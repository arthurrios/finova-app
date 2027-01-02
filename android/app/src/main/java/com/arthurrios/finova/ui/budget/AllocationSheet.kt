package com.arthurrios.finova.ui.budget

import com.arthurrios.finova.domain.coachmarks.CoachMarkEvent
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.LocalCoachMarks
import com.arthurrios.finova.ui.coachmarks.CoachMarkSheet
import com.arthurrios.finova.ui.coachmarks.coachMarkFill
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuAnchorType
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SelectableDates
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import com.arthurrios.finova.ui.categories.TransactionCategorySaver
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.allocation.AllocationDraft
import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatPreview
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.allocation.AllocationRepeats
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatHasNoDates
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.RepeatRule
import com.arthurrios.finova.domain.time.SeriesMonths
import com.arthurrios.finova.ui.addtransaction.RepeatOptionsSheet
import com.arthurrios.finova.ui.addtransaction.RepeatRow
import com.arthurrios.finova.ui.addtransaction.allocationSummary
import com.arthurrios.finova.ui.format.LocaleDates
import com.arthurrios.finova.ui.format.Money
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import com.arthurrios.finova.ui.wallets.WalletPlans
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale

/** What the allocation sheet asks its owner to do once every question is answered. */
interface AllocationSheetActions {
    /**
     * [overwrite] is "Overwrite Future Allocations". [conflicting] are then the main account's rows to
     * remove first; a wallet has no row per month, so it goes by [overwrite] alone.
     */
    fun createAllocation(
        category: TransactionCategory, amount: Long, month: YearMonth, repeating: Boolean, endMonth: YearMonth?,
        overwrite: Boolean, conflicting: List<Long>,
    )
    /** [amount] is the amount for one time of the repeat. */
    fun editAllocation(id: Long, amount: Long, scope: AllocationEditScope, through: YearMonth?)

    /** What a new or changed repeat would replace and erase. Throws `RepeatHasNoDates` when it has no day. */
    suspend fun previewRepeat(request: AllocationRepeatRequest): AllocationRepeatPreview = AllocationRepeatPreview()
    fun saveRepeat(request: AllocationRepeatRequest) {}
}

private val MonthYear: DateTimeFormatter get() = DateTimeFormatter.ofPattern("MMM yyyy", Locale.getDefault())
internal fun YearMonth.label() = format(MonthYear).replaceFirstChar { it.titlecase() }

/** How long a new repeating allocation runs, as AddAllocationModalView offers it. */
private val DurationPresets = listOf(3, 6, 12, 24)

/**
 * Port of AddAllocationModalView/Controller: category, amount and, for a new one, whether it
 * repeats and for how long. Saving asks the same questions iOS asks: which months an edit to a
 * series reaches, and what to do about later allocations a new repeating one would meet.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AllocationSheet(
    month: YearMonth,
    allocations: List<AllocationRow>,
    currencyCode: String,
    actions: AllocationSheetActions,
    onDismiss: () -> Unit,
    editing: BudgetAllocation? = null,
    preselected: TransactionCategory? = null,
    /** Set for a wallet currency's plan (iOS setWalletCurrency), in place of [allocations]. */
    walletPlans: WalletPlans? = null,
    /** Opens a new allocation filled in from a transaction (its month is [month]). */
    draft: AllocationDraft? = null,
) {
    val available = walletPlans?.available ?: remember(allocations, month) { Allocations.availableCategories(allocations, month) }
    var category by rememberSaveable(stateSaver = TransactionCategorySaver) { mutableStateOf(editing?.category ?: draft?.category ?: preselected) }
    // The stored row behind an edit: it knows its repeat.
    val editingRow = remember(editing, allocations, walletPlans) {
        editing?.let { e -> walletPlans?.of(e.category)?.repeatRow(month) ?: allocations.firstOrNull { it.id == e.id } }
    }
    val inSeries = editing != null && (walletPlans?.of(editing.category)?.repeats(month) ?: Allocations.isPartOfSeries(allocations, editing.id))
    val savedPerTime = editingRow?.let(AllocationRepeats::perTime) ?: editing?.allocated ?: 0L
    var amount by rememberSaveable { mutableStateOf(if (editing != null) savedPerTime else draft?.perTime ?: 0L) }
    var repeating by rememberSaveable { mutableStateOf(draft != null || inSeries) }
    val savedPattern = remember(editingRow) { if (inSeries) editingRow?.let(AllocationRepeats::shownPattern) ?: PlainMonthly else null }
    var start by rememberSaveable {
        mutableStateOf(editingRow?.let(AllocationRepeats::shownStart) ?: draft?.start ?: LocalDate.now().takeIf { YearMonth.from(it) == month } ?: month.atDay(1))
    }
    val savedStart = remember { start }
    var pattern by remember { mutableStateOf(savedPattern ?: draft?.pattern ?: PlainMonthly) }
    val repeatChanged = savedPattern != null &&
        (pattern != savedPattern || (pattern.unit == RepeatPattern.Unit.Week && start != savedStart))
    var showRepeat by remember { mutableStateOf(false) }
    var pickingStart by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf<Pair<AllocationRepeatRequest, AllocationRepeatPreview>?>(null) }
    val scope = rememberCoroutineScope()
    var error by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    var askScope by remember { mutableStateOf(false) }
    var askThrough by remember { mutableStateOf(false) }
    val coachMarks = LocalCoachMarks.current

    fun createOnce() {
        actions.createAllocation(category!!, amount, month, false, null, false, emptyList())
        coachMarks?.post(CoachMarkEvent.AllocationSaved)
        onDismiss()
    }

    fun saveRepeat(request: AllocationRepeatRequest) {
        actions.saveRepeat(request)
        if (editing == null) coachMarks?.post(CoachMarkEvent.AllocationSaved)
        onDismiss()
    }

    /** Asks first when months ahead already have something else. */
    fun checkRepeat(c: TransactionCategory) {
        val request = AllocationRepeatRequest(c, month, amount, pattern, start, editing?.id)
        scope.launch {
            val preview = try {
                actions.previewRepeat(request)
            } catch (e: RepeatHasNoDates) {
                error = R.string.alert_error to R.string.alloc_repeat_none
                return@launch
            }
            if (preview.isEmpty) saveRepeat(request) else confirming = request to preview
        }
    }

    fun save() {
        val c = category ?: return run {
            error = R.string.alloc_error_category_title to R.string.alloc_error_category_message
            coachMarks?.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.AllocationCategory))
        }
        if (amount <= 0) return run {
            error = R.string.alloc_error_amount_title to R.string.alloc_error_amount_message
            coachMarks?.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.AllocationAmount))
        }
        if (editing != null) {
            if (repeatChanged) checkRepeat(c)
            else if (inSeries) askScope = true
            else {
                actions.editAllocation(editing.id, amount, AllocationEditScope.ThisOnly, null)
                onDismiss()
            }
            return
        }
        if (repeating) checkRepeat(c) else createOnce()
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = FinovaColors.SheetSurface,
    ) { CoachMarkSheet {
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
            modifier = Modifier
                .coachMarkTarget(CoachMarkTarget.AllocationSheet)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .imePadding()
                .navigationBarsPadding()
                .padding(start = Spacing.S6, end = Spacing.S6, bottom = Spacing.S6),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    stringResource(if (editing != null) R.string.alloc_edit_title else R.string.alloc_new_title).uppercase(),
                    style = FinovaType.TitleSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onDismiss) {
                    Icon(painterResource(R.drawable.ic_x), contentDescription = stringResource(R.string.add_transaction_close),
                        tint = FinovaColors.Gray600, modifier = Modifier.size(20.dp))
                }
            }
            CategoryPicker(
                selected = category,
                options = if (editing != null) listOfNotNull(editing.category) else available,
                enabled = editing == null,
                onSelect = {
                    category = it
                    coachMarks?.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.AllocationCategory))
                },
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.AllocationCategory),
            )
            CurrencyTextField(
                cents = amount,
                onCentsChange = { amount = it },
                currencyCode = currencyCode,
                modifier = Modifier
                    .coachMarkTarget(CoachMarkTarget.AllocationAmount)
                    .coachMarkFill(CoachMarkTarget.AllocationAmount) { amount > 0 },
            )
            if (repeating) {
                val times = AllocationRepeats.count(
                    RepeatRule("form", pattern, if (pattern.unit == RepeatPattern.Unit.Week) start else month.atDay(1)), month,
                )
                if (times > 1) Text(
                    stringResource(R.string.alloc_repeat_total, Money.format(amount * times, currencyCode), month.label(), times),
                    style = FinovaType.TextXS, color = FinovaColors.Gray500,
                )
            }
            if (editing == null || inSeries) {
                // One target, so the guide's ring keeps the duration row in view as it opens.
                Column(
                    verticalArrangement = Arrangement.spacedBy(Spacing.S3),
                    modifier = Modifier.coachMarkTarget(CoachMarkTarget.AllocationRecurring),
                ) {
                    Text(stringResource(R.string.alloc_options), style = FinovaType.TextSMBold, color = FinovaColors.Gray600,
                        modifier = Modifier.padding(top = Spacing.S2))
                    if (editing == null) Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.repeat_title), style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                        Switch(checked = repeating, onCheckedChange = { repeating = it },
                            colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta))
                    }
                    AnimatedVisibility(visible = repeating) {
                        Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3)) {
                            RepeatRow(pattern.allocationSummary(start)) { showRepeat = true }
                            // Weeks count from a date; months only need the opened month.
                            if (pattern.unit == RepeatPattern.Unit.Week) {
                                Text(stringResource(R.string.alloc_repeat_start), style = FinovaType.TextSM, color = FinovaColors.Gray600)
                                FinovaTextField(
                                    value = start.format(LocaleDates.numericDate()),
                                    onValueChange = {},
                                    placeholder = stringResource(R.string.alloc_repeat_start),
                                    leadingIcon = R.drawable.ic_calendar,
                                    onClick = { pickingStart = true },
                                )
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.size(Spacing.S2))
            HorizontalDivider(color = FinovaColors.Gray300)
            FinovaButton(
                text = stringResource(if (editing != null) R.string.alloc_save else R.string.alloc_create),
                onClick = ::save,
                modifier = Modifier.padding(top = Spacing.S3).coachMarkTarget(CoachMarkTarget.AllocationSave),
            )
        }
    } }

    error?.let { (title, message) ->
        AlertDialog(
            onDismissRequest = { error = null },
            title = { Text(stringResource(title)) },
            text = { Text(stringResource(message)) },
            confirmButton = { TextButton(onClick = { error = null }) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
    confirming?.let { (request, preview) ->
        AllocationOverrideDialog(
            preview,
            onReplace = { saveRepeat(request) },
            onKeep = { saveRepeat(request.copy(overwrite = false)) }.takeIf { editing == null },
            onOnce = ::createOnce.takeIf { editing == null },
            onDismiss = { confirming = null },
        )
    }
    if (showRepeat) {
        RepeatOptionsSheet(
            initial = pattern,
            date = start,
            joinable = emptyList(),
            // The month's amount is the same wherever a weekend day moves to.
            workdayRule = null,
            ofMonths = true,
            onDone = { picked, _, _ ->
                pattern = AllocationRepeats.withoutDays(picked, month.atDay(1))
                showRepeat = false
            },
            onDismiss = { showRepeat = false },
        )
    }
    if (pickingStart) StartDateDialog(month, start, onPick = { start = it }, onDismiss = { pickingStart = false })
    if (askScope && editing != null) {
        ChoiceDialog(
            title = stringResource(R.string.alloc_edit_scope_title),
            message = stringResource(R.string.alloc_edit_scope_message),
            choices = listOf(
                stringResource(R.string.alloc_edit_this) to { actions.editAllocation(editing.id, amount, AllocationEditScope.ThisOnly, null); onDismiss() },
                stringResource(R.string.alloc_edit_future) to { actions.editAllocation(editing.id, amount, AllocationEditScope.ThisAndLater, null); onDismiss() },
                stringResource(R.string.alloc_edit_through) to { askScope = false; askThrough = true },
                stringResource(R.string.alloc_edit_all) to { actions.editAllocation(editing.id, amount, AllocationEditScope.All, null); onDismiss() },
            ),
            onDismiss = { askScope = false },
        )
    }
    if (askThrough && editing != null) {
        val months = remember(allocations, walletPlans) {
            walletPlans?.of(editing.category)?.seriesMonths(month, SeriesMonths.HORIZON_MONTHS)
                ?: Allocations.laterSeriesMonths(allocations, editing.id)
        }
        ChoiceDialog(
            title = stringResource(R.string.alloc_edit_through_title),
            message = null,
            choices = months.map { m -> m.label() to { actions.editAllocation(editing.id, amount, AllocationEditScope.Through, m); onDismiss() } },
            onDismiss = { askThrough = false },
        )
    }
}

private val PlainMonthly = RepeatPattern(days = listOf(RepeatDay.day(1)))

/** What a repeat changes in the months ahead, before it is saved. */
@Composable
internal fun AllocationOverrideDialog(
    preview: AllocationRepeatPreview,
    onReplace: () -> Unit,
    /** Fills only the empty months. Null: not offered. */
    onKeep: (() -> Unit)?,
    onDismiss: () -> Unit,
    onOnce: (() -> Unit)? = null,
) = ChoiceDialog(
    title = stringResource(R.string.alloc_override_title),
    message = listOfNotNull(
        monthsLine(R.string.alloc_override_replaced, preview.replaced),
        monthsLine(R.string.alloc_override_erased, preview.erased),
        monthsLine(R.string.alloc_override_transactions, preview.fromTransactions),
    ).joinToString("\n\n"),
    choices = listOfNotNull(
        stringResource(R.string.alloc_override_replace) to onReplace,
        onKeep?.let { stringResource(R.string.alloc_conflict_keep) to it },
        onOnce?.let { stringResource(R.string.alloc_conflict_this_month) to it },
    ),
    onDismiss = onDismiss,
)

/** "New value: Mar 2027, Apr 2027 (+4)". Null when there is no such month. */
@Composable
private fun monthsLine(@androidx.annotation.StringRes text: Int, months: List<YearMonth>): String? =
    if (months.isEmpty()) null
    else stringResource(text, months.take(6).joinToString(", ") { it.label() } + if (months.size > 6) " (+${months.size - 6})" else "")

/** The first date of a weekly repeat: a day of the opened month. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun StartDateDialog(month: YearMonth, start: LocalDate, onPick: (LocalDate) -> Unit, onDismiss: () -> Unit) {
    fun day(millis: Long) = Instant.ofEpochMilli(millis).atZone(ZoneOffset.UTC).toLocalDate()
    val state = rememberDatePickerState(
        initialSelectedDateMillis = start.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
        yearRange = month.year..month.year,
        selectableDates = object : SelectableDates {
            override fun isSelectableDate(utcTimeMillis: Long) = YearMonth.from(day(utcTimeMillis)) == month
        },
    )
    DatePickerDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(onClick = {
                state.selectedDateMillis?.let { onPick(day(it)) }
                onDismiss()
            }) { Text(stringResource(R.string.alert_ok)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) } },
    ) { DatePicker(state = state) }
}

/** The category input: opens the category sheet, limited to [options]. */
@Composable
private fun CategoryPicker(selected: TransactionCategory?, options: List<TransactionCategory>, enabled: Boolean, onSelect: (TransactionCategory) -> Unit, modifier: Modifier = Modifier) {
    com.arthurrios.finova.ui.categories.CategoryPickerField(
        selected = selected,
        placeholder = R.string.alloc_category_placeholder,
        enabled = enabled,
        options = options,
        onSelect = onSelect,
        modifier = modifier,
    )
}

/**
 * "Repeat for": always, a preset number of months, or an exact end month. Budgets reuse it with
 * [noEndLabel] "This month only", since a budget has no ongoing series.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DurationPicker(
    start: YearMonth,
    endMonth: YearMonth?,
    noEndLabel: String = stringResource(R.string.alloc_always),
    onChange: (YearMonth?) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    var choosingMonth by remember { mutableStateOf(false) }
    val presetFor = { end: YearMonth? -> DurationPresets.firstOrNull { end == start.plusMonths(it - 1L) } }
    val title = when (endMonth) {
        null -> noEndLabel
        else -> presetFor(endMonth)?.let { stringResource(R.string.alloc_months, it) } ?: endMonth.label()
    }
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(R.string.alloc_repeat_for), style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
            ExposedDropdownMenuBox(expanded = expanded, onExpandedChange = { expanded = it }) {
                TextButton(onClick = { expanded = true }, modifier = Modifier.menuAnchor(ExposedDropdownMenuAnchorType.PrimaryNotEditable)) {
                    Text("$title  ⌄", color = FinovaColors.AccentText, style = FinovaType.TextSMBold)
                }
                ExposedDropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }, containerColor = FinovaColors.SheetSurface,
                    modifier = Modifier.width(220.dp)) {
                    DropdownMenuItem(text = { Text(noEndLabel) }, onClick = { expanded = false; onChange(null) })
                    DurationPresets.forEach { preset ->
                        // A preset of N is the starting month plus N-1 more.
                        DropdownMenuItem(text = { Text(stringResource(R.string.alloc_months, preset)) },
                            onClick = { expanded = false; onChange(start.plusMonths(preset - 1L)) })
                    }
                    DropdownMenuItem(text = { Text(stringResource(R.string.alloc_choose_end)) }, onClick = { expanded = false; choosingMonth = true })
                }
            }
        }
        if (endMonth != null) {
            Text(stringResource(R.string.alloc_until, endMonth.label()), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
    }
    if (choosingMonth) {
        ChoiceDialog(
            title = stringResource(R.string.alloc_choose_end),
            message = null,
            choices = (1..SeriesMonths.HORIZON_MONTHS.toInt()).map { offset ->
                val month = start.plusMonths(offset.toLong())
                month.label() to { onChange(month) }
            },
            onDismiss = { choosingMonth = false },
        )
    }
}

/** A question with a list of answers (the iOS alerts and action sheets with several buttons). */
@Composable
fun ChoiceDialog(title: String, message: String?, choices: List<Pair<String, () -> Unit>>, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                if (message != null) Text(message, modifier = Modifier.padding(bottom = Spacing.S2))
                choices.forEach { (label, action) ->
                    TextButton(onClick = { onDismiss(); action() }, modifier = Modifier.fillMaxWidth()) {
                        Text(label, color = FinovaColors.AccentText, modifier = Modifier.fillMaxWidth())
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) } },
    )
}
