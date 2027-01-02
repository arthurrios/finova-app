package com.arthurrios.finova.ui.dashboard

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.ui.format.LocaleDates
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.Duration
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.temporal.ChronoUnit

/** How a month's transactions are listed. One choice for every list, kept on this phone. */
enum class ListOrder { ComingUp, ByDate }

/**
 * A month's rows in [order], always one list; [rows] come newest first. Coming up: what is after
 * [today], the soonest first, then today and back.
 */
fun monthRows(rows: List<TransactionRowUi>, order: ListOrder, today: LocalDate): List<TransactionRowUi> {
    if (order == ListOrder.ByDate) return rows
    val (next, done) = rows.partition { it.date > today }
    return next.reversed() + done
}

/** With fewer than two rows to come, both orders are the same: no button. */
fun hasListOrders(rows: List<TransactionRowUi>, today: LocalDate): Boolean = rows.count { it.date > today } >= 2

/** When a row is, seen from today. Calendar days, not hours. */
sealed interface RowDay {
    data object Today : RowDay
    data object Tomorrow : RowDay
    data object Yesterday : RowDay
    data class InDays(val days: Int) : RowDay
    data object Date : RowDay

    companion object {
        private const val LAST_COUNTED_DAY = 6

        fun of(date: LocalDate, today: LocalDate): RowDay = when (val days = ChronoUnit.DAYS.between(today, date)) {
            0L -> Today
            1L -> Tomorrow
            -1L -> Yesterday
            in 2L..LAST_COUNTED_DAY -> InDays(days.toInt())
            else -> Date
        }
    }
}

/** What a row can say about its day, the longest text first, and what the screen reader says. */
internal class DayWords(val texts: List<String>, val spoken: String)

@Composable
internal fun dayWords(date: LocalDate, today: LocalDate, isStatement: Boolean): DayWords {
    val plain = LocaleDates.shortDay(date)
    val word = when (val day = RowDay.of(date, today)) {
        RowDay.Today -> stringResource(R.string.row_day_today)
        RowDay.Tomorrow -> stringResource(R.string.row_day_tomorrow)
        RowDay.Yesterday -> stringResource(R.string.row_day_yesterday)
        is RowDay.InDays -> stringResource(R.string.row_day_in_days, day.days)
        RowDay.Date -> return DayWords(listOf(plain), plain)
    }
    // A statement has its count after the day, so it leaves the day's number out.
    val withNumber = "$word · ${date.dayOfMonth}".takeIf { RowDay.of(date, today) is RowDay.InDays && !isStatement }
    return DayWords(listOfNotNull(withNumber, word, plain), "$word, $plain")
}

@Composable
internal fun rememberListOrder(): ListOrder {
    val first by LocalContext.current.appContainer.settings.comingUpFirst.collectAsStateWithLifecycle()
    return if (first) ListOrder.ComingUp else ListOrder.ByDate
}

/** Today, also after midnight and when the app is opened again on another day. */
@Composable
internal fun rememberToday(): LocalDate {
    var today by remember { mutableStateOf(LocalDate.now()) }
    LifecycleResumeEffect(Unit) {
        today = LocalDate.now()
        onPauseOrDispose { }
    }
    LaunchedEffect(today) {
        val now = LocalDateTime.now()
        kotlinx.coroutines.delay(Duration.between(now, today.plusDays(1).atStartOfDay()).toMillis().coerceAtLeast(0) + 500)
        today = LocalDate.now()
    }
    return today
}

/**
 * The button in the list's header: the order now, and one tap for the other one. Its words show only
 * when they fit whole; the title and the count always come first.
 */
@Composable
internal fun ListOrderButton(order: ListOrder) {
    val settings = LocalContext.current.appContainer.settings
    ListOrderButton(order) { settings.setComingUpFirst(order != ListOrder.ComingUp) }
}

@Composable
internal fun ListOrderButton(order: ListOrder, onToggle: () -> Unit) {
    val isComingUp = order == ListOrder.ComingUp
    val name = stringResource(if (isComingUp) R.string.list_order_next else R.string.list_order_date)
    val spoken = stringResource(R.string.list_order_spoken, name)
    val action = stringResource(if (isComingUp) R.string.list_order_show_date else R.string.list_order_show_next)
    Row(
        Modifier
            .clip(CircleShape)
            .clickable(onClick = onToggle)
            .defaultMinSize(minWidth = 44.dp, minHeight = 44.dp)
            .clearAndSetSemantics {
                contentDescription = spoken
                role = Role.Button
                onClick(action) { onToggle(); true }
            }
            .padding(horizontal = Spacing.S3),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
    ) {
        Icon(
            if (isComingUp) Icons.Outlined.Schedule else Icons.Outlined.ArrowDownward,
            contentDescription = null, tint = FinovaColors.Gray600, modifier = Modifier.size(18.dp),
        )
        Text(
            name, style = FinovaType.TextXS, color = FinovaColors.Gray600, maxLines = 1, softWrap = false,
            modifier = WholeOrNothing.padding(start = Spacing.S1),
        )
    }
}
