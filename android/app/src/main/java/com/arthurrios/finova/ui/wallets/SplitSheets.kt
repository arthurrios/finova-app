package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius as DrawRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.stringArrayResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.data.AllWalletsPlanWriter
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.PlanKey
import com.arthurrios.finova.domain.wallet.PlanRepeat
import com.arthurrios.finova.domain.wallet.SplitForm
import com.arthurrios.finova.domain.wallet.WalletSplit
import com.arthurrios.finova.ui.addtransaction.allocationSummary
import com.arthurrios.finova.ui.budget.ChoiceDialog
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.launch
import java.time.YearMonth

private val PartColors = listOf(
    Color(0xFFDA4BDD), Color(0xFF2A9DB0), Color(0xFFF0A020), Color(0xFF4F6BED), Color(0xFF1FA342), Color(0xFFE8833A), Color(0xFF8E6BD8), Color(0xFFCE5A6B),
)

internal fun partColor(index: Int): Color = PartColors[index % PartColors.size]

@Composable
internal fun partTitle(name: PartName?): String = when {
    name?.sharedCurrency != null -> stringResource(R.string.split_shared, FxFormat.symbol(name.sharedCurrency))
    else -> name?.name ?: mainAccountName()
}

@Composable
internal fun monthName(month: YearMonth): String = stringArrayResource(R.array.month_long)[month.monthValue - 1]

@Composable
private fun repeatText(repeat: PlanRepeat, month: YearMonth): String {
    val every = PlanRepeat.every(repeat)
    return when {
        repeat is PlanRepeat.From && every == null -> repeat.pattern.allocationSummary(repeat.start)
        every == null -> stringResource(R.string.split_only_month, monthName(month))
        every == 1 -> stringResource(R.string.repeat_every_month)
        else -> stringResource(R.string.repeat_every_months, every)
    }
}

@Composable
private fun choiceName(choice: WalletSplit?, opening: SplitOpening): String = when (choice) {
    null -> stringResource(R.string.split_by_hand)
    WalletSplit.None -> stringResource(R.string.split_none)
    WalletSplit.Equal -> stringResource(R.string.split_equal)
    is WalletSplit.Percent -> stringResource(R.string.split_percent)
    is WalletSplit.One -> stringResource(R.string.split_one_named, partTitle(opening.form.parts.firstOrNull { choice.id in it.ids }?.let { opening.names[it.key] }))
}

/** What the split form shows besides the numbers; kept apart so it can be drawn on its own. */
internal class SplitFormActions(
    val onForm: (SplitForm) -> Unit,
    val onEvery: (Boolean) -> Unit,
)

/**
 * An amount for all wallets, and its split: the month's limit ([category] null) or a category. A new
 * allocation ([isNew]) asks for the category and the total first, and splits only if wanted. [view]: the
 * same for one of the person's own views, with only its accounts.
 */
@Composable
fun SplitSheet(viewModel: WalletsViewModel, month: YearMonth, category: TransactionCategory?, isNew: Boolean = false, view: String? = null, onDismiss: () -> Unit) {
    var opening by remember { mutableStateOf<SplitOpening?>(null) }
    var form by remember { mutableStateOf<SplitForm?>(null) }
    var repeat by remember { mutableStateOf<PlanRepeat>(PlanRepeat.Once) }
    var picked by remember { mutableStateOf(category) }
    var showsSplit by remember { mutableStateOf(!isNew) }
    /** The split for every amount, when it changed here. */
    var every by remember { mutableStateOf<WalletSplit?>(null) }
    var earlier by remember { mutableStateOf<List<AllWalletsPlanWriter.Change>>(emptyList()) }
    var asking by remember { mutableStateOf<List<List<AllWalletsPlanWriter.Change>>?>(null) }
    var pickingRepeat by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) {
        val o = viewModel.openSplit(month, category, isNew, view)
        // With no total of its own there is nothing to split: only the field of each account.
        if (o.form.totalKey == null) showsSplit = true
        opening = o; form = o.form; repeat = o.repeat
    }
    val o = opening ?: return
    val f = form ?: return
    val failed = stringResource(R.string.wallet_form_failed)
    val noCategory = stringResource(R.string.split_no_category)
    val noAmount = stringResource(R.string.split_no_amount)
    val title = when {
        isNew -> stringResource(R.string.split_new_title)
        category == null -> stringResource(R.string.split_limit_title, monthName(month))
        o.view != null -> stringResource(R.string.view_category_title, category.displayName(), o.view.name)
        else -> category.displayName() + " · " + stringResource(R.string.all_wallets_title)
    }
    WalletSheet(title, onDismiss) {
        if (isNew) FieldLabel(stringResource(R.string.split_category)) {
            com.arthurrios.finova.ui.categories.CategoryPickerField(
                selected = picked, placeholder = R.string.alloc_category_placeholder,
                options = remember(o) { TransactionCategory.entries.filter { it !in o.taken } },
                onSelect = { picked = it; error = null },
            )
        }
        if (f.totalKey != null) TotalField(f, o.view) { form = it; error = null }
        if (!o.isPast) FieldLabel(stringResource(R.string.split_repeat)) {
            FinovaTextField(value = repeatText(repeat, month), onValueChange = {}, placeholder = "", onClick = { pickingRepeat = true })
        }
        if (isNew && !showsSplit) Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.Large)).border(1.dp, FinovaColors.Gray300, RoundedCornerShape(CornerRadius.Large))
                .clickable(role = Role.Button) { showsSplit = true }.padding(Spacing.S4),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(stringResource(R.string.split_between), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                Text(
                    if (f.choice == null || f.choice == WalletSplit.None) stringResource(R.string.split_optional)
                    else stringResource(R.string.split_now, choiceName(f.choice, o).replaceFirstChar { it.lowercase() }),
                    style = FinovaType.TextXS, color = FinovaColors.Gray500,
                )
            }
            Text("›", style = FinovaType.TitleMD, color = FinovaColors.AccentText)
        }
        if (showsSplit) SplitFields(
            o, f, isLimit = category == null && !isNew,
            SplitFormActions(
                onForm = { form = it; error = null },
                onEvery = { on ->
                    val old = f.saved
                    val next = if (on) f.choice ?: return@SplitFormActions else WalletSplit.None
                    form = f.copy(saved = next)
                    every = next
                    earlier = emptyList()
                    // From what is saved, not from a switch flipped twice here.
                    val from = o.form.saved
                    if (on && next != from && next != old) scope.launch { asking = viewModel.earlierAmounts(from, next, o).takeIf { it.isNotEmpty() } }
                },
            ),
        )
        error?.let { Text(it, style = FinovaType.TextSM, color = FinovaColors.MainRed) }
        FinovaButton(stringResource(R.string.wallet_save), onClick = {
            val done = f.settled()
            form = done
            when {
                isNew && picked == null -> error = noCategory
                isNew && done.total == 0L -> error = noAmount
                !saving -> {
                    saving = true
                    // A saved percentage that was changed afterwards is saved as it is now.
                    val choice = if (every != null && every is WalletSplit.Percent && done.choice is WalletSplit.Percent) done.choice else every
                    viewModel.saveSplit(o, done, repeat, picked, choice, earlier) { e -> saving = false; if (e == null) onDismiss() else error = failed }
                }
            }
        })
        Spacer(Modifier.height(Spacing.S2))
    }
    if (pickingRepeat) {
        val isLimit = category == null && !isNew
        val offered = listOf(PlanRepeat.Once) + (if (isLimit) listOf(1) else PlanRepeat.EVERY).map { PlanRepeat.every(it, month) }
        ChoiceDialog(
            title = stringResource(R.string.split_repeat), message = null,
            choices = (offered + listOf(o.repeat).filter { it !in offered }).map { r -> repeatText(r, month) to { repeat = r } },
            onDismiss = { pickingRepeat = false },
        )
    }
    asking?.let { found ->
        ChoiceDialog(
            title = androidx.compose.ui.res.pluralStringResource(R.plurals.split_earlier_title, found.size, found.size), message = null,
            choices = listOf(
                stringResource(R.string.split_earlier_from, monthName(YearMonth.now())) to { earlier = found.flatten() },
                stringResource(R.string.split_earlier_new) to { earlier = emptyList() },
            ),
            onDismiss = { asking = null },
        )
    }
}

@Composable
private fun TotalField(form: SplitForm, view: com.arthurrios.finova.domain.wallet.WalletView?, onForm: (SplitForm) -> Unit) {
    val now by rememberUpdatedState(form)
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
        FieldLabel(if (view != null) stringResource(R.string.view_total, view.name) else stringResource(R.string.split_total)) {
            CurrencyTextField(
                form.typed, { onForm(now.withTotal(it)) }, form.main,
                modifier = Modifier.onFocusChanged { if (!it.isFocused && now.settled() != now) onForm(now.settled()) },
            )
        }
        if (!form.hasTotal && form.sum > 0) Text(
            stringResource(R.string.split_adds_up, WalletText.money(form.sum, form.main)), style = FinovaType.TextXS, color = FinovaColors.Gray500,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun SplitFields(opening: SplitOpening, form: SplitForm, isLimit: Boolean, actions: SplitFormActions) {
    val main = form.main
    if (form.totalKey != null) Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
        Text(stringResource(R.string.split_how), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
            ChoiceChip(stringResource(R.string.split_none), form.choice == WalletSplit.None, Modifier.weight(1f)) { actions.onForm(form.choosing(WalletSplit.None)) }
            ChoiceChip(stringResource(R.string.split_one), form.choice is WalletSplit.One, Modifier.weight(1f)) {
                if (form.choice !is WalletSplit.One) actions.onForm(form.choosing(form.saved as? WalletSplit.One ?: WalletSplit.One(form.parts.first().ids.first())))
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
            ChoiceChip(stringResource(R.string.split_equal), form.choice == WalletSplit.Equal, Modifier.weight(1f)) { actions.onForm(form.choosing(WalletSplit.Equal)) }
            ChoiceChip(stringResource(R.string.split_percent), form.isPercent, Modifier.weight(1f)) { if (!form.isPercent) actions.onForm(form.choosingPercent()) }
        }
        (form.choice as? WalletSplit.One)?.let { one ->
            FlowRow(horizontalArrangement = Arrangement.spacedBy(Spacing.S2), verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                for (part in form.parts) ChoiceChip(partTitle(opening.names[part.key]), one.id in part.ids, Modifier) { actions.onForm(form.choosing(WalletSplit.One(part.ids.first()))) }
            }
        }
        val byHand = form.choice == null
        // The saved split is for "All wallets" only.
        if (byHand || opening.view == null) Row(
            Modifier.fillMaxWidth().then(
                if (byHand) Modifier else Modifier.toggleable(form.isForEvery, enabled = !(form.isForEvery && form.choice == WalletSplit.None), role = Role.Switch) { actions.onEvery(it) },
            ).padding(vertical = Spacing.S1),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(stringResource(if (byHand) R.string.split_by_hand else R.string.split_every), style = FinovaType.TextSM, color = FinovaColors.Gray700)
                Text(
                    when {
                        byHand -> stringResource(R.string.split_by_hand_hint)
                        form.isForEvery -> stringResource(R.string.split_every_on)
                        else -> stringResource(R.string.split_every_now, choiceName(form.saved, opening).replaceFirstChar { it.lowercase() })
                    },
                    style = FinovaType.TextXS, color = FinovaColors.Gray500,
                )
            }
            if (!byHand) Switch(
                checked = form.isForEvery, onCheckedChange = null, enabled = !(form.isForEvery && form.choice == WalletSplit.None),
                colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta),
            )
        }
    }
    if (form.total > 0 && form.totalKey != null) Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
        SplitLine(opening, form)
        Row {
            Text(stringResource(R.string.split_not_in_wallet), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
            Text(WalletText.money(form.notInAWallet, main), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
        }
    }
    Column {
        form.parts.forEachIndexed { i, _ ->
            HorizontalDivider(color = FinovaColors.Gray300)
            PartRow(opening, form, i, isLimit, actions.onForm)
        }
    }
}

@Composable
private fun ChoiceChip(text: String, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    Box(
        modifier.heightIn(min = 44.dp).clip(CircleShape)
            .background(if (selected) FinovaColors.LowMagenta else Color.Transparent)
            .border(1.dp, if (selected) FinovaColors.MainMagenta else FinovaColors.Gray300, CircleShape)
            .selectable(selected, role = Role.RadioButton, onClick = onClick)
            .padding(horizontal = Spacing.S3, vertical = Spacing.S2),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text, style = if (selected) FinovaType.TextSMBold else FinovaType.TextSM, color = if (selected) FinovaColors.AccentText else FinovaColors.Gray700,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
    }
}

/** The total as one line: a coloured piece for each part, grey for what is in no wallet yet. */
@Composable
private fun SplitLine(opening: SplitOpening, form: SplitForm) {
    Row(Modifier.fillMaxWidth().height(14.dp).clip(CircleShape), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        val total = form.total.toFloat()
        form.parts.indices.forEach { i -> val share = form.inMain(i) / total; if (share > 0) Box(Modifier.weight(share).height(14.dp).background(partColor(opening.place(i)))) }
        val rest = form.notInAWallet / total
        if (rest > 0) Box(Modifier.weight(rest).height(14.dp).background(FinovaColors.Gray300))
    }
}

@Composable
private fun PartRow(opening: SplitOpening, form: SplitForm, index: Int, isLimit: Boolean, onForm: (SplitForm) -> Unit) {
    val part = form.parts[index]
    val name = partTitle(opening.names[part.key])
    val now by rememberUpdatedState(form)
    Column(Modifier.padding(vertical = Spacing.S3), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(10.dp).clip(CircleShape).background(partColor(opening.place(index))))
            Spacer(Modifier.width(Spacing.S2))
            Text(name, style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis)
            // While it is typed the field keeps what was typed, also above the limit.
            var draft by remember { mutableStateOf<Long?>(null) }
            var focused by remember { mutableStateOf(false) }
            val field = Modifier.width(150.dp).onFocusChanged { focused = it.isFocused; if (!it.isFocused) draft = null }.semantics { contentDescription = name }
            if (form.isPercent) FinovaTextField(
                value = (draft ?: form.percent(index).toLong()).takeIf { it > 0 }?.toString().orEmpty(),
                onValueChange = { text ->
                    val value = text.filter(Char::isDigit).take(3).toLongOrNull() ?: 0
                    if (focused) draft = value
                    onForm(now.withPercent(index, value.toInt()))
                },
                placeholder = stringResource(R.string.split_no_part), suffix = "%",
                keyboardType = androidx.compose.ui.text.input.KeyboardType.Number, modifier = field,
            ) else CurrencyTextField(
                draft ?: part.amount,
                { value -> if (focused) draft = value; onForm(now.withPart(index, value)) },
                part.currency, modifier = field, placeholder = stringResource(R.string.split_no_part),
            )
        }
        if (form.canSlide(index)) PartSlider(form, index, partColor(opening.place(index)), name) { onForm(now.slidTo(index, it)) }
        Row {
            Text(
                stringResource(if (isLimit) R.string.split_used else R.string.split_spent, WalletText.money(part.used, part.currency)),
                style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.weight(1f),
            )
            if (form.canSlide(index)) Text(limitText(form, index), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            else if (form.hasTotal && part.rateMicros == null && part.currency != form.main)
                Text(stringResource(R.string.wallet_costs_no_rate), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        form.refusal?.takeIf { it.index == index }?.let { refusal ->
            Text(stringResource(R.string.split_only_fits, WalletText.money(refusal.fits, part.currency)), style = FinovaType.TextSM, color = FinovaColors.MainRed)
            Text(
                stringResource(R.string.split_make_total, WalletText.money(form.wantedTotal(refusal), form.main)),
                style = FinovaType.TextSMBold, color = FinovaColors.AccentText,
                modifier = Modifier.clickable(role = Role.Button) { onForm(now.acceptingRefusal()) }.padding(vertical = Spacing.S2),
            )
        }
    }
}

@Composable
private fun limitText(form: SplitForm, index: Int): String {
    val part = form.parts[index]
    val fits = form.fits(index)
    return when {
        fits == 0L -> stringResource(R.string.split_nothing_left)
        form.isFull(index) -> stringResource(R.string.split_all_left)
        form.isPercent -> WalletText.money(part.amount, part.currency) + " · " + stringResource(R.string.split_up_to, "${form.percentLimit(index)}%").replaceFirstChar { it.lowercase() }
        else -> stringResource(R.string.split_up_to, WalletText.money(fits, part.currency))
    }
}

/** As long as the whole total. What the others took is the striped end, where the knob can't go. */
@Composable
private fun PartSlider(form: SplitForm, index: Int, color: Color, name: String, onValue: (Long) -> Unit) {
    val total = form.total.coerceAtLeast(1)
    val value = form.inMain(index)
    val limit = if (form.isPercent) total * form.percentLimit(index) / 100 else form.limit(index)
    val rest = FinovaColors.Gray300
    val stripe = FinovaColors.Gray500
    val isRtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val report by rememberUpdatedState(onValue)
    val whole by rememberUpdatedState(total)
    val text = WalletText.money(form.parts[index].amount, form.parts[index].currency)
    Canvas(
        Modifier.fillMaxWidth().height(36.dp)
            .semantics {
                contentDescription = name
                stateDescription = text
                progressBarRangeInfo = ProgressBarRangeInfo(value.toFloat(), 0f..limit.toFloat().coerceAtLeast(1f))
                setProgress { target -> report(target.toLong()); true }
            }
            .pointerInput(isRtl) {
                val knob = 13.dp.toPx()
                fun at(x: Float): Long {
                    val p = ((x - knob) / (size.width - 2 * knob)).coerceIn(0f, 1f)
                    return ((if (isRtl) 1 - p else p).toDouble() * whole).toLong()
                }
                detectHorizontalDragGestures { change, _ -> change.consume(); report(at(change.position.x)) }
            }
            .pointerInput(isRtl) {
                val knob = 13.dp.toPx()
                detectTapGestures { offset ->
                    val p = ((offset.x - knob) / (size.width - 2 * knob)).coerceIn(0f, 1f)
                    report(((if (isRtl) 1 - p else p).toDouble() * whole).toLong())
                }
            },
    ) {
        val knob = 13.dp.toPx()
        val track = 6.dp.toPx()
        val y = size.height / 2
        fun x(amount: Long) = (knob + (size.width - 2 * knob) * (amount.toFloat() / total)).let { if (isRtl) size.width - it else it }
        fun bar(from: Float, to: Float, c: Color) = drawRoundRect(c, Offset(minOf(from, to), y - track / 2), Size(kotlin.math.abs(to - from), track), DrawRadius(track / 2))
        val start = if (isRtl) size.width else 0f
        val end = size.width - start
        bar(start, end, rest)
        if (limit < total) {
            val from = x(limit)
            clipRect(minOf(from, end), y - track / 2, maxOf(from, end), y + track / 2) {
                drawRect(FinovaColors.Gray100)
                val gap = 5.dp.toPx()
                var at = minOf(from, end) - track
                while (at < maxOf(from, end) + track) { drawLine(stripe, Offset(at, y + track), Offset(at + 2 * track, y - track), 2.dp.toPx()); at += gap }
            }
        }
        bar(start, x(value), color)
        drawCircle(Color.White, knob, Offset(x(value), y))
        drawCircle(color, knob - 1.5.dp.toPx(), Offset(x(value), y), style = Stroke(3.dp.toPx()))
    }
}

// ---- A category in every account ----------------------------------------------------------------

/** "Groceries · January": what is left of the total, and each account's part. */
@Composable
fun SplitCategorySheet(
    viewModel: WalletsViewModel, month: YearMonth, category: TransactionCategory, hidden: Boolean,
    canEdit: Boolean, view: String? = null, onOpenPart: (String) -> Unit, onChange: () -> Unit, onDismiss: () -> Unit,
) {
    val revision by viewModel.revision.collectAsStateWithLifecycle()
    val line by produceState<AllWallets.Line?>(null, revision) { value = viewModel.categoryLine(month, category, view) }
    val order by produceState(emptyMap<String, Int>(), revision) { value = viewModel.partOrder(month, category) }
    WalletSheet(category.displayName() + " · " + monthName(month), onDismiss) {
        line?.let { SplitCategory(it, order, viewModel.service.mainCurrency, hidden, onOpenPart) }
        com.arthurrios.finova.ui.components.FinovaAccentOutlinedButton(
            stringResource(if ((line?.full ?: 0) > 0) R.string.split_change else R.string.split_set), onClick = onChange, locked = !canEdit,
        )
        Spacer(Modifier.height(Spacing.S2))
    }
}

@Composable
internal fun SplitCategory(line: AllWallets.Line, order: Map<String, Int>, main: String, hidden: Boolean, onOpenPart: (String) -> Unit) {
    val approx = if (line.isConverted) "≈ " else ""
    val left = line.allocated - line.used
    Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
        Text(approx + WalletText.money(if (line.allocated > 0) kotlin.math.abs(left) else line.used, main, hidden), style = FinovaType.TitleLG, color = if (line.allocated > 0 && left < 0) FinovaColors.MainRed else FinovaColors.Gray700)
        Text(
            when {
                line.allocated == 0L -> stringResource(R.string.split_spent_no_total)
                left >= 0 -> stringResource(R.string.split_left_of, WalletText.money(line.allocated, main, hidden))
                else -> stringResource(R.string.split_over, WalletText.money(line.allocated, main, hidden))
            },
            style = FinovaType.TextSM, color = FinovaColors.Gray500, modifier = Modifier.padding(bottom = 3.dp),
        )
    }
    WalletProgress(line.used, line.allocated)
    Column {
        line.parts.forEachIndexed { i, part ->
            if (!part.isShown) return@forEachIndexed
            val color = partColor(order[part.wallets.firstOrNull()?.uuid ?: part.key] ?: i)
            Row(
                Modifier.fillMaxWidth().clickable { onOpenPart(part.key) }.padding(vertical = Spacing.S3),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Spacing.S2),
            ) {
                Box(Modifier.size(10.dp).clip(CircleShape).background(color))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
                    Row {
                        Text(
                            partTitle(PartName(part.wallets.singleOrNull()?.name ?: PlanKey.walletUuid(part.key)?.let { "–" }, part.currency.takeIf { _ -> PlanKey.isShared(part.key) && part.key != AllWallets.MAIN && part.wallets.size != 1 })),
                            style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f),
                        )
                        Text(WalletText.money(part.used, part.currency, hidden), style = FinovaType.TextSM, color = FinovaColors.Gray700)
                        Text(
                            if (part.allocated > 0) " / " + WalletText.money(part.allocated, part.currency, hidden) else " · " + stringResource(R.string.split_no_part).lowercase(),
                            style = FinovaType.TextSM, color = FinovaColors.Gray500,
                        )
                    }
                    val share = if (part.allocated > 0) (part.used.toFloat() / part.allocated).coerceIn(0f, 1f) else if (part.used > 0) 1f else 0f
                    Row(Modifier.fillMaxWidth().height(6.dp).clip(CircleShape).background(FinovaColors.Gray200)) {
                        if (share > 0) Box(Modifier.fillMaxWidth(share).height(6.dp).clip(CircleShape).background(color))
                    }
                }
                Text("›", style = FinovaType.TextSM, color = FinovaColors.Gray400)
            }
            HorizontalDivider(color = FinovaColors.Gray300)
        }
        if (line.notInAWallet > 0) Row(Modifier.padding(vertical = Spacing.S3), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(10.dp).clip(CircleShape).background(FinovaColors.Gray300))
            Spacer(Modifier.width(Spacing.S2))
            Text(stringResource(R.string.split_not_in_wallet), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
            Text(WalletText.money(line.notInAWallet, main, hidden), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
        }
    }
}

// ---- What Home opens over the wallets -------------------------------------------------------------

sealed interface HomeWalletSheet {
    /** "Wallets in this view". */
    data object Choose : HomeWalletSheet
    /** The form of one of the person's own views: a new one, with [picked] ticked, or [view]. */
    data class ViewForm(val view: com.arthurrios.finova.domain.wallet.WalletView?, val picked: Set<String> = view?.accounts.orEmpty()) : HomeWalletSheet
    class Add(val main: com.arthurrios.finova.ui.dashboard.WalletPageActions) : HomeWalletSheet
    class Adjust(val main: com.arthurrios.finova.ui.dashboard.WalletPageActions) : HomeWalletSheet
    data class AdjustWallet(val account: ViewAccount) : HomeWalletSheet
    data class Category(val month: YearMonth, val category: TransactionCategory) : HomeWalletSheet
    /** [category] null: the month's limit. */
    data class Split(val month: YearMonth, val category: TransactionCategory?) : HomeWalletSheet
    data class NewAllocation(val month: YearMonth) : HomeWalletSheet
    /** A new limit or allocation for one wallet: its own, or the one its currency shares. */
    data class Target(val walletUuid: String, val month: YearMonth, val isLimit: Boolean) : HomeWalletSheet
    data class Allocation(val key: String, val currency: String, val month: YearMonth) : HomeWalletSheet
}

@Composable
fun HomeWalletSheets(
    sheet: HomeWalletSheet, viewModel: WalletsViewModel, hidden: Boolean, canEditPlans: Boolean,
    onShow: (HomeWalletSheet?) -> Unit,
    /** The person's own view on screen ([com.arthurrios.finova.domain.wallet.WalletView.key]): the sheets show only its accounts. */
    view: String? = null,
    /** A view was saved: it opens. */
    onViewSaved: (String) -> Unit = {},
    onAddToWallet: (String) -> Unit,
    /** The limits of one plan. */
    onOpenLimit: (String) -> Unit,
    /** A category in one account: [AllWallets.MAIN], or a plan's key. */
    onOpenPart: (String, YearMonth, TransactionCategory) -> Unit = { _, _, _ -> },
) {
    val close = { onShow(null) }
    when (sheet) {
        HomeWalletSheet.Choose -> WalletsInViewSheet(viewModel, hidden, close, onSaveAs = { onShow(HomeWalletSheet.ViewForm(null, it)) })
        is HomeWalletSheet.ViewForm -> WalletViewSheet(viewModel, sheet.view, sheet.picked, hidden, close) { key -> close(); onViewSaved(key) }
        is HomeWalletSheet.Add -> AccountPickerSheet(viewModel, stringResource(R.string.all_wallets_add_to), hidden, close, view) { account ->
            close()
            if (account.id == AllWallets.MAIN) sheet.main.onAddToMain() else onAddToWallet(account.id)
        }
        is HomeWalletSheet.Adjust -> AccountPickerSheet(viewModel, stringResource(R.string.all_wallets_adjust), hidden, close, view) { account ->
            if (account.id == AllWallets.MAIN) { close(); sheet.main.onAdjustMain() } else onShow(HomeWalletSheet.AdjustWallet(account))
        }
        is HomeWalletSheet.AdjustWallet -> com.arthurrios.finova.ui.dashboard.AdjustBalanceSheet(
            currentBalance = sheet.account.balance, currencyCode = sheet.account.currency,
            onConfirm = { real -> close(); viewModel.adjustBalance(sheet.account.id, real, sheet.account.balance) },
            onDismiss = close,
        )
        is HomeWalletSheet.Category -> SplitCategorySheet(
            viewModel, sheet.month, sheet.category, hidden, canEditPlans, view,
            onOpenPart = { close(); onOpenPart(it, sheet.month, sheet.category) },
            onChange = { if (canEditPlans) onShow(HomeWalletSheet.Split(sheet.month, sheet.category)) }, onDismiss = close,
        )
        is HomeWalletSheet.Split -> SplitSheet(viewModel, sheet.month, sheet.category, view = view, onDismiss = close)
        is HomeWalletSheet.NewAllocation -> SplitSheet(viewModel, sheet.month, null, isNew = true, view = view, onDismiss = close)
        is HomeWalletSheet.Target -> {
            fun go(key: String, currency: String) = if (sheet.isLimit) { close(); onOpenLimit(key) } else onShow(HomeWalletSheet.Allocation(key, currency, sheet.month))
            val target by produceState<Pair<com.arthurrios.finova.domain.wallet.Wallet, com.arthurrios.finova.domain.wallet.WalletPlans.Target>?>(null, sheet) {
                val plans = viewModel.service.plans()
                value = plans.wallets.firstOrNull { it.uuid == sheet.walletUuid }?.let { it to plans.target(it, sheet.month) }
            }
            val (wallet, plan) = target ?: return
            if (!plan.asks) LaunchedEffect(plan) { go(plan.key, wallet.currency) }
            else ChoiceDialog(
                title = stringResource(if (sheet.isLimit) R.string.split_which_budget else R.string.split_which_allocation), message = null,
                choices = listOf(
                    stringResource(R.string.split_only_wallet, wallet.name) to { go(PlanKey.wallet(wallet.uuid), wallet.currency) },
                    stringResource(R.string.split_shared, FxFormat.symbol(wallet.currency)) to { go(plan.key, wallet.currency) },
                ),
                // Picking one closes the question first; only a dismissal closes the sheet.
                onDismiss = close,
            )
        }
        is HomeWalletSheet.Allocation -> WalletAllocationSheet(viewModel, sheet.currency, sheet.month, sheet.key, close)
    }
}
