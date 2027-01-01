package com.arthurrios.finova.ui.wallets

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.wallet.WalletAllocationPlan
import com.arthurrios.finova.domain.wallet.WalletService
import com.arthurrios.finova.ui.budget.AllocationSheet
import com.arthurrios.finova.ui.budget.AllocationSheetActions
import java.time.YearMonth

/** What the allocation sheet knows of a wallet currency: the categories it can still plan, and each category's rows. */
data class WalletPlans(val available: List<TransactionCategory>, private val byCategory: Map<String, WalletAllocationPlan>) {
    fun of(category: TransactionCategory) = byCategory[category.key] ?: WalletAllocationPlan(emptyList())

    companion object {
        suspend fun read(service: WalletService, currency: String, month: YearMonth) = WalletPlans(
            WalletBudgetFace.available(service.categoryLines(currency, month)),
            service.allocationPlans(currency),
        )
    }
}

/** A new allocation in a wallet's currency, on the main allocation sheet (iOS walletCurrency). */
@Composable
fun WalletAllocationSheet(viewModel: WalletsViewModel, currency: String, month: YearMonth, /** The plan it writes to. */ planKey: String = currency, onDismiss: () -> Unit) {
    val plans by produceState<WalletPlans?>(null, planKey, month) { value = WalletPlans.read(viewModel.service, planKey, month) }
    AllocationSheet(
        month = month,
        allocations = emptyList(),
        currencyCode = currency,
        actions = remember(viewModel, planKey) { WalletSheetActions(viewModel, planKey) },
        onDismiss = onDismiss,
        walletPlans = plans ?: return,
    )
}

/** Writes through the view model: the sheet closes before the write ends. */
private class WalletSheetActions(private val viewModel: WalletsViewModel, private val currency: String) : AllocationSheetActions {
    override fun createAllocation(
        category: TransactionCategory, amount: Long, month: YearMonth, repeating: Boolean, endMonth: YearMonth?,
        overwrite: Boolean, conflicting: List<Long>,
    ) = viewModel.write({ createAllocation(currency, month, category.key, amount, repeating, endMonth, overwrite) })

    override suspend fun previewRepeat(request: AllocationRepeatRequest) = viewModel.service.previewRepeat(currency, request)
    override fun saveRepeat(request: AllocationRepeatRequest) = viewModel.write({ saveRepeat(currency, request) })

    /** This sheet only adds; Allocation Details edits. */
    override fun editAllocation(id: Long, amount: Long, scope: AllocationEditScope, through: YearMonth?) = Unit
}
