//
//  SyncFixtureTests.swift
//  FinovaTests
//
//  Cloud sync plan step 4: runs every shared conflict case in `sync-fixtures/cases` (C1–C18)
//  through `SyncSession` with two devices in memory and one fake cloud. Android runs the same files
//  (`SyncFixtureTest.kt`). No database, no network, no real data.
//

import XCTest
@testable import Finova

final class SyncFixtureTests: XCTestCase {

    func testEveryCaseFile() throws {
        let files = try SyncFixtureRunner.caseFiles()
        XCTAssertEqual(files.count, 18, "expected cases C1–C18 in sync-fixtures/cases")
        for file in files {
            let failures = try SyncFixtureRunner(file: file).run()
            for failure in failures {
                XCTFail("\(file.lastPathComponent): \(failure)")
            }
        }
    }

    // A wrong expectation must fail, so the runner can not pass by checking nothing.
    func testRunnerReportsAWrongExpectation() throws {
        let json: [String: Any] = [
            "case": "X", "devices": ["A": ["account": "acct-x", "synced": true]], "cloudAccount": "acct-x",
            "shared": [["t": "transactions", "id": "T1", "v": ["amount": 1]]],
            "steps": [] as [Any],
            "expect": [["on": "A", "t": "transactions", "id": "T1", "v": ["amount": 2]]],
        ]
        XCTAssertEqual(try SyncFixtureRunner(json: json).run().count, 1)
    }
}

// MARK: - Device and cloud in memory

final class InMemorySyncStore: SyncLocalStore {
    let account: String
    var firstPullDone: Bool
    var pullToken: String?
    var rows: [SyncRowKey: SyncRowState] = [:]
    var dirty: [SyncRowKey: Set<String>] = [:]
    var automaticBackups: [String] = []

    init(account: String, firstPullDone: Bool, pullToken: String?) {
        self.account = account
        self.firstPullDone = firstPullDone
        self.pullToken = pullToken
    }

    /// A local edit: what the database triggers do in the app.
    func write(_ key: SyncRowKey, _ values: [String: SyncValue], clock: HybridLogicalClock) {
        var row = rows[key] ?? SyncRowState()
        for (field, value) in values {
            row.values[field] = value
            row.clocks[field] = clock
        }
        rows[key] = row
        dirty[key, default: []].formUnion(values.keys)
    }

    func row(_ key: SyncRowKey) -> SyncRowState? { rows[key] }

    func liveRowCount() -> Int { rows.values.filter { !$0.isDeleted }.count }

    func commit(_ writes: [SyncRowWrite], pullToken: String, firstPullDone: Bool) throws {
        for write in writes where !write.cloudClocksOnly {
            rows[write.key] = write.row
            var fields = dirty[write.key, default: []]
            fields.subtract(write.clean)
            fields.formUnion(write.dirty)
            dirty[write.key] = fields
        }
        self.pullToken = pullToken
        self.firstPullDone = firstPullDone
    }

    func dirtyChanges() -> [SyncChange] {
        dirty.filter { !$0.value.isEmpty }
            .sorted { ($0.key.table, $0.key.id) < ($1.key.table, $1.key.id) }
            .compactMap { key, fields in
                guard let row = rows[key] else { return nil }
                var values: [String: SyncValue] = [:]
                var clocks: [String: HybridLogicalClock] = [:]
                for field in fields {
                    values[field] = row.values[field] ?? .null
                    clocks[field] = row.clocks[field]
                }
                return SyncChange(table: key.table, id: key.id, values: values, clocks: clocks, schema: 1)
            }
    }

    func markSent(_ changes: [SyncChange]) throws {
        for change in changes {
            let key = SyncRowKey(table: change.table, id: change.id)
            for (field, sent) in change.clocks where rows[key]?.clocks[field] == sent {
                dirty[key]?.remove(field)
            }
        }
    }

    func takeBackup(reason: String) throws { automaticBackups.append(reason) }

    func restampAll(newClock: () -> HybridLogicalClock) throws {
        for (key, var row) in rows {
            for field in row.values.keys { row.clocks[field] = newClock() }
            rows[key] = row
            dirty[key] = Set(row.values.keys)
        }
        pullToken = nil
    }
}

/// A cloud that keeps one record per row and overwrites field by field in arrival order, with no
/// clock check: the worst case for both iCloud and Google Drive. Hands out copies.
final class FakeSyncCloud: SyncCloud {
    var marker: String?
    private(set) var rows: [SyncRowKey: (row: SyncRowState, seq: Int)] = [:]
    private(set) var seq = 0
    private(set) var writesBy: [String: Int] = [:]

    func accountMarker() throws -> String? { marker }
    func claim(account: String) throws { marker = account }

    func put(_ key: SyncRowKey, _ row: SyncRowState) {
        seq += 1
        rows[key] = (row, seq)
    }

    func push(_ changes: [SyncChange], from device: String) throws {
        for change in changes {
            let key = SyncRowKey(table: change.table, id: change.id)
            var row = rows[key]?.row ?? SyncRowState()
            for (field, value) in change.values {
                row.values[field] = value
                row.clocks[field] = change.clocks[field]
            }
            put(key, row)
            writesBy[device, default: 0] += 1
        }
    }

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        let from = Int(token ?? "0") ?? 0
        let newer = rows.filter { $0.value.seq > from }.sorted { $0.value.seq < $1.value.seq }
        let page = newer.prefix(limit)
        let changes = page.map { key, entry in
            SyncChange(table: key.table, id: key.id, values: entry.row.values, clocks: entry.row.clocks, schema: 1)
        }
        return SyncPullPage(changes: changes, nextToken: String(page.last?.value.seq ?? from),
                            hasMore: newer.count > limit)
    }
}

// MARK: - Runner

final class SyncFixtureRunner {
    static let startMillis: Int64 = 1_765_300_000_000
    static let sharedDevice = "0000000c"

    final class Device {
        let name: String
        let id: String
        var store: InMemorySyncStore
        var offset: Int64 = 0
        var clock: HybridLogicalClockGenerator!
        var session: SyncSession!
        var sideJobs: Set<String> = []
        var pulledRows = 0
        var pulledPages = 0
        var namedBackups: [String: [SyncRowKey: SyncRowState]] = [:]

        init(name: String, id: String, store: InMemorySyncStore) {
            self.name = name
            self.id = id
            self.store = store
        }
    }

    private let json: [String: Any]
    private let label: String
    private var now = startMillis
    private let cloud = FakeSyncCloud()
    private var devices: [String: Device] = [:]
    private var failures: [String] = []
    private var pageSize = 500
    private var pushBatchSize = 100

    static func caseFiles() throws -> [URL] {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("sync-fixtures/cases").path) {
            let parent = dir.deletingLastPathComponent()
            guard parent.path != dir.path else { throw NSError(domain: "sync-fixtures not found", code: 1) }
            dir = parent
        }
        let cases = dir.appendingPathComponent("sync-fixtures/cases")
        return try FileManager.default.contentsOfDirectory(at: cases, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    convenience init(file: URL) throws {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        self.init(json: object as? [String: Any] ?? [:])
    }

    init(json: [String: Any]) {
        self.json = json
        self.label = json["case"] as? String ?? "?"
    }

    /// Runs the case. Returns one line per failed check (empty = passed).
    func run() throws -> [String] {
        let settings = json["settings"] as? [String: Any] ?? [:]
        pageSize = settings["pageSize"] as? Int ?? 500
        pushBatchSize = settings["pushBatchSize"] as? Int ?? 100
        cloud.marker = json["cloudAccount"] as? String

        let shared = (json["shared"] as? [[String: Any]] ?? []).map(Self.parseRow)
        let sharedClock = HybridLogicalClock(millis: Self.startMillis, counter: 0, device: Self.sharedDevice)
        for (key, values) in shared {
            cloud.put(key, SyncRowState(values: values, clocks: values.mapValues { _ in sharedClock }))
        }

        let deviceSpecs = json["devices"] as? [String: [String: Any]] ?? [:]
        for name in deviceSpecs.keys.sorted() {
            let spec = deviceSpecs[name]!
            let synced = spec["synced"] as? Bool ?? false
            let id = String(repeating: "0", count: 7) + name.lowercased()
            let store = InMemorySyncStore(account: spec["account"] as? String ?? "acct-x",
                                          firstPullDone: synced, pullToken: synced ? String(cloud.seq) : nil)
            let device = Device(name: name, id: id, store: store)
            device.clock = HybridLogicalClockGenerator(device: id) { [unowned self, unowned device] in
                self.now + device.offset
            }
            if synced {
                for (key, values) in shared {
                    store.rows[key] = SyncRowState(values: values, clocks: values.mapValues { _ in sharedClock })
                }
            }
            for (key, values) in (spec["rows"] as? [[String: Any]] ?? []).map(Self.parseRow) {
                store.write(key, values, clock: device.clock.next())
            }
            devices[name] = device
            makeSession(device)
        }

        for (index, step) in (json["steps"] as? [[String: Any]] ?? []).enumerated() {
            now += 1000
            try perform(step, index: index)
        }
        check(json["expect"] as? [[String: Any]] ?? [], at: "end")
        return failures
    }

    private func makeSession(_ device: Device) {
        device.session = SyncSession(store: device.store, cloud: cloud, clock: device.clock,
                                     pageSize: pageSize, pushBatchSize: pushBatchSize) { [unowned device] keys in
            device.sideJobs.formUnion(keys.map(\.id))
        }
    }

    private func perform(_ step: [String: Any], index: Int) throws {
        let op = step["op"] as? String ?? ""
        let device = (step["on"] as? String).flatMap { devices[$0] }
        let table = step["t"] as? String ?? ""
        let key = SyncRowKey(table: table, id: step["id"] as? String ?? "")
        let at = "step \(index + 1) (\(op))"

        switch op {
        case "edit":
            device!.store.write(key, Self.values(step["set"]), clock: device!.clock.next())
        case "insert":
            device!.store.write(key, Self.values(step["v"]), clock: device!.clock.next())
        case "generate":
            guard device!.store.firstPullDone else { return }
            device!.store.write(key, Self.values(step["v"]), clock: device!.clock.next())
        case "delete", "undelete":
            device!.store.write(key, [syncDeletedField: .bool(op == "delete")], clock: device!.clock.next())
        case "seed", "editMany", "deleteMany":
            let prefix = step["prefix"] as? String ?? "S"
            for n in 1...(step["count"] as? Int ?? 0) {
                let rowKey = SyncRowKey(table: table, id: prefix + String(format: "%04d", n))
                let values: [String: SyncValue] = op == "seed" ? ["title": .text("Seed \(n)"), "amount": .int(Int64(n))]
                    : op == "editMany" ? Self.values(step["set"]) : [syncDeletedField: .bool(true)]
                device!.store.write(rowKey, values, clock: device!.clock.next())
            }
        case "dedupe":
            let ids = (step["ids"] as? [String] ?? []).sorted()
            let clock = device!.clock.next()
            for id in ids.dropFirst() {
                device!.store.write(SyncRowKey(table: table, id: id), [syncDeletedField: .bool(true)], clock: clock)
            }
        case "sync":
            var options = SyncRunOptions()
            options.confirmDeletes = step["confirmDeletes"] as? Bool ?? false
            options.stopAfterPages = step["stopAfterPages"] as? Int
            options.stopAfterPushBatches = step["stopAfterPushBatches"] as? Int
            let report = try device!.session.run(options)
            device!.pulledRows += report.pulledChanges
            device!.pulledPages += report.pulledPages
            let expected = step["result"] as? String ?? "ok"
            if report.status.rawValue != expected {
                failures.append("\(label) \(at) on \(device!.name): status \(report.status.rawValue), expected \(expected)")
            }
        case "clockOffset":
            device!.offset = Int64(step["ms"] as? Int ?? 0)
        case "backup":
            device!.namedBackups[step["name"] as? String ?? ""] = device!.store.rows
        case "restoreAll":
            device!.store.rows = device!.namedBackups[step["name"] as? String ?? ""] ?? [:]
            device!.store.dirty = [:]
            try device!.session.prepareRestoreForAllDevices()
        case "switchAccount":
            let store = InMemorySyncStore(account: step["account"] as? String ?? "", firstPullDone: false, pullToken: nil)
            for (rowKey, values) in (step["rows"] as? [[String: Any]] ?? []).map(Self.parseRow) {
                store.write(rowKey, values, clock: device!.clock.next())
            }
            device!.store = store
            makeSession(device!)
        case "check":
            check(step["expect"] as? [[String: Any]] ?? [], at: at)
        default:
            failures.append("\(label) \(at): unknown op")
        }
    }

    // MARK: Checks

    private func check(_ checks: [[String: Any]], at: String) {
        for check in checks {
            let on = check["on"] as? String ?? ""
            let fail = { (text: String) in self.failures.append("\(self.label) \(at) on \(on): \(text)") }
            let rows: [SyncRowKey: SyncRowState]
            if on == "cloud" {
                rows = cloud.rows.mapValues(\.row)
            } else if let device = devices[on] {
                rows = device.store.rows
            } else {
                fail("unknown place"); continue
            }
            let table = check["t"] as? String
            let tableRows = rows.filter { $0.key.table == table }

            if let id = check["id"] as? String, let table {
                guard let row = rows[SyncRowKey(table: table, id: id)] else { fail("\(id) is missing"); continue }
                for (field, expected) in Self.values(check["v"]) where row.values[field] != expected {
                    fail("\(id).\(field) = \(String(describing: row.values[field])), expected \(expected)")
                }
                if let deleted = check["deleted"] as? Bool, row.isDeleted != deleted {
                    fail("\(id) deleted = \(row.isDeleted), expected \(deleted)")
                }
                continue
            }
            if let live = check["live"] as? Int, tableRows.values.filter({ !$0.isDeleted }).count != live {
                fail("\(table ?? "") live = \(tableRows.values.filter { !$0.isDeleted }.count), expected \(live)")
            }
            if let all = check["all"] as? Int, tableRows.count != all {
                fail("\(table ?? "") all = \(tableRows.count), expected \(all)")
            }
            if let deleted = check["deleted"] as? Int, tableRows.values.filter(\.isDeleted).count != deleted {
                fail("\(table ?? "") deleted = \(tableRows.values.filter(\.isDeleted).count), expected \(deleted)")
            }
            if let missing = check["missing"] as? String, tableRows.keys.contains(where: { $0.id == missing }) {
                fail("\(missing) exists, expected missing")
            }
            if let writes = check["writesBy"] as? [String: Int] {
                for (name, expected) in writes {
                    let id = devices[name]?.id ?? name
                    if cloud.writesBy[id, default: 0] != expected {
                        fail("writes by \(name) = \(cloud.writesBy[id, default: 0]), expected \(expected)")
                    }
                }
            }
            guard let device = devices[on] else { continue }
            if let backups = check["backups"] as? Int, device.store.automaticBackups.count != backups {
                fail("backups = \(device.store.automaticBackups), expected \(backups)")
            }
            if let done = check["firstPullDone"] as? Bool, device.store.firstPullDone != done {
                fail("firstPullDone = \(device.store.firstPullDone)")
            }
            if let jobs = check["sideJobs"] as? [String], !Set(jobs).isSubset(of: device.sideJobs) {
                fail("side jobs \(device.sideJobs.sorted()), expected \(jobs)")
            }
            if let pulled = check["pulledRows"] as? Int, device.pulledRows != pulled {
                fail("pulled rows = \(device.pulledRows), expected \(pulled)")
            }
            if let pages = check["pulledPages"] as? Int, device.pulledPages != pages {
                fail("pulled pages = \(device.pulledPages), expected \(pages)")
            }
        }
    }

    // MARK: JSON

    private static func parseRow(_ object: [String: Any]) -> (SyncRowKey, [String: SyncValue]) {
        (SyncRowKey(table: object["t"] as? String ?? "", id: object["id"] as? String ?? ""), values(object["v"]))
    }

    static func values(_ object: Any?) -> [String: SyncValue] {
        (object as? [String: Any] ?? [:]).mapValues(value)
    }

    static func value(_ any: Any) -> SyncValue {
        if any is NSNull { return .null }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            return .int(number.int64Value)
        }
        if let text = any as? String { return .text(text) }
        return .null
    }
}
