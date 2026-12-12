package com.arthurrios.finova.ui.importer

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.data.repo.ImportRepository
import com.arthurrios.finova.domain.importer.ColumnRole
import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.pdf.PdfImportEngine
import com.arthurrios.finova.domain.importer.DateFormatSpec
import com.arthurrios.finova.domain.importer.ImportBatch
import com.arthurrios.finova.domain.importer.ImportError
import com.arthurrios.finova.domain.importer.ImportOverrides
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.importer.ImportRollbackReport
import com.arthurrios.finova.domain.importer.ImportRow
import com.arthurrios.finova.domain.importer.InferenceConfidence
import com.arthurrios.finova.domain.importer.MappingAspect
import com.arthurrios.finova.domain.importer.NumberFormatSpec
import com.arthurrios.finova.domain.importer.ResolvedSchema
import com.arthurrios.finova.domain.importer.SignConvention
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** A picked file's bytes. Everything downstream works on these; no Uri escapes the picker. */
class LoadedFile(val displayName: String, val data: ByteArray)

/** Something to tell the user. Resolved to text by the screen, which has the resources. */
sealed interface ImportMessage {
    data class Failure(val error: ImportError) : ImportMessage
    data class BatchTooLarge(val count: Int, val limit: Int) : ImportMessage
    data object ApplyFailed : ImportMessage
    data object MappingIncomplete : ImportMessage
    data object SignUnsupported : ImportMessage
    data class KeptEdited(val count: Int) : ImportMessage
    /** Undo refused: the later import [filename] still uses rows this one created. Undo that one first. */
    data class UndoBlocked(val filename: String) : ImportMessage
    /** A locked PDF: ask for its password, then read [file] again. [wrong] after a failed try. */
    class PdfPassword(val file: LoadedFile, val wrong: Boolean) : ImportMessage
}

/** Where the flow goes next, sent once. */
enum class ImportStep { Mapping, Review, Finished }

/** The review section a row sits in. Port of ImportReviewSection. */
enum class ReviewSection {
    Bank, Card, WillBeAdded, CardSection, NeedsDecision, StatementPayments, Duplicates, CouldNotBeRead, NotOnBill,
    /** "Cartões" step: the expenses the user can put on the card picked at the top. */
    CardAssign,
    /** "Cartões" step: bill payments the user can tie to a card, to mark its bill paid. */
    BillPaymentAssign,
    /** "Revisão final" step: one line per place the money goes. */
    Summary;

    /** A row tap on these puts the row on the picked card, or takes it off. */
    val isCardStep: Boolean get() = this == CardAssign || this == BillPaymentAssign
}

/** The steps of the review, shown as a bar at the top. The bank step only for a PDF or a fatura. */
enum class ReviewStep { Bank, Transactions, Cards, Final }

/** One line of the final review: where a group of rows goes, and the step to fix it. */
data class SummaryLine(
    val kind: Kind,
    /** The card of a [Kind.Card] or [Kind.BillPaid] line. */
    val cardId: Long? = null,
    val rows: Int = 0,
    /** A card's installments past the file's own rows: "+N outras parcelas". */
    val otherInstallments: Int = 0,
    /** Signed cents, or null for a line with no total. */
    val amount: Long? = null,
    val step: ReviewStep,
) {
    enum class Kind { Account, Card, BillPaid, LeftOut, Failed }
}

/**
 * One block of the review list. [cardSection] and [check] are set for [ReviewSection.CardSection]
 * (a fatura with more than one card, plan §6.1b); [ledgerRows] for [ReviewSection.NotOnBill].
 */
data class ReviewGroup(
    val kind: ReviewSection,
    val rows: List<ImportRow> = emptyList(),
    val cardSection: com.arthurrios.finova.domain.importer.pdf.StatementCardSection? = null,
    val check: com.arthurrios.finova.domain.importer.pdf.ReconciliationResult.SectionCheck? = null,
    val ledgerRows: List<com.arthurrios.finova.domain.model.Transaction> = emptyList(),
) {
    val count: Int get() = if (kind == ReviewSection.NotOnBill) ledgerRows.size else rows.size
    val key: String get() = "$kind-${cardSection?.last4.orEmpty()}"
    /** A card section whose printed subtotal does not match its rows: the amber note. */
    val mismatch get() = check?.takeIf { !it.matches }
}

data class ImportUiState(
    val parsing: Boolean = false,
    val file: LoadedFile? = null,
    val plan: ImportPlan? = null,
    /** The schema being corrected on the mapping screen. */
    val schema: ResolvedSchema? = null,
    val overrides: ImportOverrides = ImportOverrides(),
    /** What the user picked on the mapping screen; only these count as confirmed by the replan. */
    val confirmed: Set<com.arthurrios.finova.domain.importer.MappingAspect> = emptySet(),
    val priorImport: ImportBatch? = null,
    /** Rows written so far and the total, while an apply runs. */
    val applying: Pair<Int, Int>? = null,
    val applyError: ImportMessage? = null,
    val finished: ImportBatch? = null,
    val currencyCode: String = "BRL",
    /** Fatura only: the user's cards, for the card row (plan §6.1). */
    val cards: List<com.arthurrios.finova.domain.model.CreditCard> = emptyList(),
    /** Fatura only: statement S as it is now, for the card chosen. Null: no card, or S does not exist yet. */
    val faturaStatement: com.arthurrios.finova.domain.model.CreditCardStatement? = null,
    /** The rows already on S. */
    val statementRows: List<com.arthurrios.finova.domain.model.Transaction> = emptyList(),
    /** PDF only: the bank the user picked on the bank row. Null: the one found in the PDF. */
    val bankChoice: String? = null,
    /** Several files picked: this file's place in the queue, for "Review file 2 of 4". Null for one file. */
    val queuePosition: Pair<Int, Int>? = null,
    val step: ReviewStep = ReviewStep.Transactions,
    /** The card the rows the user taps go on, in the "Cartões" step. Picked from the chips at the top. */
    val activeCardId: Long? = null,
) {
    val isFatura: Boolean get() = plan?.isFatura == true

    /** A PDF shows the bank row. */
    val showsBank: Boolean get() = plan?.pdfParse != null

    /** The bank the rows are filed under, or null when it is not known. */
    val bank: com.arthurrios.finova.domain.importer.pdf.StatementBank?
        get() = com.arthurrios.finova.domain.importer.pdf.StatementBank.named(plan?.document?.bank)

    /** The card the rows go on, when there is one. */
    val chosenCard: com.arthurrios.finova.domain.model.CreditCard?
        get() = plan?.faturaCard?.cardId?.let { id -> cards.firstOrNull { it.id == id } }

    /** S is marked paid: what its total becomes (plan §6.2b). */
    val paidNote: com.arthurrios.finova.domain.importer.pdf.FaturaBillComparison.PaidNote?
        get() {
            val statement = faturaStatement ?: return null
            val plan = plan ?: return null
            return com.arthurrios.finova.domain.importer.pdf.FaturaBillComparison.paidNote(
                statement, plan.resolve(overrides).rows, statementRows, plan.document?.totalDueCents,
            )
        }

    fun isIncluded(row: ImportRow) = overrides.isIncluded(row)

    /**
     * The date of the newest row that will be added. After the import, the dashboard opens on this
     * row's month, so the user sees what was added. As iOS.
     */
    val newestIncludedDate: java.time.LocalDate?
        get() = plan?.rows?.filter(::isIncluded)?.mapNotNull { it.parsed?.date }?.maxOrNull()

    fun category(row: ImportRow): TransactionCategory =
        overrides.byFingerprint[row.fingerprint]?.category ?: row.categorySuggestion?.category ?: TransactionCategory.Miscellaneous

    /** The direction the row will be written with: the user's choice, else the file's sign. */
    fun type(row: ImportRow): TransactionType =
        overrides.byFingerprint[row.fingerprint]?.type
            ?: if ((row.parsed?.signedCents ?: 0) > 0) TransactionType.Income else TransactionType.Expense

    /**
     * The "n/m" a fatura charge carries: it is saved as installment n of a real series, and
     * installments n+1…m go on the coming months. Same rule as the planner. (index, total).
     * Only for a row that will be added: a skipped or duplicate row writes nothing.
     */
    fun installment(row: ImportRow): Pair<Int, Int>? =
        if ((isFatura || overrides.byFingerprint[row.fingerprint]?.cardId != null) && isIncluded(row) && type(row) == TransactionType.Expense) {
            row.parsed?.title?.installmentHint
        } else null

    fun title(row: ImportRow): String =
        overrides.byFingerprint[row.fingerprint]?.title ?: row.parsed?.title?.title ?: row.rawCells.firstOrNull().orEmpty()

    // ---- Steps ----

    /** The bank step only when there is something to pick: a PDF's bank, or a fatura's card. */
    val steps: List<ReviewStep>
        get() = (if (showsBank || isFatura) listOf(ReviewStep.Bank) else emptyList()) +
            listOf(ReviewStep.Transactions, ReviewStep.Cards, ReviewStep.Final)

    val stepNumber: Int get() = steps.indexOf(step).coerceAtLeast(0) + 1
    val isFirstStep: Boolean get() = step == steps.first()
    val isFinalStep: Boolean get() = step == ReviewStep.Final

    /** The step after this one; the last step stays. */
    fun next(): ImportUiState = steps.getOrNull(steps.indexOf(step) + 1)?.let { copy(step = it) } ?: this

    /** The step before this one; null on the first step, where there is nothing to go back to. */
    fun back(): ImportUiState? = steps.getOrNull(steps.indexOf(step) - 1)?.let { copy(step = it) }

    fun goTo(target: ReviewStep): ImportUiState = if (target in steps) copy(step = target) else this

    // ---- Cards step ----

    fun card(id: Long?): com.arthurrios.finova.domain.model.CreditCard? = id?.let { cards.firstOrNull { card -> card.id == it } }

    /**
     * The card a row goes on: the user's pick, else a fatura's own card, else none (the account).
     * A bill payment has a card only when the user tied one.
     */
    fun cardId(row: ImportRow): Long? {
        overrides.byFingerprint[row.fingerprint]?.cardId?.let { return it }
        if (row.disposition is com.arthurrios.finova.domain.importer.Disposition.StatementPayment) return null
        return if (isFatura) chosenCard?.id else null
    }

    /** Puts the row on the active card, or back off it. */
    fun withCardToggled(row: ImportRow): ImportUiState {
        val active = activeCardId ?: return this
        var next: Long? = if (cardId(row) == active) null else active
        // A fatura's rows already sit on its card's bill. Keep them there, not on a bill picked by purchase date.
        if (isFatura && row.disposition !is com.arthurrios.finova.domain.importer.Disposition.StatementPayment && next == chosenCard?.id) next = null
        return copy(overrides = overrides.update(row.fingerprint) { it.copy(cardId = next) })
    }

    /** Expenses that will be added: the ones a card can take. Money in never goes on a card. */
    val cardableRows: List<ImportRow>
        get() = plan?.rows.orEmpty().filter {
            isIncluded(it) && it.disposition !is com.arthurrios.finova.domain.importer.Disposition.StatementPayment &&
                it.parsed != null && type(it) == TransactionType.Expense
        }

    /** Rows on the active card, for the footer "2 no Nubank". */
    val activeCardCount: Int get() = activeCardId?.let { active -> cardableRows.count { cardId(it) == active } } ?: 0

    /** The cards to pick from have changed: keep the pick if it is still there, else the fatura's card or the first. */
    fun withCards(cards: List<com.arthurrios.finova.domain.model.CreditCard>): ImportUiState {
        val live = cards.filter { !it.isDeleted }
        val keep = activeCardId?.takeIf { id -> live.any { it.id == id } }
        val withList = copy(cards = live)
        return withList.copy(activeCardId = keep ?: withList.chosenCard?.id ?: live.firstOrNull()?.id)
    }

    // ---- Final step ----

    val summaryLines: List<SummaryLine>
        get() {
            val resolved = resolved ?: return emptyList()
            val fileCard = if (isFatura) chosenCard?.id else null
            val lines = mutableListOf<SummaryLine>()
            val account = resolved.rows.filter { (it.cardId ?: fileCard) == null }
            if (account.isNotEmpty()) {
                lines += SummaryLine(SummaryLine.Kind.Account, rows = account.size, amount = account.sumOf { it.transaction.signedAmount }, step = ReviewStep.Transactions)
            }
            resolved.rows.filter { (it.cardId ?: fileCard) != null }.groupBy { it.cardId ?: fileCard!! }.toSortedMap().forEach { (id, rows) ->
                lines += SummaryLine(
                    SummaryLine.Kind.Card, cardId = id, rows = rows.size,
                    otherInstallments = rows.mapNotNull { it.installment }.sumOf { it.second - 1 },
                    amount = rows.sumOf { it.transaction.signedAmount }, step = ReviewStep.Cards,
                )
            }
            resolved.billPayments.forEach { lines += SummaryLine(SummaryLine.Kind.BillPaid, cardId = it.cardId, step = ReviewStep.Cards) }
            if (resolved.skippedCount > 0) lines += SummaryLine(SummaryLine.Kind.LeftOut, rows = resolved.skippedCount, step = ReviewStep.Transactions)
            if (resolved.failedCount > 0) lines += SummaryLine(SummaryLine.Kind.Failed, rows = resolved.failedCount, step = ReviewStep.Transactions)
            return lines
        }

    /** What the current step shows. */
    val sections: List<ReviewGroup>
        get() {
            val plan = plan ?: return emptyList()
            return when (step) {
                ReviewStep.Bank -> listOfNotNull(
                    if (showsBank) ReviewGroup(ReviewSection.Bank) else null,
                    if (isFatura) ReviewGroup(ReviewSection.Card) else null,
                )
                ReviewStep.Transactions -> transactionSections
                ReviewStep.Cards -> listOf(
                    ReviewGroup(ReviewSection.CardAssign, cardableRows),
                    ReviewGroup(ReviewSection.BillPaymentAssign, plan.statementPaymentRows.filterNot { isIncluded(it) }),
                ).filter { it.count > 0 }
                ReviewStep.Final -> listOf(ReviewGroup(ReviewSection.Summary))
            }
        }

    /** Included rows first, then those waiting on a decision, duplicates, and the unreadable. */
    private val transactionSections: List<ReviewGroup>
        get() {
            val plan = plan ?: return emptyList()
            val included = plan.rows.filter { isIncluded(it) }
            val added = if (plan.cardSections.size > 1) {
                // One group per card section, in print order; rows outside any section first.
                listOf(ReviewGroup(ReviewSection.WillBeAdded, included.filter { plan.rowCardLast4[it.id] == null })) +
                    plan.cardSections.map { section ->
                        ReviewGroup(
                            ReviewSection.CardSection, included.filter { plan.rowCardLast4[it.id] == section.last4 }, section,
                            plan.reconciliation?.sectionChecks?.firstOrNull { it.last4 == section.last4 },
                        )
                    }
            } else listOf(ReviewGroup(ReviewSection.WillBeAdded, included))
            val notOnBill = if (isFatura) com.arthurrios.finova.domain.importer.pdf.FaturaBillComparison.notOnBill(plan, statementRows) else emptyList()
            return (
                added + listOf(
                    ReviewGroup(ReviewSection.NeedsDecision, plan.undecidedRows.filterNot { isIncluded(it) }),
                    ReviewGroup(ReviewSection.StatementPayments, plan.statementPaymentRows.filterNot { isIncluded(it) }),
                    ReviewGroup(ReviewSection.Duplicates, plan.duplicateRows.filterNot { isIncluded(it) }),
                    ReviewGroup(ReviewSection.CouldNotBeRead, plan.failedRows),
                    ReviewGroup(ReviewSection.NotOnBill, ledgerRows = notOnBill),
                )
            ).filter { it.count > 0 }
        }

    val resolved get() = plan?.resolve(overrides)

    /** The signed total of what will actually be written. */
    val netTotal: Long get() = resolved?.rows?.sumOf { it.transaction.signedAmount } ?: 0

    val canApply: Boolean get() = applying == null && resolved?.let { it.rows.isNotEmpty() || it.billPayments.isNotEmpty() } == true

    /**
     * Nothing in memory to show: the process was killed in the background and the screen restored
     * without its plan. The mapping and review screens then go back to import history.
     */
    val hasNothingToShow: Boolean get() = plan == null && applying == null && finished == null

    /** A row still waiting for "money in or out?": once the user picks a direction, it is settled. */
    fun isUndecided(row: ImportRow): Boolean =
        row.disposition is Disposition.NeedsDecision && overrides.byFingerprint[row.fingerprint]?.type == null

    val needsSignDecision: Boolean get() = plan?.undecidedRows?.any(::isUndecided) == true
}

/**
 * The whole import flow, shared by its three screens: history (pick a file, undo a past import),
 * mapping (correct how the file was read) and review (the diff the user signs off). Port of
 * ImportHistoryViewModel, ImportMappingViewModel and ImportReviewViewModel.
 */
class ImportViewModel(
    private val imports: ImportRepository,
    private val finance: FinanceRepository,
    settings: UserSettingsStore,
    private val categoryNames: Map<TransactionCategory, String>,
    private val untitled: String,
    private val billPaymentTitle: String = "Card bill payment",
    /** Called once an import was applied; true for a PDF (Subscriptions 2.0: counts toward the free number). */
    private val onApplied: (isPdf: Boolean) -> Unit = {},
) : ViewModel() {

    private val _state = MutableStateFlow(ImportUiState(currencyCode = settings.currencyCode))
    val state: StateFlow<ImportUiState> = _state

    val history: StateFlow<List<ImportBatch>> = imports.history.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    private val _messages = Channel<ImportMessage>(Channel.BUFFERED)
    val messages = _messages.receiveAsFlow()

    private val _steps = Channel<ImportStep>(Channel.BUFFERED)
    val steps = _steps.receiveAsFlow()

    init {
        // Settles anything a crash left mid-write, the first moment the user asks about imports.
        viewModelScope.launch { imports.reconcileInterrupted() }
    }

    /** The batch's rows still in the ledger, as the user counts them (no hidden installment parents). */
    suspend fun liveCount(batch: ImportBatch) = imports.visibleCount(batch.uuid)

    // ---- Reading a file ------------------------------------------------------------------------

    /**
     * @param password for a locked PDF only. Passed straight to the reader and never kept: not in the
     *   state, the plan, or a log.
     */
    fun parse(file: LoadedFile, password: String? = null) {
        _state.update { it.copy(parsing = true) }
        viewModelScope.launch {
            val result = withContext(Dispatchers.Default) {
                runCatching {
                    if (password != null) PdfImportEngine.makePlan(input(file), password) else CsvImportEngine.makePlan(input(file))
                }
            }
            _state.update { it.copy(parsing = false) }
            result.onSuccess { plan ->
                val prior = imports.priorImport(plan.source.sha256)
                _state.update {
                    val fresh = ImportUiState(
                        file = file, plan = plan, schema = plan.schema, priorImport = prior,
                        currencyCode = it.currencyCode, queuePosition = currentPosition,
                    )
                    fresh.copy(step = fresh.steps.first())
                }
                // Every review has a "Cartões" step: the cards come first.
                if (plan.isFatura) loadFaturaContext() else imports.cards().let { cards -> _state.update { it.withCards(cards) } }
                // A file read with low confidence, or with no date or amount found, is checked first;
                // the diff after it is the one step never skipped.
                _steps.send(if (plan.confidence.band == InferenceConfidence.Band.Low || !plan.schema.isUsable) ImportStep.Mapping else ImportStep.Review)
            }.onFailure { error ->
                _messages.send(
                    when (error) {
                        ImportError.PdfPasswordRequired -> ImportMessage.PdfPassword(file, wrong = false)
                        ImportError.PdfPasswordWrong -> ImportMessage.PdfPassword(file, wrong = true)
                        else -> ImportMessage.Failure(error as? ImportError ?: ImportError.CannotReadFile)
                    },
                )
            }
        }
    }

    // ---- Several files ---------------------------------------------------------------------------

    /** One picked file: read, or the reason it could not be read. */
    sealed interface PickedFile {
        class Ready(val file: LoadedFile) : PickedFile
        class Unreadable(val error: ImportError) : PickedFile
    }

    // The queue lives outside the state: [reset] after each file must not forget it.
    private val queue = ImportFileQueue<PickedFile>()
    private val currentPosition: Pair<Int, Int>? get() = queue.position

    /** The newest row date over all files added from this queue. The dashboard opens on its month. */
    val newestAddedDate: java.time.LocalDate? get() = queue.newestAddedDate

    val hasQueuedFiles: Boolean get() = queue.hasMore

    /**
     * Starts the files one by one. Each gets its own review, so a statement of one month is checked
     * on its own. Port of ImportHistoryViewModel.enqueue on iOS.
     */
    fun enqueue(files: List<PickedFile>) {
        queue.start(files)
        startNextFile()
    }

    /** Opens the next file. Called after a review ends, an error is closed, or a password is cancelled. */
    fun startNextFile() {
        when (val next = queue.next()) {
            null -> Unit
            is PickedFile.Ready -> parse(next.file)
            is PickedFile.Unreadable -> reportPickerFailure(next.error)
        }
    }

    /** Remembers the newest row of a file that was added. */
    fun noteAdded(newest: java.time.LocalDate?) = queue.noteAdded(newest)

    fun reportPickerFailure(error: ImportError) {
        viewModelScope.launch { _messages.send(ImportMessage.Failure(error)) }
    }

    private suspend fun input(file: LoadedFile) = CsvImportEngine.Input(
        filename = file.displayName,
        data = file.data,
        alreadyImported = imports.appliedFingerprints(),
        existing = finance.storedRows(),
        categoryNames = categoryNames,
        untitled = untitled,
        billPaymentTitle = billPaymentTitle,
        // A fatura matches its printed last 4 digits against these (plan §6.1).
        cards = imports.cards(),
    )

    // ---- Mapping -------------------------------------------------------------------------------

    fun setDateFormat(spec: DateFormatSpec) =
        _state.update { it.copy(schema = it.schema?.copy(dateFormat = spec), confirmed = it.confirmed + MappingAspect.DateFormat) }

    fun setNumberFormat(format: NumberFormatSpec) =
        _state.update { it.copy(schema = it.schema?.copy(numberFormat = format), confirmed = it.confirmed + MappingAspect.NumberFormat) }

    fun setSignConvention(convention: SignConvention) =
        _state.update { it.copy(schema = it.schema?.copy(signConvention = convention), confirmed = it.confirmed + MappingAspect.Sign) }

    /** Picking a debit, credit or D/C column states the direction too. */
    fun setColumn(index: Int, role: ColumnRole) = _state.update {
        val statesSign = role == ColumnRole.Debit || role == ColumnRole.Credit || role == ColumnRole.DirectionFlag
        it.copy(schema = it.schema?.withColumn(index, role), confirmed = if (statesSign) it.confirmed + MappingAspect.Sign else it.confirmed)
    }

    fun clearRole(role: ColumnRole) = _state.update { it.copy(schema = it.schema?.withoutRole(role)) }

    fun confirmMapping() {
        val current = _state.value
        val schema = current.schema ?: return
        val file = current.file ?: return
        val plan = current.plan ?: return
        if (!schema.isUsable) {
            viewModelScope.launch { _messages.send(ImportMessage.MappingIncomplete) }
            return
        }
        if (!schema.isConsistent) {
            viewModelScope.launch { _messages.send(ImportMessage.SignUnsupported) }
            return
        }
        _state.update { it.copy(parsing = true) }
        viewModelScope.launch {
            val result = withContext(Dispatchers.Default) { runCatching { CsvImportEngine.replan(input(file), schema, plan, current.confirmed) } }
            _state.update { it.copy(parsing = false) }
            result.onSuccess { replanned ->
                _state.update { it.copy(plan = replanned, schema = replanned.schema) }
                _steps.send(ImportStep.Review)
            }.onFailure { error ->
                _messages.send(ImportMessage.Failure(error as? ImportError ?: ImportError.CannotReadFile))
            }
        }
    }

    // ---- Fatura card (plan §6.1, §6.2b) ---------------------------------------------------------

    /** Reads the cards, statement S and its rows. No writes. */
    private suspend fun loadFaturaContext() {
        val cards = imports.cards()
        _state.update { it.withCards(cards).copy(faturaStatement = null, statementRows = emptyList()) }
        val current = _state.value
        val card = current.chosenCard ?: return
        val due = current.plan?.document?.let { it.dueDate ?: it.periodEnd } ?: return
        val (statement, rows) = imports.faturaStatement(card, due)
        _state.update { it.copy(faturaStatement = statement, statementRows = rows) }
    }

    /** The user picked on the card row: re-plan the same parse, so duplicates are checked against the new card's rows. */
    fun chooseCard(choice: com.arthurrios.finova.domain.importer.FaturaCardChoice) = replan(choice, _state.value.bankChoice)

    /**
     * The user picked on the bank row: re-plan the same parse. The bank is part of each row's
     * identity, so the duplicate checks follow it. The PDF is not read again.
     */
    fun chooseBank(id: String) {
        val detected = _state.value.plan?.pdfParse?.info?.bank ?: return
        val choice = id.takeIf { it != detected }
        _state.update { it.copy(bankChoice = choice) }
        replan(_state.value.plan?.faturaCard?.choice ?: com.arthurrios.finova.domain.importer.FaturaCardChoice.Automatic, choice)
    }

    private fun replan(cardChoice: com.arthurrios.finova.domain.importer.FaturaCardChoice, bankChoice: String?) {
        val current = _state.value
        val file = current.file ?: return
        val parse = current.plan?.pdfParse ?: return
        viewModelScope.launch {
            val replanned = withContext(Dispatchers.Default) {
                PdfImportEngine.plan(parse, CsvImportEngine.Input(
                    filename = file.displayName, data = ByteArray(0), alreadyImported = imports.appliedFingerprints(),
                    existing = finance.storedRows(), categoryNames = categoryNames, untitled = untitled,
                    billPaymentTitle = billPaymentTitle, cards = imports.cards(), cardChoice = cardChoice, bankChoice = bankChoice,
                ))
            }
            _state.update { it.copy(plan = replanned) }
            if (_state.value.isFatura) loadFaturaContext()
        }
    }

    /**
     * Back from "Create card": a new card may match the printed digits now. A card made from the
     * "Cartões" step is the one the user wants to fill next: it is picked.
     */
    fun refreshCards() {
        if (_state.value.plan == null) return
        viewModelScope.launch {
            val before = _state.value.cards.map { it.id }
            val all = imports.cards()
            val now = all.filter { !it.isDeleted }.map { it.id }
            if (before == now) return@launch
            val added = now.firstOrNull { it !in before }
            _state.update { state -> state.withCards(all).let { if (added != null) it.copy(activeCardId = added) else it } }
            if (!_state.value.isFatura) return@launch
            if (_state.value.plan?.faturaCard?.choice == com.arthurrios.finova.domain.importer.FaturaCardChoice.Automatic) {
                chooseCard(com.arthurrios.finova.domain.importer.FaturaCardChoice.Automatic)
            } else loadFaturaContext()
        }
    }

    // ---- Steps -----------------------------------------------------------------------------------

    fun goNext() = _state.update { it.next() }

    /** False on the first step: there is nothing to go back to. */
    fun goBack(): Boolean {
        val back = _state.value.back() ?: return false
        _state.value = back
        return true
    }

    fun goTo(step: ReviewStep) = _state.update { it.goTo(step) }

    fun setActiveCard(id: Long) = _state.update { it.copy(activeCardId = id) }

    fun toggleCard(row: ImportRow) = _state.update { it.withCardToggled(row) }

    // ---- Review edits --------------------------------------------------------------------------

    private fun edit(row: ImportRow, change: (com.arthurrios.finova.domain.importer.RowOverride) -> com.arthurrios.finova.domain.importer.RowOverride) =
        _state.update { it.copy(overrides = it.overrides.update(row.fingerprint, change)) }

    fun toggle(row: ImportRow) {
        val included = _state.value.isIncluded(row)
        edit(row) { it.copy(isIncluded = !included) }
    }

    fun setCategory(row: ImportRow, category: TransactionCategory) = edit(row) { it.copy(category = category) }

    fun setTitle(row: ImportRow, title: String) = edit(row) { it.copy(title = title.trim().ifEmpty { null }) }

    /** Settles an ambiguous-sign row by stating its direction. */
    fun setType(row: ImportRow, type: TransactionType) = edit(row) { it.copy(type = type, isIncluded = true) }

    /** One direction for every row still waiting on the sign question. */
    fun resolveAllSigns(asWritten: Boolean) {
        val rows = _state.value.plan?.undecidedRows.orEmpty()
        _state.update { state ->
            var overrides = state.overrides
            for (row in rows) {
                val parsed = row.parsed ?: continue
                val asRead = if (parsed.signedCents > 0) TransactionType.Income else TransactionType.Expense
                val chosen = if (asWritten) asRead else if (asRead == TransactionType.Income) TransactionType.Expense else TransactionType.Income
                overrides = overrides.update(row.fingerprint) { it.copy(type = chosen, isIncluded = true) }
            }
            state.copy(overrides = overrides)
        }
    }

    // ---- Apply ---------------------------------------------------------------------------------

    fun apply() {
        val current = _state.value
        val plan = current.plan ?: return
        val file = current.file ?: return
        if (!current.canApply) return
        val resolved = plan.resolve(current.overrides)
        _state.update { it.copy(applying = 0 to resolved.rows.size, applyError = null) }
        viewModelScope.launch {
            try {
                val batch = imports.apply(
                    ImportRepository.Request(
                        sourceFilename = file.displayName,
                        fileHash = plan.source.sha256,
                        fileByteCount = plan.source.byteCount,
                        columnMapping = plan.schema.describe(),
                        rowsInFile = plan.rows.size,
                        rowsSkipped = resolved.skippedCount,
                        rowsFailed = resolved.failedCount,
                        rows = resolved.rows,
                        billPayments = resolved.billPayments,
                        fatura = plan.document?.takeIf { plan.isFatura }?.let {
                            com.arthurrios.finova.domain.importer.FaturaInfo(
                                it.accountLast4, it.dueDate, it.periodEnd,
                                plan.faturaCard?.applyChoice ?: com.arthurrios.finova.domain.importer.FaturaCardChoice.Automatic,
                            )
                        },
                    ),
                ) { done, total -> _state.update { it.copy(applying = done to total) } }
                onApplied(plan.document != null)
                _state.update { it.copy(applying = null, finished = batch) }
            } catch (e: ImportRepository.TooManyRows) {
                _state.update { it.copy(applying = null, applyError = ImportMessage.BatchTooLarge(e.count, e.limit)) }
            } catch (e: Exception) {
                _state.update { it.copy(applying = null, applyError = ImportMessage.ApplyFailed) }
            }
        }
    }

    /** Back to the history screen, with the finished or discarded import forgotten. */
    fun reset() = _state.update { ImportUiState(currencyCode = it.currencyCode) }

    // ---- Undo ----------------------------------------------------------------------------------

    fun rollback(batch: ImportBatch) {
        viewModelScope.launch {
            val report: ImportRollbackReport? = imports.rollback(batch.uuid)
            when {
                report == null -> Unit
                report.blockedBy != null -> _messages.send(ImportMessage.UndoBlocked(report.blockedByFilename ?: report.blockedBy))
                report.editedKept > 0 -> _messages.send(ImportMessage.KeptEdited(report.editedKept))
            }
        }
    }
}
