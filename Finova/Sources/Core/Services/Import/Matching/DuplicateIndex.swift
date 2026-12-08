//
//  DuplicateIndex.swift
//  Finova
//
//  Matching imported rows against what the user already has.
//
//  Note what this deliberately does NOT use: `TransactionRepository.fetchMatchingTransaction(
//  title:amount:budgetMonthDate:)`. It is the obvious reach and it is wrong here on two counts —
//  month granularity, so a R$50 charge on the 3rd collides with one on the 20th, and raw string
//  equality, so nothing folds. It exists for CloudKit conflict resolution; it stays there.
//

import Foundation

/// The exact-match key.
///
/// The cents are SIGNED even though the database stores a positive magnitude plus a `type`. Without
/// the sign a R$50 refund matches a R$50 charge on the same day, and one of the two silently
/// disappears — the worst possible outcome for a feature whose job is to not lose money.
struct MatchKey: Hashable {
    let dayStart: Int
    let signedCents: Int
    let normalizedTitle: String
}

struct DuplicateIndex {

    /// Every ledger row per key, oldest id first. A key can hold twins: two R$ 8,00 coffees on one
    /// day. Count-aware matching (B5) needs all of them, not the last one written.
    private var exact: [MatchKey: [Int]] = [:]
    /// Bucketed by (day, signed cents) so the ±3-day fuzzy scan touches a handful of rows rather
    /// than the whole ledger.
    private var byDayAndAmount: [Int: [(id: Int, dayStart: Int, title: String, tokens: Set<String>)]] = [:]

    /// How many days either side a fuzzy match may sit.
    ///
    /// Three covers the common cause — a transaction posting on the Monday after a weekend purchase.
    /// Wider starts matching genuinely different transactions, and the failure is invisible.
    static let fuzzyDayWindow = 3

    init(existing: [Transaction]) {
        for transaction in existing {
            guard let id = transaction.id else { continue }
            let day = Self.dayStart(of: transaction.date)
            let signed = Self.signedCents(amount: transaction.amount, type: transaction.type)
            let normalized = Self.ledgerKeyTitle(transaction)

            exact[MatchKey(dayStart: day, signedCents: signed, normalizedTitle: normalized), default: []]
                .append(id)
            byDayAndAmount[signed, default: []].append(
                (id: id, dayStart: day, title: transaction.title,
                 tokens: TitleSimilarity.tokens(of: transaction.title)))
        }
    }

    /// B6: the ledger side of the exact key. The installment marker comes from the row's series
    /// fields when both are set, else from a trailing " n/m" in its title, which is then cut from
    /// the title part. Same shape as `ImportPlanner.exactMatchTitle`.
    static func ledgerKeyTitle(_ transaction: Transaction) -> String {
        let split = TitleCleaner.splitInstallmentMarker(transaction.title)
        let index = transaction.installmentNumber ?? split.hint?.index
        let total = transaction.totalInstallments ?? split.hint?.total
        let base = (split.hint != nil ? split.base : transaction.title).normalizedForSearch()
        guard let index, let total, total > 1 else { return base }
        return "\(base)#\(index)/\(total)"
    }

    /// `Calendar.startOfDay`, never `epoch / 86400`: integer division truncates toward zero, so a
    /// pre-1970 date in a corrupt file lands in the same bucket as a 1970 one.
    static func dayStart(of date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return Int(calendar.startOfDay(for: date).timeIntervalSince1970)
    }

    static func signedCents(amount: Int, type: TransactionType) -> Int {
        type == .income ? abs(amount) : -abs(amount)
    }

    func exactMatch(dayStart: Int, signedCents: Int, normalizedTitle: String) -> Int? {
        exactMatches(MatchKey(dayStart: dayStart, signedCents: signedCents,
                              normalizedTitle: normalizedTitle)).first
    }

    /// All ledger rows with this exact key.
    func exactMatches(_ key: MatchKey) -> [Int] {
        exact[key] ?? []
    }

    /// Same amount to the cent, within a few days, and a similar title.
    ///
    /// The amount must match EXACTLY. Loosening it as well as the date is what turns a fuzzy matcher
    /// into a false-positive machine, and recurring instances — which are near-identical month to
    /// month by construction — are precisely the rows that would start matching each other.
    func fuzzyMatch(
        dayStart: Int, signedCents: Int, title: String
    ) -> (id: Int, similarity: Double)? {
        guard let bucket = byDayAndAmount[signedCents] else { return nil }
        let tokens = TitleSimilarity.tokens(of: title)
        let window = Self.fuzzyDayWindow * 86_400

        var best: (id: Int, similarity: Double)?
        for candidate in bucket {
            guard abs(candidate.dayStart - dayStart) <= window else { continue }
            let similarity = TitleSimilarity.score(
                tokens, candidate.tokens, rawA: title, rawB: candidate.title)
            guard similarity >= TitleSimilarity.threshold else { continue }
            if best == nil || similarity > best!.similarity {
                best = (candidate.id, similarity)
            }
        }
        return best
    }
}
