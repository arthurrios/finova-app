//
//  SyncFieldMerge.swift
//  Finova
//
//  The merge rules of docs/cloud-sync-plan.md section 3, as pure code: no database, no network.
//  iCloud and Google Drive both hand their changes to `SyncFieldMerge.merge`.
//
//  Rules this file enforces (plan section 2):
//  - R1: fields merge one by one, by clock. The cloud never writes a whole row over a local row.
//    A local value without a clock is NOT overwritten by the cloud when the values differ.
//  - R2: nothing here can produce a deletion from a missing row or field. A delete is only the
//    `_deleted` field, with a clock, like any other field.
//

import Foundation

/// One value on the wire (docs/sync-wire-format.md section 3).
enum SyncValue: Hashable, Codable {
    case int(Int64)
    case text(String)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let b = try? container.decode(Bool.self) { self = .bool(b); return }
        if let i = try? container.decode(Int64.self) { self = .int(i); return }
        if let s = try? container.decode(String.self) { self = .text(s); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "unsupported sync value")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let i): try container.encode(i)
        case .text(let s): try container.encode(s)
        case .bool(let b): try container.encode(b)
        case .null: try container.encodeNil()
        }
    }
}

/// The name of the delete mark field (docs/sync-wire-format.md section 1).
let syncDeletedField = "_deleted"

/// One change on the wire: some fields of one row, each with its clock.
struct SyncChange: Hashable {
    let table: String
    let id: String
    let values: [String: SyncValue]
    let clocks: [String: HybridLogicalClock]
    let schema: Int
    /// Who saved the record last, as the cloud stamped it (CloudKit user record name), when the
    /// transport knows. Family groups use it as the join proof (`GroupChangeGuard`). Optional and
    /// never sent: personal sync ignores it.
    var savedBy: String? = nil
}

/// What this device knows about one row: field values and, where known, their clocks.
/// A value with no clock is a legacy value written before sync existed.
struct SyncRowState: Hashable {
    var values: [String: SyncValue] = [:]
    var clocks: [String: HybridLogicalClock] = [:]

    var isDeleted: Bool { values[syncDeletedField] == .bool(true) }
}

/// The result of merging one inbound change into one local row.
struct SyncMergeOutcome: Equatable {
    /// Fields to write locally: the inbound value and the inbound clock.
    var apply: [String: (value: SyncValue, clock: HybridLogicalClock)] = [:]
    /// Fields where the local side is newer than the cloud: send the local value again.
    var resend: Set<String> = []
    /// Local fields that had no clock and now get one from the inbound change (same value).
    var adoptClock: [String: HybridLogicalClock] = [:]
    /// Local fields that had no clock and differ from the cloud: keep local, stamp a NEW clock,
    /// and send it (plan rule R1). Kept apart from `resend` so the caller knows to stamp.
    var stampAndResend: Set<String> = []
    /// Inbound fields that were ignored because they had no valid clock.
    var rejected: Set<String> = []

    var changesLocalRow: Bool { !apply.isEmpty }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.resend == rhs.resend,
              lhs.adoptClock == rhs.adoptClock,
              lhs.stampAndResend == rhs.stampAndResend,
              lhs.rejected == rhs.rejected,
              Set(lhs.apply.keys) == Set(rhs.apply.keys)
        else { return false }
        for (key, left) in lhs.apply {
            guard let right = rhs.apply[key], right.value == left.value, right.clock == left.clock
            else { return false }
        }
        return true
    }
}

enum SyncFieldMerge {
    /// Merges an inbound change into the local state of the same row.
    ///
    /// - Parameter local: the local row, or nil when this device does not have the row yet.
    static func merge(local: SyncRowState?, inbound: SyncChange) -> SyncMergeOutcome {
        var outcome = SyncMergeOutcome()
        let local = local ?? SyncRowState()

        for (field, value) in inbound.values {
            guard let inboundClock = inbound.clocks[field] else {
                // A value without a clock can not be ordered, so it never wins.
                outcome.rejected.insert(field)
                continue
            }

            guard let localClock = local.clocks[field] else {
                switch local.values[field] {
                case nil:
                    // This device never had this field: take it.
                    outcome.apply[field] = (value, inboundClock)
                case .some(let localValue) where localValue == value:
                    // Same value, written before sync: just learn its clock.
                    outcome.adoptClock[field] = inboundClock
                case .some where inbound.table == "settings":
                    // A setting with no clock was never edited here: the app decided it, or it is
                    // left in UserDefaults from before (a wiped device kept an old offset). Any
                    // clocked value beats it (SyncedSettings; real-device run 3, 2026-12-10: the Mac
                    // sent its old offset back over the phone's Adjust balance).
                    outcome.apply[field] = (value, inboundClock)
                case .some:
                    // A legacy local value that differs. The old sync said "cloud wins" here and
                    // lost data. Keep local, give it a new clock, send it.
                    outcome.stampAndResend.insert(field)
                }
                continue
            }

            if localClock.millis == 0, inboundClock.millis == 0, inboundClock != localClock {
                // Two "oldest" clocks (a setting the app decided, a seeded built-in): neither was
                // edited, so they can not be ordered. The cloud keeps the value it already has;
                // the device id must not decide (real-device run 4, 2026-12-10: a wiped Mac's old
                // offset beat the phone's copied offset on the device-id tie-break).
                outcome.apply[field] = (value, inboundClock)
            } else if inboundClock > localClock {
                outcome.apply[field] = (value, inboundClock)
            } else if inboundClock < localClock {
                outcome.resend.insert(field)
            }
            // Equal clocks: the same change seen twice. Nothing to do.
        }
        return outcome
    }

    /// Applies an outcome to a row state. Used by the tests and the fake clouds; the database
    /// layer does the same thing with SQL. `stampAndResend` fields get `newClock()`.
    static func applying(
        _ outcome: SyncMergeOutcome,
        to row: SyncRowState?,
        newClock: () -> HybridLogicalClock
    ) -> SyncRowState {
        var row = row ?? SyncRowState()
        for (field, entry) in outcome.apply {
            row.values[field] = entry.value
            row.clocks[field] = entry.clock
        }
        for (field, clock) in outcome.adoptClock {
            row.clocks[field] = clock
        }
        for field in outcome.stampAndResend {
            row.clocks[field] = newClock()
        }
        return row
    }
}

/// The mass-delete brake of plan section 3.4.
enum SyncDeleteBrake {
    static let maxDeletesPerBatch = 50
    static let maxDeleteShare = 0.20
    /// The share rule starts at this many deletes, so deleting 1 of 4 rows does not ask.
    static let minDeletesForShareRule = 10

    /// True when an inbound batch would delete so many rows that sync must stop, back up, and ask.
    ///
    /// - Parameters:
    ///   - deletes: rows the batch would newly mark deleted (live here, deleted after the merge).
    ///   - liveRows: rows that are live on this device before the batch.
    /// Deleted rows counted by act: the rows of one series (same parent or series uuid, or the
    /// series' first row itself) count once; every other row counts once.
    static func deleteUnits(_ rows: [(SyncRowKey, SyncRowState)]) -> Int {
        var units = Set<String>()
        for (key, row) in rows {
            func text(_ field: String) -> String? {
                if case .text(let s)? = row.values[field], !s.isEmpty { return s }
                return nil
            }
            let parentField: String? = {
                switch key.table {
                case "transactions": return "parent_transaction_uuid"
                case "budget_allocations": return "parent_allocation_uuid"
                case "wallet_entries": return "series_uuid"
                default: return nil
                }
            }()
            let series = parentField.flatMap(text) ?? key.id
            units.insert(key.table + "|" + series)
        }
        return units.count
    }

    /// A wipe made of whole series (few acts, most rows) still asks: more than this share of all
    /// rows, counted as rows.
    static let maxRawDeleteShare = 0.50

    static func mustAsk(deletes: Int, liveRows: Int, rawDeletes: Int? = nil) -> Bool {
        guard deletes > 0 else { return false }
        if let raw = rawDeletes, raw > maxDeletesPerBatch, liveRows > 0,
           Double(raw) / Double(liveRows) > maxRawDeleteShare { return true }
        if deletes > maxDeletesPerBatch { return true }
        guard deletes >= minDeletesForShareRule, liveRows > 0 else { return false }
        return Double(deletes) / Double(liveRows) > maxDeleteShare
    }
}
