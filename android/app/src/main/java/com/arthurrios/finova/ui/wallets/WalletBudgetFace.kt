package com.arthurrios.finova.ui.wallets

import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.allocation.UnallocatedSpending
import com.arthurrios.finova.domain.allocation.UnallocatedSummary
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.wallet.WalletMath
import java.time.YearMonth

/**
 * The budget side of a wallet's dashboard card, in the main account's shapes. Port of iOS
 * WalletAccountView.updateBudgetFace: planned categories (with what was spent), the categories
 * spent in with no plan, and what the budget leaves unplanned.
 */
data class WalletBudgetFace(
    val allocations: List<BudgetAllocation>,
    val offPlan: List<UnallocatedSpending>,
    val unallocated: UnallocatedSummary,
) {
    companion object {
        fun of(month: YearMonth, lines: List<WalletMath.CategoryLine>, budget: Long?): WalletBudgetFace {
            // Wallet plans have no ids of their own on this side: short negative ones, never a real row.
            val allocations = lines.filter { it.allocated > 0 }.mapIndexed { i, line ->
                BudgetAllocation(
                    id = -(i + 1L), month = month, category = TransactionCategory.fromKey(line.categoryKey),
                    allocated = line.allocated, isRecurring = false, parentId = null, used = line.used,
                )
            }.sortedByDescending { it.allocated }
            val offPlan = lines.filter { it.allocated == 0L && it.used > 0 }
                .map { UnallocatedSpending(TransactionCategory.fromKey(it.categoryKey), it.used) }
                .sortedByDescending { it.spent }
            val summary = UnallocatedSummary(month, budget ?: 0, allocations.sumOf { it.allocated }, offPlan.sumOf { it.spent })
            return WalletBudgetFace(allocations, offPlan, summary)
        }

        /** Categories a new wallet plan can take this month (iOS configureAvailableCategories). */
        fun available(lines: List<WalletMath.CategoryLine>): List<TransactionCategory> {
            val planned = lines.filter { it.allocated > 0 }.map { it.categoryKey }.toSet()
            return TransactionCategory.entries.filter { it.key !in planned }
        }
    }
}
