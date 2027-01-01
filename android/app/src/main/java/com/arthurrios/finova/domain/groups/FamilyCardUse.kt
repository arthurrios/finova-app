package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import java.time.YearMonth

/** What one person put on a shared card: this month, and the installments still to come (port of iOS `FamilyCardUse`). */
data class FamilyCardUse(val current: Month, /** Only months with a purchase. */ val next: List<Month>) {
    data class Month(val month: YearMonth, val purchases: List<Transaction>) {
        /** A refund takes off. */
        val total: Long get() = purchases.sumOf { if (it.type == TransactionType.Income) -it.amount else it.amount }
    }

    companion object {
        fun make(rows: List<Transaction>, cardId: Long, person: String, now: YearMonth = YearMonth.now()): FamilyCardUse {
            val mine = rows.filter { row ->
                row.creditCardId == cardId && row.createdByUid == person && !row.isCreditCardStatement &&
                    // The first row of a series only says how it repeats.
                    !((row.isRecurring || row.hasInstallments) && row.parentTransactionId == null && row.amount == 0L)
            }.sortedByDescending { it.date }.groupBy { it.budgetMonth }
            return FamilyCardUse(Month(now, mine[now].orEmpty()), mine.filterKeys { it > now }.toSortedMap().entries.take(12).map { Month(it.key, it.value) })
        }
    }
}
