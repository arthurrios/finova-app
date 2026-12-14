//
//  GroupSyncController.swift
//  Finova
//
//  Syncs every family group this login reaches, one `SyncSession` per group, one after the other,
//  after the personal pass (`SyncController` calls `runAll` once at the end of a pass, and routes
//  shared-database pushes here). Each group is its own space: store =
//  `DatabaseSyncStore(space: .group(id))`, cloud = `GroupGuardedCloud` around the group's zone.
//  Personal rows are never read or written here.
//
//  - Hydration per group is the group store's `firstPullDone` (`isHydrated`).
//  - A group zone that is gone (owner deleted the group, or removed this login) is removed from
//    this device: backup, rows out with no tombstones (`GroupLocalStore.removeGroupLocally`).
//  - Owner's phones: refused fields are restamped (sent back), members' device lists are vouched
//    for, and the share follows the member rows (`applySharePermissions`).
//  - `onChanges` gets each run's `report.changed` and who made what (group activity notices, step 5).
//

import CloudKit
import Foundation

/// What the group sync needs from one group's cloud on top of `SyncCloud`.
protocol GroupZoneCloud: SyncCloud {
    /// The zone was deleted, or this login can no longer reach it.
    var zoneWasDeleted: Bool { get }
    func clearFlags()
    func beginRun()
}

extension CloudKitSyncCloud: GroupZoneCloud {}

struct GroupSyncStatus: Equatable {
    var lastRun: Date?
    var lastStatus: SyncRunStatus?
    var lastError: String?
    var hydrated = false
    var pulled = 0
    var sent = 0
    var refusedFields = 0
}

/// One group run's result for the activity callback.
struct GroupRunChanges {
    let groupId: String
    /// The login this run synced for (this phone's user).
    var account: String = ""
    let changed: Set<SyncRowKey>
    /// Member uid of the maker of each accepted change, where known.
    let makers: [SyncRowKey: String]
    /// True for the run that did the group's first full pull on this device (no notices then).
    let wasFirstPull: Bool
    /// Each changed row before the run (nil inside = no row yet) and after it. Empty on a first pull.
    var before: [SyncRowKey: SyncRowState?] = [:]
    var after: [SyncRowKey: SyncRowState] = [:]
}

final class GroupSyncController {
    static let defaultBackend: GroupCloudBackend = {
        #if DEBUG || DEMO
        // Screenshot demo on a simulator with no iCloud (`-GroupsDemo`, never in Release).
        if GroupsDemo.isOn { return GroupsDemo.backend }
        #endif
        return CloudKitGroupBackend()
    }()
    static let shared: GroupSyncController = {
        #if DEBUG || DEMO
        let controller = GroupsDemo.isOn ? GroupSyncController(makeCloud: GroupsDemo.cloud(for:)) : GroupSyncController()
        #else
        let controller = GroupSyncController()
        #endif
        controller.onChanges = { GroupActivityNotifier.shared.handle($0) }
        controller.onGroupRemoved = {
            GroupActivityNotifier.shared.groupGone(groupId: $0, name: $1, ownerUid: $2, account: $3)
        }
        return controller
    }()

    private let db: DBHelper
    private let backend: GroupCloudBackend?
    private let makeCloud: (GroupZoneTarget) -> GroupZoneCloud
    private let backup: (String) -> Bool
    private let cloudIdentity: () -> String?
    /// The group runs, the service and the push path may come from different threads: one at a time.
    private let runLock = NSRecursiveLock()
    private var clouds: [GroupZoneTarget: GroupZoneCloud] = [:]
    private var statusByGroup: [String: GroupSyncStatus] = [:]
    private var lastListed = Date.distantPast
    /// How often the zone list is read from iCloud on a normal pass (a push or launch reads it at once).
    static let listInterval: TimeInterval = 300

    /// Called after a group run that changed rows on this device (any thread).
    var onChanges: ((GroupRunChanges) -> Void)?
    /// Called after a JOINED group was removed from this device because its zone is gone (the
    /// owner deleted it, or removed this login): group id, its name, the owner's uid, this login.
    var onGroupRemoved: ((String, String, String, String) -> Void)?

    init(db: DBHelper = .shared, backend: GroupCloudBackend? = GroupSyncController.defaultBackend,
         backup: ((String) -> Bool)? = nil,
         cloudIdentity: (() -> String?)? = nil,
         makeCloud: ((GroupZoneTarget) -> GroupZoneCloud)? = nil) {
        self.db = db
        self.backend = backend
        self.cloudIdentity = cloudIdentity ?? { try? backend?.currentUserRecordName() }
        self.backup = backup ?? { reason in
            BackupService.shared.createBackup(tag: reason, snapshot: { db.snapshotDatabase(tag: $0) }) != nil
        }
        self.makeCloud = makeCloud ?? { target in
            CloudKitSyncCloud(systemFields: SyncSystemFieldsCache(db: db), scope: target.scope, zoneID: target.zoneID)
        }
    }

    // MARK: - When groups run

    /// Family groups do not follow the personal sync switch, its clouds or the Plus gate: a group
    /// lives in iCloud by itself, and a member may join without buying anything (subscription plan
    /// 2b). Only a login that already holds a group here is run, so nobody else gets iCloud calls.
    static func runsWithoutPersonalSync(holdsGroup: Bool, syncPaused: Bool) -> Bool {
        holdsGroup && !syncPaused
    }

    /// A group zone is registered on this device for `account`.
    func holdsGroup(account: String) -> Bool {
        !GroupLocalStore.registeredZones(account: account, db: db).isEmpty
    }

    // MARK: - Status

    func status(groupId: String) -> GroupSyncStatus? { runLock.withLock { statusByGroup[groupId] } }
    var statuses: [String: GroupSyncStatus] { runLock.withLock { statusByGroup } }

    /// The group's first full pull is done on this device. Before it: no delete, no generated row,
    /// no repair in the group (`GroupRules` `hydrated`).
    func isHydrated(groupId: String, account: String) -> Bool {
        GroupLocalStore.isHydrated(groupId: groupId, account: account, db: db)
    }

    // MARK: - Push

    /// True for a silent push about the shared database (a group this login joined changed).
    static func isSharedDatabasePush(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let note = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKDatabaseNotification,
              note.containerIdentifier == SyncCloudRecordFormat.containerId else { return false }
        return note.databaseScope == .shared
    }

    // MARK: - Runs

    /// Every group of this login, one after the other. Never throws: a failure stays on its group.
    @discardableResult
    func runAll(account: String, refreshList: Bool = false,
                shouldStop: () -> Bool = { false }) -> [String: SyncRunReport] {
        runLock.lock()
        defer { runLock.unlock() }
        if let user = UserDefaultsManager.getUser()?.name, db === DBHelper.shared {
            GroupCloudKitService.shared.acceptPendingShare(account: account, memberName: user)
        }
        let targets = targets(account: account, refreshList: refreshList)
        guard !targets.isEmpty else { return [:] }
        if backend != nil { try? backend?.ensureSharedSubscription() }

        var reports: [String: SyncRunReport] = [:]
        for target in targets {
            if shouldStop() { break }
            do {
                reports[target.groupId] = try run(target, account: account)
            } catch {
                logError("[Groups] \(target.groupId.prefix(8)) run failed: \(error)")
                statusByGroup[target.groupId, default: GroupSyncStatus()].lastRun = Date()
                statusByGroup[target.groupId, default: GroupSyncStatus()].lastError = "\(error)"
            }
        }
        return reports
    }

    /// The zones to run: the ones this device registered, plus any the iCloud lists show (a group
    /// joined on another phone of this login, or owned and made there). Gone joined zones go.
    private func targets(account: String, refreshList: Bool) -> [GroupZoneTarget] {
        var known = GroupLocalStore.registeredZones(account: account, db: db)
        guard let backend, refreshList || Date().timeIntervalSince(lastListed) > Self.listInterval else { return known }
        do {
            let joined = try backend.sharedZoneIDs().compactMap(GroupZoneTarget.init(zoneID:))
            let owned = try backend.ownGroupZoneIDs().compactMap(GroupZoneTarget.init(zoneID:))
            lastListed = Date()
            let listed = Set(joined + owned)
            for target in listed where !known.contains(target) {
                GroupLocalStore.registerZone(target, account: account, db: db)
                known.append(target)
            }
            // A joined group this device holds in full, no longer in the shared database: removed
            // from the group, or the group was deleted.
            for target in known where !target.ownedHere && !listed.contains(target) && isHydrated(groupId: target.groupId, account: account) {
                removeGone(target, account: account)
                known.removeAll { $0 == target }
            }
        } catch {
            logWarning("[Groups] Could not list group zones: \(error)")
        }
        return known
    }

    private func cloud(_ target: GroupZoneTarget) -> GroupZoneCloud {
        if let cloud = clouds[target] { return cloud }
        let made = makeCloud(target)
        clouds[target] = made
        return made
    }

    private func removeGone(_ target: GroupZoneTarget, account: String) {
        let group = GroupSpaceStore.load(groupId: target.groupId, db: db)  // read before it goes
        do {
            try GroupLocalStore.removeGroupLocally(groupId: target.groupId, account: account, db: db,
                                                   backup: backup, reason: "gone")
        } catch {
            logError("[Groups] Could not remove gone group \(target.groupId.prefix(8)): \(error)")
            return
        }
        clouds[target] = nil
        statusByGroup[target.groupId] = nil
        if !target.ownedHere, let group {
            onGroupRemoved?(group.id, group.name, group.ownerUid, account)
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .familyGroupsChanged, object: nil) }
    }

    /// One group: pull (judged), merge, send. Then the owner's follow-ups.
    @discardableResult
    func run(_ target: GroupZoneTarget, account: String) throws -> SyncRunReport {
        runLock.lock()
        defer { runLock.unlock() }
        let groupId = target.groupId
        let store = GroupSpaceStore.syncStore(db: db, account: account, groupId: groupId, backup: backup)
        let wasHydrated = store.firstPullDone
        let zone = cloud(target)
        zone.beginRun()
        let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
        if let local = store.currentLocalClock() { clock.observe(local) }
        let guarded = GroupGuardedCloud(inner: zone, groupId: groupId, me: account, myCloudId: cloudIdentity(),
                                        zoneOwnerCloudId: target.zoneOwner, store: store, clock: clock,
                                        loadGroup: { [db] in GroupSpaceStore.load(groupId: groupId, db: db) })
        let session = SyncSession(store: store, cloud: guarded, clock: clock) { [db] changed in
            Self.afterApply(changed, db: db)
        }
        var report = try session.run()

        if zone.zoneWasDeleted {
            zone.clearFlags()
            removeGone(target, account: account)
            return report
        }
        GroupLocalStore.registerZone(target, account: account, db: db)

        // Owner's phones: send back refused values, vouch for members' device lists.
        var restamped = false
        if !guarded.restores.isEmpty || !guarded.endorsements.isEmpty {
            for (key, fields) in guarded.restores {
                GroupLocalStore.restamp(key, fields: fields, clock: clock, db: db)
            }
            for key in guarded.endorsements {
                GroupLocalStore.restamp(key, fields: [GroupWire.deviceIds], clock: clock, db: db)
            }
            restamped = true
        }
        // This phone in this login's member row (a second phone of a member, or of the owner).
        if store.firstPullDone, var me = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(account),
           !me.deviceIds.contains(db.syncDeviceId) {
            me.deviceIds.insert(db.syncDeviceId)
            restamped = GroupSpaceStore.saveMember(me, groupId: groupId, db: db, account: account) || restamped
        }
        // Group rows that point at this login's personal custom categories get a group copy, so
        // every member sees the name. Only after the first full pull (the copy uuid is fixed).
        if store.firstPullDone {
            do {
                if try GroupCategoryCopies.ensure(groupId: groupId, account: account, db: db) > 0 {
                    restamped = true
                    Self.afterApply([SyncRowKey(table: "categories", id: "")], db: db)
                }
            } catch {
                logWarning("[Groups] Category copies not added: \(error)")
            }
        }
        if guarded.needsRepull {
            // Phones became known in this pull: read the zone again so their changes are judged anew.
            db.runStatement("DELETE FROM SyncState WHERE key = ?;",
                            ["sync_pull_token@\(SyncPlace.icloud.rawValue)\(SyncSpace.group(groupId).stateSuffix):\(account)"])
        }
        if restamped || guarded.needsRepull {
            let second = try SyncSession(store: store, cloud: guarded, clock: clock) { [db] changed in
                Self.afterApply(changed, db: db)
            }.run()
            report.changed.formUnion(second.changed)
            report.pushedChanges += second.pushedChanges
            report.pulledChanges += second.pulledChanges
        }

        if backend != nil, target.ownedHere, report.changed.contains(where: { $0.table == GroupWire.membersTable }) {
            do { try GroupCloudKitService.shared.applySharePermissions(groupId: groupId, account: account) } catch {
                logWarning("[Groups] Share not updated: \(error)")
            }
        }

        var status = statusByGroup[groupId] ?? GroupSyncStatus()
        status.lastRun = Date()
        status.lastStatus = report.status
        status.lastError = nil
        status.hydrated = store.firstPullDone
        status.pulled = report.pulledChanges
        status.sent = report.pushedChanges
        status.refusedFields = guarded.refusals.values.reduce(0) { $0 + $1.count }
        statusByGroup[groupId] = status

        if !report.changed.isEmpty {
            var changes = GroupRunChanges(groupId: groupId, account: account, changed: report.changed,
                                          makers: guarded.makers.filter { report.changed.contains($0.key) },
                                          wasFirstPull: !wasHydrated)
            if wasHydrated {
                changes.before = guarded.before.filter { report.changed.contains($0.key) }
                for key in report.changed { changes.after[key] = store.row(key) }
            }
            GroupChangeLog.record(changes, db: db)
            onChanges?(changes)
        }
        logInfo("[Groups] \(groupId.prefix(8)) run: \(report.status.rawValue), pulled \(report.pulledChanges), sent \(report.pushedChanges), refused \(status.refusedFields)")
        return report
    }

    /// The same follow-up jobs as an inbound personal change: caches, screens and reminders.
    private static func afterApply(_ changed: Set<SyncRowKey>, db: DBHelper) {
        TransactionRepository.invalidateCache()
        guard db === DBHelper.shared, !changed.isEmpty else { return }
        let txUuids = changed.filter { $0.table == "transactions" }.map(\.id)
        let ids = txUuids.compactMap {
            db.queryRows("SELECT id FROM Transactions WHERE uuid = ? AND is_deleted = 0;", [$0]).first?["id"] as? Int
        }
        let tables = Set(changed.map(\.table))
        DispatchQueue.main.async {
            if tables.contains("categories") {
                // The group's categories changed: names and pickers read them again.
                CategoryCatalog.shared.reload()
                NotificationCenter.default.post(name: .categoriesDidChange, object: nil)
            }
            let repo = TransactionRepository(db: db)
            for id in ids { repo.reconcileNotifications(forLocalId: id) }
            if !txUuids.isEmpty { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
            if tables.contains("budgets") { NotificationCenter.default.post(name: .budgetDataChanged, object: nil) }
            if tables.contains("budget_allocations") { NotificationCenter.default.post(name: .allocationDataChanged, object: nil) }
            if tables.contains("credit_cards") || tables.contains("credit_card_statements") {
                NotificationCenter.default.post(name: .creditCardDataChanged, object: nil)
                StatementNotificationManager.shared.rescheduleAllNotifications()
            }
            if tables.contains("wallets") || tables.contains("wallet_entries") || tables.contains("currency_budgets") {
                NotificationCenter.default.post(name: .walletDataChanged, object: nil)
            }
            if tables.contains("currency_budget_allocations") {
                NotificationCenter.default.post(name: .allocationDataChanged, object: nil)
            }
            // The group row holds the owner's adjusted balance: balances read it.
            if tables.contains(GroupWire.groupsTable) {
                NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
            }
            if tables.contains(GroupWire.groupsTable) || tables.contains(GroupWire.membersTable) {
                NotificationCenter.default.post(name: .familyGroupsChanged, object: nil)
            }
        }
    }
}
