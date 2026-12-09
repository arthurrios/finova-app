//
//  HybridLogicalClockTests.swift
//  FinovaTests
//
//  docs/sync-wire-format.md section 2.
//

import XCTest
@testable import Finova

final class HybridLogicalClockTests: XCTestCase {

    func testTextFormHasFixedWidths() {
        let clock = HybridLogicalClock(millis: 1_765_300_000_123, counter: 3, device: "a1b2c3d4")
        XCTAssertEqual(clock.description, "0001765300000123-0003-a1b2c3d4")
    }

    func testTextRoundTrips() {
        let clock = HybridLogicalClock(millis: 42, counter: 0xbeef, device: "0000ffff")
        XCTAssertEqual(HybridLogicalClock(clock.description), clock)
    }

    func testTextOrderEqualsValueOrder() {
        let clocks = [
            HybridLogicalClock(millis: 9, counter: 0, device: "ffffffff"),
            HybridLogicalClock(millis: 10, counter: 0, device: "00000000"),
            HybridLogicalClock(millis: 10, counter: 1, device: "00000000"),
            HybridLogicalClock(millis: 10, counter: 1, device: "00000001"),
            HybridLogicalClock(millis: 1_000_000_000_000_000, counter: 0, device: "00000000"),
        ]
        for a in clocks {
            for b in clocks {
                XCTAssertEqual(a < b, a.description < b.description, "\(a) vs \(b)")
            }
        }
    }

    func testDamagedTextIsRejected() {
        for bad in [
            "", "1-2-3",
            "0001765300000123-0003-A1B2C3D4",   // uppercase device
            "0001765300000123-0003-a1b2c3",     // short device
            "001765300000123-0003-a1b2c3d4",    // short millis
            "0001765300000123-003-a1b2c3d4",    // short counter
            "0001765300000123-000G-a1b2c3d4",   // not hex
            "0001765300000123-000A-a1b2c3d4",   // uppercase counter
            "0001765300000123-0003-a1b2c3d4-x",
        ] {
            XCTAssertNil(HybridLogicalClock(bad), bad)
        }
    }

    func testNextNeverGoesBackWhenTheWallClockDoes() {
        var wall: Int64 = 1_000
        let gen = HybridLogicalClockGenerator(device: "0000000a", now: { wall })
        let first = gen.next()
        wall = 500 // the phone clock jumps back
        let second = gen.next()
        XCTAssertGreaterThan(second, first)
        XCTAssertEqual(second.millis, 1_000)
        XCTAssertEqual(second.counter, 1)
    }

    func testCounterOverflowMovesToTheNextMillisecond() {
        let gen = HybridLogicalClockGenerator(device: "0000000a", now: { 1_000 })
        var last = gen.next()
        for _ in 0..<70_000 {
            let next = gen.next()
            XCTAssertGreaterThan(next, last)
            last = next
        }
    }

    func testObservingARemoteClockMakesTheNextLocalClockLater() {
        let gen = HybridLogicalClockGenerator(device: "0000000a", now: { 1_000 })
        let remote = HybridLogicalClock(millis: 5_000, counter: 7, device: "0000000b")
        gen.observe(remote)
        XCTAssertGreaterThan(gen.next(), remote)
    }

    func testAFarFutureClockIsNotAdopted() {
        let gen = HybridLogicalClockGenerator(device: "0000000a", now: { 1_000 })
        let broken = HybridLogicalClock(
            millis: 1_000 + HybridLogicalClockGenerator.maxAdoptedDriftMillis + 1, counter: 0, device: "0000000b")
        gen.observe(broken)
        XCTAssertEqual(gen.next().millis, 1_000)
    }

    func testMadeDeviceIdsAreValid() {
        for _ in 0..<100 {
            XCTAssertTrue(HybridLogicalClock.isValidDevice(HybridLogicalClockGenerator.makeDeviceId()))
        }
    }
}
