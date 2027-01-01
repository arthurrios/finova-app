package com.arthurrios.finova.ui.allocation

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.repo.AllocationRepository
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatPreview
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.AllocationStatus
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.history.BudgetHistoryFilter
import com.arthurrios.finova.domain.history.BudgetHistoryReader
import com.arthurrios.finova.domain.history.BudgetHistorySeries
import com.arthurrios.finova.ui.history.previewEnding
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.ui.budget.AllocationSheetActions
import com.arthurrios.finova.ui.dashboard.TransactionRowUi
import com.arthurrios.finova.ui.dashboard.toRowUi
import com.arthurrios.finova.ui.wallets.WalletPlans
import com.arthurrios.finova.domain.groups.FamilySpace
import com.arthurrios.finova.ui.family.FamilyDetailFace
import com.arthurrios.finova.ui.family.limitedFace
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.YearMonth

data class AllocationDetailsUiState(
    val category: TransactionCategory,
    val month: YearMonth,
    /** Null in unallocated mode: spending in a category no allocation covers. */
    val allocation: BudgetAllocation? = null,
    /** What was spent: against the allocation, or in the category when there is none. */
    val used: Long = 0,
    val rows: List<TransactionRowUi> = emptyList(),
    val allocationRows: List<AllocationRow> = emptyList(),
    val currencyCode: String = "BRL",
    val valuesHidden: Boolean = false,
    /** True once the allocation this screen showed was deleted. */
    val gone: Boolean = false,
    /** This category's last six months for the history card; null hides the card. */
    val history: BudgetHistorySeries? = null,
    /** Set for a wallet currency's plan: what the sheet needs of it. */
    val walletPlans: WalletPlans? = null,
    /** Family groups: what a family member sees of it, or how it is divided. Null: the screen as it always was. */
    val face: FamilyDetailFace? = null,
) {
    val isUnallocated: Boolean get() = allocation == null
    val showsActions: Boolean get() = face?.showsActions ?: true
    val remaining: Long get() = allocation?.remaining ?: -used
    /** iOS shows a full ring at 100% for unallocated spending. */
    val percentage: Int get() = allocation?.usagePercentage?.toInt() ?: 100
    val status: AllocationStatus get() = allocation?.status ?: AllocationStatus.OverBudget
    val isRecurring: Boolean get() = allocation?.isPartOfSeries == true
}

/**
 * Port of BudgetAllocationDetailsViewModel. Opened by category and month, so it follows the data:
 * an allocation created here switches the screen from unallocated to allocated mode, as iOS does
 * after its create flow.
 */
class AllocationDetailsViewModel(
    private val repository: FinanceRepository,
    private val allocations: AllocationRepository,
    private val settings: UserSettingsStore,
    private val category: TransactionCategory,
    private val month: YearMonth,
    private val today: () -> LocalDate = LocalDate::now,
    /** Set for a wallet currency's plan (2.0): reads and writes go to the wallet instead. */
    val wallet: WalletAllocationSource? = null,
    /** The group's part on a limited person's phone; null for everyone who sees it all. */
    family: kotlinx.coroutines.flow.Flow<FamilySpace?> = kotlinx.coroutines.flow.flowOf(null),
    /** For who sees it all: how the allocation is divided between people. Null: nobody is limited here. */
    private val divided: (suspend () -> FamilyDetailFace?)? = null,
) : ViewModel(), AllocationSheetActions {
    private val valuesHidden = MutableStateFlow(settings.hideValues)
    private var hadAllocation = false

    val state: StateFlow<AllocationDetailsUiState> = wallet?.let { w ->
        combine(w.snapshots, valuesHidden) { snap, hidden ->
            val gone = hadAllocation && snap.allocation == null
            if (snap.allocation != null) hadAllocation = true
            AllocationDetailsUiState(
                category = category, month = month, allocation = snap.allocation, used = snap.used, rows = snap.rows,
                currencyCode = w.currency, valuesHidden = hidden, gone = gone, walletPlans = snap.plans,
            )
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), AllocationDetailsUiState(category, month, currencyCode = w.currency))
    } ?:
        combine(repository.mainRows, allocations.all, repository.budgets, valuesHidden, family) { rows, allocationRows, budgets, hidden, part ->
            if (part != null) return@combine limited(part, rows, hidden)
            val allocation = Allocations.withUsage(allocationRows, rows, month).firstOrNull { it.category == category }
            val gone = hadAllocation && allocation == null
            if (allocation != null) hadAllocation = true
            // This category's expenses in the budget month. Installments paid early stay listed with
            // their "paid early" mark, as on iOS, though usage counts the early payment instead.
            val members = rows.filter {
                FinanceRepository.isListed(it) && it.category == category && it.type == TransactionType.Expense &&
                    it.budgetMonth == month && !it.isCreditCardStatement && !it.isStatementPayment && !it.isWalletTransfer
            }
            AllocationDetailsUiState(
                category = category,
                month = month,
                allocation = allocation,
                used = allocation?.used ?: members.filterNot { it.isSettledEarly }.sumOf { it.amount },
                rows = members.sortedWith(compareByDescending<Transaction> { it.date }.thenByDescending { it.id }).map { it.toRowUi() },
                allocationRows = allocationRows,
                currencyCode = settings.currencyCode,
                valuesHidden = hidden,
                gone = gone,
                // The month totals run the full balance pass, and one category has no use for them.
                history = BudgetHistoryReader.read(rows, budgets, 0, allocationRows, today(), includeWholeMonth = false)
                    .series(BudgetHistoryFilter.Category(category))
                    .previewEnding(month),
                face = divided?.invoke(),
            )
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), AllocationDetailsUiState(category, month))

    /** Only what this person may see: nothing here is added up from the group's rows. */
    private fun limited(part: FamilySpace, rows: List<Transaction>, hidden: Boolean): AllocationDetailsUiState {
        val detail = part.detail(category.key, month)
            ?: return AllocationDetailsUiState(category, month, valuesHidden = hidden, gone = true, face = FamilyDetailFace(showsActions = false))
        val (allocation, face) = detail.limitedFace(category.key, month)
        val seen = detail.entries.map { it.id }.toSet()
        return AllocationDetailsUiState(
            category = category, month = month, allocation = allocation, used = allocation.used,
            rows = rows.filter { it.uuid in seen }.sortedWith(compareByDescending<Transaction> { it.date }.thenByDescending { it.id }).map { it.toRowUi() },
            currencyCode = settings.currencyCode, valuesHidden = hidden, face = face,
        )
    }

    fun deleteAllocation(scope: AllocationEditScope) {
        wallet?.let { w -> viewModelScope.launch { runCatching { w.deletePlan(scope) } }; return }
        val id = state.value.allocation?.id ?: return
        viewModelScope.launch { allocations.delete(id, scope) }
    }

    /** A wallet row's entry, to open it. */
    fun walletEntryUuid(id: Long): String? = wallet?.entry(id)?.uuid

    fun deleteTransaction(row: TransactionRowUi, option: SeriesDeleteOption) {
        wallet?.let { w -> viewModelScope.launch { 
            // A purchase on the wallet's card is a row of the main ledger.
            runCatching { w.entry(row.id)?.card?.let { repository.delete(it.transaction.id, option) } ?: w.delete(row, option) }
        }; return }
        viewModelScope.launch { repository.delete(row.id, option) }
    }

    override fun createAllocation(
        category: TransactionCategory, amount: Long, month: YearMonth,
        repeating: Boolean, endMonth: YearMonth?, overwrite: Boolean, conflicting: List<Long>,
    ) {
        wallet?.let { w -> viewModelScope.launch { runCatching { w.create(amount, repeating, endMonth, overwrite) } }; return }
        viewModelScope.launch {
            if (conflicting.isNotEmpty()) allocations.deleteEach(conflicting)
            allocations.create(category, amount, month, repeating, endMonth, today())
        }
    }

    override fun editAllocation(id: Long, amount: Long, scope: AllocationEditScope, through: YearMonth?) {
        wallet?.let { w -> viewModelScope.launch { runCatching { w.edit(amount, scope, through) } }; return }
        viewModelScope.launch { allocations.edit(id, amount, scope, through) }
    }

    override suspend fun previewRepeat(request: AllocationRepeatRequest): AllocationRepeatPreview =
        wallet?.previewRepeat(request) ?: allocations.previewRepeat(request, today())

    override fun saveRepeat(request: AllocationRepeatRequest) {
        viewModelScope.launch { if (wallet != null) runCatching { wallet.saveRepeat(request) } else allocations.saveRepeat(request, today()) }
    }

    fun toggleValues() {
        val hidden = !valuesHidden.value
        settings.hideValues = hidden
        valuesHidden.value = hidden
    }
}
