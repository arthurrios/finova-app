//
//  SyncFieldMergeTests.swift
//  FinovaTests
//
//  The merge rules of docs/cloud-sync-plan.md section 3, and the conflict cases of section 6
//  that need no database: two and three simulated devices over a fake cloud that overwrites
//  blindly in arrival order (the worst case for both iCloud and Google Drive).
//

import XCTest
@testable import Finova

final class SyncFieldMergeTests: XCTestCase {

    private func clock(_ ms: Int64, _ device: String = "0000000a", counter: UInt16 = 0) -> HybridLogicalClock {
        HybridLogicalClock(millis: ms, counter: counter, device: device)
    }

    private func change(_ values: [String: SyncValue], _ clocks: [String: HybridLogicalClock]) -> SyncChange {
        SyncChange(table: "transactions", id: "row-1", values: values, clocks: clocks, schema: 1)
    }

    // MARK: - One merge

    func testNewerInboundFieldIsApplied() {
        let local = SyncRowState(values: ["amount": .int(10)], clocks: ["amount": clock(1)])
        let outcome = SyncFieldMerge.merge(local: local, inbound: change(["amount": .int(20)], ["amount": clock(2)]))
        XCTAssertEqual(outcome.apply["amount"]?.value, .int(20))
        XCTAssertTrue(outcome.resend.isEmpty)
    }

    func testOlderInboundFieldKeepsLocalAndResends() {
        let local = SyncRowState(values: ["amount": .int(10)], clocks: ["amount": clock(5)])
        let outcome = SyncFieldMerge.merge(local: local, inbound: change(["amount": .int(20)], ["amount": clock(2)]))
        XCTAssertTrue(outcome.apply.isEmpty)
        XCTAssertEqual(outcome.resend, ["amount"])
    }

    func testEqualClocksDoNothing() {
        let local = SyncRowState(values: ["amount": .int(10)], clocks: ["amount": clock(5)])
        let outcome = SyncFieldMerge.merge(local: local, inbound: change(["amount": .int(10)], ["amount": clock(5)]))
        XCTAssertEqual(outcome, SyncMergeOutcome())
    }

    /// Real-device run 4: two app-decided values (oldest clocks) must not be ordered by device id.
    /// The cloud's value wins either way round, and nothing is sent back.
    func testTwoOldestClocksTakeTheCloudValue() {
        for (localDevice, cloudDevice) in [("2d0f37b5", "fffe7874"), ("fffe7874", "2d0f37b5")] {
            let local = SyncRowState(values: ["value": .int(-1)], clocks: ["value": clock(0, localDevice)])
            let outcome = SyncFieldMerge.merge(
                local: local, inbound: change(["value": .int(23)], ["value": clock(0, cloudDevice)]))
            XCTAssertEqual(outcome.apply["value"]?.value, .int(23))
            XCTAssertTrue(outcome.resend.isEmpty)
        }
    }

    func testRealEditBeatsOldestClockInBothDirections() {
        let seeded = SyncRowState(values: ["value": .int(-1)], clocks: ["value": clock(0, "fffe7874")])
        let edit = SyncFieldMerge.merge(local: seeded, inbound: change(["value": .int(5)], ["value": clock(1, "00000001")]))
        XCTAssertEqual(edit.apply["value"]?.value, .int(5))
        let edited = SyncRowState(values: ["value": .int(5)], clocks: ["value": clock(1, "00000001")])
        let old = SyncFieldMerge.merge(local: edited, inbound: change(["value": .int(-1)], ["value": clock(0, "fffe7874")]))
        XCTAssertTrue(old.apply.isEmpty)
        XCTAssertEqual(old.resend, ["value"])
    }

    func testDifferentFieldsBothSurvive() {
        let local = SyncRowState(
            values: ["amount": .int(10), "title": .text("Coffee")],
            clocks: ["amount": clock(5), "title": clock(1)])
        let outcome = SyncFieldMerge.merge(
            local: local,
            inbound: change(["amount": .int(1), "title": .text("Lunch")], ["amount": clock(1), "title": clock(6)]))
        XCTAssertEqual(outcome.apply.keys.sorted(), ["title"])
        XCTAssertEqual(outcome.resend, ["amount"])
    }

    /// Old cause 1: "no local time, so the cloud wins". A legacy local value must survive.
    func testLegacyLocalValueThatDiffersIsKept() {
        let local = SyncRowState(values: ["amount": .int(10)], clocks: [:])
        let outcome = SyncFieldMerge.merge(local: local, inbound: change(["amount": .int(99)], ["amount": clock(9)]))
        XCTAssertTrue(outcome.apply.isEmpty)
        XCTAssertEqual(outcome.stampAndResend, ["amount"])
    }

    func testLegacyLocalValueThatMatchesLearnsTheClock() {
        let local = SyncRowState(values: ["amount": .int(10)], clocks: [:])
        let outcome = SyncFieldMerge.merge(local: local, inbound: change(["amount": .int(10)], ["amount": clock(9)]))
        XCTAssertEqual(outcome.adoptClock, ["amount": clock(9)])
        XCTAssertTrue(outcome.apply.isEmpty)
    }

    func testFieldWithoutAClockIsRejected() {
        let outcome = SyncFieldMerge.merge(local: nil, inbound: change(["amount": .int(10)], [:]))
        XCTAssertEqual(outcome.rejected, ["amount"])
        XCTAssertTrue(outcome.apply.isEmpty)
    }

    func testUnknownRowIsTakenWhole() {
        let outcome = SyncFieldMerge.merge(
            local: nil,
            inbound: change(["amount": .int(10), "title": .text("Coffee")], ["amount": clock(1), "title": clock(1)]))
        XCTAssertEqual(outcome.apply.keys.sorted(), ["amount", "title"])
    }

    /// Rule R2: an inbound change that does not mention a field never touches it.
    func testMissingInboundFieldNeverDeletesAnything() {
        let local = SyncRowState(
            values: ["amount": .int(10), "title": .text("Coffee")],
            clocks: ["amount": clock(1), "title": clock(1)])
        let outcome = SyncFieldMerge.merge(local: local, inbound: change([:], [:]))
        XCTAssertEqual(outcome, SyncMergeOutcome())
    }

    func testSyncValueJSONRoundTrip() throws {
        let values: [String: SyncValue] = ["a": .int(-5), "b": .text("x"), "c": .bool(true), "d": .null]
        let data = try JSONEncoder().encode(values)
        XCTAssertEqual(try JSONDecoder().decode([String: SyncValue].self, from: data), values)
    }

    // MARK: - Delete brake

    func testDeleteBrake() {
        XCTAssertFalse(SyncDeleteBrake.mustAsk(deletes: 0, liveRows: 0))
        XCTAssertFalse(SyncDeleteBrake.mustAsk(deletes: 1, liveRows: 4), "one small delete must not ask")
        XCTAssertFalse(SyncDeleteBrake.mustAsk(deletes: 9, liveRows: 20))
        XCTAssertTrue(SyncDeleteBrake.mustAsk(deletes: 10, liveRows: 40), "25 % of rows")
        XCTAssertFalse(SyncDeleteBrake.mustAsk(deletes: 30, liveRows: 1_000))
        XCTAssertTrue(SyncDeleteBrake.mustAsk(deletes: 51, liveRows: 100_000), "more than 50 rows")
    }

    func testADeletedSeriesCountsAsOneDelete() {
        func row(_ parent: String?) -> SyncRowState {
            var values: [String: SyncValue] = ["title": .text("Rent")]
            if let parent { values["parent_transaction_uuid"] = .text(parent) }
            return SyncRowState(values: values)
        }
        // A 3-year repeat (first row points at itself) and a 12x purchase (parent has no link).
        var rows = [(SyncRowKey(table: "transactions", id: "head"), row("head"))]
        rows += (1...72).map { (SyncRowKey(table: "transactions", id: "m\($0)"), row("head")) }
        rows.append((SyncRowKey(table: "transactions", id: "tv"), row(nil)))
        rows += (1...12).map { (SyncRowKey(table: "transactions", id: "i\($0)"), row("tv")) }
        XCTAssertEqual(SyncDeleteBrake.deleteUnits(rows), 2)
        XCTAssertFalse(SyncDeleteBrake.mustAsk(deletes: SyncDeleteBrake.deleteUnits(rows), liveRows: 2_000))

        // A wipe of whole series still asks: 20 repeats x 72 months of 1,500 rows.
        XCTAssertFalse(SyncDeleteBrake.mustAsk(deletes: 20, liveRows: 1_500))
        XCTAssertTrue(SyncDeleteBrake.mustAsk(deletes: 20, liveRows: 1_500, rawDeletes: 1_440))
        XCTAssertFalse(SyncDeleteBrake.mustAsk(deletes: 1, liveRows: 1_500, rawDeletes: 73), "one repeat deleted")

        // 60 one-time rows still ask.
        let loose = (1...60).map { (SyncRowKey(table: "transactions", id: "t\($0)"), row(nil)) }
        XCTAssertEqual(SyncDeleteBrake.deleteUnits(loose), 60)
        XCTAssertTrue(SyncDeleteBrake.mustAsk(deletes: 60, liveRows: 2_000))
    }

    // MARK: - Devices over a fake cloud

    func testC1DifferentFieldsOfflineBothKept() {
        let (a, b, cloud) = makePair()
        a.edit("row-1", "amount", .int(100)); b.edit("row-1", "title", .text("Coffee"))
        converge([a, b], cloud)
        a.edit("row-1", "amount", .int(50))
        b.edit("row-1", "title", .text("Lunch"))
        converge([a, b], cloud)
        XCTAssertEqual(a.rows, b.rows)
        XCTAssertEqual(a.rows["row-1"]?.values["amount"], .int(50))
        XCTAssertEqual(a.rows["row-1"]?.values["title"], .text("Lunch"))
    }

    func testC2SameFieldLaterEditWinsWhateverTheArrivalOrder() {
        let (a, b, cloud) = makePair()
        a.edit("row-1", "amount", .int(50))
        b.edit("row-1", "amount", .int(70)) // later
        // B arrives first, A (older) second: the cloud now holds the OLDER value.
        b.push(to: cloud); a.push(to: cloud)
        converge([a, b], cloud)
        XCTAssertEqual(a.rows["row-1"]?.values["amount"], .int(70))
        XCTAssertEqual(b.rows["row-1"]?.values["amount"], .int(70))
        XCTAssertEqual(cloud.rows["row-1"]?.values["amount"], .int(70))
    }

    /// C3: the old sync let a fast clock win every conflict. With the HLC, once A's change has
    /// been seen, B's next edit is later, however wrong A's clock was.
    func testC3FastClockDoesNotWinLaterEdits() {
        let (a, b, cloud) = makePair(skewA: 60 * 60 * 1000)
        a.edit("row-1", "amount", .int(50))
        converge([a, b], cloud)
        b.edit("row-1", "amount", .int(70))
        converge([a, b], cloud)
        XCTAssertEqual(a.rows["row-1"]?.values["amount"], .int(70))
    }

    /// C4: delete against edit. The row ends deleted on both, with the edit kept inside.
    func testC4DeleteVsEditKeepsTheEditInsideTheTombstone() {
        let (a, b, cloud) = makePair()
        a.edit("row-1", "amount", .int(10))
        converge([a, b], cloud)
        a.edit("row-1", syncDeletedField, .bool(true))
        b.edit("row-1", "amount", .int(99))
        converge([a, b], cloud)
        XCTAssertEqual(a.rows, b.rows)
        XCTAssertTrue(a.rows["row-1"]!.isDeleted)
        XCTAssertEqual(a.rows["row-1"]?.values["amount"], .int(99))
        // Bring it back on B.
        b.edit("row-1", syncDeletedField, .bool(false))
        converge([a, b], cloud)
        XCTAssertFalse(a.rows["row-1"]!.isDeleted)
    }

    /// C5 (merge part): first sync with data on both sides is a union.
    func testC5FirstSyncWithDataOnBothSidesIsAUnion() {
        let (a, b, cloud) = makePair()
        a.edit("a-only", "amount", .int(1))
        b.edit("b-only", "amount", .int(2))
        a.edit("shared-derived", "amount", .int(3)) // same derived uuid made on both
        b.edit("shared-derived", "amount", .int(3))
        converge([a, b], cloud)
        XCTAssertEqual(Set(a.rows.keys), ["a-only", "b-only", "shared-derived"])
        XCTAssertEqual(a.rows, b.rows)
    }

    /// Legacy data on a device that never synced must reach the other device, not be replaced.
    func testLegacyLocalDataWinsOverTheCloudCopy() {
        let (a, b, cloud) = makePair()
        a.edit("row-1", "amount", .int(10))
        converge([a, b], cloud)
        b.rows["row-1"]?.values["amount"] = .int(55)  // written before sync existed
        b.rows["row-1"]?.clocks["amount"] = nil
        converge([a, b], cloud)
        XCTAssertEqual(a.rows["row-1"]?.values["amount"], .int(55))
        XCTAssertEqual(b.rows["row-1"]?.values["amount"], .int(55))
    }

    /// Many random edits on three devices with skewed clocks, synced in random order. All end the
    /// same, and every field holds the value of the edit with the highest clock.
    func testRandomEditsOnThreeDevicesConverge() {
        for seed in UInt64(1)...UInt64(25) {
            var rng = SplitMix64(seed: seed)
            var tick: Int64 = 1_000_000
            let skews: [Int64] = [0, 3_600_000, -3_600_000]
            let devices = (0..<3).map { i in
                SimDevice(id: String(format: "%08x", i + 1), now: { tick + skews[i] })
            }
            let cloud = FakeCloud()
            var winners: [String: (clock: HybridLogicalClock, value: SyncValue)] = [:]
            let fields = ["amount", "title", syncDeletedField]

            for _ in 0..<300 {
                tick += Int64(rng.next(below: 50))
                let device = devices[Int(rng.next(below: 3))]
                switch rng.next(below: 4) {
                case 0, 1:
                    let row = "row-\(rng.next(below: 5))"
                    let field = fields[Int(rng.next(below: 3))]
                    let value: SyncValue = field == syncDeletedField
                        ? .bool(rng.next(below: 2) == 0) : .int(Int64(rng.next(below: 1_000)))
                    let clock = device.edit(row, field, value)
                    let key = "\(row).\(field)"
                    if winners[key].map({ clock > $0.clock }) ?? true { winners[key] = (clock, value) }
                case 2: device.push(to: cloud)
                default: device.pull(from: cloud)
                }
            }
            converge(devices, cloud)

            for device in devices.dropFirst() {
                XCTAssertEqual(device.rows, devices[0].rows, "seed \(seed)")
            }
            for (key, winner) in winners {
                let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
                XCTAssertEqual(devices[0].rows[parts[0]]?.values[parts[1]], winner.value, "seed \(seed) \(key)")
            }
        }
    }

    // MARK: - Helpers

    private func makePair(skewA: Int64 = 0) -> (SimDevice, SimDevice, FakeCloud) {
        var tick: Int64 = 1_000_000
        let a = SimDevice(id: "0000000a", now: { tick += 1; return tick + skewA })
        let b = SimDevice(id: "0000000b", now: { tick += 1; return tick })
        return (a, b, FakeCloud())
    }

    /// Push and pull until nothing is dirty anywhere. Fails if it does not settle.
    private func converge(_ devices: [SimDevice], _ cloud: FakeCloud, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<10 {
            for device in devices { device.push(to: cloud) }
            for device in devices { device.pull(from: cloud) }
            if devices.allSatisfy({ $0.dirty.isEmpty }) { return }
        }
        XCTFail("devices did not converge in 10 rounds", file: file, line: line)
    }
}

/// A device: its rows, the fields it has not sent yet, and its clock.
private final class SimDevice {
    var rows: [String: SyncRowState] = [:]
    var dirty: [String: Set<String>] = [:]
    let clock: HybridLogicalClockGenerator

    init(id: String, now: @escaping () -> Int64) {
        clock = HybridLogicalClockGenerator(device: id, now: now)
    }

    @discardableResult
    func edit(_ row: String, _ field: String, _ value: SyncValue) -> HybridLogicalClock {
        let stamp = clock.next()
        rows[row, default: SyncRowState()].values[field] = value
        rows[row, default: SyncRowState()].clocks[field] = stamp
        dirty[row, default: []].insert(field)
        return stamp
    }

    func push(to cloud: FakeCloud) {
        for (row, fields) in dirty {
            guard let state = rows[row] else { continue }
            var values: [String: SyncValue] = [:]
            var clocks: [String: HybridLogicalClock] = [:]
            for field in fields {
                values[field] = state.values[field]
                clocks[field] = state.clocks[field]
            }
            cloud.receive(SyncChange(table: "transactions", id: row, values: values, clocks: clocks, schema: 1))
        }
        dirty = [:]
    }

    func pull(from cloud: FakeCloud) {
        for (row, state) in cloud.rows {
            let inbound = SyncChange(table: "transactions", id: row, values: state.values, clocks: state.clocks, schema: 1)
            inbound.clocks.values.forEach(clock.observe)
            let outcome = SyncFieldMerge.merge(local: rows[row], inbound: inbound)
            rows[row] = SyncFieldMerge.applying(outcome, to: rows[row], newClock: clock.next)
            let again = outcome.resend.union(outcome.stampAndResend)
            if !again.isEmpty { dirty[row, default: []].formUnion(again) }
        }
    }
}

/// A cloud with no rules: each field takes whatever arrives last. iCloud with a whole-row save and
/// Google Drive both behave like this at worst, so the devices must fix it themselves.
private final class FakeCloud {
    var rows: [String: SyncRowState] = [:]

    func receive(_ change: SyncChange) {
        for (field, value) in change.values {
            rows[change.id, default: SyncRowState()].values[field] = value
            rows[change.id, default: SyncRowState()].clocks[field] = change.clocks[field]
        }
    }
}

/// A small seeded random generator, so a failing run can be repeated.
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next(below bound: UInt64) -> UInt64 { next() % bound }
}
