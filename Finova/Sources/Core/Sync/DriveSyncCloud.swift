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
//    kind   = owner | changes | generation | plus ("plus until" record, SyncPlusRecord)
//    device = the writer's device id (changes)
//    seq    = the file number, 10 digits (changes)
//  Receiving downloads several files at once and keeps them on the device until applied.
//  Not built yet: snapshots and the cleanup of old change files (plan 5.2).
//

import Foundation

/// One file in the Drive app data folder.
struct DriveFile: Codable, Equatable {
    let id: String
    let name: String
    let appProperties: [String: String]?
    var createdTime: String? = nil
    /// Who owns the file, as Google stamps it (only asked for in a family group's folder). A
    /// changed app can not fake it: it is the group's join proof (`SyncChange.savedBy`).
    var owners: [DriveFileOwner]? = nil

    /// The owner's Google permission id, when Drive gave it.
    var ownerId: String? { owners?.first?.permissionId }
}

struct DriveFileOwner: Codable, Equatable {
    let permissionId: String?
}

/// The few Drive calls sync needs. The app uses `DriveRESTClient`; tests use a fake folder.
protocol DriveAPI: AnyObject {
    /// Every file whose app properties match all of `properties`.
    func list(properties: [String: String]) throws -> [DriveFile]
    func download(id: String) throws -> Data
    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile
    func delete(id: String) throws
}

/// A folder that writes several files in one upload (a slot, `SlotDriveFolder`: every upload there sends the
/// person's whole file again).
protocol DriveBatchAPI: DriveAPI {
    func create(_ files: [DriveNewFile]) throws
}

struct DriveNewFile {
    let name: String
    let properties: [String: String]
    var data: Data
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

/// Downloaded change files kept on the device. A Drive change file is never edited after it is
/// written, so a copy stays right: a first download that stops (iOS takes the time away, Google
/// asks to slow down) goes on from the files it already has instead of downloading them again.
protocol DriveFileCache: AnyObject {
    func data(device: String, seq: Int, id: String) -> Data?
    func store(_ data: Data, device: String, seq: Int, id: String)
    /// Drops the copies the device has already applied (`seq <= applied[device]`).
    func dropApplied(_ applied: [String: Int])
}

/// The app's cache: one file per Drive file in Library/Caches. iOS may empty it; then the files
/// are only downloaded again.
final class DriveDiskCache: DriveFileCache, @unchecked Sendable {
    private let folder: URL
    private let lock = NSLock()

    init(space: String, root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let safe = String(space.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        let parent = base.appendingPathComponent("sync-drive", isDirectory: true)
        folder = parent.appendingPathComponent(safe, isDirectory: true)
        // Copies of another login's files are of no use here: drop them.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [] where name != safe {
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    /// Deletes every kept copy (Google Drive disconnected).
    static func removeAll(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent("sync-drive", isDirectory: true))
    }

    private func url(_ device: String, _ seq: Int, _ id: String) -> URL {
        folder.appendingPathComponent("\(device)~\(seq)~\(id)")
    }

    func data(device: String, seq: Int, id: String) -> Data? {
        try? Data(contentsOf: url(device, seq, id))
    }

    func store(_ data: Data, device: String, seq: Int, id: String) {
        lock.withLock {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The same protection as the app's data: readable once the device was unlocked.
            try? data.write(to: url(device, seq, id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func dropApplied(_ applied: [String: Int]) {
        lock.withLock {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names {
                let parts = name.split(separator: "~", maxSplits: 2).map(String.init)
                guard parts.count == 3, let seq = Int(parts[1]) else { continue }
                if seq <= (applied[parts[0]] ?? 0) {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
                }
            }
        }
    }
}

/// Where a device keeps the next number for its own change files. The list alone is not enough:
/// Drive's list can lag behind a new file, and a number taken twice with different changes makes a
/// device that already read the first file skip the second forever (real review, 2026-12-11).
protocol DriveSeqStore: AnyObject {
    func load() -> Int?
    func save(_ next: Int)
}

/// The app's store: one UserDefaults number per space and device.
final class UserDefaultsDriveSeqStore: DriveSeqStore {
    private let key: String
    init(space: String, device: String) { key = "sync.drive.nextSeq.\(space).\(device)" }
    func load() -> Int? {
        let value = UserDefaults.standard.integer(forKey: key)
        return value > 0 ? value : nil
    }
    func save(_ next: Int) { UserDefaults.standard.set(next, forKey: key) }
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

    /// Files downloaded at the same time during a receive. Drive answers each file in its own
    /// request, so a new device with a long history waits mostly on round trips.
    static let parallelDownloads = 6
    private let cache: DriveFileCache?
    private let seqStore: DriveSeqStore?

    init(api: DriveAPI, space: String, device: String, cache: DriveFileCache? = nil,
         seqStore: DriveSeqStore? = nil) {
        self.api = api
        self.space = space
        self.device = device
        self.seqStore = seqStore ?? (api is DriveRESTClient ? UserDefaultsDriveSeqStore(space: space, device: device) : nil)
        // The app keeps downloaded files on the device; tests pass their own cache or none.
        self.cache = cache ?? (api is DriveRESTClient ? DriveDiskCache(space: space) : nil)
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

    // MARK: - Space generation ("Start the cloud fresh")

    func readGeneration() throws -> SyncSpaceGeneration? {
        let files = try api.list(properties: ["space": space, "kind": "generation"])
        guard let newest = files.max(by: { Self.writtenAt($0) < Self.writtenAt($1) }),
              let properties = newest.appProperties,
              let id = properties["generation"], let device = properties["device"] else { return nil }
        return SyncSpaceGeneration(id: id, device: device, ready: properties["ready"] == "1")
    }

    func writeGeneration(_ generation: SyncSpaceGeneration) throws {
        let old = try api.list(properties: ["space": space, "kind": "generation"])
        // Written first, old ones removed after: a reader always finds one (the newest wins).
        _ = try api.create(name: "\(space).generation.json", properties: [
            "space": space, "kind": "generation", "generation": generation.id, "device": generation.device,
            "ready": generation.ready ? "1" : "0", "at": String(Int64(Date().timeIntervalSince1970 * 1000)),
        ], data: Data("{}".utf8))
        for file in old { try? api.delete(id: file.id) }
    }

    private static func writtenAt(_ file: DriveFile) -> Int64 { Int64(file.appProperties?["at"] ?? "") ?? 0 }

    // MARK: - "Plus until" record (SyncPlusRecord)

    /// Every device's record: device id → until. Not a change file: `pull` never reads it.
    func readPlusRecords() throws -> [String: Date] {
        var out: [String: Date] = [:]
        for file in try api.list(properties: ["space": space, "kind": "plus"]) {
            guard let device = file.appProperties?["device"],
                  let until = SyncPlusRecord.decode(file.appProperties?["until"]) else { continue }
            out[device] = max(out[device] ?? until, until)
        }
        return out
    }

    /// Writes this device's record. The new file first, then this device's old ones go: a reader
    /// always finds one. Other devices' records are never touched.
    func writePlusRecord(until: Date) throws {
        let old = try api.list(properties: ["space": space, "kind": "plus", "device": device])
        let value = SyncPlusRecord.encode(until)
        let body = try JSONEncoder().encode(["until": value, "device": device])
        _ = try api.create(name: "\(space).plus.\(device).json", properties: [
            "space": space, "kind": "plus", "device": device, "until": value,
            "at": String(Int64(Date().timeIntervalSince1970 * 1000)),
        ], data: body)
        for file in old { try? api.delete(id: file.id) }
    }

    /// Reads every device's record, writes this device's own when `wanted` (its store Plus) changed,
    /// and returns the date for `canSync` (the latest of all, nil when none). Never deletes a record.
    func refreshPlusRecord(wanted: Date?) throws -> Date? {
        var records = try readPlusRecords()
        if SyncPlusRecord.needsWrite(own: records[device], wanted: wanted), let wanted {
            try writePlusRecord(until: wanted)
            records[device] = wanted
        }
        return SyncPlusRecord.best(Array(records.values))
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
        cache?.dropApplied(applied)
        let unread = try api.list(properties: ["space": space, "kind": "changes"])
            .compactMap { file -> (device: String, seq: Int, file: DriveFile)? in
                guard let device = file.appProperties?["device"],
                      let seq = file.appProperties?["seq"].flatMap(Int.init) else { return nil }
                return seq > (applied[device] ?? 0) ? (device, seq, file) : nil
            }
            .sorted { ($0.device, $0.seq) < ($1.device, $1.seq) }

        // The files this pull may read, in order. A device's files are applied in number order
        // with no gap: the read position says "everything up to here", so a file the list does not
        // show yet must not be jumped.
        var readable: [(device: String, seq: Int, file: DriveFile)] = []
        var next = applied
        var blocked: Set<String> = []
        for entry in unread {
            if blocked.contains(entry.device) { continue }
            // Two files with the same number (a retried upload, or a number taken twice): read both.
            // Their changes carry clocks, so reading a change twice changes nothing.
            if entry.seq == next[entry.device], entry.seq > (applied[entry.device] ?? 0) {
                readable.append(entry)
                continue
            }
            guard entry.seq == (next[entry.device] ?? 0) + 1 else {
                logWarning("[Sync] Drive file \(entry.seq) of device \(entry.device) waits for an earlier one")
                blocked.insert(entry.device)
                continue
            }
            readable.append(entry)
            next[entry.device] = entry.seq
        }

        // Download a few files at once, then apply them in order. The page ends at a file
        // boundary once it holds `limit` changes; the rest waits for the next page.
        var changes: [SyncChange] = []
        var waiting = false
        var start = 0
        read: while start < readable.count {
            let batch = Array(readable[start..<min(start + Self.parallelDownloads, readable.count)])
            let contents = try fetch(batch)
            // Same page size as reading one by one: stop at the first file boundary at or past
            // `limit`. Files fetched but not used stay in the cache for the next page.
            for (entry, data) in zip(batch, contents) {
                // Never between two files with the same number: the read position would pass the
                // second one, and the next page would skip it.
                let sameNumberAsLast = applied[entry.device] == entry.seq
                if !changes.isEmpty, changes.count >= limit, !sameNumberAsLast { waiting = true; break read }
                // The file owner is who saved these changes (family groups: the join proof).
                // Personal sync ignores it.
                let owner = entry.file.ownerId
                changes += try Self.decodeLines(data, name: entry.file.name).map { change in
                    var stamped = change
                    stamped.savedBy = owner
                    return stamped
                }
                applied[entry.device] = entry.seq
                start += 1
            }
            onFetched?(changes.count)
        }
        if !waiting, start < readable.count { waiting = true }
        return SyncPullPage(changes: changes, nextToken: Self.encodeToken(applied), hasMore: waiting)
    }

    /// The bytes of each file, from the device cache or downloaded in parallel. Throws the first
    /// failure; files that did arrive stay in the cache for the next try.
    private func fetch(_ batch: [(device: String, seq: Int, file: DriveFile)]) throws -> [Data] {
        var results = [Result<Data, Error>?](repeating: nil, count: batch.count)
        let resultsLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: batch.count) { index in
            let entry = batch[index]
            let result: Result<Data, Error>
            if let kept = cache?.data(device: entry.device, seq: entry.seq, id: entry.file.id) {
                result = .success(kept)
            } else {
                result = Result { try api.download(id: entry.file.id) }
                if case .success(let data) = result {
                    cache?.store(data, device: entry.device, seq: entry.seq, id: entry.file.id)
                }
            }
            resultsLock.withLock { results[index] = result }
        }
        return try results.map { try $0!.get() }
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
        var files: [DriveNewFile] = []
        for start in stride(from: 0, to: changes.count, by: Self.maxChangesPerFile) {
            let batch = Array(changes[start..<min(start + Self.maxChangesPerFile, changes.count)])
            let number = String(format: "%010d", seq + files.count)
            files.append(DriveNewFile(
                name: "\(space).\(self.device).changes.\(number).jsonl",
                properties: ["space": space, "kind": "changes", "device": self.device, "seq": String(seq + files.count)],
                data: Self.encodeLines(batch)))
        }
        let sent = { [self] (count: Int) in
            seq += count
            lock.withLock { nextSeq = seq }
            seqStore?.save(seq)
        }
        if let together = api as? DriveBatchAPI {
            try together.create(files)
            return sent(files.count)
        }
        for file in files {
            _ = try api.create(name: file.name, properties: file.properties, data: file.data)
            sent(1)
        }
    }

    private func nextFileNumber() throws -> Int {
        let own = try api.list(properties: ["space": space, "kind": "changes", "device": device])
        let listed = (own.compactMap { $0.appProperties?["seq"].flatMap(Int.init) }.max() ?? 0) + 1
        // The list can miss the newest files, even all of them: the number this device kept never
        // goes back. `deleteSpace` clears it. (A space emptied outside the app is not detected on
        // Drive: `spaceWasReset` is false. "Start the cloud fresh" writes a generation instead.)
        return max(listed, seqStore?.load() ?? 0)
    }

    // MARK: - Test panel

    /// Deletes every file of this space (test runs, and "Start the cloud fresh").
    func deleteSpace() throws {
        for file in try api.list(properties: ["space": space]) { try api.delete(id: file.id) }
        lock.withLock { nextSeq = nil }
        seqStore?.save(0)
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
