package com.arthurrios.finova.ui.dashboard

import androidx.annotation.DrawableRes
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.allocation.UnallocatedSpending
import com.arthurrios.finova.domain.allocation.UnallocatedSummary
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionMode
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.SeriesKind
import java.time.LocalDate
import java.time.YearMonth

/** What the dashboard draws. Built by DashboardViewModel from the ledger. */
data class DashboardUiState(
    val userName: String = "",
    val unreadNotifications: Int = 0,
    val currencyCode: String = "BRL",
    val defaultBusinessDayRule: BusinessDayRule = BusinessDayRule.Exact,
    val valuesHidden: Boolean = false,
    /** The month card shows the daily balance chart instead of the day slider. Off by default. */
    val showsDailyChart: Boolean = false,
    val months: List<MonthPageUi> = emptyList(),
    /** Every month's rows, the ones past [months] too: what a search looks in. */
    val everyRow: List<TransactionRowUi> = emptyList(),
    val selectedMonth: Int = 0,
    val isLoading: Boolean = true,
    /** The cards the add sheet offers. */
    val cards: List<CreditCard> = emptyList(),
    /** Every allocation (deleted series months included), for the allocation sheet's checks. */
    val allocationRows: List<AllocationRow> = emptyList(),
    /** The account's allocation tags (a lens over categories; see AllocationTagBook). */
    val tagBook: com.arthurrios.finova.domain.tags.AllocationTagBook = com.arthurrios.finova.domain.tags.AllocationTagBook(),
    /** Set in a group this person sees only a part of: every number in [months] then comes from it. */
    val family: com.arthurrios.finova.domain.groups.FamilySpace? = null,
)

/** One page of the month carousel: the month card plus that month's transactions. */
data class MonthPageUi(
    val month: YearMonth,
    val isCurrentMonth: Boolean,
    val isPastMonth: Boolean,
    /** Spent (and income-adjusted) value that month, in cents. */
    val usedValue: Long,
    /** Null or zero means no budget set: the card shows "Set budget". */
    val budgetLimit: Long?,
    /** Balance on the last day of the month. */
    val finalBalance: Long?,
    /** Balance today (current month only). */
    val currentBalance: Long?,
    val transactions: List<TransactionRowUi>,
    /** This month's allocations with what was spent against each, biggest first. */
    val allocations: List<BudgetAllocation> = emptyList(),
    val unallocated: UnallocatedSummary = UnallocatedSummary(month, 0, 0, 0),
    /** Categories spent in with no allocation, biggest first. */
    val offPlan: List<UnallocatedSpending> = emptyList(),
    /** Card money this month's balance has not absorbed. See Allocations.outstandingCard. */
    val deferredCardSpending: Long = 0,
    /** The plan left from the current month through this one. Null on a closed month. */
    val reservedPlan: Long? = null,
    /** Repeating and installment expenses of this month that no allocation covers. Empty on a closed month. */
    val unplanned: List<com.arthurrios.finova.domain.allocation.AllocationDraft> = emptyList(),
    /** The parts behind the two figures above, for "How this is worked out". Null on a closed month. */
    val commitment: com.arthurrios.finova.domain.allocation.BalanceCommitment? = null,
    /** The balance the budget side starts from when it is not this card's own: a wallet's budget is its whole currency's. */
    val budgetBalance: Long? = null,
    /** What a family member may see of this month, in place of the group's own numbers. */
    val family: com.arthurrios.finova.ui.family.FamilyMonth? = null,
) {
    val hasBudget: Boolean get() = (budgetLimit ?: 0) > 0

    /** The month's closing balance as the budget side shows it. */
    val budgetSideBalance: Long? get() = budgetBalance ?: finalBalance
}

enum class TransactionModeUi { Normal, Recurring, Installments }

data class TransactionRowUi(
    val id: Long,
    val title: String,
    val date: LocalDate,
    val amount: Long,
    val isIncome: Boolean,
    @DrawableRes val icon: Int,
    val mode: TransactionModeUi = TransactionModeUi.Normal,
    val installmentNumber: Int? = null,
    val totalInstallments: Int? = null,
    /** Paid with a credit card (shows the small card mark next to the date). */
    val isCreditCard: Boolean = false,
    /** A whole credit card statement collapsed into one row. */
    val statementTransactionCount: Int? = null,
    /** An installment paid ahead of time: shown dimmed, not counted in the month. */
    val isSettledEarly: Boolean = false,
    /** Decides which delete question the row gets. */
    val seriesKind: SeriesKind = SeriesKind.Simple,
    /** One side of money between Personal and a family group. */
    val familyTransfer: String? = null,
    /** The statement a statement row stands for (it opens the statement). */
    val statementId: Long? = null,
    /** What the filter's category chips match against. */
    val category: TransactionCategory = TransactionCategory.Miscellaneous,
    /** Received in another currency (1.7.0): the row shows the foreign amount and the % badge. */
    val foreign: com.arthurrios.finova.domain.fx.ForeignAmount? = null,
    /** An income with parts in wallets: the row shows the split mark after the date (iOS). */
    val isSplit: Boolean = false,
    /** A repeat with several days a month: the day this row stands for (the delete question names it). */
    val oneDay: com.arthurrios.finova.domain.series.RepeatDay? = null,
    /** Who added it. In a family group of two or more, their photo and name go before the date. */
    val addedByUid: String? = null,
    /** In "All wallets": the account the row belongs to, on the second line. */
    val account: String? = null,
    /** In "All wallets": the row's own currency, when the list mixes them. */
    val currencyCode: String? = null,
    /** Money moved between two of the person's accounts: neither income nor expense, and it adds 0. */
    val isMove: Boolean = false,
    /** The same for every row of one repeat or installment plan, and for every statement of one card. */
    val series: String = "row:$id",
)

/** How a stored (or statement) row shows in a list. Shared by the dashboard and statement details. */
fun Transaction.toRowUi() = TransactionRowUi(
    id = id,
    title = title,
    date = date,
    amount = amount,
    isIncome = type == TransactionType.Income,
    icon = category.icon(type),
    category = category,
    mode = when (mode) {
        TransactionMode.Recurring -> TransactionModeUi.Recurring
        TransactionMode.Installments -> TransactionModeUi.Installments
        TransactionMode.Normal -> TransactionModeUi.Normal
    },
    installmentNumber = installmentNumber,
    totalInstallments = totalInstallments,
    addedByUid = createdByUid,
    isCreditCard = creditCardId != null,
    statementTransactionCount = if (isCreditCardStatement) totalInstallments else null,
    statementId = statementId,
    isSettledEarly = isSettledEarly,
    seriesKind = SeriesRules.kindOf(this),
    familyTransfer = familyTransfer,
    foreign = foreign.takeUnless { isCreditCardStatement },
    oneDay = com.arthurrios.finova.domain.series.RepeatSeries.oneDay(this),
    series = if (isCreditCardStatement && creditCardId != null) "card:$creditCardId" else "row:${parentTransactionId ?: id}",
)
