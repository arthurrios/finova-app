//
//  DeterministicIdentity.swift
//  Finova
//
//  Identity for rows the app GENERATES rather than the user creating: recurring instances,
//  installment children, and credit-card statements.
//
//  Stage 1 gave stored rows a stable uuid, derived from their CloudKit record name. That works
//  because the name already existed — one device minted it, pushed it, and every other device
//  derived the same uuid from it. Generated rows have no such anchor. They are materialised lazily,
//  on whichever device happens to open the month first, and the insert trigger gives each one a
//  RANDOM v4 uuid. Two devices that both render March before either syncs therefore mint two
//  different identities for the same logical row, and the receiving device cannot tell they are the
//  same thing.
//
//  That is precisely why `ConflictResolver` still carries content-based matchers — "recurring
//  instance by parent + month", "title + amount + month", "creditCardId + closingDate". Content
//  matching is the worst available conflict-resolution strategy: two genuinely distinct coffees for
//  the same amount in the same month get merged into one, and one coffee generated on two devices
//  becomes two. No ordering rule can repair a wrong match — you resolve the conflict correctly, on
//  the wrong pair of records.
//
//  A UUIDv5 over (parent identity + bucket) removes the guesswork. Both devices compute the SAME
//  uuid from data they already hold, with no coordination and no network, exactly as
//  derive-don't-mint did for stored rows.
//
//  IMPORTANT: apply these only to NEWLY generated rows. Recomputing the uuid of a row that has
//  already been pushed is a re-key, and because CKRecord names are immutable a re-key means delete
//  plus create — which a device on an older build would receive as a deletion and faithfully apply.
//  `DBHelper.assignDeterministicUuid` enforces this by refusing any row that has a `ck_record_id`.
//

import CryptoKit
import Foundation

enum DeterministicIdentity {

    /// Fixed namespace for this app's derived identifiers. It must never change: every derived uuid
    /// in every user's database and in CloudKit is a function of it.
    private static let namespace = UUID(uuidString: "6E9C1B7A-4F3D-4A21-9E62-8D5C0A17B3F4")!

    /// RFC 4122 §4.3 name-based UUID, SHA-1 variant. Returns the canonical uppercase form so derived
    /// values are indistinguishable from `UUID().uuidString` and from the insert trigger's output.
    static func v5(_ name: String) -> String {
        var hasher = Insecure.SHA1()
        withUnsafeBytes(of: namespace.uuid) { hasher.update(bufferPointer: $0) }
        hasher.update(data: Data(name.utf8))
        var bytes = Array(hasher.finalize().prefix(16))

        bytes[6] = (bytes[6] & 0x0F) | 0x50  // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80  // RFC 4122 variant

        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let groups = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { range in
            String(hex[hex.index(hex.startIndex, offsetBy: range.lowerBound)
                       ..< hex.index(hex.startIndex, offsetBy: range.upperBound)])
        }
        return groups.joined(separator: "-")
    }

    /// The month inside a derived name: `yyyymm` (for example 202612), never the month anchor.
    ///
    /// Sync plan step 3b. A month anchor is the epoch second of the month's start in the device's
    /// own time zone, so two devices in different zones hold different anchors for the same month,
    /// and Android stores months as `yyyymm`. A derived name must be the same on every device, so it
    /// uses the calendar month. (Rows generated before this change keep the uuids they have.)
    ///
    /// It must not depend on the zone the phone is in NOW: an anchor made in São Paulo and read in
    /// Los Angeles is still in the previous day there, so March would read as February, and February
    /// would then find its derived uuid taken (review of step 3b). An anchor is midnight on the 1st
    /// in some zone between UTC−12 and UTC+14, so in UTC it lies between 10:00 on the last day of the
    /// month before and 12:00 on the 1st. 14 hours later it is always inside its own month in UTC.
    static func monthKey(_ monthAnchor: Int) -> Int {
        let parts = utcCalendar.dateComponents(
            [.year, .month], from: Date(timeIntervalSince1970: TimeInterval(monthAnchor + anchorShiftSeconds)))
        return (parts.year ?? 0) * 100 + (parts.month ?? 0)
    }

    private static let anchorShiftSeconds = 14 * 60 * 60

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    // MARK: - Generated rows
    //
    // Each key is (what kind of thing) + (its parent's stable identity) + (the bucket that makes it
    // unique within that parent). The prefixes keep the keyspaces apart, so a transaction instance
    // and an allocation instance for the same month can never collide.

    /// One row per (repeat, day of the repeat, date). `day` is yyyymmdd. See `RepeatRule`.
    static func repeatInstance(group: String, lane: String, day: Int) -> String {
        v5("txrepeat|\(group)|\(lane)|\(day)")
    }

    /// One recurring transaction instance per (series, month).
    static func recurringInstance(parentUuid: String, monthDate: Int) -> String {
        v5("txinstance|\(parentUuid)|\(monthKey(monthDate))")
    }

    /// One installment child per (parent purchase, installment number). Numbered rather than
    /// month-bucketed because a series can be re-dated, and #3 stays #3.
    static func installment(parentUuid: String, installmentNumber: Int) -> String {
        v5("installment|\(parentUuid)|\(installmentNumber)")
    }

    /// One wallet repeat month per (series, month). Its own prefix: a wallet row never shares a
    /// uuid with a Transactions row of the same series shape.
    static func walletRecurringInstance(seriesUuid: String, monthDate: Int) -> String {
        v5("walletinstance|\(seriesUuid)|\(monthKey(monthDate))")
    }

    /// One wallet installment per (series, installment number).
    static func walletInstallment(seriesUuid: String, installmentNumber: Int) -> String {
        v5("walletinstallment|\(seriesUuid)|\(installmentNumber)")
    }

    /// One allocation instance per (series, month).
    static func allocationInstance(parentUuid: String, monthDate: Int) -> String {
        v5("allocinstance|\(parentUuid)|\(monthKey(monthDate))")
    }

    /// One allocation per (repeat, month). `month` is yyyymm. See `AllocationRepeat`.
    static func allocationRepeat(group: String, month: Int) -> String {
        v5("allocrepeat|\(group)|\(month)")
    }

    /// One statement per (card, month) — which is also an invariant the app already enforces with a
    /// repair pass. Deriving the identity this way makes it true by construction instead.
    static func statement(cardUuid: String, statementMonth: Int) -> String {
        v5("statement|\(cardUuid)|\(monthKey(statementMonth))")
    }

    // MARK: - Rows with a natural key (sync plan step 3b)
    //
    // A month's budget is unique per (account, scope, month). Two devices that each set January must
    // hold the SAME row, or the first sync would carry two Januaries into one unique key. The account
    // is part of the name so two accounts on one phone never share a uuid; on every device of the
    // same account it is the same value.

    /// One main-currency budget per (account, scope, month). An empty string stands for "none".
    static func budget(userId: String, sharedGroupId: String, monthDate: Int) -> String {
        v5("budget|\(userId)|\(sharedGroupId)|\(monthKey(monthDate))")
    }

    /// One wallet-currency budget per (account, currency, month).
    static func currencyBudget(userId: String, currency: String, monthDate: Int) -> String {
        v5("currencybudget|\(userId)|\(currency)|\(monthKey(monthDate))")
    }
}
