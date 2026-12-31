package com.arthurrios.finova.domain.series

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.time.SeriesMonths
import java.time.LocalDate
import java.time.YearMonth
import kotlin.math.abs

/*
 * Months that lost their series, and the old copies they leave next to a repeat made again.
 * Port of iOS `LooseSeriesLinker.swift`: rows of ONE space in, a plan out. Writes nothing.
 */

/** The rows of one space, and what this member may do with them. */
class LooseSeriesRows(
    val all: List<Transaction>,
    /** Incomes split across wallets. They can be linked, but the user deletes them by hand. */
    val splitIncomeIds: Set<Long> = emptySet(),
    /** First rows whose own month the user deleted: still stored so the series goes on, never shown. */
    val hiddenIds: Set<Long> = emptySet(),
    val mayEdit: (Long) -> Boolean = { true },
    val mayDelete: (Long) -> Boolean = { true },
) {
    val byId: Map<Long, Transaction> = all.associateBy { it.id }

    /** Wallet transfers and statement payments stay as they are. */
    fun blocked(row: Transaction): Boolean = row.isWalletTransfer || row.isStatementPayment || row.isCreditCardStatement || row.id in hiddenIds
}

private fun name(row: Transaction): String = row.title.trim().lowercase()

private fun sameItem(a: Transaction, b: Transaction): Boolean =
    name(a) == name(b) && a.category.key == b.category.key && a.type == b.type

private fun sameMoneySource(a: Transaction, b: Transaction): Boolean =
    a.creditCardId == b.creditCardId && a.foreign?.currency == b.foreign?.currency

private fun hasInstallmentMarks(row: Transaction): Boolean =
    row.hasInstallments || row.installmentNumber != null || row.totalInstallments != null

private fun day(row: Transaction): Int = row.unadjusted.dayOfMonth

/** The rows changed while the question was open. Nothing was written. */
class SeriesPlanChanged : Exception("The rows changed since the plan was made")

/**
 * Which rows would join into one series again. A loose month has no live parent, no repeat flag and
 * no installment number: an edit or a delete reaches that row alone. Nothing on the row says it was
 * a repeat, so this never runs by itself: the user opens one row and confirms.
 */
data class LooseSeriesPlan(
    /** The row the user opened. It becomes the first row of the series. */
    val headId: Long,
    /** The later months, in order. At most one per month. */
    val memberIds: List<Long>,
    val firstMonth: YearMonth,
    val lastMonth: YearMonth,
    /** Matching rows left alone, because their month is already taken in this plan. */
    val extraCopies: Int,
    /** Months the series would gain if it repeats again. */
    val monthsToAdd: Int,
    /** Another series with the same name already holds some of these months. */
    val overlap: Overlap,
) {
    enum class Overlap {
        None,
        /** On another day of the month: a salary paid twice a month, or an old copy. The user picks. */
        OtherDay,
        /** On the same day: repeating this one too would show the transaction twice. Only linking. */
        SameDay,
    }

    /** Rows in the series, the opened one included. */
    val count: Int get() = memberIds.size + 1

    companion object {
        fun make(headId: Long, rows: LooseSeriesRows, today: LocalDate): LooseSeriesPlan? {
            val headsWithChildren = rows.all.mapNotNull { r -> r.parentTransactionId?.takeIf { it != r.id } }.toSet()
            fun isLoose(row: Transaction) = !rows.blocked(row) && row.id !in headsWithChildren && !row.isRecurring &&
                !hasInstallmentMarks(row) && (row.parentTransactionId == null || row.parentTransactionId !in rows.byId)

            val head = rows.byId[headId]?.takeIf { isLoose(it) && rows.mayEdit(headId) } ?: return null
            val headDay = day(head)

            // A row that still points at a missing first row belongs with the rows that point there
            // too, or with rows on its own day. Without this, a second salary on another day of the
            // month would lend its months to the first one.
            fun belongs(row: Transaction): Boolean {
                val dead = row.parentTransactionId ?: return true
                return dead == head.parentTransactionId || day(row) == headDay
            }

            // The amount and the day may differ: prices change, and old rows carry a day that a weekend moved.
            val matches = rows.all.filter {
                it.id != headId && isLoose(it) && sameItem(it, head) && belongs(it) && sameMoneySource(it, head) &&
                    it.slot >= head.slot && rows.mayEdit(it.id)
            }.sortedWith(compareBy({ it.slot }, { day(it) != headDay }, { it.amount != head.amount }, { it.id }))

            // One row per month, by slot AND by date: a second row of a series in one month is a duplicate.
            val slots = mutableSetOf(head.slot)
            val dateMonths = mutableSetOf(YearMonth.from(head.date))
            val members = mutableListOf<Transaction>()
            for (row in matches) {
                val month = YearMonth.from(row.date)
                if (row.slot in slots || month in dateMonths) continue
                slots += row.slot
                dateMonths += month
                members += row
            }
            // Only a group that reaches into the future is a lost repeat. Past one-off rows that share
            // a name (rides, meals) are not.
            val last = members.lastOrNull()?.takeIf { it.slot > YearMonth.from(today) } ?: return null

            val joined = members.map { it.id }.toSet() + headId
            val others = rows.all.filter { it.id !in joined && it.mode == TransactionMode.Recurring && sameItem(it, head) }
            // The day rule month generation uses: a row on the same day blocks that month, any other does not.
            val sameDayMonths = others.filter { day(rows.byId[SeriesRules.seriesId(it)] ?: it) == headDay }.map { it.slot }.toSet()
            val overlap = when {
                slots.any { it in sameDayMonths } -> Overlap.SameDay
                others.any { it.slot in slots } -> Overlap.OtherDay
                else -> Overlap.None
            }
            return LooseSeriesPlan(
                headId = headId,
                memberIds = members.map { it.id },
                firstMonth = head.slot,
                lastMonth = last.slot,
                extraCopies = matches.size - members.size,
                monthsToAdd = SeriesMonths.seriesMonths(head.slot, null, YearMonth.from(today)).count { it !in slots && it !in sameDayMonths },
                overlap = overlap,
            )
        }
    }
}

/**
 * The old copies of a series that repeats: old months lost their series, the user made the repeat
 * again, and now both show in the same months.
 */
data class OldCopiesPlan(
    /** A row of the series that stays. */
    val openedId: Long,
    /** The copies to delete, in order. At most one for each row of the series. */
    val ids: List<Long>,
    val firstMonth: YearMonth,
    val lastMonth: YearMonth,
    /** Copies with another amount than the series has in that month, with the row of the series. */
    val otherAmounts: List<OtherAmount>,
    /** More copies in the same months. They stay: two rows of one name in a month can both be real. */
    val extraCopies: Int,
) {
    data class OtherAmount(val copyId: Long, val rowId: Long)

    /** The series rows that take the amount of their copy ("Keep the old amounts"), typed final value included. */
    fun rowsWithOldAmounts(rows: List<Transaction>): List<Transaction> {
        val byId = rows.associateBy { it.id }
        return otherAmounts.map { pair ->
            val copy = byId.getValue(pair.copyId)
            byId.getValue(pair.rowId).copy(amount = copy.amount, foreign = copy.foreign)
        }
    }

    /** The delete. A copy that is the first row of a stopped series hands it to the next row that stays. */
    fun deletion(rows: List<Transaction>): SeriesDeletion {
        val doomed = ids.toSet()
        val heirs = mutableMapOf<Long, Long>()
        for (id in ids) {
            val left = rows.filter { it.parentTransactionId == id && it.id !in doomed }.sortedBy { it.slot }
            val heir = left.firstOrNull() ?: continue
            left.forEach { heirs[it.id] = heir.id }
        }
        return SeriesDeletion(doomed, newParents = heirs)
    }

    companion object {
        /** A copy made by hand can be on a day a weekend moved, so it counts up to this many days away. */
        const val DAY_REACH = 3

        /** The old copies next to the series of the opened row. Only from today on: a past row is money that moved. */
        fun besides(openedId: Long, rows: LooseSeriesRows, today: LocalDate): OldCopiesPlan? {
            fun repeats(row: Transaction) = row.repeatRule != null || rows.byId[SeriesRules.seriesId(row)]?.isRecurring == true

            val opened = rows.byId[openedId]?.takeIf { it.mode == TransactionMode.Recurring && repeats(it) } ?: return null
            val own = SeriesRules.seriesId(opened)
            // A month the user deleted from the series has no row to stand in for the copy.
            val series = rows.all.filter { SeriesRules.seriesId(it) == own && it.unadjusted >= today && it.id !in rows.hiddenIds }

            // Single rows, and rows of a series that no longer repeats.
            val copies = rows.all.filter {
                SeriesRules.seriesId(it) != own && !rows.blocked(it) && it.id !in rows.splitIncomeIds && !repeats(it) &&
                    !hasInstallmentMarks(it) && sameItem(it, opened) && sameMoneySource(it, opened) &&
                    it.unadjusted >= today && rows.mayDelete(it.id)
            }.groupBy { it.slot }.mapValues { it.value.toMutableList() }

            val taken = mutableListOf<Transaction>()
            val otherAmounts = mutableListOf<OtherAmount>()
            var extra = 0
            for (row in series.sortedBy { it.unadjusted }) {
                fun distance(copy: Transaction) = abs(day(copy) - day(row))
                val near = copies[row.slot].orEmpty().filter { distance(it) <= DAY_REACH }
                    .sortedWith(compareBy({ it.amount != row.amount }, ::distance, { it.id }))
                val copy = near.firstOrNull() ?: continue
                copies.getValue(row.slot).remove(copy)
                taken += copy
                if (amountDiffers(row, copy)) otherAmounts += OtherAmount(copy.id, row.id)
                extra += near.size - 1
            }
            if (taken.isEmpty()) return null
            return OldCopiesPlan(openedId, taken.map { it.id }, taken.minOf { it.slot }, taken.maxOf { it.slot }, otherAmounts, extra)
        }

        /**
         * The same clean-up, opened from an old copy: the repeat made again already has these months,
         * so linking them would keep every month twice. Null when the copies can only be linked.
         */
        fun from(copyId: Long, rows: LooseSeriesRows, today: LocalDate): OldCopiesPlan? {
            val loose = LooseSeriesPlan.make(copyId, rows, today)
            if (loose != null && loose.overlap != LooseSeriesPlan.Overlap.SameDay) return null
            val copy = rows.byId[copyId] ?: return null
            val lost = loose?.memberIds.orEmpty().toSet() + copyId
            return rows.all.filter { it.mode == TransactionMode.Recurring && sameItem(it, copy) }
                .groupBy(SeriesRules::seriesId).toSortedMap().values.asSequence()
                .mapNotNull { besides(it.first().id, rows, today) }
                .firstOrNull { plan -> plan.ids.any { it in lost } }
        }

        /** A final value the user typed on the copy counts too: deleting it without a question would lose it. */
        private fun amountDiffers(row: Transaction, copy: Transaction): Boolean =
            RepeatSeries.amountDiffers(row, copy.amount, copy.foreign) ||
                (copy.foreign?.isReceivedAmount == true && copy.amount != row.amount)
    }
}

/** What the details screen offers for one row. The clean-up wins over linking. */
sealed interface SeriesRepair {
    val count: Int

    data class Link(val plan: LooseSeriesPlan) : SeriesRepair {
        override val count get() = plan.count
    }

    data class DeleteCopies(val plan: OldCopiesPlan) : SeriesRepair {
        override val count get() = plan.ids.size
    }

    companion object {
        fun of(rowId: Long, rows: LooseSeriesRows, today: LocalDate): SeriesRepair? =
            (OldCopiesPlan.besides(rowId, rows, today) ?: OldCopiesPlan.from(rowId, rows, today))?.let(::DeleteCopies)
                ?: LooseSeriesPlan.make(rowId, rows, today)?.let(::Link)
    }
}
