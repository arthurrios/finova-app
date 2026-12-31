package com.arthurrios.finova.ui.addtransaction

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Remove
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SelectableDates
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
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.series.JoinableSeries
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.ui.budget.label
import com.arthurrios.finova.ui.format.LocaleDates
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.Instant
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneOffset

/** How often, on which days and until when. Port of iOS `RepeatOptionsViewController`. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RepeatOptionsSheet(
    initial: RepeatPattern,
    date: LocalDate,
    joinable: List<JoinableSeries>,
    /** Where a day on a weekend goes. Null for a card purchase: the bill sets its date. */
    workdayRule: BusinessDayRule?,
    /** For an allocation: by month it has no day, and it shows months instead of dates. */
    ofMonths: Boolean = false,
    onDone: (RepeatPattern, Set<Long>, BusinessDayRule?) -> Unit,
    onDismiss: () -> Unit,
) {
    var pattern by remember { mutableStateOf(initial) }
    var joining by remember { mutableStateOf(emptySet<Long>()) }
    var asking by remember { mutableStateOf<JoinableSeries?>(null) }
    var pickingEnd by remember { mutableStateOf(false) }
    val monthly = pattern.unit == RepeatPattern.Unit.Month
    var rule by remember { mutableStateOf(workdayRule) }
    // By month, the whole month the date is in counts.
    val from = if (ofMonths && monthly) date.withDayOfMonth(1) else date
    val showsMonths = ofMonths && monthly
    val next = pattern.nextDates(from, rule ?: BusinessDayRule.Exact)
    // The last workday is never on a weekend, so alone it has nothing to ask.
    val asksWorkday = rule != null && !(monthly && pattern.days == listOf(RepeatDay.LastWorkday))

    fun pick(days: List<RepeatDay>) {
        pattern = pattern.copy(days = days.sorted())
        if (pattern.days.size <= joining.size) joining = emptySet()
    }
    // Fewer days than series to join would delete one of them.
    fun finish(joined: Set<Long>) = onDone(pattern, if (monthly && pattern.days.size > joined.size) joined else emptySet(), rule)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = FinovaColors.SheetSurface,
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = Spacing.S3), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel), color = FinovaColors.Gray600) }
            Text(
                stringResource(R.string.repeat_title),
                style = FinovaType.TitleSM, color = FinovaColors.Gray700,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                modifier = Modifier.weight(1f),
            )
            TextButton(
                enabled = next.isNotEmpty(),
                onClick = {
                    // A day was added by hand, and there is another series for the same money: without
                    // this question the user would get that day twice.
                    val other = joinable.firstOrNull { it.headId !in joining }
                    if (monthly && other != null && pattern.days.size > initial.days.size + joining.size) asking = other
                    else finish(joining)
                },
            ) { Text(stringResource(R.string.repeat_done), color = if (next.isEmpty()) FinovaColors.Gray400 else FinovaColors.AccentText) }
        }
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(start = Spacing.S6, end = Spacing.S6, bottom = Spacing.S6),
            verticalArrangement = Arrangement.spacedBy(Spacing.S5),
        ) {
            Section(
                stringResource(R.string.repeat_section_every),
                if (monthly) null else stringResource(R.string.repeat_footer_week, weekday(date)),
            ) {
                Choice(listOf(stringResource(R.string.repeat_unit_weeks), stringResource(R.string.repeat_unit_months)), if (monthly) 1 else 0) { index ->
                    val unit = if (index == 0) RepeatPattern.Unit.Week else RepeatPattern.Unit.Month
                    if (unit != pattern.unit) {
                        pattern = pattern.copy(unit = unit, days = if (index == 1) listOf(RepeatDay.day(if (ofMonths) 1 else date.dayOfMonth)) else emptyList())
                        joining = emptySet()
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(pattern.everyText(), style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                    IconButton(onClick = { pattern = pattern.copy(every = pattern.every - 1) }, enabled = pattern.every > RepeatPattern.EVERY.first) {
                        Icon(Icons.Outlined.Remove, contentDescription = stringResource(R.string.repeat_every_less))
                    }
                    IconButton(onClick = { pattern = pattern.copy(every = pattern.every + 1) }, enabled = pattern.every < RepeatPattern.EVERY.last) {
                        Icon(Icons.Outlined.Add, contentDescription = stringResource(R.string.repeat_every_more))
                    }
                }
            }

            if (monthly && !ofMonths) {
                Section(stringResource(R.string.repeat_section_days), stringResource(R.string.repeat_footer_days)) {
                    DayGrid(pattern.days) { day, on -> pick(if (on) pattern.days + day else pattern.days - day) }
                    SwitchRow(stringResource(R.string.repeat_last_workday_row), RepeatDay.LastWorkday in pattern.days) { on ->
                        pick(if (on) pattern.days + RepeatDay.LastWorkday else pattern.days - RepeatDay.LastWorkday)
                    }
                }
            }

            if (asksWorkday) {
                Section(stringResource(R.string.repeat_section_workday), stringResource(R.string.repeat_footer_workday)) {
                    BusinessDayRule.entries.forEach { option -> CheckRow(stringResource(option.label), option == rule) { rule = option } }
                }
            }

            Section(stringResource(R.string.repeat_section_end)) {
                Choice(listOf(stringResource(R.string.repeat_end_never), stringResource(R.string.repeat_end_date)), if (pattern.until == null) 0 else 1) { index ->
                    if (index == 0) pattern = pattern.copy(until = null)
                    else if (pattern.until == null) pattern = pattern.copy(until = maxOf(date, LocalDate.now()).plusYears(1))
                }
                pattern.until?.let { until ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(if (showsMonths) R.string.alloc_repeat_last_month else R.string.repeat_end_last), style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
                        TextButton(onClick = { pickingEnd = true }) { Text(if (showsMonths) YearMonth.from(until).label() else until.format(LocaleDates.numericDate()), color = FinovaColors.AccentText) }
                    }
                }
            }

            if (monthly && joinable.isNotEmpty()) {
                Section(stringResource(R.string.repeat_section_join), stringResource(R.string.repeat_footer_join)) {
                    joinable.forEach { other ->
                        SwitchRow(stringResource(R.string.repeat_join_row, other.day, other.count), other.headId in joining) { on ->
                            val day = RepeatDay.day(other.day)
                            if (on) {
                                joining = joining + other.headId
                                if (day !in pattern.days) pattern = pattern.copy(days = (pattern.days + day).sorted())
                            } else {
                                joining = joining - other.headId
                                if (pattern.days.size > 1) pattern = pattern.copy(days = pattern.days - day)
                            }
                        }
                    }
                }
            }

            Section(stringResource(if (showsMonths) R.string.alloc_repeat_next_months else R.string.repeat_section_preview)) {
                val dates = next.joinToString("\n") { if (showsMonths) YearMonth.from(it).label() else it.format(LocaleDates.numericDate()) }
                Text(
                    dates.ifEmpty { stringResource(if (ofMonths) R.string.alloc_repeat_none else R.string.repeat_preview_none) },
                    style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.padding(vertical = Spacing.S2),
                )
            }
        }
    }

    asking?.let { other ->
        AlertDialog(
            onDismissRequest = { asking = null },
            title = { Text(stringResource(R.string.repeat_join_ask_title)) },
            text = { Text(stringResource(R.string.repeat_join_ask_message, other.day)) },
            confirmButton = { TextButton(onClick = { finish(joining + other.headId) }) { Text(stringResource(R.string.repeat_join_ask_yes)) } },
            dismissButton = {
                Row {
                    TextButton(onClick = { asking = null }) { Text(stringResource(R.string.alert_cancel)) }
                    TextButton(onClick = { finish(joining) }) { Text(stringResource(R.string.repeat_join_ask_no)) }
                }
            },
        )
    }

    if (pickingEnd) {
        fun millis(day: LocalDate) = day.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        val state = rememberDatePickerState(
            initialSelectedDateMillis = millis(pattern.until ?: date),
            selectableDates = object : SelectableDates {
                override fun isSelectableDate(utcTimeMillis: Long) = utcTimeMillis >= millis(date)
                override fun isSelectableYear(year: Int) = year >= date.year
            },
        )
        DatePickerDialog(
            onDismissRequest = { pickingEnd = false },
            confirmButton = {
                TextButton(onClick = {
                    state.selectedDateMillis?.let { pattern = pattern.copy(until = Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate()) }
                    pickingEnd = false
                }) { Text(stringResource(R.string.alert_ok)) }
            },
            dismissButton = { TextButton(onClick = { pickingEnd = false }) { Text(stringResource(R.string.alert_cancel)) } },
        ) { DatePicker(state = state) }
    }
}

@Composable
private fun Section(title: String, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
        Text(title, style = FinovaType.TextSMBold, color = FinovaColors.Gray600)
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(CornerRadius.ExtraLarge))
                .background(FinovaColors.Gray200)
                .padding(horizontal = Spacing.S4, vertical = Spacing.S2),
            content = content,
        )
        if (footer != null) Text(footer, style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Choice(titles: List<String>, selected: Int, onSelect: (Int) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(vertical = Spacing.S1)) {
        titles.forEachIndexed { index, title ->
            SegmentedButton(
                selected = index == selected,
                onClick = { onSelect(index) },
                shape = SegmentedButtonDefaults.itemShape(index, titles.size),
                colors = SegmentedButtonDefaults.colors(
                    activeContainerColor = FinovaColors.AccentFill,
                    activeContentColor = FinovaColors.TextOnColor,
                    activeBorderColor = FinovaColors.Gray300,
                    inactiveContainerColor = FinovaColors.Gray200,
                    inactiveContentColor = FinovaColors.Gray700,
                    inactiveBorderColor = FinovaColors.Gray300,
                ),
                icon = {},
            ) { Text(title, style = FinovaType.TextSM) }
        }
    }
}

@Composable
private fun CheckRow(title: String, on: Boolean, onSelect: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .selectable(selected = on, role = Role.RadioButton, onClick = onSelect),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
        if (on) Icon(Icons.Outlined.Check, contentDescription = null, tint = FinovaColors.MainMagenta)
    }
}

@Composable
private fun SwitchRow(title: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .toggleable(value = on, role = Role.Switch, onValueChange = onChange),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
    ) {
        Text(title, style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
        Switch(checked = on, onCheckedChange = null, colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta))
    }
}

/** The days 1 to 31, seven in a row like a calendar. Several can be on. */
@Composable
private fun DayGrid(selected: List<RepeatDay>, onChange: (RepeatDay, Boolean) -> Unit) {
    Column(Modifier.padding(vertical = Spacing.S2), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
        (1..31).chunked(7).forEach { week ->
            Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S1)) {
                week.forEach { number ->
                    val day = RepeatDay.day(number)
                    val on = day in selected
                    Box(
                        Modifier
                            .weight(1f)
                            .heightIn(min = 44.dp)
                            .clip(RoundedCornerShape(CornerRadius.Large))
                            .background(if (on) FinovaColors.AccentFill else FinovaColors.Gray200)
                            .toggleable(value = on, role = Role.Checkbox) { onChange(day, it) },
                        contentAlignment = Alignment.Center,
                    ) { Text(number.toString(), style = FinovaType.TextSM, color = if (on) FinovaColors.TextOnColor else FinovaColors.Gray700) }
                }
                repeat(7 - week.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}
