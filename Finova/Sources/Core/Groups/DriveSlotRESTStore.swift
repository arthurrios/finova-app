//
//  DriveSlotRESTStore.swift
//  Finova
//
//  The Google Drive calls of `SlotDriveFolder`. Checked against real Google on 2026-12-31
//  (`tools/drive-file-test --slots`):
//  - Slots are opened by id. Google's search did not show them to a member in time.
//  - The writer is the one of the newest VERSION. The file's own `lastModifyingUser` also changes when
//    the owner only edits the app properties.
//

import Foundation

final class DriveSlotRESTStore: DriveSlotStore, @unchecked Sendable {
    private struct SlotFile: Decodable {
        let id: String
        let trashed: Bool?
        let appProperties: [String: String]?
        let headRevisionId: String?
    }
    private struct Page: Decodable {
        struct Item: Decodable {
            let id: String
            let lastModifyingUser: DriveFileOwner?
        }
        let nextPageToken: String?
        let revisions: [Item]?
    }

    static let personKey = "person"
    /// On the owner's slot: `more1`, `more2`… = the id of a slot added later, for a person who took the
    /// place of a removed one.
    static let moreKey = "more"

    static func more(_ properties: [String: String]?) -> [String] {
        (properties ?? [:]).filter { $0.key.hasPrefix(moreKey) && !$0.value.isEmpty }
            .sorted { $0.key.count == $1.key.count ? $0.key < $1.key : $0.key.count < $1.key.count }.map(\.value)
    }

    /// Called on each `slots()`: true when a slot added later is closed for this account (not picked
    /// yet). The rest of the group goes on.
    var onLaterSlotClosed: ((Bool) -> Void)?

    private let ids: [String]
    /// Sends one signed request (`DriveRESTClient.send`): waits, retries and the token are there.
    private let send: ((String) throws -> URLRequest) throws -> Data
    private let lock = NSLock()
    /// "slot@version" → writer. The writer of a version never changes.
    private var writers: [String: String] = [:]

    init(ids: [String], send: @escaping ((String) throws -> URLRequest) throws -> Data) {
        self.ids = ids
        self.send = send
    }

    /// Throws `http(404)` when a slot is gone or closed for this account: the caller decides what that
    /// means. Part of a group is never returned as if it were all of it.
    func slots() throws -> [DriveSlot] {
        let main = try ids.concurrentMap(slot)
        let later = Self.more(main.first?.1).filter { !ids.contains($0) }
        let more: [DriveSlot?] = try later.concurrentMap { id in
            do { return try self.slot(id).0 } catch DriveSyncError.http(let code, _) where code == 403 || code == 404 { return nil }
        }
        onLaterSlotClosed?(more.contains { $0 == nil })
        return main.map(\.0) + more.compactMap { $0 }
    }

    private func slot(_ id: String) throws -> (DriveSlot, [String: String]?) {
        let data = try get("files/\(id)", ["fields": "id,trashed,appProperties,headRevisionId"])
        let file = try JSONDecoder().decode(SlotFile.self, from: data)
        if file.trashed == true { throw DriveSyncError.http(404, "slot in the trash") }
        guard let head = file.headRevisionId else {
            throw DriveSyncError.badFile("slot \(id)")
        }
        let person = file.appProperties?[Self.personKey].flatMap { $0.isEmpty ? nil : $0 }
        return (DriveSlot(id: id, person: person, revision: head,
                          lastWriter: person == nil ? nil : try writer(slot: id, revision: head)), file.appProperties)
    }

    func revisions(slot: String) throws -> [DriveSlotRevision] {
        var out: [DriveSlotRevision] = []
        var token: String?
        repeat {
            var query = ["pageSize": "1000", "fields": "nextPageToken,revisions(id,lastModifyingUser(permissionId))"]
            query["pageToken"] = token
            let page = try JSONDecoder().decode(Page.self, from: get("files/\(slot)/revisions", query))
            out += (page.revisions ?? []).map { DriveSlotRevision(id: $0.id, writer: $0.lastModifyingUser?.permissionId) }
            token = page.nextPageToken
        } while token != nil
        lock.withLock { for item in out { writers["\(slot)@\(item.id)"] = item.writer } }
        return out
    }

    func read(slot: String, revision: String) throws -> Data {
        try get("files/\(slot)/revisions/\(revision)", ["alt": "media"])
    }

    func write(slot: String, data: Data) throws -> String {
        let url = Self.url("upload/drive/v3/files/\(slot)", ["uploadType": "media", "fields": "id,headRevisionId"])
        let answer = try send { token in
            var request = URLRequest(url: url)
            request.httpMethod = "PATCH"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            return request
        }
        guard let head = try JSONDecoder().decode(SlotFile.self, from: answer).headRevisionId else {
            throw DriveSyncError.badFile("slot \(slot)")
        }
        return head
    }

    private func writer(slot: String, revision: String) throws -> String? {
        if let known = lock.withLock({ writers["\(slot)@\(revision)"] }) { return known }
        return try revisions(slot: slot).first { $0.id == revision }?.writer
    }

    private func get(_ path: String, _ query: [String: String]) throws -> Data {
        let url = Self.url("drive/v3/\(path)", query)
        return try send { token in
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return request
        }
    }

    private static func url(_ path: String, _ query: [String: String]) -> URL {
        var parts = URLComponents(string: "https://www.googleapis.com/\(path)")!
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return parts.url!
    }
}

extension Array {
    /// Runs one Google call per element at the same time: one after the other, a group's 6 files take
    /// seconds. Same order as the array; throws the first failure.
    func concurrentMap<T>(_ work: (Element) throws -> T) throws -> [T] {
        var results = [Result<T, Error>?](repeating: nil, count: count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let result = Result { try work(self[index]) }
            lock.withLock { results[index] = result }
        }
        return try results.map { try $0!.get() }
    }
}
