package com.arthurrios.finova.domain.ledger

import com.arthurrios.finova.domain.model.Transaction

/**
 * Which rows the month list shows. Arthur's rule (2026-12-12): a card purchase shows ONCE, on the
 * day it was made, at its full value. It never shows again on the bill day or in later months.
 *
 * - A card installment purchase is one row on the purchase day (its series parent's date) with the
 *   full value and "Nx". Its installments are not listed one by one. The row is installment 1 with
 *   a new date and amount, so a tap opens and deletes the same series as before.
 * - "Payment received" (the card-side half of a statement payment) is not listed: the "Statement
 *   payment" debit already shows that money.
 * - The bill row (unpaid rest of a statement, on its due day) and the payment debit stay. They are
 *   the rows that move the balance.
 *
 * Display only. The balance and budget figures read the stored rows, never this list.
 */
object MonthList {

    /** Rows of every month to list, dated where they show. Series parents are dropped. */
    fun listed(rows: List<Transaction>): List<Transaction> {
        val byId = rows.associateBy { it.id }
        val cardInstallments = rows.filter(::isCardInstallment).groupBy { it.parentTransactionId!! }
        val collapsed = cardInstallments.map { (parentId, children) -> collapse(byId[parentId], children) }
        val rest = rows.filter { row ->
            !isCardInstallment(row) && !isPaymentReceived(row) &&
                !(row.isRecurring && row.parentTransactionId == null) &&
                !(row.hasInstallments && row.parentTransactionId == null)
        }
        return rest + collapsed
    }

    /** One installment of a purchase made on a card. */
    fun isCardInstallment(row: Transaction): Boolean =
        row.creditCardId != null && !row.isCreditCardStatement && row.parentTransactionId != null &&
            row.parentTransactionId != row.id && row.installmentNumber != null && row.totalInstallments != null

    /** The card-side credit of a statement payment. */
    fun isPaymentReceived(row: Transaction): Boolean = row.creditCardId != null && row.statementPaymentId != null

    private fun collapse(parent: Transaction?, children: List<Transaction>): Transaction {
        val first = children.minWith(compareBy<Transaction> { it.installmentNumber }.thenBy { it.id })
        val total = parent?.originalAmount?.takeIf { it > 0 }
            ?: first.originalAmount?.takeIf { it > 0 }
            ?: children.sumOf { it.amount }
        return first.copy(
            // An import has no purchase day: its parent carries a computed start (first bill's due
            // day). Arthur chose that date (2026-12-12).
            date = parent?.date ?: first.date,
            amount = total,
            // In-memory only: hasInstallments with no number reads as "the whole purchase" ("Nx").
            hasInstallments = true,
            installmentNumber = null,
            settledByTransactionId = null,
        )
    }
}
