package com.arthurrios.finova.ui.addtransaction

import com.arthurrios.finova.domain.allocation.AllocationDrafts
import com.arthurrios.finova.domain.allocation.AllocationRepeatPreview
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.coachmarks.CoachMarkEvent
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.budget.AllocationOverrideDialog
import com.arthurrios.finova.ui.coachmarks.LocalCoachMarks
import com.arthurrios.finova.ui.coachmarks.CoachMarkSheet
import com.arthurrios.finova.ui.coachmarks.coachMarkFill
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import com.arthurrios.finova.ui.theme.CornerRadius
import androidx.compose.foundation.clickable
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Repeat
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuAnchorType
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import com.arthurrios.finova.ui.categories.TransactionCategorySaver
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.foundation.focusable
import androidx.compose.runtime.remember
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.card.CardCycle
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.fx.FxCurrency
import com.arthurrios.finova.domain.fx.FxDay
import com.arthurrios.finova.domain.fx.FxEditPlanner
import com.arthurrios.finova.domain.fx.FxMath
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.fx.fxSourceText
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.JoinableSeries
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.TransactionDraft
import com.arthurrios.finova.domain.time.BusinessDayAdjuster
import com.arthurrios.finova.domain.series.RepeatRule
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.EntryWallet
import com.arthurrios.finova.domain.wallet.EntryWalletOption
import androidx.compose.runtime.saveable.Saver
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.components.OptionTile
import com.arthurrios.finova.ui.components.TransactionTypeSelector
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

enum class AddMode { Normal, Recurring, Installments }

/** What the sheet hands back on Save. */
data class AddTransactionRequest(
    val draft: TransactionDraft,
    val mode: AddMode,
    val installments: Int,
    /** An income's parts in wallets ("Split across wallets"); null: leave the saved parts alone. */
    val split: List<com.arthurrios.finova.domain.wallet.IncomeSplitPart>? = null,
    /** True once the user changed the parts in this sheet. */
    val splitEdited: Boolean = false,
    /** How it repeats (recurring only). Opening an edit: the repeat it has. Saving: the new one, or null when untouched. */
    val repeat: RepeatPattern? = null,
    /** First rows of other series that become part of this repeat. */
    val joining: Set<Long> = emptySet(),
    /** "Also create an allocation": saved after the new repeating or installment expense. */
    val allocation: AllocationRepeatRequest? = null,
    /** A new entry's wallet: [AllWallets.MAIN], a wallet's uuid, or null in a form without the field. A card's purchase names the card's. */
    val account: String? = null,
)

/** What the wallet field of a new transaction offers. */
class EntryWalletField(
    val options: List<EntryWalletOption>,
    /** The wallet each card belongs to. */
    val owners: Map<Long, String>,
    /** What it is filled in with. */
    val start: String,
    /** Asked again when saving: is this wallet still there and open? */
    val isOpen: suspend (String) -> Boolean,
)

private val RepeatSaver = Saver<RepeatPattern?, String>(
    save = { pattern -> pattern?.let { RepeatRule("form", it, LocalDate.of(2000, 1, 1)).text } },
    restore = { RepeatRule.parse(it)?.pattern },
)

// Display only, in the user's own order (en_US 12/20/2026, pt_BR 20/12/2026).
private val DateFormat: DateTimeFormatter get() = com.arthurrios.finova.ui.format.LocaleDates.numericDate()

/**
 * "New transaction". Port of AddTransactionModalView on iOS 1.5.2. The iOS system parts use their Android counterparts: the sheet is a Material
 * bottom sheet, the mode switch Material segmented buttons, the category wheel a dropdown, and
 * the date wheel the Material date picker.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AddTransactionSheet(
    currencyCode: String,
    defaultRule: BusinessDayRule,
    onSave: (AddTransactionRequest) -> Unit,
    onDismiss: () -> Unit,
    /** Opens the sheet on an existing transaction ("Edit Transaction"); its mode cannot change. */
    editing: AddTransactionRequest? = null,
    /** The cards an expense can be paid with (not deleted). */
    cards: List<CreditCard> = emptyList(),
    /** "Create Card" when there is none yet: the sheet closes and the card form opens. */
    onCreateCard: () -> Unit = {},
    /** False for a wallet entry (2.0): it is already in its own currency and never on a card. */
    allowForeignAndCards: Boolean = true,
    /** Editing a repeat: other series that look like the same money on another day. */
    joinable: List<JoinableSeries> = emptyList(),
    /** Can this category get an allocation in this month? Null hides "Also create an allocation". */
    canAllocate: ((TransactionCategory, YearMonth) -> Boolean)? = null,
    /** The category's later allocations a new one would change. */
    previewAllocation: suspend (AllocationRepeatRequest) -> AllocationRepeatPreview = { AllocationRepeatPreview() },
    /** "Transfer" beside Income and Expense, for someone in a family group: this form closes and the other one opens. */
    onTransfer: (() -> Unit)? = null,
    /** "Wallet" on a new income or expense. Null: there is none to choose, or this is an edit. */
    wallets: EntryWalletField? = null,
    startType: TransactionType? = null,
    /** The save is running, or why it didn't work. */
    saving: Boolean = false,
    error: String? = null,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    // When a dialog closes, Compose gives focus back to the last focused field, which reopened
    // the keyboard on the amount after picking a date. Parking focus on the sheet itself (not a
    // text field) first leaves nothing to restore it to.
    val parking = remember { FocusRequester() }
    val closeKeyboard = {
        parking.requestFocus()
        keyboard?.hide()
    }

    var title by rememberSaveable { mutableStateOf(editing?.draft?.title ?: "") }
    var category by rememberSaveable(stateSaver = TransactionCategorySaver) { mutableStateOf(editing?.draft?.category) }
    var mode by rememberSaveable { mutableStateOf(editing?.mode ?: AddMode.Normal) }
    var installments by rememberSaveable { mutableStateOf(editing?.installments?.takeIf { it > 0 }?.toString() ?: "") }
    // A foreign income is edited in its own money: the field shows the foreign amount.
    val editingForeign = editing?.draft?.foreign
    var amount by rememberSaveable { mutableStateOf(editingForeign?.amount ?: editing?.draft?.amount ?: 0L) }
    var date by rememberSaveable { mutableStateOf(editing?.draft?.date) }
    var rule by rememberSaveable { mutableStateOf(editing?.draft?.rule ?: defaultRule) }
    var type by rememberSaveable { mutableStateOf(editing?.draft?.type ?: startType) }
    var showErrors by rememberSaveable { mutableStateOf(false) }
    var showDatePicker by rememberSaveable { mutableStateOf(false) }
    var showTypeAlert by rememberSaveable { mutableStateOf(false) }
    var payWithCard by rememberSaveable { mutableStateOf(editing?.draft?.creditCardId != null) }
    var cardId by rememberSaveable { mutableStateOf(editing?.draft?.creditCardId) }
    // Only an expense can go on a card; the section hides (and stops counting) for income.
    val isExpense = type == TransactionType.Expense

    // Foreign-currency income (1.7.0): the currency the amount is typed in. The app currency
    // unless the user picked another one (income only, not installments).
    val context = LocalContext.current
    val fx = remember { context.appContainer.fx }
    val scope = rememberCoroutineScope()
    val quotesVersion by fx.quotesVersion.collectAsState()
    var selectedCurrency by rememberSaveable { mutableStateOf(editingForeign?.currency ?: currencyCode) }
    var manualRate by rememberSaveable { mutableStateOf<Long?>(null) }
    var diffCentsValue by rememberSaveable {
        mutableStateOf(editingForeign?.spreadMicros?.let { diffCents(it, currencyCode) } ?: 0L)
    }
    var feeText by rememberSaveable { mutableStateOf(editingForeign?.feeBps?.takeIf { it > 0 }?.let(FxFormat::fee) ?: "") }
    var showManualRate by rememberSaveable { mutableStateOf(false) }
    var defaultsVersion by remember { mutableStateOf(0) }
    // The wallet. A card's purchase goes to the card's; what only the main account has hides in another one and comes back with it.
    var walletId by rememberSaveable { mutableStateOf(wallets?.start) }
    var removedCard by rememberSaveable { mutableStateOf<Long?>(null) }
    /** "Create Card" was tapped: the card made there is picked when the form is back. */
    var awaitingCard by rememberSaveable { mutableStateOf(false) }
    val account = wallets?.let { w -> cardId?.takeIf { payWithCard && isExpense }?.let(w.owners::get) ?: walletId }
    val isMain = wallets == null || account == AllWallets.MAIN
    fun currencyOf(id: String?) = if (id == AllWallets.MAIN) selectedCurrency else wallets?.options?.firstOrNull { it.id == id }?.currency ?: currencyCode
    val formCurrency = if (wallets == null) selectedCurrency else currencyOf(account)
    fun entryWallet() = EntryWallet(account, payWithCard, cardId, removedCard)
    /** The amount keeps its number in the new wallet's currency. */
    fun show(next: EntryWallet) {
        if (wallets != null) amount = EntryWallet.sameNumber(amount, formCurrency, currencyOf(next.walletId))
        walletId = next.walletId
        payWithCard = next.paysWithCard
        cardId = next.cardId
        removedCard = next.removedCard
    }
    val isForeign = isMain && selectedCurrency != currencyCode
    val fxPossible = allowForeignAndCards && type == TransactionType.Income && mode != AddMode.Installments && FxCurrency.isAvailable(currencyCode)
    val fxAvailable = fxPossible && isMain
    /** A row's own difference and fee when editing it; otherwise the defaults saved for [code]. */
    fun selectCurrency(code: String) {
        selectedCurrency = code
        manualRate = null
        if (code == currencyCode) return
        val own = editingForeign?.takeIf { it.currency == code }
        val micros = own?.spreadMicros ?: if (own != null) 0 else fx.store.providerDiffMicros(code)
        val fee = own?.feeBps ?: if (own != null) 0 else fx.store.providerFeeBps(code)
        diffCentsValue = diffCents(micros, currencyCode)
        feeText = if (fee > 0) FxFormat.fee(fee) else ""
    }
    LaunchedEffect(fxPossible) {
        if (!fxPossible && selectedCurrency != currencyCode) selectCurrency(currencyCode)
    }
    LaunchedEffect(selectedCurrency) {
        if (selectedCurrency != currencyCode) fx.latest(selectedCurrency)
    }
    val card = cards.firstOrNull { it.id == cardId }?.takeIf { payWithCard && isExpense }

    // Split across wallets (2.0): an income's parts, in the income's currency. Port of the iOS split row.
    val walletService = remember { context.appContainer.wallets }
    var hasWallets by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { hasWallets = walletService.wallets().isNotEmpty() }
    val cardWallets = com.arthurrios.finova.ui.wallets.rememberCardWallets()
    // Deleted or archived on another device meanwhile: it has to be chosen again, never Main without a word.
    LaunchedEffect(wallets?.options) {
        if (wallets != null && card == null && walletId != null && wallets.options.none { it.id == walletId }) show(EntryWallet(null))
    }
    LaunchedEffect(cards, wallets?.owners) {
        val made = cards.firstOrNull()?.takeIf { awaitingCard } ?: return@LaunchedEffect
        if (wallets != null && made.id !in wallets.owners) return@LaunchedEffect // Its wallet is still being read.
        awaitingCard = false
        show(entryWallet().pickCard(made.id, wallets?.owners.orEmpty()))
    }
    var splitParts by remember { mutableStateOf(editing?.split ?: emptyList()) }
    var splitTouched by remember { mutableStateOf(!editing?.split.isNullOrEmpty()) }
    var splitEdited by remember { mutableStateOf(false) }
    var showSplit by remember { mutableStateOf(false) }

    // The repeat. Nothing picked: every month on the date's day (add), or as it is (edit).
    var pickedRepeat by rememberSaveable(stateSaver = RepeatSaver) { mutableStateOf<RepeatPattern?>(null) }
    var editedRepeat by remember { mutableStateOf(editing?.repeat) }
    var joining by remember { mutableStateOf(emptySet<Long>()) }
    var showRepeat by remember { mutableStateOf(false) }
    var showNoDates by remember { mutableStateOf(false) }
    val repeatDate = date ?: LocalDate.now()
    val shownRepeat = pickedRepeat ?: editedRepeat ?: RepeatPattern(days = listOf(RepeatDay.day(repeatDate.dayOfMonth)))
    // A repeat in a wallet of another currency is a plain monthly one.
    val repeatPossible = mode == AddMode.Recurring && allowForeignAndCards
    // A card's purchase repeats in every way, whosever card it is.
    val repeatAvailable = repeatPossible && (isMain || card != null)
    /** The date field moved: that day of the repeat follows it. */
    fun moveRepeatDay(old: Int, new: Int) {
        pickedRepeat = pickedRepeat?.movingDay(old, new)
        editedRepeat = editedRepeat?.movingDay(old, new)
    }
    // A new income splits in every mode (Arthur 2026-12-18): a repeating one copies the parts to
    // every month, installments to every installment. An edit still splits all but installments.
    val splitAvailable = allowForeignAndCards && hasWallets && isMain && type == TransactionType.Income &&
        (editing == null || editing.mode != AddMode.Installments)
    val splitIncome = com.arthurrios.finova.domain.wallet.SplitIncome(
        currency = selectedCurrency,
        // Installments: the parts go to each installment, so they must fit the smallest one.
        sourceMinor = SplitAmounts.perMonth(amount, if (editing == null && mode == AddMode.Installments) installments.toIntOrNull() else null),
        rateMicros = if (!isForeign) null else editingForeign?.takeIf { it.currency == selectedCurrency }?.rateMicros
            ?: manualRate ?: fx.cachedLatest(selectedCurrency)?.rateMicros,
        date = date ?: LocalDate.now(),
    )
    val splitRest = com.arthurrios.finova.ui.wallets.splitRemainder(splitIncome, splitParts)
    val splitInvalid = splitAvailable && splitParts.isNotEmpty() && splitRest < 0

    val installmentCount = installments.toIntOrNull() ?: 0
    // "Also create an allocation": only while the category has none in its first month.
    var alsoAllocate by rememberSaveable { mutableStateOf(false) }
    var confirmingAllocation by remember { mutableStateOf<Pair<AddTransactionRequest, AllocationRepeatPreview>?>(null) }
    val allocation = category?.takeIf { editing == null && isExpense && canAllocate != null }?.let {
        when (mode) {
            AddMode.Normal -> null
            AddMode.Recurring -> AllocationDrafts.repeating(it, amount, shownRepeat, repeatDate, LocalDate.now())
            AddMode.Installments -> if (installmentCount < 2) null else AllocationDrafts.installments(it, amount, installmentCount, repeatDate, LocalDate.now())
        }
    }
    val allocationPossible = allocation != null && canAllocate?.invoke(allocation.category, allocation.month) == true
    val allocationAvailable = allocationPossible && isMain
    LaunchedEffect(allocationPossible) { if (!allocationPossible) alsoAllocate = false }
    val titleError = showErrors && title.isBlank()
    val categoryError = showErrors && category == null
    val amountError = showErrors && amount <= 0
    val dateError = showErrors && date == null
    val installmentsError = showErrors && mode == AddMode.Installments && installmentCount < 2
    val walletError = showErrors && wallets != null && account == null
    // Nothing is paid with "a card" that was never picked. An edit may hold a card deleted since.
    val cardMissing = isExpense && payWithCard && if (editing == null) card == null else cardId == null
    val coachMarks = LocalCoachMarks.current

    var checking by remember { mutableStateOf(false) }
    fun submit(request: AddTransactionRequest) {
        if (wallets == null) return onSave(request)
        if (saving || checking) return
        checking = true
        scope.launch {
            val open = request.draft.creditCardId != null || request.account?.let { wallets.isOpen(it) } == true
            checking = false
            if (open) onSave(request) else {
                confirmingAllocation = null
                show(EntryWallet(null))
            }
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = FinovaColors.SheetSurface,
    ) { CoachMarkSheet {
        Column(
            modifier = Modifier
                .coachMarkTarget(CoachMarkTarget.TransactionSheet)
                .fillMaxWidth()
                .focusRequester(parking)
                .focusable()
                .verticalScroll(rememberScrollState())
                .imePadding()
                .navigationBarsPadding()
                .padding(start = Spacing.S6, end = Spacing.S6, bottom = Spacing.S6),
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    stringResource(if (editing != null) R.string.edit_transaction_title else R.string.add_transaction_title).uppercase(),
                    style = FinovaType.TitleSM,
                    color = FinovaColors.Gray700,
                    modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onDismiss) {
                    Icon(
                        painterResource(R.drawable.ic_x),
                        contentDescription = stringResource(R.string.add_transaction_close),
                        tint = FinovaColors.Gray600,
                        modifier = Modifier.size(20.dp),
                    )
                }
            }

            FinovaTextField(
                value = title,
                onValueChange = { title = it },
                placeholder = stringResource(R.string.add_transaction_input_title),
                isError = titleError,
                imeAction = ImeAction.Next,
                keyboardActions = KeyboardActions(onNext = { closeKeyboard() }),
                modifier = Modifier
                    .coachMarkTarget(CoachMarkTarget.TransactionTitle)
                    .coachMarkFill(CoachMarkTarget.TransactionTitle) { title.isNotEmpty() },
            )

            CategoryField(
                selected = category,
                isError = categoryError,
                onSelect = {
                    category = it
                    coachMarks?.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.TransactionCategory))
                },
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.TransactionCategory),
            )

            ModeSelector(
                mode = mode,
                onSelect = {
                    mode = it
                    if (it == AddMode.Recurring) coachMarks?.post(CoachMarkEvent.TransactionModeRecurring)
                },
                enabled = editing == null,
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.TransactionMode),
            )

            AnimatedVisibility(visible = mode == AddMode.Installments) {
                FinovaTextField(
                    value = installments,
                    onValueChange = { text -> installments = text.filter(Char::isDigit).take(3) },
                    placeholder = stringResource(R.string.add_transaction_installments_placeholder),
                    isError = installmentsError,
                    keyboardType = KeyboardType.Number,
                    suffix = if (installments.isEmpty()) null else " " + stringResource(R.string.add_transaction_installments_suffix),
                )
            }

            AnimatedVisibility(visible = repeatAvailable) {
                RepeatRow(shownRepeat.summary(repeatDate), Modifier.coachMarkTarget(CoachMarkTarget.TransactionRepeat)) {
                    closeKeyboard()
                    showRepeat = true
                }
            }

            if (wallets != null) EntryWalletPicker(
                options = wallets.options,
                selected = account,
                mainCurrency = currencyCode,
                isError = walletError,
                note = when {
                    card != null -> stringResource(R.string.entry_wallet_card_owns, walletName(wallets.options, account))
                    removedCard != null -> stringResource(
                        R.string.entry_wallet_card_removed, cards.firstOrNull { it.id == removedCard }?.name.orEmpty(),
                        walletName(wallets.options, wallets.owners[removedCard]),
                    )
                    else -> null
                },
                repeatNote = repeatPossible && !repeatAvailable && account != null && !shownRepeat.isPlainMonthly(repeatDate),
                onOpen = { closeKeyboard() },
                onSelect = {
                    show(entryWallet().pickWallet(it, wallets.owners, isExpense))
                    coachMarks?.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.TransactionWallet))
                },
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.TransactionWallet),
            )

            Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S5)) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
                    CurrencyTextField(
                        cents = amount,
                        onCentsChange = { amount = it },
                        currencyCode = formCurrency,
                        trailing = if (fxAvailable) {
                            { CurrencyPickerButton(selectedCurrency, currencyCode) { selectCurrency(it) } }
                        } else null,
                        isError = amountError,
                        keyboardActions = KeyboardActions(onDone = { closeKeyboard() }),
                        modifier = Modifier
                            .coachMarkTarget(CoachMarkTarget.TransactionAmount)
                            .coachMarkFill(CoachMarkTarget.TransactionAmount) { amount > 0 },
                    )
                    if (mode == AddMode.Installments) {
                        Text(stringResource(R.string.add_transaction_total_value), style = FinovaType.TextSM, color = FinovaColors.Gray500)
                    }
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
                    FinovaTextField(
                        value = date?.format(DateFormat).orEmpty(),
                        onValueChange = {},
                        placeholder = stringResource(R.string.add_transaction_input_date),
                        isError = dateError,
                        leadingIcon = R.drawable.ic_calendar,
                        onClick = {
                            closeKeyboard()
                            showDatePicker = true
                        },
                        modifier = Modifier.coachMarkTarget(CoachMarkTarget.TransactionDate),
                    )
                    if (card != null) {
                        // A card purchase is charged on the statement's due date, which the card
                        // decides, so the weekend rule has nothing to act on.
                        Text(stringResource(R.string.add_transaction_card_rule_hint), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                    } else {
                        BusinessDayRuleButton(
                            rule = rule,
                            onSelect = {
                                rule = it
                                coachMarks?.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.TransactionDateRule))
                            },
                            modifier = Modifier.coachMarkTarget(CoachMarkTarget.TransactionDateRule),
                        )
                    }
                    val picked = date
                    if (card == null && picked != null && rule != BusinessDayRule.Exact) {
                        val effective = BusinessDayAdjuster.adjust(picked, rule)
                        if (effective != picked) {
                            Text(
                                stringResource(R.string.add_transaction_business_day_effective, effective.format(DateFormat)),
                                style = FinovaType.TextXS,
                                color = FinovaColors.Gray500,
                            )
                        }
                    }
                }
            }

            AnimatedVisibility(visible = isForeign) {
                quotesVersion // A new quote redraws the card.
                val locked = editingForeign?.takeIf { it.isLocked && it.currency == selectedCurrency && it.rateMicros != null }
                val cached = fx.cachedLatest(selectedCurrency)
                val typedRate = manualRate
                val rateMicros = locked?.rateMicros ?: typedRate ?: cached?.rateMicros
                // A final value typed by the user already has every fee and difference inside.
                val hasFinalValue = locked?.isReceivedAmount == true
                val rateLabel = when {
                    hasFinalValue -> stringResource(R.string.fx_card_final_value)
                    locked != null -> stringResource(R.string.fx_card_locked, locked.lockedAt?.let(FxFormat::shortDate).orEmpty())
                    typedRate != null -> stringResource(R.string.fx_hint_manual)
                    cached != null -> fxSourceText(cached)
                    else -> null
                }
                val feeBps = FxMath.feeBps(feeText)
                defaultsVersion // Saving a default redraws the line.
                val defaultState = when {
                    feeBps == null -> FxDefaultState.Disabled
                    spreadMicros(diffCentsValue, currencyCode) == fx.store.providerDiffMicros(selectedCurrency) &&
                        feeBps == fx.store.providerFeeBps(selectedCurrency) ->
                        if (diffCentsValue > 0 || feeBps > 0) FxDefaultState.IsDefault else FxDefaultState.Hint
                    else -> FxDefaultState.CanSave
                }
                FxIncomeCard(
                    currency = selectedCurrency,
                    appCurrency = currencyCode,
                    fxAmount = amount,
                    rateMicros = rateMicros,
                    rateLabel = rateLabel,
                    rateTappable = locked == null,
                    onRateTap = { showManualRate = true },
                    diffCents = if (hasFinalValue) 0 else diffCentsValue,
                    onDiffChange = { diffCentsValue = it },
                    feeText = if (hasFinalValue) "" else feeText,
                    onFeeChange = { feeText = it },
                    defaultState = defaultState,
                    onSaveDefault = {
                        FxMath.feeBps(feeText)?.let { fee ->
                            fx.store.saveDefaults(selectedCurrency, spreadMicros(diffCentsValue, currencyCode), fee)
                            defaultsVersion++
                        }
                    },
                    onDone = { closeKeyboard() },
                )
            }

            AnimatedVisibility(visible = splitAvailable) {
                SplitRow(
                    summary = if (splitParts.isEmpty()) null
                    else stringResource(R.string.wallet_split_summary, com.arthurrios.finova.ui.wallets.WalletText.money(splitRest, splitIncome.currency)),
                    invalid = splitInvalid,
                    onClick = {
                        closeKeyboard()
                        showSplit = true
                    },
                )
            }

            TransactionTypeSelector(
                selected = type,
                onSelect = {
                    type = it
                    coachMarks?.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.TransactionType))
                },
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.TransactionType),
                onTransfer = onTransfer?.takeIf { editing == null && com.arthurrios.finova.ui.family.rememberCanMoveMoney() },
            )

            // A card's amounts are in the main currency: a wallet in another one has none.
            AnimatedVisibility(visible = isExpense && allowForeignAndCards && (wallets == null || formCurrency == currencyCode)) {
                PaymentMethodSection(
                    payWithCard = payWithCard,
                    cards = if (wallets == null) cards else EntryWallet.sorted(cards, wallets.owners, account),
                    selected = card,
                    purchaseDate = date ?: LocalDate.now(),
                    defaultRule = defaultRule,
                    onPayWithCard = { withCard ->
                        if (wallets != null) {
                            show(entryWallet().payWithCard(withCard, cards, wallets.owners))
                            return@PaymentMethodSection
                        }
                        payWithCard = withCard
                        // Like iOS: the default card, else the first one.
                        if (withCard && cards.none { it.id == cardId }) {
                            cardId = (cards.firstOrNull { it.isDefault } ?: cards.firstOrNull())?.id
                        }
                    },
                    onSelectCard = { if (wallets != null) show(entryWallet().pickCard(it.id, wallets.owners)) else cardId = it.id },
                    onCreateCard = {
                        awaitingCard = true
                        onCreateCard()
                    },
                    owners = cardWallets,
                    isMissing = showErrors && cardMissing,
                )
            }

            AnimatedVisibility(visible = allocationAvailable) {
                AllocationSwitchRow(alsoAllocate) { alsoAllocate = it }
            }

            Spacer(Modifier.height(Spacing.S3))
            HorizontalDivider(color = FinovaColors.Gray300)
            Spacer(Modifier.height(Spacing.S3))

            if (error != null) Text(error, style = FinovaType.TextXS, color = FinovaColors.MainRed)
            FinovaButton(
                text = stringResource(if (editing != null) R.string.edit_transaction_save else R.string.add_transaction_save),
                loading = saving,
                onClick = {
                    focusManager.clearFocus()
                    showErrors = true
                    val valid = title.isNotBlank() && category != null && amount > 0 && date != null &&
                        (mode != AddMode.Installments || installmentCount >= 2) && !(wallets != null && account == null) && !cardMissing
                    if (!valid) {
                        when {
                            title.isBlank() -> CoachMarkTarget.TransactionTitle
                            category == null -> CoachMarkTarget.TransactionCategory
                            mode == AddMode.Installments && installmentCount < 2 -> null
                            wallets != null && account == null -> CoachMarkTarget.TransactionWallet
                            amount <= 0 -> CoachMarkTarget.TransactionAmount
                            date == null -> CoachMarkTarget.TransactionDate
                            else -> null
                        }.let { coachMarks?.post(CoachMarkEvent.SaveRefused(it)) }
                        return@FinovaButton
                    }
                    // Parts larger than the income: the row shows the rest in red and nothing is saved.
                    if (splitInvalid) {
                        coachMarks?.post(CoachMarkEvent.SaveRefused(null))
                        return@FinovaButton
                    }
                    if (repeatAvailable && pickedRepeat != null && shownRepeat.nextDates(date!!).isEmpty()) {
                        showNoDates = true
                        return@FinovaButton
                    }
                    val chosenType = type ?: run {
                        showTypeAlert = true
                        coachMarks?.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.TransactionType))
                        return@FinovaButton
                    }
                    // Foreign-currency income: convert now, so the draft's amount is in the app
                    // currency everywhere after this.
                    val fxTouched = isMain && (isForeign || editingForeign != null) && mode != AddMode.Installments
                    val result = if (fxTouched) {
                        // A fee that is not a percent from 0 to 99,99 must never be saved as 0.
                        val fee = FxMath.feeBps(feeText) ?: return@FinovaButton
                        val cached = fx.cachedLatest(selectedCurrency)
                        val typedRate = manualRate
                        FxEditPlanner.apply(
                            old = editingForeign,
                            oldDate = editing?.draft?.date ?: date!!,
                            newDate = date!!,
                            currency = selectedCurrency,
                            typedAmount = amount,
                            appCurrency = currencyCode,
                            liveRateMicros = typedRate ?: cached?.rateMicros,
                            liveRateDate = if (typedRate != null) System.currentTimeMillis() / 1000
                            else cached?.let { it.quotedAt ?: FxDay.epoch(it.date) },
                            feeBps = fee,
                            spreadMicros = spreadMicros(diffCentsValue, currencyCode),
                            oldAmount = editing?.draft?.amount,
                        ) ?: run {
                            // No rate anywhere: ask for one, then the user taps Save again.
                            showManualRate = true
                            return@FinovaButton
                        }
                    } else null
                    val request =
                        AddTransactionRequest(
                            draft = TransactionDraft(
                                title.trim(), category!!, chosenType, result?.amount ?: amount, date!!, rule,
                                // The id, not the listed card: a transaction on a card deleted
                                // since keeps its card when edited.
                                creditCardId = cardId.takeIf { payWithCard && chosenType == TransactionType.Expense },
                                foreign = result?.foreign,
                                foreignTouched = result != null,
                            ),
                            mode = mode,
                            installments = installmentCount,
                            split = splitParts.takeIf { splitAvailable && splitTouched && chosenType == TransactionType.Income },
                            splitEdited = splitEdited,
                            repeat = pickedRepeat.takeIf { repeatAvailable },
                            joining = joining.takeIf { repeatAvailable && pickedRepeat != null }.orEmpty(),
                            allocation = allocation.takeIf { alsoAllocate && allocationAvailable },
                            account = account,
                        )
                    if (request.allocation == null) submit(request)
                    // The new allocation takes the place of later ones: the user sees which before anything is saved.
                    else if (confirmingAllocation == null) scope.launch {
                        val preview = previewAllocation(request.allocation)
                        if (preview.isEmpty) submit(request) else confirmingAllocation = request to preview
                    }
                },
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.TransactionSave),
            )
        }
    } }

    if (showSplit) {
        com.arthurrios.finova.ui.wallets.WalletSplitSheet(
            service = walletService,
            fx = fx,
            income = splitIncome,
            initialParts = splitParts,
            onDone = { parts ->
                if (parts != splitParts) splitEdited = true
                splitParts = parts
                splitTouched = true
            },
            onDismiss = { showSplit = false },
        )
    }

    if (showRepeat) {
        RepeatOptionsSheet(
            initial = shownRepeat,
            date = repeatDate,
            joinable = joinable,
            workdayRule = rule.takeIf { card == null },
            onDone = { pattern, joined, workdayRule ->
                joining = joined
                // The same choice as the button under the date.
                workdayRule?.let { rule = it }
                // The date field is the start: it shows the first picked day. An edited row stays in its month.
                pattern.firstDate(repeatDate)?.let { first ->
                    if (editing == null || YearMonth.from(first) == YearMonth.from(repeatDate)) date = first
                }
                pickedRepeat = pattern.takeUnless { it == editedRepeat && joined.isEmpty() }
                showRepeat = false
            },
            onDismiss = { showRepeat = false },
        )
    }

    confirmingAllocation?.let { (request, preview) ->
        AllocationOverrideDialog(
            preview,
            onReplace = { submit(request) },
            onKeep = { submit(request.copy(allocation = request.allocation?.copy(overwrite = false))) },
            onDismiss = { confirmingAllocation = null },
        )
    }

    if (showNoDates) {
        AlertDialog(
            onDismissRequest = { showNoDates = false },
            title = { Text(stringResource(R.string.alert_error)) },
            text = { Text(stringResource(R.string.repeat_preview_none)) },
            confirmButton = { TextButton(onClick = { showNoDates = false }) { Text(stringResource(R.string.alert_ok)) } },
        )
    }

    if (showDatePicker) {
        val pickerState = rememberDatePickerState(
            initialSelectedDateMillis = (date ?: LocalDate.now()).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
        )
        DatePickerDialog(
            onDismissRequest = { showDatePicker = false },
            confirmButton = {
                TextButton(onClick = {
                    pickerState.selectedDateMillis?.let {
                        val old = repeatDate.dayOfMonth
                        date = Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate()
                        moveRepeatDay(old, date!!.dayOfMonth)
                        coachMarks?.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.TransactionDate))
                    }
                    showDatePicker = false
                    closeKeyboard()
                }) { Text(stringResource(R.string.alert_ok)) }
            },
            dismissButton = {
                TextButton(onClick = {
                    showDatePicker = false
                    closeKeyboard()
                }) { Text(stringResource(R.string.alert_cancel)) }
            },
        ) { DatePicker(state = pickerState) }
    }

    if (showManualRate) {
        ManualRateDialog(
            currency = selectedCurrency,
            appCurrency = currencyCode,
            onDismiss = { showManualRate = false },
            onRate = {
                manualRate = it
                showManualRate = false
            },
        )
    }

    if (showTypeAlert) {
        AlertDialog(
            onDismissRequest = { showTypeAlert = false },
            title = { Text(stringResource(R.string.add_transaction_alert_type_title)) },
            text = { Text(stringResource(R.string.add_transaction_alert_type_description)) },
            confirmButton = { TextButton(onClick = { showTypeAlert = false }) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
}

/** Normal / Recurring / Installments. iOS uses the system segmented control; this is Android's. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ModeSelector(mode: AddMode, onSelect: (AddMode) -> Unit, enabled: Boolean = true, modifier: Modifier = Modifier) {
    val labels = listOf(R.string.transaction_mode_normal, R.string.transaction_mode_recurring, R.string.transaction_mode_installments)
    SingleChoiceSegmentedButtonRow(modifier.fillMaxWidth().height(Spacing.InputHeight)) {
        AddMode.entries.forEachIndexed { index, option ->
            SegmentedButton(
                selected = mode == option,
                onClick = { onSelect(option) },
                enabled = enabled || mode == option,
                shape = SegmentedButtonDefaults.itemShape(index, AddMode.entries.size),
                colors = SegmentedButtonDefaults.colors(
                    activeContainerColor = FinovaColors.AccentFill,
                    activeContentColor = FinovaColors.TextOnColor,
                    activeBorderColor = FinovaColors.Gray300,
                    inactiveContainerColor = FinovaColors.Gray200,
                    inactiveContentColor = FinovaColors.Gray700,
                    inactiveBorderColor = FinovaColors.Gray300,
                    disabledActiveContainerColor = FinovaColors.MainMagenta,
                    disabledActiveContentColor = FinovaColors.TextOnColor,
                    disabledActiveBorderColor = FinovaColors.Gray300,
                    disabledInactiveContainerColor = FinovaColors.Gray200,
                    disabledInactiveContentColor = FinovaColors.Gray400,
                    disabledInactiveBorderColor = FinovaColors.Gray300,
                ),
                // No check mark: iOS shows only the filled segment.
                icon = {},
                modifier = Modifier.height(Spacing.InputHeight),
            ) { Text(stringResource(labels[index]), style = FinovaType.Input) }
        }
    }
}

/** The category input: opens the category sheet (New category, yours, defaults). Credit card is left out, as on iOS. */
@Composable
private fun CategoryField(selected: TransactionCategory?, isError: Boolean, onSelect: (TransactionCategory) -> Unit, modifier: Modifier = Modifier) {
    com.arthurrios.finova.ui.categories.CategoryPickerField(
        selected = selected,
        placeholder = R.string.add_transaction_input_category,
        isError = isError,
        onSelect = onSelect,
        modifier = modifier,
    )
}

/** "Exact date ▾" under the date, opening a menu of the three rules (a UIMenu on iOS). */
@Composable
internal fun BusinessDayRuleButton(rule: BusinessDayRule, onSelect: (BusinessDayRule) -> Unit, modifier: Modifier = Modifier) {
    var open by rememberSaveable { mutableStateOf(false) }
    Box(modifier) {
        Text(
            text = stringResource(rule.label) + " ▾",
            style = FinovaType.TextXS,
            color = FinovaColors.Gray500,
            modifier = Modifier
                .padding(vertical = Spacing.S1)
                .clickable { open = true },
        )
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = FinovaColors.SheetSurface) {
            BusinessDayRule.entries.forEach { option ->
                DropdownMenuItem(
                    text = { Text(stringResource(option.label)) },
                    onClick = {
                        onSelect(option)
                        open = false
                    },
                )
            }
        }
    }
}

internal val BusinessDayRule.label: Int
    get() = when (this) {
        BusinessDayRule.Exact -> R.string.business_day_rule_exact
        BusinessDayRule.NextBusinessDay -> R.string.business_day_rule_next
        BusinessDayRule.PreviousBusinessDay -> R.string.business_day_rule_previous
    }

/**
 * Cash / debit or a card. Port of the payment method section of AddTransactionModalView: two
 * option tiles with a radio (hand-built on iOS as well), then the card picker and a line saying
 * which statement the purchase lands on.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PaymentMethodSection(
    payWithCard: Boolean,
    cards: List<CreditCard>,
    selected: CreditCard?,
    purchaseDate: LocalDate,
    defaultRule: BusinessDayRule,
    onPayWithCard: (Boolean) -> Unit,
    onSelectCard: (CreditCard) -> Unit,
    onCreateCard: () -> Unit,
    /** The wallet each card belongs to, for cards that are not the main account's. */
    owners: Map<Long, String> = emptyMap(),
    /** Saved without a card picked. */
    isMissing: Boolean = false,
) {
    fun label(card: CreditCard) = "${card.name} ****${card.lastFourDigits}" + owners[card.id]?.let { " · $it" }.orEmpty()
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3), modifier = Modifier.padding(top = Spacing.S2)) {
        Text(stringResource(R.string.payment_method_title), style = FinovaType.TextSMBold, color = FinovaColors.Gray600)
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S3)) {
            OptionTile(
                title = stringResource(R.string.payment_method_cash),
                subtitle = stringResource(R.string.payment_method_cash_subtitle),
                selected = !payWithCard,
                onClick = { onPayWithCard(false) },
                modifier = Modifier.weight(1f),
            )
            OptionTile(
                title = stringResource(R.string.payment_method_card),
                subtitle = stringResource(R.string.payment_method_card_subtitle),
                selected = payWithCard,
                onClick = { onPayWithCard(true) },
                modifier = Modifier.weight(1f),
            )
        }
        AnimatedVisibility(visible = payWithCard) {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                if (isMissing) Text(stringResource(R.string.entry_wallet_choose_card), style = FinovaType.TextXS, color = FinovaColors.MainRed)
                if (cards.isEmpty()) {
                    FinovaTextField(
                        value = stringResource(R.string.payment_method_no_cards),
                        onValueChange = {},
                        placeholder = "",
                        enabled = false,
                        leadingIcon = R.drawable.ic_lucide_icon_credit_card,
                    )
                    com.arthurrios.finova.ui.components.FinovaAccentOutlinedButton(
                        text = stringResource(R.string.payment_method_create_card),
                        onClick = onCreateCard,
                    )
                } else {
                    var expanded by rememberSaveable { mutableStateOf(false) }
                    ExposedDropdownMenuBox(expanded = expanded, onExpandedChange = { expanded = it }) {
                        FinovaTextField(
                            value = selected?.let(::label).orEmpty(),
                            onValueChange = {},
                            placeholder = stringResource(R.string.payment_method_select_card),
                            leadingIcon = R.drawable.ic_lucide_icon_credit_card,
                            isError = isMissing,
                            onClick = { expanded = true },
                            modifier = Modifier.menuAnchor(ExposedDropdownMenuAnchorType.PrimaryNotEditable),
                        )
                        ExposedDropdownMenu(
                            expanded = expanded,
                            onDismissRequest = { expanded = false },
                            containerColor = FinovaColors.SheetSurface,
                        ) {
                            cards.forEach { option ->
                                DropdownMenuItem(
                                    text = { Text(label(option), style = FinovaType.Input) },
                                    onClick = {
                                        expanded = false
                                        onSelectCard(option)
                                    },
                                )
                            }
                        }
                    }
                    if (selected != null) {
                        val closing = CardCycle.closingDate(selected.closingDay, purchaseDate)
                        val due = CardCycle.dueDate(closing, selected.dueDay, defaultRule)
                        val month = androidx.compose.ui.res.stringArrayResource(R.array.month_short)[closing.monthValue - 1]
                        Text(
                            stringResource(R.string.payment_method_statement_info, month, due.format(DateFormat)),
                            style = FinovaType.TextXS,
                            color = FinovaColors.Gray500,
                        )
                    }
                }
            }
        }
    }
}

/** The name of an account in the field; the main account's own, or "Main". */
@Composable
private fun walletName(options: List<EntryWalletOption>, id: String?): String =
    options.firstOrNull { it.id == id }?.name ?: if (id == AllWallets.MAIN) com.arthurrios.finova.ui.wallets.mainAccountName() else ""

/** "Wallet": where a new income or expense goes. One in another currency says so: "Wise · USD". */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun EntryWalletPicker(
    options: List<EntryWalletOption>,
    selected: String?,
    mainCurrency: String,
    isError: Boolean,
    note: String?,
    /** The repeat picked for the main account does not go along. */
    repeatNote: Boolean,
    onOpen: () -> Unit,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    @Composable
    fun label(id: String): String {
        val code = options.firstOrNull { it.id == id }?.currency
        return walletName(options, id) + if (code == null || code == mainCurrency) "" else " · $code"
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
        Text(stringResource(R.string.entry_wallet), style = FinovaType.TextSM, color = FinovaColors.Gray600)
        var expanded by remember { mutableStateOf(false) }
        ExposedDropdownMenuBox(expanded = expanded, onExpandedChange = { expanded = it }) {
            FinovaTextField(
                value = selected?.let { label(it) }.orEmpty(),
                onValueChange = {},
                placeholder = stringResource(R.string.entry_wallet_choose),
                isError = isError,
                onClick = {
                    onOpen()
                    expanded = true
                },
                modifier = Modifier.menuAnchor(ExposedDropdownMenuAnchorType.PrimaryNotEditable),
            )
            ExposedDropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }, containerColor = FinovaColors.SheetSurface) {
                options.forEach { option ->
                    DropdownMenuItem(
                        text = { Text(label(option.id), style = FinovaType.Input) },
                        onClick = {
                            expanded = false
                            onSelect(option.id)
                        },
                    )
                }
            }
        }
        if (isError) Text(stringResource(R.string.entry_wallet_choose), style = FinovaType.TextXS, color = FinovaColors.MainRed)
        if (note != null) Text(note, style = FinovaType.TextXS, color = FinovaColors.Gray500)
        if (repeatNote) Text(stringResource(R.string.entry_wallet_repeats_monthly), style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}

/** "Every month · day 15 ›": how a recurring transaction repeats. */
@Composable
internal fun RepeatRow(summary: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val title = stringResource(R.string.repeat_title)
    Row(
        modifier
            .fillMaxWidth()
            .heightIn(min = Spacing.InputHeight)
            .clip(RoundedCornerShape(CornerRadius.Large))
            .border(1.dp, FinovaColors.Gray300, RoundedCornerShape(CornerRadius.Large))
            .background(FinovaColors.Gray200)
            .clickable(onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = title }
            .padding(horizontal = Spacing.S3, vertical = Spacing.S2),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S2),
    ) {
        Icon(Icons.Outlined.Repeat, null, tint = FinovaColors.Gray700, modifier = Modifier.size(18.dp))
        Text(summary, style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
        Icon(painterResource(R.drawable.ic_chevron_right), null, tint = FinovaColors.Gray500, modifier = Modifier.size(12.dp))
    }
}

/** "Also create an allocation", off until the user turns it on. */
@Composable
private fun AllocationSwitchRow(on: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = Spacing.InputHeight)
            .toggleable(value = on, role = Role.Switch, onValueChange = onChange),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
    ) {
        Column(Modifier.weight(1f)) {
            Text(stringResource(R.string.alloc_also_create), style = FinovaType.TextSM, color = FinovaColors.Gray700)
            Text(stringResource(R.string.alloc_also_create_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        Switch(checked = on, onCheckedChange = null, colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta))
    }
}

/** "Split across wallets ›" and, with parts, what stays in the account the income was added to. */
@Composable
private fun SplitRow(summary: String?, invalid: Boolean, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(CornerRadius.Large))
            .border(1.dp, FinovaColors.Gray300, RoundedCornerShape(CornerRadius.Large))
            .background(FinovaColors.Gray100)
            .clickable(onClick = onClick)
            .padding(horizontal = Spacing.S4, vertical = Spacing.S3),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(stringResource(R.string.wallet_split_row), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
            if (summary != null) Text(summary, style = FinovaType.TextXS, color = if (invalid) FinovaColors.MainRed else FinovaColors.Gray500)
        }
        Icon(painterResource(R.drawable.ic_chevron_right), null, tint = FinovaColors.Gray400, modifier = Modifier.size(12.dp))
    }
}

/** The amount one month of a new income has, for the split (iOS `AddTransactionModalView.splitIncomeAmount`). */
object SplitAmounts {
    /** Installments: the smallest installment (the total split evenly, the remainder on the first). Else [amount]. */
    fun perMonth(amount: Long, installments: Int?): Long = if (installments != null && installments > 1) amount / installments else amount
}
