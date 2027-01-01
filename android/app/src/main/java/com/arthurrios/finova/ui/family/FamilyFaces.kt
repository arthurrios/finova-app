package com.arthurrios.finova.ui.family

import androidx.annotation.StringRes
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.allocation.UnallocatedSummary
import com.arthurrios.finova.domain.groups.FamilyAllocation
import com.arthurrios.finova.domain.groups.FamilyAllocationDetail
import com.arthurrios.finova.domain.groups.FamilyCard
import com.arthurrios.finova.domain.groups.FamilyMemberView
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.ui.dashboard.MonthPageUi
import java.time.YearMonth

/*
 * One person's part of a group in the dashboard's own types (port of iOS `FamilyFaces.swift`). Used by the
 * real dashboard of a limited person, and by "See as".
 */

/** An allocation a family member sees in part. No amount is ever given to these rows. */
sealed interface FamilyRow {
    val key: String

    data class Progress(override val key: String, val percent: Int) : FamilyRow
    data class AddOnly(override val key: String) : FamilyRow
}

/** What one family member may see of a month. */
data class FamilyMonth(
    val card: FamilyCard,
    val rows: List<FamilyRow> = emptyList(),
    /** Nothing on the allocations side: the card does not turn. */
    val isEmpty: Boolean = false,
    /** Someone who sees the whole group ("See as" on a Partner). */
    val seesEverything: Boolean = false,
) {
    /** The balances the person was given, or none at all. Never the ledger. */
    fun balance(day: Int): Long = card.dayBalances.let { if (it.isEmpty()) 0 else it[day.coerceIn(1, it.size) - 1] }

    /** The words over the big number of a card that shows no balance. */
    @get:StringRes val caption: Int
        get() = when (card.kind) {
            FamilyCard.Kind.BALANCE, FamilyCard.Kind.SPENT -> R.string.family_card_spent
            FamilyCard.Kind.OWN_LIMIT -> if (card.headline < 0) R.string.family_card_over else R.string.family_card_left
            FamilyCard.Kind.GROUP_LIMIT -> if (card.headline < 0) R.string.family_card_group_over else R.string.family_card_group_left
        }
}

/**
 * The same month with only what this person may see. Every number of the group goes: the rows on a limited
 * person's phone do not add up to it. [whole]: the group's allocations, for someone who sees everything.
 */
fun MonthPageUi.limited(view: FamilyMemberView, card: FamilyCard, whole: List<FamilyAllocation>? = null): MonthPageUi {
    var nextId = 0L
    fun allocation(key: String, amount: Long, used: Long) =
        BudgetAllocation(--nextId, month, TransactionCategory.fromKey(key), amount, isRecurring = false, parentId = null, used = used)
    val shown = (
        whole?.map { item -> allocation(item.key, item.amount, view.entries.filter { it.categoryKey == item.key && !it.isIncome }.sumOf { it.amount }) }
            ?: (view.whole + view.limits).mapNotNull { item -> item.key?.let { allocation(it, item.limit, item.used) } }
        ).sortedByDescending { it.allocated }
    val rows = view.progress.map { FamilyRow.Progress(it.key, it.percent) } + view.addOnly.map { FamilyRow.AddOnly(it.key) }
    val total = shown.sumOf { it.allocated }
    return copy(
        usedValue = card.used, budgetLimit = card.limit, finalBalance = card.forecast, currentBalance = card.balance.takeIf { isCurrentMonth },
        allocations = shown, unallocated = UnallocatedSummary(month, total, total, 0), offPlan = emptyList(), deferredCardSpending = 0,
        reservedPlan = null, unplanned = emptyList(), commitment = null, budgetBalance = null,
        family = FamilyMonth(card, rows, isEmpty = shown.isEmpty() && rows.isEmpty(), seesEverything = whole != null),
    )
}

/** What the allocation details of a family member show. */
data class FamilyDetailFace(
    /** Edit, delete and the category's history: only for someone who sees the plans. */
    val showsActions: Boolean = true,
    /** Set when no amount of the allocation may show. */
    val percent: Int? = null,
    /** May only add here: what they spent themselves. */
    val spentOnly: Boolean = false,
    /** How the allocation is divided, only for someone who sees everything. */
    val parts: List<FamilyAllocationDetail.Part> = emptyList(),
    /** First name and photo of the people in [parts]. */
    val people: Map<String, Pair<String, androidx.compose.ui.graphics.ImageBitmap?>> = emptyMap(),
    /** "Who sees this" under the parts. */
    val managesAccess: Boolean = false,
) {
    val showsAmounts: Boolean get() = percent == null && !spentOnly
}

/** The allocation of a limited person's details screen, and what it may say about it. */
fun FamilyAllocationDetail.limitedFace(key: String, month: YearMonth): Pair<BudgetAllocation, FamilyDetailFace> {
    val face = FamilyDetailFace(
        showsActions = false, percent = (amounts as? FamilyAllocationDetail.Amounts.Percent)?.percent,
        spentOnly = amounts is FamilyAllocationDetail.Amounts.Spent,
    )
    val (limit, used) = when (val a = amounts) {
        is FamilyAllocationDetail.Amounts.Group -> a.limit to a.used
        is FamilyAllocationDetail.Amounts.Own -> a.limit to a.used
        // Only the ring reads these two: no amount reaches the screen.
        is FamilyAllocationDetail.Amounts.Percent -> 100L to a.percent.toLong()
        is FamilyAllocationDetail.Amounts.Spent -> 0L to a.amount
    }
    return BudgetAllocation(0, month, TransactionCategory.fromKey(key), limit, isRecurring = false, parentId = null, used = used) to face
}
