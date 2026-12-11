//
//  HybridLogicalClock.swift
//  Finova
//
//  The change time of one synced field (docs/sync-wire-format.md section 2).
//
//  A wall clock can be wrong: the old sync let a phone with a fast clock win every conflict.
//  A hybrid logical clock never goes back, and it moves forward to the newest time it has seen
//  from any device. Its text form has fixed widths, so comparing two clocks as text gives the
//  same order as comparing them as values. Both apps and both clouds rely on that.
//

import Foundation

struct HybridLogicalClock: Hashable, Comparable, CustomStringConvertible {
    /// Milliseconds since 1970.
    let millis: Int64
    /// Orders changes made in the same millisecond on one device.
    let counter: UInt16
    /// 8 lowercase hex digits. Breaks ties between devices, so every device picks the same winner.
    let device: String

    static let maxCounter = UInt16.max

    init(millis: Int64, counter: UInt16, device: String) {
        self.millis = millis
        self.counter = counter
        self.device = device
    }

    /// `<16-digit ms>-<4-hex counter>-<8-hex device>`.
    var description: String {
        let ms = String(millis)
        let paddedMs = String(repeating: "0", count: max(0, 16 - ms.count)) + ms
        let hex = String(counter, radix: 16)
        let paddedCounter = String(repeating: "0", count: max(0, 4 - hex.count)) + hex
        return "\(paddedMs)-\(paddedCounter)-\(device)"
    }

    /// Parses the text form. Returns nil for anything that is not exactly that form, so a damaged
    /// clock is never trusted (a field without a valid clock is not applied).
    init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 16, parts[0].allSatisfy(\.isASCII), parts[0].allSatisfy(\.isNumber),
              let ms = Int64(parts[0]), ms >= 0,
              parts[1].count == 4, let counter = UInt16(parts[1], radix: 16),
              parts[1] == parts[1].lowercased(),
              Self.isValidDevice(String(parts[2]))
        else { return nil }
        self.init(millis: ms, counter: counter, device: String(parts[2]))
    }

    static func isValidDevice(_ device: String) -> Bool {
        device.count == 8 && device.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.millis != rhs.millis { return lhs.millis < rhs.millis }
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return lhs.device < rhs.device
    }
}

/// Makes new clocks for this device. One per app run, shared by every write.
final class HybridLogicalClockGenerator {
    /// A clock from another device further ahead than this is still stored and compared, but this
    /// device does not adopt it as its own "now". One broken phone clock can not drag every other
    /// device years into the future.
    static let maxAdoptedDriftMillis: Int64 = 24 * 60 * 60 * 1000

    let device: String
    private let now: () -> Int64
    private var lastMillis: Int64 = 0
    private var lastCounter: UInt16 = 0
    private let lock = NSLock()

    /// - Parameters:
    ///   - device: this install's id (8 hex digits), stored outside the database.
    ///   - now: milliseconds since 1970. Tests pass a fake clock.
    init(device: String, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        precondition(HybridLogicalClock.isValidDevice(device), "device id must be 8 lowercase hex digits")
        self.device = device
        self.now = now
    }

    /// A clock later than every clock this generator has made or seen.
    func next() -> HybridLogicalClock {
        lock.lock(); defer { lock.unlock() }
        let wall = now()
        if wall > lastMillis {
            lastMillis = wall
            lastCounter = 0
        } else if lastCounter == HybridLogicalClock.maxCounter {
            // 65,536 changes in one millisecond: move to the next millisecond instead of wrapping.
            lastMillis += 1
            lastCounter = 0
        } else {
            lastCounter += 1
        }
        return HybridLogicalClock(millis: lastMillis, counter: lastCounter, device: device)
    }

    /// Call for every clock that arrives from another device, so the next local change is later.
    func observe(_ remote: HybridLogicalClock) {
        lock.lock(); defer { lock.unlock() }
        guard remote.millis <= now() + Self.maxAdoptedDriftMillis else { return }
        if remote.millis > lastMillis {
            lastMillis = remote.millis
            lastCounter = remote.counter
        } else if remote.millis == lastMillis, remote.counter > lastCounter {
            lastCounter = remote.counter
        }
    }

    /// A new random device id: 8 lowercase hex digits.
    static func makeDeviceId() -> String {
        String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    }
}
