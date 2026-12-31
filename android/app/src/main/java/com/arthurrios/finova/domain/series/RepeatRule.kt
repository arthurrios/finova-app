package com.arthurrios.finova.domain.series

import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.time.BusinessDayAdjuster
import java.time.LocalDate
import java.time.YearMonth

/*
 * How a transaction repeats: every N weeks or months, on which days, until when. Pure. The same
 * rules, text and uuids as iOS `RepeatRule.swift`: both apps read and write the same rows.
 */

/** A day of the month a transaction repeats on: 1 to 31, or the last day not on a weekend. */
@JvmInline
value class RepeatDay private constructor(val number: Int) : Comparable<RepeatDay> {
    val isLastWorkday: Boolean get() = number == 32
    val token: String get() = if (isLastWorkday) "W" else number.toString()

    override fun compareTo(other: RepeatDay): Int = number.compareTo(other.number)

    companion object {
        /** No holidays, only weekends (`BusinessDayAdjuster`). */
        val LastWorkday = RepeatDay(32)

        /** In a shorter month it is that month's last day. */
        fun day(number: Int): RepeatDay {
            require(number in 1..31) { "No day $number" }
            return RepeatDay(number)
        }

        fun parse(token: String): RepeatDay? =
            if (token == "W") LastWorkday else token.toIntOrNull()?.takeIf { it in 1..31 }?.let(::RepeatDay)
    }
}

/** What the user picks in the form. */
data class RepeatPattern(
    val unit: Unit = Unit.Month,
    val every: Int = 1,
    /** Months only, sorted. Empty for weeks: the weekday is the one of the first date. */
    val days: List<RepeatDay> = emptyList(),
    /** The last day a row may fall on. Null: no end. */
    val until: LocalDate? = null,
) {
    enum class Unit(val key: Char) { Week('w'), Month('m') }

    /** Every month, one plain day, no end: the repeat Nituva always had. It needs no rule on its rows. */
    fun isPlainMonthly(date: LocalDate): Boolean =
        unit == Unit.Month && every == 1 && until == null && days == listOf(RepeatDay.day(date.dayOfMonth))

    companion object {
        val EVERY = 1..12
    }
}

/**
 * The rule every row of a repeat carries (`transactions.repeat_rule`, synced as text).
 *
 * A repeat with several days is several series ("lanes"), one per day, that share [group]. So each
 * series still has at most one row per month. Their first rows have `is_recurring = 0`: older
 * versions, which do not know the rule, then never add months to them by themselves.
 *
 * When the user changes the repeat, the later rows get the new rule and the earlier ones keep the
 * old rule, which then ends. Both have the same [group], so "all" still means all.
 *
 * Text: `1|group|m2|15,W|20270115|20271231|15` = version, group, unit + interval, days, first day,
 * last day (may be empty), lane.
 */
data class RepeatRule(
    val group: String,
    val pattern: RepeatPattern,
    val from: LocalDate,
    /** Months: the token of the row's day. Weeks: the number of the row inside its month. */
    val lane: String = "",
) {
    val text: String
        get() = listOf(
            "1", group, "${pattern.unit.key}${pattern.every}", pattern.days.joinToString(",") { it.token },
            number(from), pattern.until?.let(::number).orEmpty(), lane,
        ).joinToString("|")

    /** [day] is the day before any weekend shift. For the last workday it is the month's last day. */
    data class Occurrence(val day: LocalDate, val lane: String) {
        val isLastWorkday: Boolean get() = lane == RepeatDay.LastWorkday.token
        val slot: YearMonth get() = YearMonth.from(day)
        /** Where it is shown: the last workday itself. */
        val landing: LocalDate get() = if (isLastWorkday) lastWorkday(day) else day
    }

    /** The days of this repeat from [first] through [last], in order. */
    fun occurrences(first: LocalDate, last: LocalDate): List<Occurrence> {
        val low = maxOf(first, from)
        val high = pattern.until?.let { minOf(last, it) } ?: last
        if (low > high) return emptyList()
        val result = mutableListOf<Occurrence>()
        when (pattern.unit) {
            RepeatPattern.Unit.Week -> {
                val step = 7 * pattern.every
                for (index in 0 until 5_000) {
                    val day = from.plusDays(step.toLong() * index)
                    if (day > high) break
                    // Two rows of one lane are never in one month: they are `step` days apart.
                    if (day >= low) result += Occurrence(day, ((day.dayOfMonth - 1) / step).toString())
                }
            }
            RepeatPattern.Unit.Month -> {
                var month = YearMonth.from(from)
                for (step in 0 until 1_200) {
                    if (month.atDay(1) > high) break
                    for (picked in pattern.days) {
                        val day = if (picked.isLastWorkday) month.atEndOfMonth() else month.atDay(minOf(picked.number, month.lengthOfMonth()))
                        val next = Occurrence(day, picked.token)
                        if (next.landing in low..high) result += next
                    }
                    month = month.plusMonths(pattern.every.toLong())
                }
                result.sortWith(compareBy({ it.day }, { it.lane }))
            }
        }
        return result
    }

    companion object {
        /** Null for a rule this version can not read. Such rows are then left as they are. */
        fun parse(text: String?): RepeatRule? {
            val parts = text?.split("|") ?: return null
            if (parts.size != 7 || parts[0] != "1" || parts[1].isEmpty()) return null
            val unit = RepeatPattern.Unit.entries.firstOrNull { it.key == parts[2].firstOrNull() } ?: return null
            val every = parts[2].drop(1).toIntOrNull()?.takeIf { it >= 1 } ?: return null
            val days = parts[3].split(",").filter { it.isNotEmpty() }.map { RepeatDay.parse(it) ?: return null }
            if (unit == RepeatPattern.Unit.Month && days.isEmpty()) return null
            val from = date(parts[4]) ?: return null
            val until = if (parts[5].isEmpty()) null else date(parts[5]) ?: return null
            return RepeatRule(parts[1], RepeatPattern(unit, every, days, until), from, parts[6])
        }

        /** yyyymmdd. */
        fun number(day: LocalDate): String = (day.year * 10_000 + day.monthValue * 100 + day.dayOfMonth).toString()

        private fun date(text: String): LocalDate? {
            val number = text.toIntOrNull() ?: return null
            return runCatching { LocalDate.of(number / 10_000, number / 100 % 100, number % 100) }.getOrNull()
        }

        fun lastWorkday(monthEnd: LocalDate): LocalDate = BusinessDayAdjuster.adjust(monthEnd, BusinessDayRule.PreviousBusinessDay)

        /**
         * Seconds after noon in the time a row is sent with. Each day of a repeat gets its own, so two
         * that land on one date (the 30th and the 31st, in February) are not equal: the iPhone's
         * duplicate clean-up removes rows with the same name, amount and exact time.
         */
        fun wireSeconds(text: String?): Long {
            val lane = parse(text)?.lane ?: return 0
            return if (lane == RepeatDay.LastWorkday.token) 32 else lane.toLongOrNull() ?: 0
        }
    }
}
