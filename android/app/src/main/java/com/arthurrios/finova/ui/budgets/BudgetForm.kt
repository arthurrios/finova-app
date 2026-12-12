package com.arthurrios.finova.ui.budgets

import java.time.YearMonth

/**
 * What the Budgets form's Add button does. With "budget follows income" on, no amount is typed:
 * the month's income × percent is saved, and a month with no income saves nothing (Arthur,
 * 2026-12-11). With it off, the typed amount is required, as before.
 */
object BudgetForm {
    sealed interface Add {
        data object NeedMonth : Add
        /** Off: no amount typed. */
        data object NeedAmount : Add
        /** On: the picked month has no income yet, so there is nothing to save. */
        data object NoIncome : Add
        data class Typed(val month: YearMonth, val amount: Long) : Add
        data class FollowingIncome(val month: YearMonth) : Add
    }

    fun add(followIncome: Boolean, month: YearMonth?, typedAmount: Long, followAmount: Long): Add = when {
        month == null -> Add.NeedMonth
        followIncome -> if (followAmount > 0) Add.FollowingIncome(month) else Add.NoIncome
        typedAmount <= 0 -> Add.NeedAmount
        else -> Add.Typed(month, typedAmount)
    }
}
