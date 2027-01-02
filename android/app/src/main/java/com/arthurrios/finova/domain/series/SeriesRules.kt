package com.arthurrios.finova.domain.series

import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.time.BusinessDayAdjuster
import com.arthurrios.finova.domain.time.OccurrenceDates
import com.arthurrios.finova.domain.time.SeriesMonths
import java.time.LocalDate
import java.time.YearMonth

/** A recurring occurrence the user removed on its own: (series parent id, slot month). */
data class SeriesExclusion(val parentId: Long, val slot: YearMonth)

/** What the user picks when deleting part of a series. Port of RecurringCleanupOption. */
enum class SeriesDeleteOption {
    ThisOnly,
    /** A repeat with several days a month: only this day (the 15th, not the 31st). Elsewhere = [ThisAndLater]. */
    ThisDayAndLater,
    ThisAndLater,
    All,
}

/** What the user picks when editing one row of a recurring series. Port of RecurringEditOption. */
enum class SeriesEditOption {
    ThisOnly,
    /** See [SeriesDeleteOption.ThisDayAndLater]. */
    ThisDayAndLater,
    ThisAndLater,
    All,
}

/**
 * The rows an edit rewrites. When the series splits: the old parent stops repeating, and the
 * months the user deleted from the split point on move to the new parent.
 */
data class SeriesEdit(
    val updates: List<Transaction>,
    val stopRepeating: Set<Long> = emptySet(),
    val moveExclusions: ExclusionMove? = null,
)

/** Exclusions of series [fromParent] at or after [fromSlot] now belong to series [toParent]. */
data class ExclusionMove(val fromParent: Long, val toParent: Long, val fromSlot: YearMonth)

/** Which delete question a row needs. Port of TransactionComplexityType, collapsed. */
enum class SeriesKind { Simple, Recurring, Installments }

/** Rows to remove, occurrences to remember as removed, and parents that stop repeating. */
data class SeriesDeletion(
    val deleteIds: Set<Long>,
    val addExclusions: Set<SeriesExclusion> = emptySet(),
    val clearExclusionsFor: Set<Long> = emptySet(),
    val stopRepeating: Set<Long> = emptySet(),
    /**
     * Rows that leave their series before they are deleted: a deleted row that is still in a series
     * means "the user removed this one month", and it would never come back.
     */
    val detach: Set<Long> = emptySet(),
    /** New `repeat_rule` text of rows that stay. */
    val rules: Map<Long, String> = emptyMap(),
    /** New series of rows, when their first row goes. */
    val newParents: Map<Long, Long> = emptyMap(),
    /** The first month of a plain monthly repeat goes on its own: this row repeats from now on. */
    val newHead: NewHead? = null,
) {
    data class NewHead(val from: Long, val to: Long, val isRecurring: Boolean)
}

/** What the user typed in the add sheet, before it becomes rows. */
data class TransactionDraft(
    val title: String,
    val category: TransactionCategory,
    val type: TransactionType,
    /** The whole amount; for installments, the total to split. */
    val amount: Long,
    /** The picked date, before any weekend shift. */
    val date: LocalDate,
    val rule: BusinessDayRule = BusinessDayRule.Exact,
    /** Paid with this card; null means cash or debit. */
    val creditCardId: Long? = null,
    /** Foreign-currency income: the conversion to save. [amount] is then already in the app currency. */
    val foreign: com.arthurrios.finova.domain.fx.ForeignAmount? = null,
    /**
     * The save must write the foreign columns: the row is foreign now, or was before (set back to
     * the app currency clears them). Untouched, an edit keeps the row's own conversion.
     */
    val foreignTouched: Boolean = false,
)

/**
 * Recurring and installment rules. Ports of RecurringTransactionManager (materialize, cleanup)
 * and AddTransactionModalViewModel (creation) on iOS 1.5.2, as pure functions.
 */
object SeriesRules {

    /** The suffix iOS gives the hidden, zero-amount row that holds an installment series together. */
    const val INSTALLMENT_PARENT_SUFFIX = " - Installment Parent"

    fun kindOf(row: Transaction): SeriesKind = when (row.mode) {
        TransactionMode.Recurring -> SeriesKind.Recurring
        TransactionMode.Installments -> SeriesKind.Installments
        TransactionMode.Normal -> SeriesKind.Simple
    }

    /** The id that holds the row's series together (a recurring parent points at itself). */
    fun seriesId(row: Transaction): Long = row.parentTransactionId ?: row.id

    // ---- Creation -------------------------------------------------------------------------

    /**
     * The first row of a recurring series. The repository inserts it, then points it at its own id
     * (iOS self-links the parent) and generates the months ahead.
     */
    fun recurringParent(draft: TransactionDraft): Transaction {
        val month = YearMonth.from(draft.date)
        return Transaction(
            title = draft.title,
            category = draft.category,
            type = draft.type,
            amount = draft.amount,
            date = BusinessDayAdjuster.adjust(draft.date, draft.rule),
            // iOS files the series under the picked (unadjusted) month.
            budgetMonth = month,
            isRecurring = true,
            creditCardId = draft.creditCardId,
            businessDayRule = draft.rule,
            unadjustedDate = draft.date,
            seriesPeriod = month,
            foreign = draft.foreign,
        )
    }

    /**
     * An installment purchase: a hidden parent of amount 0 and [count] children. The total is split
     * evenly and the remainder goes on the first installment. Children get their parent id when
     * the repository has inserted the parent.
     */
    fun installmentSeries(draft: TransactionDraft, count: Int): Pair<Transaction, List<Transaction>> {
        require(count > 1) { "An installment series needs more than one installment" }
        val startMonth = YearMonth.from(draft.date)
        val each = draft.amount / count
        val remainder = draft.amount % count
        val parent = Transaction(
            title = draft.title + INSTALLMENT_PARENT_SUFFIX,
            category = draft.category,
            type = draft.type,
            amount = 0,
            date = draft.date,
            budgetMonth = startMonth,
            hasInstallments = true,
            originalAmount = draft.amount,
            totalInstallments = count,
        )
        val children = (1..count).map { number ->
            val unadjusted = OccurrenceDates.occurrence(draft.date.dayOfMonth, startMonth.plusMonths(number - 1L))
            val slot = YearMonth.from(unadjusted)
            Transaction(
                title = draft.title,
                category = draft.category,
                type = draft.type,
                amount = if (number == 1) each + remainder else each,
                date = BusinessDayAdjuster.adjust(unadjusted, draft.rule),
                budgetMonth = slot,
                originalAmount = draft.amount,
                installmentNumber = number,
                totalInstallments = count,
                // The repository moves card installments onto their statements' due dates.
                creditCardId = draft.creditCardId,
                businessDayRule = draft.rule,
                unadjustedDate = unadjusted,
                seriesPeriod = slot,
            )
        }
        return parent to children
    }

    // ---- Materialization -----------------------------------------------------------------

    /**
     * The recurring occurrences missing from the next [SeriesMonths.HORIZON_MONTHS] months. Port of
     * `materializeMissingOccurrences`: a series only generates forward from its parent's slot, one
     * row per slot, skipping slots the user deleted and slots another identical series already fills.
     */
    fun missingOccurrences(
        rows: List<Transaction>,
        exclusions: Set<SeriesExclusion>,
        today: LocalDate,
        /**
         * A new month of a foreign income at the newest cached rate, or null offline (it then
         * keeps the template's amount until the next rate pass).
         */
        convertForeign: (com.arthurrios.finova.domain.fx.ForeignAmount) -> Long? = { null },
    ): List<Transaction> {
        val thisMonth = YearMonth.from(today)
        val parents = rows.filter { it.isRecurring && (it.parentTransactionId == null || it.parentTransactionId == it.id) }
        val slotsBySeries = rows.filter { it.parentTransactionId != null }
            .groupBy({ it.parentTransactionId!! }, { it.slot })
            .mapValues { it.value.toSet() }
        val occupiedByFingerprint = rows.filter { it.mode == TransactionMode.Recurring }
            .groupBy { fingerprint(it, rows) }
            .mapValues { entry -> entry.value.map { it.slot }.toSet() }

        return parents.flatMap { parent ->
            val owned = slotsBySeries[parent.id].orEmpty() + parent.slot
            val sameSeriesElsewhere = occupiedByFingerprint[fingerprint(parent, rows)].orEmpty()
            val anchorDay = parent.unadjusted.dayOfMonth
            SeriesMonths.seriesMonths(parent.slot, null, thisMonth)
                .filter { it > parent.slot && it !in owned && it !in sameSeriesElsewhere }
                .filterNot { SeriesExclusion(parent.id, it) in exclusions }
                .map { slot ->
                    val unadjusted = OccurrenceDates.occurrence(anchorDay, slot)
                    // A foreign income's new month keeps the currency, the foreign amount and the
                    // series' entry rate, never the template's lock; the lock pass freezes it on
                    // its own payday.
                    val foreign = parent.foreign?.unlockedCopy()
                    Transaction(
                        title = parent.title,
                        category = parent.category,
                        type = parent.type,
                        amount = foreign?.let(convertForeign) ?: parent.amount,
                        foreign = foreign,
                        date = BusinessDayAdjuster.adjust(unadjusted, parent.businessDayRule),
                        budgetMonth = slot,
                        parentTransactionId = parent.id,
                        creditCardId = parent.creditCardId,
                        businessDayRule = parent.businessDayRule,
                        unadjustedDate = unadjusted,
                        seriesPeriod = slot,
                    )
                }
        }
    }

    /**
     * Port of SeriesFingerprint: title (trimmed, lowercase), category, type and the anchor day of
     * the series parent. Two series with the same fingerprint must not both fill one month.
     */
    private fun fingerprint(row: Transaction, rows: List<Transaction>): String {
        val parent = rows.firstOrNull { it.id == seriesId(row) } ?: row
        return listOf(row.title.trim().lowercase(), row.category.key, row.type.key, parent.unadjusted.dayOfMonth).joinToString("|")
    }

    // ---- Editing -------------------------------------------------------------------------

    /** A one-off edited in place: the picked date moves by the rule, and it counts where it lands. */
    fun editOneOff(row: Transaction, draft: TransactionDraft): Transaction {
        val date = BusinessDayAdjuster.adjust(draft.date, draft.rule)
        return row.copy(
            title = draft.title,
            category = draft.category,
            type = draft.type,
            amount = draft.amount,
            date = date,
            budgetMonth = YearMonth.from(date),
            businessDayRule = draft.rule,
            unadjustedDate = draft.date,
            seriesPeriod = YearMonth.from(date),
            creditCardId = draft.creditCardId,
            foreign = if (draft.foreignTouched) draft.foreign else row.foreign,
            statementId = keptStatement(row, draft.creditCardId, draft.date),
            isStatementOverridden = row.isStatementOverridden && draft.creditCardId == row.creditCardId,
        )
    }

    /**
     * A card row keeps its statement only while its card and picked date stay the same; otherwise
     * the repository routes it again, as iOS reassigns it on edit.
     */
    private fun keptStatement(row: Transaction, cardId: Long?, picked: LocalDate): Long? =
        row.statementId.takeIf { cardId != null && cardId == row.creditCardId && picked == row.unadjusted }

    /**
     * Port of `editRecurringTransactionsFromDate`: each chosen occurrence takes the new title,
     * category, type, amount and rule. A new day moves every chosen occurrence to that day inside its
     * own month (clamped, never spilling into the next month).
     *
     * One change over iOS: "this and later" from a month after the first splits the series there.
     * The chosen month becomes the parent of a new series and the old one stops repeating, so the
     * months generated later copy the new values; on iOS they kept copying the old parent.
     */
    fun editRecurring(target: Transaction, draft: TransactionDraft, option: SeriesEditOption, rows: List<Transaction>): SeriesEdit {
        val parentId = seriesId(target)
        val members = rows.filter { it.id == parentId || it.parentTransactionId == parentId }
        val parent = members.firstOrNull { it.id == parentId } ?: target
        val chosen = when (option) {
            SeriesEditOption.ThisOnly -> members.filter { it.id == target.id }
            SeriesEditOption.ThisDayAndLater, SeriesEditOption.ThisAndLater -> members.filter { it.slot >= target.slot }
            SeriesEditOption.All -> members
        }.sortedBy { it.slot }
        val anchorDay = parent.unadjusted.dayOfMonth
        val newDay = draft.date.dayOfMonth

        val rewritten = chosen.map { row ->
            val keepDates = newDay == anchorDay && draft.rule == row.businessDayRule && row.budgetMonth == row.slot
            val base = row.copy(
                title = draft.title,
                category = draft.category,
                type = draft.type,
                amount = draft.amount,
                businessDayRule = draft.rule,
                creditCardId = draft.creditCardId,
                statementId = row.statementId.takeIf { draft.creditCardId != null && draft.creditCardId == row.creditCardId },
            )
            if (keepDates) base
            else {
                val unadjusted = OccurrenceDates.occurrence(newDay, row.slot)
                base.copy(
                    date = BusinessDayAdjuster.adjust(unadjusted, draft.rule),
                    unadjustedDate = unadjusted,
                    budgetMonth = row.slot,
                    seriesPeriod = row.slot,
                    // A new day can fall in another billing cycle.
                    statementId = base.statementId.takeIf { unadjusted == row.unadjusted },
                )
            }
        }

        val splits = (option == SeriesEditOption.ThisAndLater || option == SeriesEditOption.ThisDayAndLater) && chosen.none { it.id == parentId }
        if (!splits) return SeriesEdit(rewritten)
        val head = rewritten.first()
        // The new part repeats only if the series still did: a series the user already stopped
        // must not start filling months again.
        val newSeries = rewritten.map { row ->
            if (row.id == head.id) row.copy(isRecurring = parent.isRecurring, parentTransactionId = row.id)
            else row.copy(parentTransactionId = head.id)
        }
        return SeriesEdit(
            updates = newSeries,
            stopRepeating = setOf(parentId),
            moveExclusions = ExclusionMove(fromParent = parentId, toParent = head.id, fromSlot = head.slot),
        )
    }

    // ---- Deletion ------------------------------------------------------------------------

    /**
     * What deleting [target] with [option] does. Port of `cleanupRecurringInstancesFromDate` and
     * `cleanupInstallmentTransactionsFromDate`, with two changes:
     * - "This only" on a recurring parent really deletes it, and the next month on the series' own day
     *   becomes the parent, as iOS does now. It used to be only hidden on this phone, so the person's
     *   other phones and a group's other people went on showing and counting it.
     * - Removed occurrences are remembered for good; iOS kept them in memory, so they came back.
     */
    fun deletion(target: Transaction, option: SeriesDeleteOption, rows: List<Transaction>): SeriesDeletion =
        when (kindOf(target)) {
            SeriesKind.Simple -> SeriesDeletion(deleteIds = setOf(target.id))
            SeriesKind.Recurring -> if (target.repeat != null) RepeatSeries.deletion(target, option, rows) else recurringDeletion(target, option, rows)
            SeriesKind.Installments -> installmentDeletion(target, option, rows)
        }

    private fun recurringDeletion(target: Transaction, option: SeriesDeleteOption, rows: List<Transaction>): SeriesDeletion {
        val parentId = seriesId(target)
        val members = rows.filter { it.id == parentId || it.parentTransactionId == parentId }
        val isParent = target.id == parentId
        return when (option) {
            SeriesDeleteOption.ThisOnly -> if (isParent) deleteHead(target, members) else SeriesDeletion(
                deleteIds = setOf(target.id),
                addExclusions = setOf(SeriesExclusion(parentId, target.slot)),
            )
            SeriesDeleteOption.ThisDayAndLater, SeriesDeleteOption.ThisAndLater -> {
                val doomed = members.filter { it.slot >= target.slot }.map { it.id }.toSet()
                if (parentId in doomed) {
                    SeriesDeletion(deleteIds = members.map { it.id }.toSet(), clearExclusionsFor = setOf(parentId))
                } else {
                    SeriesDeletion(deleteIds = doomed, stopRepeating = setOf(parentId))
                }
            }
            SeriesDeleteOption.All -> SeriesDeletion(
                deleteIds = members.map { it.id }.toSet(),
                clearExclusionsFor = setOf(parentId),
            )
        }
    }

    private fun deleteHead(head: Transaction, members: List<Transaction>): SeriesDeletion {
        val later = members.filter { it.id != head.id }.sortedBy { it.slot }
        // The first one after a short month would carry a clamped day, the 28th of a series on the 31st.
        val heir = later.firstOrNull { it.unadjusted.dayOfMonth == head.unadjusted.dayOfMonth } ?: later.firstOrNull()
            ?: return SeriesDeletion(setOf(head.id), clearExclusionsFor = setOf(head.id))
        return SeriesDeletion(
            setOf(head.id), newParents = later.associate { it.id to heir.id },
            // A stopped series stays stopped.
            newHead = SeriesDeletion.NewHead(head.id, heir.id, head.isRecurring),
        )
    }

    private fun installmentDeletion(target: Transaction, option: SeriesDeleteOption, rows: List<Transaction>): SeriesDeletion {
        val parentId = seriesId(target)
        val children = rows.filter { it.parentTransactionId == parentId && it.installmentNumber != null }
        val number = target.installmentNumber ?: 1
        val doomed = when (option) {
            SeriesDeleteOption.ThisOnly -> setOf(target.id)
            SeriesDeleteOption.ThisDayAndLater, SeriesDeleteOption.ThisAndLater -> children.filter { (it.installmentNumber ?: 0) >= number }.map { it.id }.toSet()
            SeriesDeleteOption.All -> children.map { it.id }.toSet()
        }
        // The hidden parent goes once no installment is left.
        val parentGoes = children.all { it.id in doomed } && rows.any { it.id == parentId }
        return SeriesDeletion(deleteIds = if (parentGoes) doomed + parentId else doomed)
    }
}
