package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth

/**
 * A family group's real months as the family rules read them ([FamilyLedger]): allocations, what counts as
 * spending, and the balance of each day (port of iOS `FamilyLedgerReader`). The same numbers as the
 * dashboard: what counts follows `Allocations.usage`, the balance [LedgerCalculator].
 *
 * `rows` are `FinanceRepository.ledgerRows` of the space: every stored row and the card statements.
 */
object FamilyLedgerReader {
    /** How far back and ahead a limited person's amounts are worked out. */
    val MONTHS = -6L..12L
    private val PERSONAL_MONTHS = -2L..1L

    /** No more than one cloud record holds. */
    private const val MAX_ENTRIES = 300

    private fun counts(row: Transaction): Boolean = !row.isSettledEarly && !row.isStatementPayment && !row.isWalletTransfer &&
        !row.isCreditCardStatement && !((row.isRecurring || row.hasInstallments) && row.parentTransactionId == null && row.amount == 0L)

    /** The group's rows that count as spending or income, by the month they count in. */
    fun entries(rows: List<Transaction>, visibility: Map<String, Map<String, Boolean>> = emptyMap()): Map<YearMonth, List<FamilyEntry>> =
        rows.filter(::counts).mapNotNull { row ->
            val uuid = row.uuid ?: return@mapNotNull null
            row.budgetMonth to FamilyEntry(
                uuid, row.title, row.category.key, row.amount, row.type == TransactionType.Income, row.createdByUid.orEmpty(), row.date, visibility[uuid].orEmpty(),
            )
        }.groupBy({ it.first }, { it.second })

    fun allocations(rows: List<AllocationRow>, month: YearMonth, name: (AllocationRow) -> String = { "" }): List<FamilyAllocation> =
        rows.filter { !it.isDeleted && it.month == month }.map { FamilyAllocation(it.category.key, name(it), it.amount) }.sortedBy { it.key }

    /** [offset] null: no balance is worked out (nobody may see one). */
    fun ledgers(
        rows: List<Transaction>, allocations: List<AllocationRow>, offset: Long?, today: LocalDate, visibility: Map<String, Map<String, Boolean>> = emptyMap(),
    ): Map<String, FamilyLedger> {
        val entries = entries(rows, visibility)
        return MONTHS.associate { step ->
            val month = YearMonth.from(today).plusMonths(step)
            val days = if (offset == null) emptyList() else LedgerCalculator.dailyBalances(rows, offset, month)
            FamilyPartView.monthKey(month) to FamilyLedger(
                balance = (if (step == 0L) days.getOrNull(today.dayOfMonth - 1) else days.lastOrNull()) ?: 0, forecast = days.lastOrNull() ?: 0,
                allocations = allocations(allocations, month), entries = entries[month].orEmpty(), dayBalances = days,
            )
        }
    }

    /**
     * A login's own Personal, for what they share with the owner ([FamilyShared]). Its main balance: wallets
     * in other currencies are not in it. [offset]: `FinanceRepository.balanceOffset`.
     */
    fun personal(rows: List<Transaction>, offset: Long, account: String, withEntries: Boolean, today: LocalDate): Map<String, FamilyShared.Month> {
        val byMonth = rows.filter(::counts).groupBy { it.budgetMonth }
        return PERSONAL_MONTHS.associate { step ->
            val month = YearMonth.from(today).plusMonths(step)
            val mine = byMonth[month].orEmpty()
            FamilyPartView.monthKey(month) to FamilyShared.Month(
                income = mine.filter { it.type == TransactionType.Income }.sumOf { it.amount },
                expenses = mine.filter { it.type == TransactionType.Expense }.sumOf { it.amount },
                balance = LedgerCalculator.balanceOn(rows, offset, if (step == 0L) today else month.atEndOfMonth()),
                entries = if (!withEntries) null else mine.sortedByDescending { it.date }.take(MAX_ENTRIES).map {
                    FamilyEntry("${it.id}", it.title, it.category.key, it.amount, it.type == TransactionType.Income, account, it.date)
                },
            )
        }
    }
}
