package com.arthurrios.finova.data.repo

import com.arthurrios.finova.data.db.BudgetEntity
import com.arthurrios.finova.data.db.TransactionEntity
import com.arthurrios.finova.domain.fx.ForeignAmount
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType

fun TransactionEntity.toDomain() = Transaction(
    id = id,
    title = title,
    category = TransactionCategory.fromKey(category),
    type = TransactionType.fromKey(type),
    amount = amount,
    date = date,
    budgetMonth = budgetMonth,
    isRecurring = isRecurring,
    hasInstallments = hasInstallments,
    parentTransactionId = parentTransactionId,
    installmentNumber = installmentNumber,
    totalInstallments = totalInstallments,
    originalAmount = originalAmount,
    creditCardId = creditCardId,
    statementId = statementId,
    businessDayRule = BusinessDayRule.fromKey(businessDayRule),
    unadjustedDate = unadjustedDate,
    seriesPeriod = seriesPeriod,
    isStatementOverridden = isStatementOverridden,
    settledByTransactionId = settledByTransactionId,
    isEarlyPayment = isEarlyPayment,
    cancelledByTransactionId = cancelledByTransactionId,
    isCancellationRefund = isCancellationRefund,
    statementPaymentId = statementPaymentId,
    isStatementPayment = isStatementPayment,
    foreign = fxCurrency?.let { currency ->
        ForeignAmount(
            currency = currency,
            amount = fxAmount ?: 0,
            rateMicros = fxRateMicros,
            rateDate = fxRateDate,
            lockedAt = fxLockedAt,
            entryRateMicros = fxEntryRateMicros,
            entryRateDate = fxEntryRateDate,
            isReceivedAmount = fxIsReceived,
            rateSource = fxRateSource,
            feeBps = fxFeeBps,
            spreadMicros = fxSpreadMicros,
        )
    },
    uuid = uuid,
    walletTransferUuid = walletTransferUuid,
    familyTransfer = familyTransfer,
    repeatRule = repeatRule,
    createdByUid = createdByUid,
)

fun Transaction.toEntity() = TransactionEntity(
    id = id,
    title = title,
    category = category.key,
    type = type.key,
    amount = amount,
    date = date,
    budgetMonth = budgetMonth,
    isRecurring = isRecurring,
    hasInstallments = hasInstallments,
    parentTransactionId = parentTransactionId,
    installmentNumber = installmentNumber,
    totalInstallments = totalInstallments,
    originalAmount = originalAmount,
    creditCardId = creditCardId,
    statementId = statementId,
    isStatementOverridden = isStatementOverridden,
    settledByTransactionId = settledByTransactionId,
    isEarlyPayment = isEarlyPayment,
    cancelledByTransactionId = cancelledByTransactionId,
    isCancellationRefund = isCancellationRefund,
    statementPaymentId = statementPaymentId,
    isStatementPayment = isStatementPayment,
    businessDayRule = businessDayRule.key,
    // iOS writers always set these; readers treat null as "same as date / budget month".
    unadjustedDate = unadjustedDate ?: date,
    seriesPeriod = seriesPeriod ?: budgetMonth,
    fxCurrency = foreign?.currency,
    fxAmount = foreign?.amount,
    fxRateMicros = foreign?.rateMicros,
    fxRateDate = foreign?.rateDate,
    fxLockedAt = foreign?.lockedAt,
    fxEntryRateMicros = foreign?.entryRateMicros,
    fxEntryRateDate = foreign?.entryRateDate,
    fxIsReceived = foreign?.isReceivedAmount ?: false,
    fxRateSource = foreign?.rateSource,
    fxFeeBps = foreign?.feeBps,
    fxSpreadMicros = foreign?.spreadMicros,
    // A new row (no id yet) gets its own uuid from the insert trigger, or a derived one right after
    // the insert. Never the uuid of the row it was copied from.
    uuid = uuid.takeIf { id != 0L },
    walletTransferUuid = walletTransferUuid,
    familyTransfer = familyTransfer,
    repeatRule = repeatRule,
)

fun BudgetEntity.toDomain() = Budget(month, amount)
/**
 * [accountId]: the signed-in account. The uuid is the one every device derives for (account, month);
 * in a family group ([groupId]) for (group, month), with no account, so every member's phone makes
 * the same row (iOS `DBHelper.saveBudget`).
 */
fun Budget.toEntity(accountId: String, groupId: String? = null) =
    BudgetEntity(
        month, amount,
        uuid = com.arthurrios.finova.domain.importer.DeterministicIdentity.budget(if (groupId == null) accountId else "", groupId ?: "", month),
    )
