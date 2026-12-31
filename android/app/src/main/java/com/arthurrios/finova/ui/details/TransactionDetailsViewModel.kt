package com.arthurrios.finova.ui.details

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.domain.card.CardCycle
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.repo.CardRepository
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.card.Installments
import com.arthurrios.finova.domain.fx.FxEditPlanner
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.LooseSeriesPlan
import com.arthurrios.finova.domain.series.OldCopiesPlan
import com.arthurrios.finova.domain.series.RepeatChange
import com.arthurrios.finova.domain.series.RepeatHasNoDates
import com.arthurrios.finova.domain.series.RepeatSeries
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesEditOption
import com.arthurrios.finova.domain.series.SeriesKind
import com.arthurrios.finova.domain.series.SeriesRepair
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.series.TransactionDraft
import com.arthurrios.finova.ui.addtransaction.AddMode
import com.arthurrios.finova.ui.addtransaction.AddTransactionRequest
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.mapLatest
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.time.LocalDate

data class TransactionDetailsUiState(
    val row: Transaction? = null,
    val kind: SeriesKind = SeriesKind.Simple,
    val currencyCode: String = "BRL",
    val valuesHidden: Boolean = false,
    /** The series' installments, in order (installment rows only). */
    val installments: List<Transaction> = emptyList(),
    val totalValue: Long? = null,
    val lastInstallment: LocalDate? = null,
    /** What the edit sheet opens with. */
    val editRequest: AddTransactionRequest? = null,
    /** For a repeating row: other series that look like the same money on another day. */
    val joinable: List<com.arthurrios.finova.domain.series.JoinableSeries> = emptyList(),
    /** True once the row is gone (deleted, or rebuilt by an installment edit). */
    val gone: Boolean = false,
    /** Installments of this series that can still be paid early. */
    val payableCount: Int = 0,
    /** What cancelling the purchase would credit (0: nothing left to cancel, or already cancelled). */
    val cancelAmount: Long = 0,
    val cancelCount: Int = 0,
    /** This row is an early-payment debit; these are the installments it paid. */
    val earlyPaidInstallments: List<Transaction>? = null,
    /** This row is a cancellation credit; these are the installments it refunds. */
    val refundedInstallments: List<Transaction>? = null,
    /** For a card purchase: the due date of the statement it is on. */
    val statementDue: LocalDate? = null,
    /** How many wallet parts this income has (0: not split). */
    val splitCount: Int = 0,
    /** "SPLIT ACROSS WALLETS": what stayed here, then one line per part (iOS configureSplit). */
    val split: SplitCardUi? = null,
    /** A wallet income in another currency: its value in the main currency, which the user can type. */
    val walletFinalValue: WalletFinalValueUi? = null,
    /** For a card transaction: "Nubank ****1234" (deleted cards too). */
    val paymentMethod: String? = null,
    /** Where it can be moved: a closing month and that statement's due date (6 back, 2 ahead). */
    val moveOptions: List<Pair<java.time.YearMonth, LocalDate>> = emptyList(),
)

/** [valueMinor] is the value kept so far (null = none); [typed] when the user typed it. */
data class WalletFinalValueUi(val mainCurrency: String, val valueMinor: Long?, val typed: Boolean)

/** One wallet part of a split income, on the details screen. */
data class SplitLineUi(
    val entryUuid: String?,
    val walletName: String,
    val walletCurrency: String,
    /** The part in the income's currency. */
    val sourceMinor: Long,
    /** What arrived, when the wallet has another currency. */
    val receivedMinor: Long?,
    val feeMinor: Long,
)

/** The split card: the income's currency, what stayed in the main account (and in main money). */
data class SplitCardUi(val incomeCurrency: String, val mainCurrency: String, val restMinor: Long, val restInMainMinor: Long?, val parts: List<SplitLineUi>)

/** Port of TransactionDetailsViewModel.swift (cards, early payment and cancellation come later). */
class TransactionDetailsViewModel(
    private val repository: FinanceRepository,
    private val settings: UserSettingsStore,
    rowId: Long,
    cardRepository: CardRepository,
    private val today: () -> LocalDate = LocalDate::now,
    /** Foreign-currency income: saved quotes, the lock pass and "amount received". */
    val fx: com.arthurrios.finova.data.fx.ForeignCurrencyService? = null,
    /** Set for a wallet income or expense (2.0): rows, edits and deletes go to the wallet instead. */
    val wallet: WalletDetailsSource? = null,
    /** An income's parts in wallets ("Split across wallets"): read for the edit sheet, saved with it. */
    private val splits: com.arthurrios.finova.domain.wallet.WalletService? = null,
) : ViewModel() {

    /** The cards the edit sheet offers. */
    val cards: StateFlow<List<CreditCard>> = cardRepository.activeCards
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    val defaultRule get() = settings.defaultBusinessDayRule

    private val valuesHidden = MutableStateFlow(settings.hideValues)
    private var allRows: List<Transaction> = emptyList()
    private var loaded = false

    /** A wallet entry is in its own currency and never on a card or a statement. */
    val isWallet: Boolean get() = wallet != null
    /** The row this screen shows (a wallet entry: its opened row). */
    val transactionId: Long = wallet?.openedId ?: rowId

    val state: StateFlow<TransactionDetailsUiState> = combine(
        wallet?.rows ?: repository.transactions,
        if (wallet != null) flowOf(emptyList()) else repository.statements,
        if (wallet != null) flowOf(emptyList()) else repository.allCards,
        valuesHidden,
    ) { rows, statements, allCards, hidden ->
        allRows = rows
        val row = rows.firstOrNull { it.id == transactionId }
        if (row == null) return@combine TransactionDetailsUiState(gone = loaded, valuesHidden = hidden)
        loaded = true
        val kind = SeriesRules.kindOf(row)
        val seriesId = SeriesRules.seriesId(row)
        val installments = if (kind == SeriesKind.Installments) {
            rows.filter { it.parentTransactionId == seriesId && it.installmentNumber != null }.sortedBy { it.installmentNumber }
        } else emptyList()
        val parent = rows.firstOrNull { it.id == seriesId }
        val splitParts = if (wallet == null && row.type == TransactionType.Income) splits?.splitParts(row.id).orEmpty() else emptyList()
        val refundable = if (kind == SeriesKind.Installments) Installments.refundable(row, rows, statements, today()) else emptyList()
        TransactionDetailsUiState(
            row = row,
            kind = kind,
            currencyCode = wallet?.currency ?: settings.currencyCode,
            valuesHidden = hidden,
            installments = installments,
            totalValue = if (kind == SeriesKind.Installments) row.originalAmount else null,
            lastInstallment = installments.lastOrNull()?.date,
            editRequest = editRequestFor(row, kind, parent, installments).copy(
                split = splitParts,
                // A repeat in a wallet of another currency is a plain monthly one.
                repeat = if (kind == SeriesKind.Recurring && wallet == null) RepeatSeries.shownPattern(row, rows) else null,
            ),
            joinable = if (kind == SeriesKind.Recurring && wallet == null) RepeatSeries.joinable(row, rows, today()) else emptyList(),
            walletFinalValue = wallet?.finalValue(),
            splitCount = splitParts.size,
            split = if (splitParts.isEmpty()) null else splitCard(row.id),
            // Paying ahead and cancelling are main-account card features.
            payableCount = if (kind == SeriesKind.Installments && wallet == null) Installments.payable(row, rows, statements, today()).size else 0,
            cancelAmount = if (wallet == null) refundable.sumOf { it.amount } else 0,
            cancelCount = if (wallet == null) refundable.size else 0,
            earlyPaidInstallments = if (row.isEarlyPayment) rows.filter { it.settledByTransactionId == row.id }.sortedBy { it.installmentNumber } else null,
            statementDue = statements.firstOrNull { it.id == row.statementId }?.dueDate,
            paymentMethod = allCards.firstOrNull { it.id == row.creditCardId }?.let { "${it.name} ****${it.lastFourDigits}" },
            moveOptions = moveOptions(row, statements, allCards),
            refundedInstallments = if (row.isCancellationRefund) rows.filter { it.cancelledByTransactionId == row.id }.sortedBy { it.installmentNumber } else null,
        )
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), TransactionDetailsUiState())

    /**
     * An installment is edited as its whole series, from the series' start (iOS pre-fills the start
     * date, not this installment's, or the rebuild would restart the series at this installment).
     */
    private fun editRequestFor(row: Transaction, kind: SeriesKind, parent: Transaction?, installments: List<Transaction>) =
        when (kind) {
            SeriesKind.Installments -> AddTransactionRequest(
                draft = TransactionDraft(
                    title = row.title,
                    category = row.category,
                    type = row.type,
                    amount = row.originalAmount ?: installments.sumOf { it.amount },
                    // An imported series may start at parcela 3: its parent holds the purchase start.
                    date = installments.firstOrNull { it.installmentNumber == 1 }?.unadjusted ?: parent?.date
                        ?: installments.firstOrNull()?.unadjusted ?: row.unadjusted,
                    rule = row.businessDayRule,
                    creditCardId = row.creditCardId,
                ),
                mode = AddMode.Installments,
                installments = row.totalInstallments ?: installments.size,
            )
            else -> AddTransactionRequest(
                draft = TransactionDraft(
                    row.title, row.category, row.type, row.amount, row.unadjusted, row.businessDayRule,
                    creditCardId = row.creditCardId,
                    foreign = row.foreign,
                ),
                mode = if (kind == SeriesKind.Recurring) AddMode.Recurring else AddMode.Normal,
                installments = 0,
            )
        }

    /**
     * Months a card purchase can move to, named by the due date of the statement each one means.
     * iOS names them by the closing month while the row shows the due month, so on a card closing
     * late in the month the list offered "November" meaning a different statement from the
     * "November" shown. The one it is already on is left out.
     */
    private fun moveOptions(row: Transaction, statements: List<CreditCardStatement>, cards: List<CreditCard>): List<Pair<java.time.YearMonth, LocalDate>> {
        if (row.creditCardId == null || row.isCreditCardStatement) return emptyList()
        val card = cards.firstOrNull { it.id == row.creditCardId } ?: return emptyList()
        val thisMonth = java.time.YearMonth.from(today())
        return (-6L..2L).map { thisMonth.plusMonths(it) }.mapNotNull { month ->
            val target = StatementBook.route(statements, card, CardCycle.routingDate(month), settings.defaultBusinessDayRule)
            if (target.id != 0L && target.id == row.statementId) null else month to target.dueDate
        }
    }

    fun moveToStatement(month: java.time.YearMonth) {
        viewModelScope.launch { repository.moveToStatement(transactionId, month) }
    }

    /** "Link matching months" or "Delete old copies", worked out again after every change. Main account only. */
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    val repair: StateFlow<SeriesRepair?> = (if (wallet != null) flowOf(null) else repository.transactions.mapLatest { repository.seriesRepair(transactionId, today()) })
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    fun linkSeries(plan: LooseSeriesPlan, repeats: Boolean) {
        viewModelScope.launch {
            runCatching { repository.linkLooseSeries(plan, repeats, today()) }
                .onFailure { _failure.value = com.arthurrios.finova.R.string.link_series_error }
        }
    }

    /** When the opened row is one of the copies it goes too, and the screen closes ([TransactionDetailsUiState.gone]). */
    fun deleteOldCopies(plan: OldCopiesPlan, keepOldAmounts: Boolean) {
        viewModelScope.launch {
            runCatching {
                repository.deleteOldCopies(plan, keepOldAmounts, today())
                // A month that was split and took another amount: its wallet parts follow.
                if (keepOldAmounts) splits?.let { s -> s.resyncSplits(s.splitIncomeIds()) { fx?.cachedLatestMicros(it) } }
            }.onFailure { _failure.value = com.arthurrios.finova.R.string.old_copies_error }
        }
    }

    fun toggleValues() {
        val hidden = !valuesHidden.value
        settings.hideValues = hidden
        valuesHidden.value = hidden
    }

    /** A split income is deleted with its parts ([deleteParts]) or leaves them as plain transfers. */
    fun deleteSplit(deleteParts: Boolean, option: SeriesDeleteOption) {
        viewModelScope.launch {
            runCatching { splits?.releaseSplit(transactionId, deleteParts) }
            repository.delete(transactionId, option)
        }
    }

    fun delete(option: SeriesDeleteOption) {
        val w = wallet
        if (w != null) {
            val row = state.value.row ?: return
            viewModelScope.launch { runCatching { w.delete(row, option) } }
            return
        }
        viewModelScope.launch { repository.delete(transactionId, option) }
    }

    /** A sibling row's entry, to open it (wallet only). */
    fun walletEntryUuid(id: Long): String? = wallet?.uuidOf(id)

    /** Set when an action failed; the screen shows the matching error. */
    private val _failure = MutableStateFlow<Int?>(null)
    val failure: StateFlow<Int?> = _failure

    fun clearFailure() {
        _failure.value = null
    }

    /** The refund credit a cancellation just made; the screen opens it, as iOS does. */
    private val _createdRefund = MutableStateFlow<Long?>(null)
    val createdRefund: StateFlow<Long?> = _createdRefund

    fun refundShown() {
        _createdRefund.value = null
    }

    /** Port of TransactionDetailsViewModel.cancelPurchase. */
    fun cancelPurchase(title: String, @androidx.annotation.StringRes errorRes: Int) {
        viewModelScope.launch {
            runCatching { repository.cancelInstallmentPurchase(transactionId, title, today()) }
                .onSuccess { _createdRefund.value = it }
                .onFailure { _failure.value = errorRes }
        }
    }

    /**
     * Undoes an early payment or a cancellation by deleting this row: the delete puts its
     * installments back, as on iOS.
     */
    fun undo() = delete(SeriesDeleteOption.ThisOnly)

    /** A one-off saves straight away; series edits come through [saveRecurring] / [saveInstallments]. */
    fun saveOneOff(request: AddTransactionRequest) {
        val row = state.value.row ?: return
        wallet?.let { w ->
            viewModelScope.launch { runCatching { w.saveOneOff(row, request.draft) } }
            return
        }
        viewModelScope.launch {
            repository.update(SeriesRules.editOneOff(row, request.draft))
            if (request.draft.foreign != null) fx?.refresh()
            saveSplit(row, request)
        }
    }

    fun saveRecurring(request: AddTransactionRequest, option: SeriesEditOption) {
        val row = state.value.row ?: return
        wallet?.let { w ->
            viewModelScope.launch { runCatching { w.saveSeries(row, request.draft, option) } }
            return
        }
        val draft = request.draft
        if (request.repeat != null || row.repeat != null) {
            viewModelScope.launch {
                try {
                    repository.editRepeat(row.id, draft, option, request.repeat?.let { RepeatChange(it, request.joining) }, today())
                    afterSeriesEdit(row, request, option)
                } catch (e: RepeatHasNoDates) {
                    _failure.value = com.arthurrios.finova.R.string.repeat_preview_none
                }
            }
            return
        }
        var edit = SeriesRules.editRecurring(row, draft, option, allRows)
        if (draft.foreignTouched) {
            // The foreign half of a series edit: a locked month keeps its money, the others take
            // the new money at the newest saved rate.
            val before = allRows.associateBy { it.id }
            val app = settings.currencyCode
            edit = edit.copy(
                updates = edit.updates.map { updated ->
                    val old = before[updated.id] ?: return@map updated
                    FxEditPlanner.seriesRow(old, updated, draft.foreign, app) { fx?.cachedLatestMicros(it) }
                },
            )
        }
        viewModelScope.launch {
            repository.applyEdit(edit)
            afterSeriesEdit(row, request, option)
        }
    }

    /** The rate and the wallet parts of the months an edit just wrote. */
    private suspend fun afterSeriesEdit(row: Transaction, request: AddTransactionRequest, option: SeriesEditOption) {
        if (request.draft.foreign != null) fx?.refresh()
        val parts = request.split
        val service = splits
        if (service != null && parts != null && row.type == TransactionType.Income) {
            if (option == SeriesEditOption.ThisOnly) {
                // "Only this one": the split goes with this month (its id does not change).
                saveSplit(row, request)
            } else if (request.splitEdited) {
                // A split set in this edit goes to every month in the scope, or to none.
                runCatching {
                    service.applySplitToSeries(
                        row.id, parts, option != SeriesEditOption.All, { fx?.cachedLatestMicros(it) },
                        previousDate = row.date, dayRate = ::closeRate, onlyThisDay = option == SeriesEditOption.ThisDayAndLater,
                    )
                }.onFailure { _failure.value = com.arthurrios.finova.R.string.wallet_split_series_failed_body }
            }
            // A series edit changes months in place; a month that was split gets its parts re-priced.
            service.resyncSplits(service.splitIncomeIds()) { fx?.cachedLatestMicros(it) }
        }
    }

    /**
     * "Enter final value", at any time. The typed value locks this row: rate updates and the payday
     * lock leave it alone. Only this row changes, never the other months of its series.
     */
    fun saveReceived(typedAmount: Long) {
        val row = state.value.row ?: return
        if (wallet != null) return setWalletFinalValue(typedAmount)
        val shown = row.foreign ?: return
        viewModelScope.launch {
            // Read again: a rate pass or sync may have written the row while the question was open.
            val old = fx?.stored(row.id) ?: shown
            // A split income: the final value is only for the share that stayed in the main account.
            // With nothing left there, it is for the whole income.
            val parts = splits?.splitParts(row.id)?.map { it.sourceMinor }.orEmpty()
            val result = FxEditPlanner.received(old, typedAmount, settings.currencyCode, parts) ?: return@launch
            fx?.save(row.id, result.foreign, result.amount)
        }
    }

    /** Takes the typed final value back: the exchange rate sets the amount again. */
    fun useExchangeRate() {
        val row = state.value.row ?: return
        if (wallet != null) return setWalletFinalValue(null)
        val old = row.foreign ?: return
        viewModelScope.launch {
            val result = FxEditPlanner.followRateAgain(old, settings.currencyCode, fx?.cachedLatestMicros(old.currency)) ?: return@launch
            fx?.save(row.id, result.foreign, result.amount)
            // A payday that came already locks again now, with that day's rate.
            fx?.refresh()
        }
    }

    private fun setWalletFinalValue(value: Long?) {
        val source = wallet ?: return
        viewModelScope.launch {
            runCatching { source.setFinalValue(value, fx?.cachedLatestMicros(source.currency)) }
                .onFailure { _failure.value = com.arthurrios.finova.R.string.wallet_form_failed }
        }
    }

    private suspend fun splitCard(incomeId: Long): SplitCardUi? {
        val service = splits ?: return null
        val (income, stored) = service.splitIncome(incomeId) ?: return null
        val main = service.mainCurrency
        val parts = service.splitEntries(incomeId).mapNotNull { e ->
            val w = service.wallet(e.walletUuid) ?: return@mapNotNull null
            SplitLineUi(
                e.uuid, w.name, w.currency, service.splitSource(e, income),
                e.amountMinor.takeIf { w.currency != income.currency }, e.costs?.fixedFeeMinor ?: 0,
            )
        }
        val rest = income.sourceMinor - parts.sumOf { it.sourceMinor }
        // What stayed in the main account, exactly as the list shows it: the row minus the legs.
        val legs = service.splitTotals()[incomeId]?.mainMinor
        val restInMain = if (income.currency == main) null else legs?.let { maxOf(0L, stored.amount - it) }
            ?: income.rateMicros?.let { com.arthurrios.finova.domain.fx.FxConversion.convert(rest, income.currency, it, main) }
        return SplitCardUi(income.currency, main, rest, restInMain, parts)
    }

    private fun closeRate(currency: String, day: LocalDate): Long? = fx?.cachedClose(currency, day.toString())?.rateMicros

    /** Writes this income's parts after the income itself is saved (iOS saveSplitIfNeeded). */
    private suspend fun saveSplit(row: Transaction, request: AddTransactionRequest) {
        val service = splits ?: return
        val parts = request.split ?: return
        if (request.draft.type != TransactionType.Income) return
        if (parts.isEmpty() && service.splitEntries(row.id).isEmpty()) return
        runCatching {
            service.saveSplit(row.id, parts, previousDate = row.date, dayRate = ::closeRate) { fx?.cachedLatestMicros(it) }
        }.onFailure { android.util.Log.w("Wallet", "Split parts not saved", it) }
    }

    fun saveInstallments(request: AddTransactionRequest) {
        val row = state.value.row ?: return
        wallet?.let { w ->
            viewModelScope.launch { runCatching { w.saveSeries(row, request.draft, SeriesEditOption.All, request.installments) } }
            return
        }
        viewModelScope.launch { repository.replaceInstallments(SeriesRules.seriesId(row), request.draft, request.installments) }
    }
}
