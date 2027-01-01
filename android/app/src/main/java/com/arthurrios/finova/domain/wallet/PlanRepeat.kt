package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationRepeats
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import java.time.LocalDate
import java.time.YearMonth

/** Which months an amount set in the split form is for: the form's "Repeat". */
sealed interface PlanRepeat {
    /** Only the month on screen. */
    data object Once : PlanRepeat

    /** From the month on screen, by [pattern]. [start]: the first date of a weekly one. */
    data class From(val pattern: RepeatPattern, val start: LocalDate) : PlanRepeat

    companion object {
        private fun months(every: Int) = RepeatPattern(every = every, days = listOf(RepeatDay.day(1)))
        fun every(months: Int, month: YearMonth) = From(months(months), month.atDay(1))

        /** What the form offers, besides the repeat an amount already has. */
        val EVERY = listOf(1, 2, 3, 6, 12)

        /** "Every month" and the like: how many months. Null for any other repeat. */
        fun every(repeat: PlanRepeat): Int? = (repeat as? From)?.pattern?.takeIf { it == months(it.every) }?.every

        /** The repeat a stored row has in its month: [repeats] when it is part of a plain "every month". */
        fun of(row: AllocationRow?, repeats: Boolean, month: YearMonth): PlanRepeat = when {
            row?.repeat != null -> {
                val pattern = AllocationRepeats.shownPattern(row)
                if (pattern == months(pattern.every)) every(pattern.every, month) else From(pattern, AllocationRepeats.shownStart(row))
            }
            repeats -> every(1, month)
            else -> Once
        }
    }
}
