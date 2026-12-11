//
//  DriveSyncCloud.swift
//  Finova
//
//  Sync through the user's Google Drive app data folder (docs/cloud-sync-plan.md section 5.2,
//  docs/sync-wire-format.md "Google Drive"). The same merge core as iCloud; only the transport
//  differs.
//
//  Drive stores files, with no records and no locks, so each device writes only its own files and
//  never edits one: a device's changes are numbered files, `changes` 1, 2, 3… Receiving reads every
//  device's files after the last number it applied. Merging is field by field with clocks, so the
//  order between devices does not matter, and reading a file twice changes nothing.
//
//  Files are flat (no folders) and found by their app properties:
//    space  = the Nituva account (one space per login, decided 2026-12-10)
//    kind   = owner | changes
//    device = the writer's device id (changes)
//    seq    = the file number, 10 digits (changes)
//  Not built yet: snapshots and the cleanup of old change files (plan 5.2).
//

import Foundation

/// One file in the Drive app data folder.
struct DriveFile: Codable, Equatable {
    let id: String
    let name: String
    let appProperties: [String: String]?
    var createdTime: String? = nil
}

/// The few Drive calls sync needs. The app uses `DriveRESTClient`; tests use a fake folder.
protocol DriveAPI: AnyObject {
    /// Every file whose app properties match all of `properties`.
    func list(properties: [String: String]) throws -> [DriveFile]
    func download(id: String) throws -> Data
    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile
    func delete(id: String) throws
}

enum DriveSyncError: Error, LocalizedError {
    case notConnected
    case http(Int, String)
    case badFile(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Google Drive is not connected on this device"
        case .http(let code, let body): return "Google Drive answered \(code): \(body.prefix(300))"
        case .badFile(let name): return "A sync file on Google Drive could not be read: \(name)"
        }
    }
}

/// The wire form of one change: `{"t","id","v","c","s"}` (wire format section 1).
struct DriveWireChange: Codable {
    let t: String
    let id: String
    let v: [String: SyncValue]
    let c: [String: String]
    let s: Int

    init(_ change: SyncChange) {
        t = change.table
        id = change.id
        v = change.values
        c = change.clocks.mapValues(\.description)
        s = change.schema
    }

    var change: SyncChange {
        SyncChange(table: t, id: id, values: v, clocks: c.compactMapValues(HybridLogicalClock.init), schema: s)
    }
}

final class DriveSyncCloud: SyncTransport, @unchecked Sendable {
    static let maxChangesPerFile = 500

    let placeName = "Google Drive"
    private let api: DriveAPI
    private let space: String
    private let device: String
    private let lock = NSLock()
    /// The next number for this device's change files, once known.
    private var nextSeq: Int?

    var onFetched: ((Int) -> Void)?
    var shouldKeepWaiting: () -> Bool = { true }
    var accountChanged: Bool { false }
    var spaceWasReset: Bool { false }

    init(api: DriveAPI, space: String, device: String) {
        self.api = api
        self.space = space
        self.device = device
    }

    func beginRun() {
        // Read the stop check when asked: the controller sets it after this call.
        if let rest = api as? DriveRESTClient {
            rest.beginRun(shouldKeepWaiting: { [weak self] in self?.shouldKeepWaiting() ?? false })
        }
    }
    func clearFlags() {}
    var waitBudget: TimeInterval {
        get { (api as? DriveRESTClient)?.waitBudget ?? DriveRESTClient.defaultWaitBudget }
        set { (api as? DriveRESTClient)?.waitBudget = newValue }
    }
    func ensureRealtime() throws {}
    func isReachable() throws -> Bool {
        guard let rest = api as? DriveRESTClient else { return true }
        return rest.isConnected
    }

    // MARK: - Owner marker

    func accountMarker() throws -> String? {
        try api.list(properties: ["space": space, "kind": "owner"]).first?.appProperties?["account"]
    }

    func claim(account: String) throws {
        guard try accountMarker() == nil else { return }
        let body = try JSONEncoder().encode(["account": account])
        _ = try api.create(name: "\(space).owner.json",
                           properties: ["space": space, "kind": "owner", "account": account], data: body)
    }

    // MARK: - Receive

    /// The pull token: the last file number applied per device, as JSON.
    static func decodeToken(_ token: String?) -> [String: Int] {
        guard let token, let data = token.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return map
    }

    static func encodeToken(_ map: [String: Int]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(data: (try? encoder.encode(map)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    }

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        var applied = Self.decodeToken(token)
        let unread = try api.list(properties: ["space": space, "kind": "changes"])
            .compactMap { file -> (device: String, seq: Int, file: DriveFile)? in
                guard let device = file.appProperties?["device"],
                      let seq = file.appProperties?["seq"].flatMap(Int.init) else { return nil }
                return seq > (applied[device] ?? 0) ? (device, seq, file) : nil
            }
            .sorted { ($0.device, $0.seq) < ($1.device, $1.seq) }

        var changes: [SyncChange] = []
        var waiting = false
        var blocked: Set<String> = []
        for entry in unread {
            if blocked.contains(entry.device) { continue }
            // A device's files are applied in number order with no gap: the read position says
            // "everything up to here", so a file the list does not show yet must not be jumped.
            guard entry.seq == (applied[entry.device] ?? 0) + 1 else {
                logWarning("[Sync] Drive file \(entry.seq) of device \(entry.device) waits for an earlier one")
                blocked.insert(entry.device)
                continue
            }
            if !changes.isEmpty, changes.count >= limit { waiting = true; break }
            let data = try api.download(id: entry.file.id)
            changes += try Self.decodeLines(data, name: entry.file.name)
            applied[entry.device] = entry.seq
            onFetched?(changes.count)
        }
        return SyncPullPage(changes: changes, nextToken: Self.encodeToken(applied), hasMore: waiting)
    }

    static func decodeLines(_ data: Data, name: String) throws -> [SyncChange] {
        guard let text = String(data: data, encoding: .utf8) else { throw DriveSyncError.badFile(name) }
        let decoder = JSONDecoder()
        return try text.split(separator: "\n").map { line in
            guard let wire = try? decoder.decode(DriveWireChange.self, from: Data(line.utf8)) else {
                throw DriveSyncError.badFile(name)
            }
            return wire.change
        }
    }

    static func encodeLines(_ changes: [SyncChange]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let lines = changes.compactMap { try? encoder.encode(DriveWireChange($0)) }
            .compactMap { String(data: $0, encoding: .utf8) }
        return Data(lines.joined(separator: "\n").utf8)
    }

    // MARK: - Send

    func push(_ changes: [SyncChange], from device: String) throws {
        guard !changes.isEmpty else { return }
        let cached = lock.withLock { nextSeq }
        var seq = try cached ?? nextFileNumber()
        var start = 0
        while start < changes.count {
            let batch = Array(changes[start..<min(start + Self.maxChangesPerFile, changes.count)])
            let number = String(format: "%010d", seq)
            _ = try api.create(
                name: "\(space).\(self.device).changes.\(number).jsonl",
                properties: ["space": space, "kind": "changes", "device": self.device, "seq": String(seq)],
                data: Self.encodeLines(batch))
            seq += 1
            lock.withLock { nextSeq = seq }
            start += batch.count
        }
    }

    private func nextFileNumber() throws -> Int {
        let own = try api.list(properties: ["space": space, "kind": "changes", "device": device])
        return (own.compactMap { $0.appProperties?["seq"].flatMap(Int.init) }.max() ?? 0) + 1
    }

    // MARK: - Test panel

    /// Deletes every file of this space (test runs only).
    func deleteSpace() throws {
        for file in try api.list(properties: ["space": space]) { try api.delete(id: file.id) }
        lock.withLock { nextSeq = nil }
    }

    func fileCount() throws -> Int { try api.list(properties: ["space": space]).count }

    /// Test panel: per device, how many change files and their numbers (first-last, gaps listed).
    func fileSummary() throws -> String {
        let files = try api.list(properties: ["space": space])
        var byDevice: [String: [Int]] = [:]
        var owners = 0
        for file in files {
            if file.appProperties?["kind"] == "owner" { owners += 1; continue }
            guard let device = file.appProperties?["device"],
                  let seq = file.appProperties?["seq"].flatMap(Int.init) else { continue }
            byDevice[device, default: []].append(seq)
        }
        var lines = ["\(files.count) files, \(owners) owner, this device \(device)"]
        for (device, seqs) in byDevice.sorted(by: { $0.key < $1.key }) {
            let sorted = seqs.sorted()
            let missing = Set(1...(sorted.last ?? 1)).subtracting(sorted).sorted()
            let doubles = sorted.count - Set(sorted).count
            lines.append("\(device): \(sorted.count) files, \(sorted.first ?? 0)-\(sorted.last ?? 0), missing \(missing.prefix(10)), doubles \(doubles)")
        }
        // The newest 3 files of each other device: when written, and which fields they carry.
        for file in files where file.appProperties?["kind"] == "changes" && file.appProperties?["device"] != device {
            guard let seq = file.appProperties?["seq"].flatMap(Int.init),
                  let other = file.appProperties?["device"],
                  seq > (byDevice[other]?.max() ?? 0) - 3 else { continue }
            let changes = (try? Self.decodeLines(api.download(id: file.id), name: file.name)) ?? []
            var fields: [String: Int] = [:]
            for change in changes { for field in change.values.keys { fields["\(change.table).\(field)", default: 0] += 1 } }
            let top = fields.sorted { $0.value > $1.value }.prefix(4).map { "\($0.key)×\($0.value)" }
            let clocks = changes.flatMap { $0.clocks.values }.map(\.description).sorted()
            lines.append("  \(other) #\(seq) at \(file.createdTime ?? "?"): \(changes.count) changes \(top), clocks \(clocks.first?.prefix(16) ?? "")…\(clocks.last?.prefix(16) ?? "")")
        }
        return lines.joined(separator: "\n")
    }
}
