package com.arthurrios.finova.ui.allocation

import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.dashboard.TransactionRowUi
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.wallets.WalletBudgetFace
import com.arthurrios.finova.ui.wallets.WalletText
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import java.time.YearMonth

/**
 * A wallet currency's plan for one category, on the main Allocation Details screen. Port of iOS
 * BudgetAllocationDetailsViewModel with a WalletTransactionRepository: the plan and the month's
 * expenses come from the wallet, and every change goes through [WalletService.setAllocation]
 * (from this month on; 0 removes it). No history: it reads the main ledger only.
 */
class WalletAllocationSource(
    private val service: WalletService,
    val currency: String,
    private val category: TransactionCategory,
    private val month: YearMonth,
    /** An untitled entry shows its category's name. */
    private val categoryName: (TransactionCategory) -> String = { it.key },
) {
    private val ids = mutableMapOf<String, Long>()
    private val entries = mutableMapOf<Long, WalletEntry>()

    private fun id(uuid: String) = ids.getOrPut(uuid) { -1L - ids.size }

    /** The entry behind a row, to open or delete it. */
    fun entry(id: Long): WalletEntry? = entries[id]

    data class Snapshot(
        val allocation: com.arthurrios.finova.domain.allocation.BudgetAllocation?,
        val used: Long,
        val rows: List<TransactionRowUi>,
        val available: List<TransactionCategory>,
    )

    val snapshots: Flow<Snapshot> = service.changes.map {
        val lines = service.categoryLines(currency, month)
        val face = WalletBudgetFace.of(month, lines, null)
        val allocation = face.allocations.firstOrNull { it.category == category }
        val members = service.currencyEntries(currency).filter {
            !it.isDeleted && it.kind == WalletEntryKind.Expense && it.monthAnchor == month &&
                WalletText.category(it.category, false) == category
        }.sortedWith(compareByDescending<WalletEntry> { it.date }.thenByDescending { it.createdAt })
        val rows = members.map { e ->
            val rowId = id(e.uuid)
            entries[rowId] = e
            TransactionRowUi(
                id = rowId,
                title = e.title?.takeIf { it.isNotBlank() } ?: categoryName(category),
                date = e.date,
                amount = e.amountMinor,
                isIncome = false,
                icon = category.icon(com.arthurrios.finova.domain.model.TransactionType.Expense),
                category = category,
            )
        }
        val used = lines.firstOrNull { it.categoryKey == category.key }?.used ?: members.sumOf { it.amountMinor }
        Snapshot(allocation, allocation?.used ?: used, rows, WalletBudgetFace.available(lines))
    }

    suspend fun setPlan(amount: Long) = service.setAllocation(currency, month, category.key, amount)

    suspend fun delete(row: TransactionRowUi, option: SeriesDeleteOption) {
        val e = entry(row.id) ?: return
        if (e.series != null) service.deleteSeries(e.uuid, option) else service.deleteEntry(e.uuid)
    }
}
