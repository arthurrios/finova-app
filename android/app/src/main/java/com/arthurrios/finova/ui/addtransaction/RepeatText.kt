package com.arthurrios.finova.ui.addtransaction

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.RepeatRule
import com.arthurrios.finova.domain.time.BusinessDayAdjuster
import com.arthurrios.finova.ui.budget.label
import com.arthurrios.finova.ui.format.LocaleDates
import java.time.LocalDate
import java.time.YearMonth
import java.time.format.TextStyle
import java.util.Locale

/* A repeat in words: "Every month · day 15 and last workday · until 12/31/2027". Port of iOS RepeatText.swift. */

@Composable
fun RepeatDay.title(): String =
    if (isLastWorkday) stringResource(R.string.repeat_last_workday) else stringResource(R.string.repeat_day, number)

/** "Day 15", to start a button's text. */
@Composable
fun RepeatDay.capitalTitle(): String = title().replaceFirstChar { it.titlecase() }

@Composable
fun RepeatPattern.everyText(): String = when (unit) {
    RepeatPattern.Unit.Week -> if (every == 1) stringResource(R.string.repeat_every_week) else stringResource(R.string.repeat_every_weeks, every)
    RepeatPattern.Unit.Month -> if (every == 1) stringResource(R.string.repeat_every_month) else stringResource(R.string.repeat_every_months, every)
}

/** [date] gives a weekly repeat its weekday. */
@Composable
fun RepeatPattern.summary(date: LocalDate): String {
    val parts = mutableListOf(everyText())
    if (unit == RepeatPattern.Unit.Week) parts += weekday(date) else if (days.isNotEmpty()) parts += list(days)
    until?.let { parts += stringResource(R.string.repeat_until, it.format(LocaleDates.numericDate())) }
    return parts.joinToString(" · ")
}

/** The same for an allocation. By month it has no day. */
@Composable
fun RepeatPattern.allocationSummary(date: LocalDate): String {
    if (unit == RepeatPattern.Unit.Week) return summary(date)
    val end = until?.let { stringResource(R.string.repeat_until, YearMonth.from(it).label()) }
    return listOfNotNull(everyText(), end).joinToString(" · ")
}

fun weekday(date: LocalDate): String = date.dayOfWeek.getDisplayName(TextStyle.FULL, Locale.getDefault())

@Composable
private fun list(days: List<RepeatDay>): String {
    val numbers = days.filter { !it.isLastWorkday }.map { it.number }
    val words = mutableListOf<String>()
    if (numbers.size == 1) words += stringResource(R.string.repeat_day, numbers[0])
    if (numbers.size > 1) words += stringResource(R.string.repeat_days, join(numbers.map { it.toString() }))
    if (RepeatDay.LastWorkday in days) words += stringResource(R.string.repeat_last_workday)
    return join(words)
}

@Composable
private fun join(words: List<String>): String =
    if (words.size < 2) words.firstOrNull().orEmpty()
    else words.dropLast(1).joinToString(", ") + " " + stringResource(R.string.repeat_and) + " " + words.last()

/** The next dates from [date] on, as they will be saved: a day on a weekend moves as [rule] says. */
fun RepeatPattern.nextDates(date: LocalDate, rule: BusinessDayRule = BusinessDayRule.Exact): List<LocalDate> =
    RepeatRule("preview", this, date).occurrences(date, date.plusYears(4)).take(3)
        .map { if (it.isLastWorkday) it.landing else BusinessDayAdjuster.adjust(it.day, rule) }

/** The first day of this repeat on or after [date]: where it starts. Null when it has none. */
fun RepeatPattern.firstDate(date: LocalDate): LocalDate? = nextDates(date).firstOrNull()

/** The date field went from day [old] to day [new]: that day of the repeat goes with it. */
fun RepeatPattern.movingDay(old: Int, new: Int): RepeatPattern {
    val from = RepeatDay.day(old)
    val to = RepeatDay.day(new)
    if (unit != RepeatPattern.Unit.Month || from !in days || to in days) return this
    return copy(days = (days - from + to).sorted())
}
