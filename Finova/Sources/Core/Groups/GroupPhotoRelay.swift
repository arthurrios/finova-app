//
//  GroupPhotoRelay.swift
//  Finova
//
//  A View only member's photo (Arthur, 2026-12-31: "a view only still should show photos too").
//
//  They can not write to the group: iCloud and Google Drive make them readers, and it stays so. Their
//  phone sends the photo to the owner's phones the way it sends its push address: sealed with the
//  group's notice key, through the notice relay, which can not read it and keeps nothing. The owner's
//  phone writes it on the member's row, and the group carries it to everyone.
//
//  - A box holds about 1 KB, so a smaller photo (`steps`) goes in up to `maxParts` parts.
//  - Each part is signed by the phone's own key. The owner's phone takes it only when that key is
//    already in the member's row (`GroupDeviceKeys`), only for that member's photo, and only while the
//    member is View only. Nothing else in the group can change this way.
//  - Apple and Google may drop a quiet push. Each try starts at another part, and the owner's phone
//    keeps the parts it has, so the tries add up.
//
//  Android: `GroupPhotoRelay.kt`, the same rules and bytes.
//

import CryptoKit
import Foundation

enum GroupPhotoRelay {
    /// Base64url letters per part: with the ids and the signature it fits one box.
    static let chunkLength = 960
    /// What this build sends; `acceptedParts` is what it takes.
    static let maxParts = 4, acceptedParts = 8
    /// Side in pixels and JPEG quality, tried in order until the photo fits.
    static let steps: [(side: Int, quality: Double)] = [(112, 0.5), (96, 0.5), (96, 0.35), (80, 0.35), (64, 0.35), (48, 0.3)]
    /// Hourly while the photo is not on the row, then once a day.
    static let quickTries = 6
    static func wait(afterTries tries: Int) -> TimeInterval { tries < quickTries ? 3600 : 24 * 3600 }

    private static func sentKey(_ groupId: String, _ uid: String) -> String { "group_photo_relay:\(groupId):\(uid)" }
    private static func partsKey(_ groupId: String, _ uid: String) -> String { "group_photo_parts:\(groupId):\(uid)" }

    private static func state(_ key: String, _ db: DBHelper) -> String? {
        db.queryRows("SELECT value FROM SyncState WHERE key = ?;", [key]).first?["value"] as? String
    }

    private static func setState(_ key: String, _ value: String, _ db: DBHelper) {
        db.runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, ?);", [key, value])
    }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // MARK: - The View only member's phone

    /// The parts to send now; empty when the row already has this photo, or it is not time yet.
    static func due(_ file: Data, groupId: String, uid: String, db: DBHelper, signing: P256.Signing.PrivateKey,
                    now: Date = Date(), shrink: (Data, Int, Double) -> Data? = GroupMemberPhotos.square) -> [GroupNoticePhotoPart] {
        // The owner's phone only trusts a key that is already on the row.
        guard GroupNoticeData.deviceKeys(groupId: groupId, uid: uid, db: db)[db.syncDeviceId]
                == GroupDeviceKeys.publicKeyText(signing) else { return [] }
        let row = GroupWire.memberRowUuid(groupId: groupId, uid: uid)
        let current = db.queryRows("SELECT photo FROM FamilyGroupMembers WHERE uuid = ? AND is_deleted = 0 AND is_removed = 0;", [row])
            .first?["photo"] as? String ?? ""
        let mark = String(hash(file).prefix(16))
        let doneKey = GroupMemberPhotos.stateKey(groupId: groupId, account: uid)
        let done = state(doneKey, db)?.split(separator: "|").first.map(String.init)
        // Sent before (also while this member could still write), or another phone of theirs sent one.
        if !current.isEmpty, done == nil || done == mark {
            if done == nil { setState(doneKey, "\(mark)|\(Int(now.timeIntervalSince1970))", db) }
            return []
        }
        // mark | when | hash of what was sent | tries
        let last = state(sentKey(groupId, uid), db)?.split(separator: "|").map(String.init) ?? []
        var tries = 0
        if last.count == 4, last[0] == mark {
            if let data = Data(base64Encoded: current), hash(data) == last[2] {
                setState(doneKey, "\(mark)|\(Int(now.timeIntervalSince1970))", db)
                return []
            }
            tries = Int(last[3]) ?? 0
            guard now.timeIntervalSince1970 - (TimeInterval(last[1]) ?? 0) >= wait(afterTries: tries) else { return [] }
        }
        let limit = maxParts * chunkLength / 4 * 3
        var fitting: Data?
        for step in steps where fitting == nil {
            fitting = shrink(file, step.side, step.quality).flatMap { $0.isEmpty || $0.count > limit ? nil : $0 }
        }
        guard let photo = fitting else { return [] }
        let parts = self.parts(photo, groupId: groupId, uid: uid, device: db.syncDeviceId, key: signing, now: now)
        setState(sentKey(groupId, uid), "\(mark)|\(Int(now.timeIntervalSince1970))|\(hash(photo))|\(tries + 1)", db)
        let first = parts.isEmpty ? 0 : tries % parts.count
        return Array(parts[first...] + parts[..<first])
    }

    static func forget(groupId: String, account: String, db: DBHelper) {
        db.runStatement("DELETE FROM SyncState WHERE key = ?;", [sentKey(groupId, account)])
    }

    /// The signed parts of one photo.
    static func parts(_ photo: Data, groupId: String, uid: String, device: String, key: P256.Signing.PrivateKey,
                      now: Date) -> [GroupNoticePhotoPart] {
        let text = Array(photo.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""))
        let chunks = stride(from: 0, to: text.count, by: chunkLength).map { String(text[$0 ..< min($0 + chunkLength, text.count)]) }
        let whole = hash(photo)
        return chunks.enumerated().compactMap { index, chunk in
            var part = GroupNoticePhotoPart(u: uid, d: device, h: whole, i: index, n: chunks.count, x: chunk,
                                            ts: Int(now.timeIntervalSince1970), s: "")
            guard let signature = try? key.signature(for: message(part, groupId: groupId)) else { return nil }
            part.s = signature.rawRepresentation.base64EncodedString()
            return part
        }
    }

    static func message(_ part: GroupNoticePhotoPart, groupId: String) -> Data {
        Data("nituva-photo-v1|\(groupId)|\(part.u)|\(part.d)|\(part.h)|\(part.i)|\(part.n)|\(part.ts)|\(part.x)".utf8)
    }

    /// The sealed part (same fixed size as a notice).
    static func box(groupId: String, part: GroupNoticePhotoPart, noticeKey: Data) throws -> String {
        try GroupNoticeBox.seal(GroupNoticeContent(g: groupId, id: "", b: "", p: part), noticeKey: noticeKey)
    }

    // MARK: - The owner's phone

    /// What has arrived of one member's photo. Once it is whole, only its hash and time stay.
    private struct Arrived: Codable {
        var h: String
        var n: Int
        var t: Int
        var x: [Int: String]
    }

    /// A part arrived for a group this login owns (`GroupNoticeData.acceptAddress` opened the box).
    static func accept(_ part: GroupNoticePhotoPart, groupId: String, owner: String, db: DBHelper,
                       now: Date = Date()) -> GroupNoticeData.AddressOutcome {
        let age = now.timeIntervalSince1970 - TimeInterval(part.ts)
        guard part.u != owner, GroupNoticeData.activeMemberUids(groupId: groupId, db: db).contains(part.u),
              GroupNoticeData.isViewOnly(groupId: groupId, uid: part.u, db: db),
              (1...acceptedParts).contains(part.n), (0..<part.n).contains(part.i), part.x.utf8.count <= chunkLength,
              age <= GroupDeviceKeys.maxAge, age >= -10 * 60,
              let keyText = GroupNoticeData.deviceKeys(groupId: groupId, uid: part.u, db: db)[part.d],
              let keyData = Data(base64Encoded: keyText),
              let key = try? P256.Signing.PublicKey(rawRepresentation: keyData),
              let signatureData = Data(base64Encoded: part.s),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signatureData),
              key.isValidSignature(signature, for: message(part, groupId: groupId)) else {
            logWarning("[Notices] \(groupId.prefix(8)): a photo part was refused")
            return .refused
        }
        let row = GroupWire.memberRowUuid(groupId: groupId, uid: part.u)
        let current = db.queryRows("SELECT photo FROM FamilyGroupMembers WHERE uuid = ?;", [row]).first?["photo"] as? String ?? ""
        if let data = Data(base64Encoded: current), !data.isEmpty, hash(data) == part.h { return .unchanged }

        let stateKey = partsKey(groupId, part.u)
        var arrived = state(stateKey, db).flatMap { try? JSONDecoder().decode(Arrived.self, from: Data($0.utf8)) }
        if let known = arrived, known.h != part.h || known.n != part.n {
            // A late part of an older photo must not push out a newer one.
            guard part.ts > known.t else { return .refused }
            arrived = nil
        }
        var photo = arrived ?? Arrived(h: part.h, n: part.n, t: part.ts, x: [:])
        photo.t = max(photo.t, part.ts)
        photo.x[part.i] = part.x
        func save() {
            if let json = try? JSONEncoder().encode(photo), let text = String(data: json, encoding: .utf8) { setState(stateKey, text, db) }
        }
        guard photo.x.count == photo.n else {
            save()
            return .unchanged
        }
        let url = (0..<photo.n).compactMap { photo.x[$0] }.joined()
        photo.x = [:]
        save()
        let base64 = url.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let text = base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: text), hash(data) == part.h,
              db.runStatement("UPDATE FamilyGroupMembers SET photo = ? WHERE uuid = ?;", [text, row]) else { return .refused }
        logInfo("[Notices] \(groupId.prefix(8)): a View only member's photo written")
        return .written(groupId: groupId)
    }
}
