package com.arthurrios.finova.domain.model

import java.time.LocalDate
import java.time.YearMonth

/**
 * A stored transaction. Port of TransactionData on iOS, with the "pointer" columns iOS keeps only
 * in SQLite carried here too. Money is in minor units and always positive; [type] gives the sign.
 *
 * Dates are local calendar dates: iOS stores epoch seconds at local midnight or noon, but only the
 * day ever matters, and a date cannot drift across time zones.
 */
data class Transaction(
    val id: Long = 0,
    val title: String,
    val category: TransactionCategory,
    val type: TransactionType,
    val amount: Long,
    /** The day the money moves, after any weekend shift. Card installments: the due date. */
    val date: LocalDate,
    /** The month this row counts against for budget allocations. */
    val budgetMonth: YearMonth,
    val isRecurring: Boolean = false,
    val hasInstallments: Boolean = false,
    val parentTransactionId: Long? = null,
    val installmentNumber: Int? = null,
    val totalInstallments: Int? = null,
    val originalAmount: Long? = null,
    val creditCardId: Long? = null,
    val statementId: Long? = null,
    val businessDayRule: BusinessDayRule = BusinessDayRule.Exact,
    /** The day before the weekend shift. Null means the same as [date]. */
    val unadjustedDate: LocalDate? = null,
    /** Which occurrence of a series this is. Null means the same as [budgetMonth]. */
    val seriesPeriod: YearMonth? = null,
    val isStatementOverridden: Boolean = false,
    /** Paid ahead of schedule by that payment: no longer counts in totals. */
    val settledByTransactionId: Long? = null,
    val isEarlyPayment: Boolean = false,
    /** Covered by that cancellation credit: still counts. */
    val cancelledByTransactionId: Long? = null,
    val isCancellationRefund: Boolean = false,
    val statementPaymentId: Long? = null,
    /** The money that paid a statement: counts in the balance, never as budget spending, because the card purchases it pays already did. */
    val isStatementPayment: Boolean = false,
    /** Only true on the in-memory rows that stand for a whole card statement. */
    val isCreditCardStatement: Boolean = false,
    /** Received in another currency (1.7.0); [amount] is then the converted value. */
    val foreign: com.arthurrios.finova.domain.fx.ForeignAmount? = null,
    /**
     * Identity on every device (sync plan step 3c), carried so an edit never clears it. A row with
     * no id yet is new: it never keeps a uuid copied from the row it was made from (see `toEntity`).
     */
    val uuid: String? = null,
    /**
     * The main-currency leg of a wallet transfer (2.0, docs/usd-wallet-plan.md §2). It moves the
     * balance like any row, but it is never spending or income in a budget or a chart.
     */
    val walletTransferUuid: String? = null,
    /** One side of money between a family group and a person (`FamilyTransferLink` JSON). */
    val familyTransfer: String? = null,
    /** How the row's series repeats (`RepeatRule` text). Null: a one-off, or the plain monthly repeat. */
    val repeatRule: String? = null,
    /** Family groups: who added it. Read only, the DAO sets it on a write. */
    val createdByUid: String? = null,
) {
    /** The rule, or null when there is none or this version can not read it. */
    val repeat: com.arthurrios.finova.domain.series.RepeatRule? by lazy(LazyThreadSafetyMode.PUBLICATION) {
        com.arthurrios.finova.domain.series.RepeatRule.parse(repeatRule)
    }

    val isWalletTransfer: Boolean get() = walletTransferUuid != null

    val signedAmount: Long get() = if (type == TransactionType.Income) amount else -amount
    val slot: YearMonth get() = seriesPeriod ?: budgetMonth
    val unadjusted: LocalDate get() = unadjustedDate ?: date
    val isSettledEarly: Boolean get() = settledByTransactionId != null

    /** Same order of checks as `Transaction.mode` on iOS. */
    val mode: TransactionMode
        get() = when {
            isRecurring -> TransactionMode.Recurring
            hasInstallments -> TransactionMode.Installments
            parentTransactionId != null && installmentNumber != null && totalInstallments != null -> TransactionMode.Installments
            parentTransactionId != null && installmentNumber == null && totalInstallments == null -> TransactionMode.Recurring
            else -> TransactionMode.Normal
        }
}

enum class TransactionMode { Normal, Recurring, Installments }

/** The monthly budget cap. Port of BudgetModel. */
data class Budget(val month: YearMonth, val amount: Long)
