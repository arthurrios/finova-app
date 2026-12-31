package com.arthurrios.finova.ui.details

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesEditOption
import com.arthurrios.finova.domain.series.TransactionDraft
import com.arthurrios.finova.domain.wallet.WalletEditScope
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletMath
import com.arthurrios.finova.domain.wallet.WalletSeriesKind
import com.arthurrios.finova.domain.wallet.WalletService
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

/**
 * A wallet income or expense on the main Transaction Details screen, in the wallet's currency.
 * Port of iOS WalletLedger.transaction + WalletTransactionRepository: the entry and its series
 * siblings are read as main-ledger rows, and every change goes back through [WalletService].
 * Rows get negative ids from here, kept for the screen's life.
 */
class WalletDetailsSource(
    private val service: WalletService,
    private val entryUuid: String,
    /** An untitled entry shows its category's name, as iOS does. */
    private val categoryName: (com.arthurrios.finova.domain.model.TransactionCategory) -> String = { it.key },
) {
    private val ids = mutableMapOf<String, Long>()
    private val uuids = mutableMapOf<Long, String>()

    /** The id the screen opened on. */
    val openedId: Long = id(entryUuid)

    private fun id(uuid: String): Long = ids.getOrPut(uuid) { (-1L - ids.size).also { uuids[it] = uuid } }

    /** The entry behind a row id, for edits, deletes and opening a sibling. */
    fun uuidOf(id: Long): String? = uuids[id]

    /** The wallet's currency, once read. */
    var currency: String = service.mainCurrency
        private set

    /** The opened entry and its series, as rows; empty once the entry is gone. */
    val rows: Flow<List<Transaction>> = service.changes.map {
        val entry = service.entry(entryUuid) ?: return@map emptyList()
        service.wallet(entry.walletUuid)?.let { currency = it.currency }
        val series = entry.series
        val family = if (series != null) service.seriesEntries(series.uuid) else listOf(entry)
        family.mapNotNull { transaction(it) }
    }

    /** The opened income's value in the main currency, when its wallet is in another one (null otherwise). */
    suspend fun finalValue(): WalletFinalValueUi? {
        val e = service.entry(entryUuid)?.takeIf { it.kind == WalletEntryKind.Income && it.transferUuid == null } ?: return null
        if (service.wallet(e.walletUuid)?.currency?.takeIf { it != service.mainCurrency } == null) return null
        return WalletFinalValueUi(service.mainCurrency, e.counterAmountMinor, e.hasFinalValue)
    }

    suspend fun setFinalValue(mainMinor: Long?, latestRateMicros: Long?) = service.setFinalValue(entryUuid, mainMinor, latestRateMicros)

    /** Port of WalletLedger.transaction: only a plain income or expense is a row. */
    fun transaction(e: WalletEntry): Transaction? {
        if (e.transferUuid != null || e.splitOfTransactionId != null) return null
        if (e.kind != WalletEntryKind.Income && e.kind != WalletEntryKind.Expense) return null
        val type = if (e.kind == WalletEntryKind.Income) TransactionType.Income else TransactionType.Expense
        val category = WalletMath.category(e.category, e.kind == WalletEntryKind.Income)
        val series = e.series
        val installment = series?.takeIf { it.kind == WalletSeriesKind.Installments }
        val recurringParent = series?.takeIf { it.kind == WalletSeriesKind.Recurring }?.let { id(it.uuid) }
        return Transaction(
            id = id(e.uuid),
            title = e.title?.takeIf { it.isNotEmpty() } ?: categoryName(category),
            category = category,
            type = type,
            amount = e.amountMinor,
            date = e.date,
            budgetMonth = e.monthAnchor,
            // A repeat points at its first row, like a main recurring child; the first row points at itself.
            parentTransactionId = installment?.let { id(it.uuid) } ?: recurringParent,
            installmentNumber = installment?.installmentNumber,
            totalInstallments = installment?.totalInstallments,
            originalAmount = installment?.originalAmountMinor,
            businessDayRule = e.businessDayRule ?: com.arthurrios.finova.domain.model.BusinessDayRule.Exact,
            unadjustedDate = e.unadjustedDate,
            seriesPeriod = series?.period,
        )
    }

    private fun kindOf(draft: TransactionDraft) =
        if (draft.type == TransactionType.Income) WalletEntryKind.Income else WalletEntryKind.Expense

    suspend fun saveOneOff(row: Transaction, draft: TransactionDraft) {
        val uuid = uuidOf(row.id) ?: return
        service.updateEntry(uuid, draft.amount, draft.date, draft.title, draft.category.key, kindOf(draft), draft.rule)
    }

    suspend fun saveSeries(row: Transaction, draft: TransactionDraft, option: SeriesEditOption, installmentCount: Int? = null) {
        val uuid = uuidOf(row.id) ?: return
        val scope = when (option) {
            SeriesEditOption.ThisOnly -> WalletEditScope.ThisOnly
            SeriesEditOption.ThisDayAndLater, SeriesEditOption.ThisAndLater -> WalletEditScope.ThisAndNext
            SeriesEditOption.All -> WalletEditScope.All
        }
        service.editSeries(uuid, scope, draft.amount, draft.date, draft.rule, draft.title, draft.category.key, kindOf(draft), installmentCount)
    }

    suspend fun delete(row: Transaction, option: SeriesDeleteOption) {
        val uuid = uuidOf(row.id) ?: return
        if (service.entry(uuid)?.series != null) service.deleteSeries(uuid, option) else service.deleteEntry(uuid)
    }
}
