//
//  FamilyPartMirror.swift
//  Finova
//
//  What each limited person's part holds in iCloud, as this owner's phone last saw it. Needed to send
//  only what changed, and to take a row out again once the person may no longer see it. Local only.
//

import Foundation

enum FamilyPartMirror {
    private static func prepare(_ db: DBHelper) {
        db.runStatement("""
            CREATE TABLE IF NOT EXISTS FamilyPartRows (
                zone TEXT NOT NULL,
                tbl TEXT NOT NULL,
                uuid TEXT NOT NULL,
                payload TEXT NOT NULL,
                clocks TEXT NOT NULL,
                PRIMARY KEY (zone, tbl, uuid)
            ) WITHOUT ROWID;
            """, [])
    }

    static func load(zone: String, db: DBHelper) -> [SyncRowKey: SyncRowState] {
        prepare(db)
        var rows: [SyncRowKey: SyncRowState] = [:]
        for row in db.queryRows("SELECT tbl, uuid, payload, clocks FROM FamilyPartRows WHERE zone = ?;", [zone]) {
            guard let table = row["tbl"] as? String, let id = row["uuid"] as? String,
                  let payload = row["payload"] as? String, let clocks = row["clocks"] as? String,
                  let state = SyncCloudRecordFormat.decode(payload: payload, clocks: clocks) else { continue }
            rows[SyncRowKey(table: table, id: id)] = SyncRowState(values: state.values, clocks: state.clocks)
        }
        return rows
    }

    /// Notes rows the part now holds, and rows it lost. Doing it twice changes nothing.
    static func note(_ changes: [SyncChange], removed: [SyncRowKey], zone: String, db: DBHelper) throws {
        guard !changes.isEmpty || !removed.isEmpty else { return }
        prepare(db)
        try db.inTransaction {
            for change in changes {
                let old = db.queryRows("SELECT payload, clocks FROM FamilyPartRows WHERE zone = ? AND tbl = ? AND uuid = ?;",
                                       [zone, change.table, change.id]).first.flatMap { row -> SyncRowState? in
                    guard let payload = row["payload"] as? String, let clocks = row["clocks"] as? String,
                          let state = SyncCloudRecordFormat.decode(payload: payload, clocks: clocks) else { return nil }
                    return SyncRowState(values: state.values, clocks: state.clocks)
                }
                let row = FamilyParts.merged(old, change)
                guard db.runStatement("INSERT OR REPLACE INTO FamilyPartRows (zone, tbl, uuid, payload, clocks) VALUES (?, ?, ?, ?, ?);",
                                      [zone, change.table, change.id, SyncCloudRecordFormat.encodePayload(row.values),
                                       SyncCloudRecordFormat.encodeClocks(row.clocks)]) else {
                    throw SyncStoreError.writeFailed("family part row")
                }
            }
            for key in removed {
                db.runStatement("DELETE FROM FamilyPartRows WHERE zone = ? AND tbl = ? AND uuid = ?;", [zone, key.table, key.id])
            }
        }
    }

    static func forget(zone: String, db: DBHelper) {
        prepare(db)
        db.runStatement("DELETE FROM FamilyPartRows WHERE zone = ?;", [zone])
    }

    static func forgetAll(groupId: String, db: DBHelper) {
        prepare(db)
        let prefix = "\(FamilyParts.zonePrefix)\(groupId)-"
        db.runStatement("DELETE FROM FamilyPartRows WHERE substr(zone, 1, ?) = ?;", [prefix.count, prefix])
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [FamilyGroupStore.filledPrefix + groupId])
        FamilyDriveParts.forgetAll(groupId: groupId, db: db)
        let closed = "\(FamilyGroupStore.closedPrefix)\(groupId):"
        db.runStatement("DELETE FROM SyncState WHERE substr(key, 1, ?) = ?;", [closed.count, closed])
        let back = "\(FamilyGroupStore.backPrefix)\(groupId):"
        db.runStatement("DELETE FROM SyncState WHERE substr(key, 1, ?) = ?;", [back.count, back])
    }
}

/// The family settings on the group's own rows. Writes are local edits: the sync sends them.
enum FamilyGroupStore {
    struct Member: Equatable {
        let uid: String
        let cloudId: String?
        /// Nil: the owner never chose, and today's role counts.
        let access: FamilyAccess?
        let place: FamilyPlace?
        let isRemoved: Bool
        var isLimited: Bool { access.map { !$0.seesEverything } ?? false }
        /// Came in through Google Drive (`GroupDriveCopy.isOnDrive`).
        var isOnDrive: Bool { GroupDriveCopy.isGoogle(cloudId) }
    }

    static func members(groupId: String, db: DBHelper) -> [Member] {
        db.queryRows("""
            SELECT uid, cloud_id, access, place, is_removed FROM FamilyGroupMembers
             WHERE shared_group_id = ? AND is_deleted = 0 ORDER BY joined_at, uid;
            """, [groupId]).compactMap { row in
            (row["uid"] as? String).map {
                Member(uid: $0, cloudId: row["cloud_id"] as? String, access: FamilyAccess(text: row["access"] as? String),
                       place: FamilyPlace(text: row["place"] as? String), isRemoved: (row["is_removed"] as? Int ?? 0) != 0)
            }
        }
    }

    static func member(_ uid: String, groupId: String, db: DBHelper) -> Member? {
        members(groupId: groupId, db: db).first { $0.uid == uid }
    }

    /// True when this login sees only its part of the group.
    static func isLimited(uid: String, groupId: String, db: DBHelper) -> Bool {
        member(uid, groupId: groupId, db: db)?.isLimited ?? false
    }

    /// Saves what a person may see, and today's switches that say the same (`FamilyAccess.permissions`).
    @discardableResult
    static func save(_ access: FamilyAccess, uid: String, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroupMembers SET access = ?, permissions = ? WHERE uuid = ?;",
                        [access.text, access.permissions.asJSON, GroupWire.memberRowUuid(groupId: groupId, uid: uid)])
    }

    @discardableResult
    static func setPlace(_ place: FamilyPlace, uid: String, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroupMembers SET place = ? WHERE uuid = ? AND IFNULL(place, '') <> ?;",
                        [place.text, GroupWire.memberRowUuid(groupId: groupId, uid: uid), place.text])
            && db.lastChangeCount > 0
    }

    static func clearPlace(uid: String, groupId: String, db: DBHelper) {
        db.runStatement("UPDATE FamilyGroupMembers SET place = NULL WHERE uuid = ?;", [GroupWire.memberRowUuid(groupId: groupId, uid: uid)])
    }

    /// No push from the group to a limited person: it says what they may not see. Their own phone makes
    /// their alerts (`FamilyAlerts`).
    @discardableResult
    static func clearAddresses(uid: String, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroupMembers SET push_tokens = NULL WHERE uuid = ? AND IFNULL(push_tokens, '{}') <> '{}';",
                        [GroupWire.memberRowUuid(groupId: groupId, uid: uid)]) && db.lastChangeCount > 0
    }

    /// One text column of a member's row (`GroupWire.notes`, `GroupWire.share`).
    static func text(_ column: String, uid: String, groupId: String, db: DBHelper) -> String? {
        db.queryRows("SELECT \(column) AS v FROM FamilyGroupMembers WHERE uuid = ?;",
                     [GroupWire.memberRowUuid(groupId: groupId, uid: uid)]).first?["v"] as? String
    }

    /// Writes only a real change: the same text again must not make the sync send the row.
    @discardableResult
    static func setText(_ column: String, _ text: String, uid: String, groupId: String, db: DBHelper) -> Bool {
        db.runStatement("UPDATE FamilyGroupMembers SET \(column) = ? WHERE uuid = ? AND IFNULL(\(column), '') <> ?;",
                        [text, GroupWire.memberRowUuid(groupId: groupId, uid: uid), text])
    }

    static func notes(of uid: String, groupId: String, db: DBHelper) -> FamilyNotes {
        FamilyText.read(FamilyNotes.self, text(GroupWire.notes, uid: uid, groupId: groupId, db: db)) ?? FamilyNotes()
    }

    static func setNotes(_ notes: FamilyNotes, uid: String, groupId: String, db: DBHelper) -> Bool {
        FamilyText.write(notes).map { setText(GroupWire.notes, $0, uid: uid, groupId: groupId, db: db) } ?? false
    }

    // MARK: - Single expenses

    static func visibility(groupId: String, db: DBHelper) -> [String: [String: Bool]] {
        guard let text = db.queryRows("SELECT family_visibility AS v FROM FamilyGroups WHERE uuid = ?;", [groupId]).first?["v"] as? String
        else { return [:] }
        return (try? JSONDecoder().decode([String: [String: Bool]].self, from: Data(text.utf8))) ?? [:]
    }

    @discardableResult
    static func setVisibility(_ shown: Bool?, of transaction: String, for uid: String, groupId: String, db: DBHelper) -> Bool {
        var all = visibility(groupId: groupId, db: db)
        all[transaction, default: [:]][uid] = shown
        if all[transaction]?.isEmpty == true { all[transaction] = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let text = (try? encoder.encode(all)).flatMap({ String(data: $0, encoding: .utf8) }) else { return false }
        return db.runStatement("UPDATE FamilyGroups SET family_visibility = ? WHERE uuid = ?;", [text, groupId])
    }

    /// The amounts the owner's phone worked out, on a limited person's phone.
    static func partView(groupId: String, db: DBHelper) -> FamilyPartView {
        FamilyPartView(text: partViewText(groupId: groupId, db: db))
    }

    /// Nil until the owner's phone sent it.
    static func partViewText(groupId: String, db: DBHelper) -> String? {
        db.queryRows("SELECT part_view AS v FROM FamilyGroups WHERE uuid = ?;", [groupId]).first?["v"] as? String
    }

    // MARK: - The owner's notes

    static let closedPrefix = "family_closed:"
    static let filledPrefix = "family_filled:"
    static let backPrefix = "family_back:"

    /// When the person got the whole group back, while their part still stays.
    static func back(uid: String, groupId: String, db: DBHelper) -> Date? {
        (db.queryRows("SELECT value FROM SyncState WHERE key = ?;", ["\(backPrefix)\(groupId):\(uid)"]).first?["value"] as? String)
            .flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
    }

    static func setBack(_ date: Date?, uid: String, groupId: String, db: DBHelper) {
        let key = "\(backPrefix)\(groupId):\(uid)"
        guard let date else { db.runStatement("DELETE FROM SyncState WHERE key = ?;", [key]); return }
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [key, String(date.timeIntervalSince1970)])
    }

    /// The day every part was last brought up to date with nothing left to do. Nil: do it again.
    static func filledDay(groupId: String, db: DBHelper) -> String? {
        db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [filledPrefix + groupId]).first?["value"] as? String
    }

    static func setFilledDay(_ day: String?, groupId: String, db: DBHelper) {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [filledPrefix + groupId, day])
    }

    /// The person uses their part, and can no longer open the group's own zone.
    static func isClosed(uid: String, groupId: String, db: DBHelper) -> Bool {
        db.queryRows("SELECT 1 AS x FROM SyncState WHERE key = ?;", ["\(closedPrefix)\(groupId):\(uid)"]).first != nil
    }

    static func setClosed(_ closed: Bool, uid: String, groupId: String, db: DBHelper) {
        let key = "\(closedPrefix)\(groupId):\(uid)"
        if closed {
            db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, '1');", [key])
        } else {
            db.runStatement("DELETE FROM SyncState WHERE key = ?;", [key])
        }
    }
}
