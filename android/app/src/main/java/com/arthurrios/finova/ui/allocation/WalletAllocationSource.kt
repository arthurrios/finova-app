package com.arthurrios.finova.ui.allocation

import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.dashboard.TransactionRowUi
import com.arthurrios.finova.ui.dashboard.toRowUi
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.wallets.WalletBudgetFace
import com.arthurrios.finova.ui.wallets.WalletPlans
import com.arthurrios.finova.ui.wallets.WalletText
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import java.time.YearMonth

/**
 * A wallet currency's plan for one category, on the main Allocation Details screen. Port of iOS
 * BudgetAllocationDetailsViewModel with a WalletTransactionRepository: the plan and the month's
 * expenses come from the wallet, and every change goes through [WalletService], with the main
 * account's month choices. No history: it reads the main ledger only.
 */
class WalletAllocationSource(
    private val service: WalletService,
    val currency: String,
    private val category: TransactionCategory,
    private val month: YearMonth,
    /** An untitled entry shows its category's name. */
    private val categoryName: (TransactionCategory) -> String = { it.key },
    /** The plan it reads and writes: the currency's shared one, or one wallet's own. */
    private val planKey: String = currency,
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
        val plans: WalletPlans,
    )

    val snapshots: Flow<Snapshot> = service.changes.map {
        val lines = service.categoryLines(planKey, month)
        val face = WalletBudgetFace.of(month, lines, null)
        val plans = WalletPlans.read(service, planKey, month)
        val allocation = face.allocations.firstOrNull { it.category == category }
            ?.copy(isRecurring = plans.of(category).repeats(month))
        val members = service.currencyEntries(planKey).filter {
            !it.isDeleted && it.kind == WalletEntryKind.Expense && it.monthAnchor == month &&
                WalletText.category(it.category, false) == category
        }.sortedWith(compareByDescending<WalletEntry> { it.date }.thenByDescending { it.createdAt })
        val rows = members.map { e ->
            val rowId = id(e.uuid)
            entries[rowId] = e
            e.card?.transaction?.toRowUi()?.copy(id = rowId) ?: TransactionRowUi(
                id = rowId,
                title = e.title?.takeIf { it.isNotBlank() } ?: categoryName(category),
                date = e.date,
                amount = e.amountMinor,
                isIncome = false,
                icon = category.icon(com.arthurrios.finova.domain.model.TransactionType.Expense),
                category = category,
                addedByUid = e.createdByUid,
            )
        }
        val used = lines.firstOrNull { it.categoryKey == category.key }?.used ?: members.sumOf { it.amountMinor }
        Snapshot(allocation, allocation?.used ?: used, rows, plans)
    }

    suspend fun create(amount: Long, repeating: Boolean, through: YearMonth?, overwrite: Boolean) =
        service.createAllocation(planKey, month, category.key, amount, repeating, through, overwrite)

    suspend fun previewRepeat(request: AllocationRepeatRequest) = service.previewRepeat(planKey, request)
    suspend fun saveRepeat(request: AllocationRepeatRequest) = service.saveRepeat(planKey, request)

    suspend fun edit(amount: Long, scope: AllocationEditScope, through: YearMonth?) =
        service.editAllocation(planKey, month, category.key, amount, scope, through)

    suspend fun deletePlan(scope: AllocationEditScope) = service.deleteAllocation(planKey, month, category.key, scope)

    suspend fun delete(row: TransactionRowUi, option: SeriesDeleteOption) {
        val e = entry(row.id) ?: return
        if (e.series != null) service.deleteSeries(e.uuid, option) else service.deleteEntry(e.uuid)
    }
}
