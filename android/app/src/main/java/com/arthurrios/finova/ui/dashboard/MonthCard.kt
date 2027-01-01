package com.arthurrios.finova.ui.dashboard

import com.arthurrios.finova.domain.coachmarks.CoachMarkEvent
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.LocalCoachMarks
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.filled.PieChart
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.automirrored.filled.ShowChart
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.LocalMinimumInteractiveComponentSize
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringArrayResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.components.FinovaOutlinedButton
import com.arthurrios.finova.ui.format.Money
import com.arthurrios.finova.ui.theme.CornerRadius as FinovaCorners
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import com.arthurrios.finova.ui.format.localizedDayOfMonth

/**
 * The dark card at the top of each month. Port of MonthBudgetCard.swift: the balance for the
 * chosen day, a day slider, used vs. limit, and a status bar along the bottom edge.
 *
 * [balanceForDay] answers what the balance is on a given day of this month; the slider asks it
 * as the user drags.
 */
@Composable
fun MonthCard(
    page: MonthPageUi,
    currencyCode: String,
    valuesHidden: Boolean,
    balanceForDay: (Int) -> Long,
    onToggleValues: () -> Unit,
    onAdjustBalance: () -> Unit,
    onBudgetView: () -> Unit,
    onSettings: () -> Unit,
    onDefineBudget: () -> Unit,
    modifier: Modifier = Modifier,
    /** False in a group for everyone but its owner: the button and the long press go (iOS `canAdjustBalance`). */
    canAdjustBalance: Boolean = true,
    onHistory: () -> Unit = {},
    /** Set while a search or filter is on: the card shows the shown rows' total instead. */
    filteredTotal: Long? = null,
    /** The total is a search's: only its rows until today, in every month. */
    isSearchTotal: Boolean = false,
    /** The daily balance chart takes the slider's place (one choice for every month, kept). */
    showsChart: Boolean = false,
    onToggleChart: () -> Unit = {},
    /** End-of-day balances of the month for the chart; index 0 is day 1. */
    dailyBalances: () -> List<Long> = { emptyList() },
    /** Set on "All wallets". */
    all: AllWalletsCard? = null,
) {
    fun money(cents: Long, isConverted: Boolean?) = (if (isConverted == true) "≈ " else "") + Money.formatMasked(cents, currencyCode, valuesHidden)
    val daysInMonth = page.month.lengthOfMonth()
    val today = java.time.LocalDate.now().dayOfMonth
    // Current month opens on today; every other month on its last day, like iOS.
    val startDay = if (page.isCurrentMonth) today else daysInMonth
    var selectedDay by remember(page.month) { mutableStateOf(startDay) }
    val monthNames = stringArrayResource(R.array.month_short)
    val coachMarks = LocalCoachMarks.current
    // A family member's card always has a big number, and a balance only when the owner lets them see it.
    val kind = page.family?.card?.kind
    val hasHeadline = kind != null || page.hasBudget
    val canAdjust = canAdjustBalance && kind == null
    val showsBalance = kind == null || kind == com.arthurrios.finova.domain.groups.FamilyCard.Kind.BALANCE

    Box(
        modifier = modifier
            .coachMarkTarget(CoachMarkTarget.DashboardMonthCard)
            .fillMaxWidth()
            .clip(RoundedCornerShape(FinovaCorners.ExtraLarge))
            .background(CardGradient)
            .border(1.dp, FinovaColors.CardEdge, RoundedCornerShape(FinovaCorners.ExtraLarge)),
    ) {
        Column(
            modifier = Modifier.padding(
                start = Spacing.S6, end = Spacing.S6, top = Spacing.S6, bottom = Spacing.S7,
            ),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = monthNames[page.month.monthValue - 1].uppercase(),
                    style = FinovaType.TitleSM,
                    color = FinovaColors.OnDark.Text,
                )
                Spacer(Modifier.width(Spacing.S2))
                Text(text = "/ ${page.month.year}", style = FinovaType.TitleXS, color = FinovaColors.OnDark.Secondary)
                Spacer(Modifier.weight(1f))
                if (!hasHeadline) {
                    HideValuesButton(valuesHidden, onToggleValues)
                    Spacer(Modifier.width(Spacing.S2))
                } else if (showsBalance) {
                    // Swaps the day slider for the daily balance chart. Only a month with a budget
                    // has a slider to swap.
                    CompactIconButton(onClick = onToggleChart, size = Spacing.S6) {
                        Icon(
                            imageVector = if (showsChart) Icons.Filled.Tune else Icons.AutoMirrored.Filled.ShowChart,
                            contentDescription = stringResource(
                                if (showsChart) R.string.month_card_chart_toggle_show_slider else R.string.month_card_chart_toggle_show_chart,
                            ),
                            tint = FinovaColors.OnDark.Text,
                            modifier = Modifier.size(Spacing.S6),
                        )
                    }
                    Spacer(Modifier.width(Spacing.S3))
                }
                if (page.family?.isEmpty != true) CompactIconButton(onClick = onBudgetView, size = Spacing.S6, modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardBudgetToggle)) {
                    Icon(
                        imageVector = Icons.Filled.PieChart,
                        contentDescription = stringResource(R.string.month_card_budget_view),
                        tint = FinovaColors.OnDark.Text,
                        // Same box as the gear; the Material glyph has its own padding inside.
                        modifier = Modifier.size(Spacing.S6),
                    )
                }
                // The group's history and budgets are not for someone who sees a part of it.
                if (kind == null) {
                Spacer(Modifier.width(Spacing.S3))
                // Opens the whole-month budget history with this month selected (iOS 1.6.0).
                CompactIconButton(onClick = onHistory, size = Spacing.S6, modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardHistory)) {
                    Icon(
                        imageVector = Icons.Outlined.BarChart,
                        contentDescription = stringResource(R.string.history_a11y_open),
                        tint = FinovaColors.OnDark.Text,
                        modifier = Modifier.size(Spacing.S6),
                    )
                }
                Spacer(Modifier.width(Spacing.S3))
                CompactIconButton(onClick = onSettings, size = Spacing.S6, modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardConfig)) {
                    Icon(
                        painter = painterResource(R.drawable.ic_settings_icon),
                        contentDescription = stringResource(R.string.month_card_settings),
                        tint = FinovaColors.OnDark.Text,
                        modifier = Modifier.size(Spacing.S6),
                    )
                }
                }
            }
            Spacer(Modifier.height(Spacing.S4))
            HorizontalDivider(color = FinovaColors.OpaqueWhite)
            Spacer(Modifier.height(Spacing.S3))

            if (filteredTotal != null && !hasHeadline) {
                // No budget, so no balance row to borrow: the total takes the button's place.
                FilteredLabel(isSearchTotal)
                Spacer(Modifier.height(Spacing.S3))
                Text(
                    text = money(filteredTotal, all?.isFilterConverted),
                    style = FinovaType.TitleLG,
                    color = FinovaColors.OnDark.Text,
                )
            } else if (hasHeadline) {
                val balance = filteredTotal ?: if (showsBalance) balanceForDay(selectedDay) else page.family!!.card.headline
                if (filteredTotal != null) {
                    FilteredLabel(isSearchTotal)
                } else {
                    Text(
                        text = if (showsBalance) stringResource(R.string.month_card_balance_on_day, localizedDayOfMonth(selectedDay)) + all?.caption.orEmpty()
                        else stringResource(page.family!!.caption),
                        style = FinovaType.TextSM,
                        color = FinovaColors.OnDark.Secondary,
                    )
                }
                Spacer(Modifier.height(Spacing.S3))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val haptics = androidx.compose.ui.platform.LocalHapticFeedback.current
                    val adjustLabel = stringResource(R.string.month_card_adjust_balance)
                    Text(
                        text = money(balance, if (filteredTotal != null) all?.isFilterConverted else all?.isBalanceConverted),
                        style = FinovaType.TitleLG,
                        color = FinovaColors.OnDark.Text,
                        // Holding the balance adjusts it, as on iOS (the button next to it does too).
                        modifier = if (!canAdjust) Modifier.weight(1f) else Modifier
                            .weight(1f)
                            .pointerInput(onAdjustBalance) {
                                detectTapGestures(onLongPress = {
                                    haptics.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                                    onAdjustBalance()
                                })
                            }
                            .semantics { onLongClick(label = adjustLabel) { onAdjustBalance(); true } },
                    )
                    if (canAdjust) AdjustBalanceButton(onAdjustBalance)
                    HideValuesButton(valuesHidden, onToggleValues)
                }
                Spacer(Modifier.height(Spacing.S3))
                val onDay: (Int) -> Unit = {
                    selectedDay = it
                    coachMarks?.post(CoachMarkEvent.DashboardDayChanged)
                }
                if (!showsBalance) {
                    // No balance, so no day to pick.
                } else if (showsChart) {
                    // In the slider's own 40dp, so nothing on the card moves. Today and the last
                    // day take the card's own figures, so the dot sits on the number shown above.
                    val balances = remember(page, dailyBalances) {
                        dailyBalances().toMutableList().also { list ->
                            if (list.isEmpty()) return@also
                            val current = page.currentBalance
                            val final = page.finalBalance
                            if (page.isCurrentMonth && current != null && today in 1..list.size) list[today - 1] = current
                            else if (!page.isCurrentMonth && final != null) list[list.size - 1] = final
                        }
                    }
                    DailyBalanceChart(
                        balances = balances,
                        today = if (page.isCurrentMonth) today else 0,
                        isFutureMonth = !page.isCurrentMonth && !page.isPastMonth,
                        selectedDay = selectedDay,
                        onDayChange = onDay,
                        stateText = stringResource(R.string.month_card_balance_on_day, localizedDayOfMonth(selectedDay)),
                    )
                } else {
                    DaySlider(
                        day = selectedDay,
                        daysInMonth = daysInMonth,
                        todayInMonth = if (page.isCurrentMonth) today else null,
                        onDayChange = onDay,
                    )
                }
            } else {
                FinovaOutlinedButton(
                    text = stringResource(R.string.month_card_define_budget),
                    onClick = onDefineBudget,
                    modifier = Modifier.coachMarkTarget(CoachMarkTarget.DashboardDefineBudget),
                )
            }
            Spacer(Modifier.height(Spacing.S2))

            Row {
                Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2), modifier = Modifier.weight(1f)) {
                    Text(stringResource(R.string.month_card_used_budget), style = FinovaType.TextXS, color = FinovaColors.OnDark.Secondary)
                    Text(
                        money(page.usedValue, all?.isUsedConverted),
                        style = FinovaType.TextSM,
                        color = FinovaColors.OnDark.Text,
                    )
                }
                Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2), horizontalAlignment = Alignment.End) {
                    Text(stringResource(if (kind == null || page.family.seesEverything || kind == com.arthurrios.finova.domain.groups.FamilyCard.Kind.GROUP_LIMIT) R.string.month_card_limit_budget else R.string.family_card_limit), style = FinovaType.TextXS, color = FinovaColors.OnDark.Secondary)
                    if (page.hasBudget) {
                        Text(
                            money(page.budgetLimit ?: 0, all?.isLimitConverted),
                            style = FinovaType.TextSM,
                            color = FinovaColors.OnDark.Text,
                        )
                    } else {
                        Image(painterResource(R.drawable.ic_infinity), contentDescription = null, modifier = Modifier.size(20.dp))
                    }
                }
            }
        }
        if (page.hasBudget) {
            BudgetStatusBar(
                used = page.usedValue,
                limit = page.budgetLimit ?: 0,
                modifier = Modifier.align(Alignment.BottomCenter),
            )
        }
    }
}

/** What the month card says more on "All wallets": what it counts, and which sums are converted ("≈"). */
data class AllWalletsCard(
    /** " · all wallets · without US$", after the day. */
    val caption: String = "",
    val isBalanceConverted: Boolean = false,
    val isUsedConverted: Boolean = false,
    val isLimitConverted: Boolean = false,
    val isFilterConverted: Boolean = false,
)

/** MonthBudgetCard's filtered indicator: a small magenta filter badge and "Filtered total". */
@Composable
private fun FilteredLabel(isSearch: Boolean) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(20.dp).background(FinovaColors.MainMagenta, RoundedCornerShape(4.dp)),
        ) {
            Icon(
                painterResource(R.drawable.ic_filter),
                contentDescription = null,
                tint = FinovaColors.OnDark.Text,
                modifier = Modifier.size(12.dp),
            )
        }
        Spacer(Modifier.width(Spacing.S2))
        Text(stringResource(if (isSearch) R.string.search_total else R.string.filter_result_label), style = FinovaType.TextSM, color = FinovaColors.OnDark.Magenta)
    }
}

/** The bar along the card's bottom edge: magenta under 75%, amber from 75%, red over the limit. */
@Composable
internal fun BudgetStatusBar(used: Long, limit: Long, modifier: Modifier = Modifier) {
    val fraction = if (limit > 0) used.toFloat() / limit else 0f
    val color = when {
        fraction > 1f -> FinovaColors.OnDark.Red
        fraction >= 0.75f -> FinovaColors.OnDark.Amber
        else -> FinovaColors.OnDark.Magenta
    }
    val progress by animateFloatAsState(fraction.coerceIn(0f, 1f), label = "budget")
    LinearProgressIndicator(
        progress = { progress },
        color = color,
        trackColor = FinovaColors.OnDark.Track,
        strokeCap = StrokeCap.Round,
        gapSize = 0.dp,
        drawStopIndicator = {},
        modifier = modifier.fillMaxWidth().height(8.dp),
    )
}

/**
 * Picks the day whose balance the card shows. It is the Material 3 slider (native drag and
 * accessibility) drawn like the iOS DaySlider: a 4dp track, a round white thumb with a soft
 * shadow, a small tick per day, and a tall white tick on today in the current month.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DaySlider(
    day: Int,
    daysInMonth: Int,
    todayInMonth: Int?,
    onDayChange: (Int) -> Unit,
    onChangeFinished: (() -> Unit)? = null,
    stateText: String? = null,
) {
    Slider(
        value = day.toFloat(),
        onValueChange = { onDayChange(it.roundToInt()) },
        onValueChangeFinished = onChangeFinished,
        valueRange = 1f..daysInMonth.toFloat(),
        steps = (daysInMonth - 2).coerceAtLeast(0),
        thumb = {
            Box(
                Modifier
                    .size(24.dp)
                    .shadow(4.dp, CircleShape, ambientColor = Color.Black, spotColor = Color.Black)
                    .background(FinovaColors.OnDark.Text, CircleShape),
            )
        },
        track = { sliderState ->
            DaySliderTrack(
                fraction = (sliderState.value - 1f) / (daysInMonth - 1).coerceAtLeast(1),
                selectedDay = day,
                daysInMonth = daysInMonth,
                todayInMonth = todayInMonth,
            )
        },
        modifier = Modifier.fillMaxWidth().height(40.dp)
            .then(if (stateText != null) Modifier.semantics { stateDescription = stateText } else Modifier),
    )
}

@Composable
private fun DaySliderTrack(fraction: Float, selectedDay: Int, daysInMonth: Int, todayInMonth: Int?) {
    Canvas(Modifier.fillMaxWidth().height(16.dp)) {
        val trackHeight = 4.dp.toPx()
        val y = size.height / 2
        val radius = CornerRadius(trackHeight / 2)
        drawRoundRect(
            color = FinovaColors.OnDark.Track,
            topLeft = Offset(0f, y - trackHeight / 2),
            size = Size(size.width, trackHeight),
            cornerRadius = radius,
        )
        drawRoundRect(
            color = FinovaColors.OnDark.Magenta,
            topLeft = Offset(0f, y - trackHeight / 2),
            size = Size(size.width * fraction.coerceIn(0f, 1f), trackHeight),
            cornerRadius = radius,
        )
        val tickWidth = 2.dp.toPx()
        for (d in 1..daysInMonth) {
            val x = if (daysInMonth == 1) 0f else size.width * (d - 1) / (daysInMonth - 1)
            val (color, height) = when {
                d == selectedDay -> FinovaColors.OnDark.Magenta to 1.5.dp.toPx()
                d == todayInMonth -> FinovaColors.OnDark.Text to 16.dp.toPx()
                else -> FinovaColors.OnDark.Secondary.copy(alpha = 0.6f) to 1.dp.toPx()
            }
            drawRoundRect(
                color = color,
                topLeft = Offset(x - tickWidth / 2, y - height / 2),
                size = Size(tickWidth, height),
                cornerRadius = CornerRadius(tickWidth / 2),
            )
        }
    }
}

@Composable
private fun HideValuesButton(hidden: Boolean, onToggle: () -> Unit) {
    Box(Modifier.coachMarkTarget(CoachMarkTarget.DashboardHideValues)) {
        CompactIconButton(onClick = onToggle, size = HideValuesButtonSize) {
            Icon(
                painter = painterResource(if (hidden) R.drawable.ic_eye else R.drawable.ic_eye_closed),
                contentDescription = stringResource(
                    if (hidden) R.string.month_card_show_values else R.string.month_card_hide_values
                ),
                tint = FinovaColors.OnDark.Text,
                modifier = Modifier.size(24.dp),
            )
        }
    }
}

/** iOS opens a menu from this button; so does Android. */
@Composable
private fun AdjustBalanceButton(onAdjust: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        CompactIconButton(onClick = { open = true }, size = HideValuesButtonSize) {
            Icon(
                imageVector = Icons.Outlined.Edit,
                contentDescription = stringResource(R.string.month_card_adjust_balance),
                tint = FinovaColors.OnDark.Text,
            )
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = FinovaColors.SheetSurface) {
            Text(
                text = stringResource(R.string.month_card_balance_menu_title),
                style = FinovaType.TextXS,
                color = FinovaColors.Gray500,
                modifier = Modifier.padding(horizontal = Spacing.S4, vertical = Spacing.S2),
            )
            DropdownMenuItem(
                text = { Text(stringResource(R.string.month_card_adjust_balance)) },
                leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                onClick = {
                    open = false
                    onAdjust()
                },
            )
        }
    }
}

/** Metrics.hideValuesButtonSize on iOS. */
private val HideValuesButtonSize = 36.dp

/**
 * An icon button at the iOS size. Material pads every icon button out to a 48dp touch area,
 * which made the card taller than on iOS; these keep the iOS footprint instead.
 */
@Composable
internal fun CompactIconButton(onClick: () -> Unit, size: Dp, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalMinimumInteractiveComponentSize provides Dp.Unspecified) {
        IconButton(onClick = onClick, modifier = modifier.size(size), content = content)
    }
}

/** Colors.gradientBlack on iOS. */
internal val CardGradient get() = Brush.horizontalGradient(listOf(FinovaColors.InverseSurface, FinovaColors.GradientBlackEnd))
