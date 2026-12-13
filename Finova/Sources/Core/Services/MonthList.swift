import Foundation

/// Which rows the month list shows. Arthur's rule (2026-12-12): a card purchase shows ONCE, on the
/// day it was made, at its full value. It never shows again on the bill day or in later months.
///
/// - A card installment purchase is one row on the purchase day (its series parent's date) with the
///   full value and "Nx". Its installments are not listed one by one. The row is installment 1 with a
///   new date and amount, so a tap opens and deletes the same series as before.
/// - "Payment received" (the card-side half of a statement payment) is not listed: the "Statement
///   payment" debit already shows that money.
/// - The bill row (unpaid rest of a statement, on its due day) and the payment debit stay. They are
///   the rows that move the balance.
///
/// Display only. The balance and budget figures read their own fetch, never this list. Same rule as
/// `MonthList.kt` on Android.
enum MonthList {

    /// - Parameters:
    ///   - rows: the rows to list (no series parents), statement rows included.
    ///   - installmentParents: the installment series parents, for the purchase day and full value.
    ///   - paymentCreditIds: the ids of every "Payment received" row.
    static func listed(
        _ rows: [Transaction],
        installmentParents: [Transaction],
        paymentCreditIds: Set<Int>
    ) -> [Transaction] {
        let parentById = Dictionary(
            installmentParents.compactMap { p in p.id.map { ($0, p) } }, uniquingKeysWith: { a, _ in a })
        var groups: [Int: [Transaction]] = [:]
        var order: [Int] = []
        var out: [Transaction] = []
        for row in rows {
            if isCardInstallment(row), let parentId = row.parentTransactionId {
                if groups[parentId] == nil { order.append(parentId) }
                groups[parentId, default: []].append(row)
            } else if row.creditCardId != nil, let id = row.id, paymentCreditIds.contains(id) {
                continue
            } else {
                out.append(row)
            }
        }
        for parentId in order {
            out.append(collapse(parent: parentById[parentId], children: groups[parentId] ?? []))
        }
        return out
    }

    /// One installment of a purchase made on a card.
    static func isCardInstallment(_ row: Transaction) -> Bool {
        row.creditCardId != nil && row.isCreditCardStatement != true
            && row.parentTransactionId != nil && row.parentTransactionId != row.id
            && row.installmentNumber != nil && row.totalInstallments != nil
    }

    /// The single row of a whole card purchase: no installment number, "Nx" in the list.
    static func isWholePurchase(_ row: Transaction) -> Bool {
        row.hasInstallments == true && row.installmentNumber == nil && row.parentTransactionId != nil
    }

    /// Whether the list dims the row as paid early. The whole-purchase row never is: one paid-early
    /// installment is not the purchase.
    static func showsSettledEarly(_ row: Transaction, isSettled: (Int) -> Bool) -> Bool {
        guard !isWholePurchase(row), let id = row.id else { return false }
        return isSettled(id)
    }

    private static func collapse(parent: Transaction?, children: [Transaction]) -> Transaction {
        let first = children.min {
            ($0.installmentNumber ?? 0, $0.id ?? 0) < ($1.installmentNumber ?? 0, $1.id ?? 0)
        }!
        let total = [parent?.originalAmount, first.originalAmount].compactMap { $0 }.first { $0 > 0 }
            ?? children.reduce(0) { $0 + $1.amount }
        // An import has no purchase day: its parent carries a computed start (first bill's due day).
        // Arthur chose that date (2026-12-12).
        return first.asWholePurchase(
            dateTimestamp: parent?.dateTimestamp ?? first.dateTimestamp, amount: total)
    }
}
