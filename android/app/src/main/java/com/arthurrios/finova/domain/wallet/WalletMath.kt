package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.time.BusinessDayAdjuster
import com.arthurrios.finova.domain.time.OccurrenceDates
import java.security.MessageDigest
import java.time.LocalDate
import java.time.YearMonth
import java.util.UUID

/** The pure wallet rules: no store, no clock. Shared by [WalletService] and the screens. */
object WalletMath {
    /** What [minor] of [from] is worth in [to]. [rate]: main currency per unit × 1,000,000. Null while a rate is missing. */
    fun crossAmount(minor: Long, from: String, to: String, main: String, rate: (String) -> Long?): Long? {
        if (from == to) return minor
        fun of(code: String) = if (code == main) com.arthurrios.finova.domain.fx.FxMath.MICROS_PER_UNIT else rate(code)
        val sent = of(from) ?: return null
        val received = of(to)?.takeIf { it > 0 } ?: return null
        val digits = com.arthurrios.finova.domain.fx.FxCurrency.digits(to) - com.arthurrios.finova.domain.fx.FxCurrency.digits(from)
        return Math.round(minor.toDouble() * sent / received * Math.pow(10.0, digits.toDouble()))
    }


    /** Opening balance + every live entry up to [asOf] (inclusive). Null [asOf] counts every entry. */
    fun balance(wallet: Wallet, entries: List<WalletEntry>, asOf: LocalDate? = null): Long =
        wallet.openingBalanceMinor + entries
            .filter { it.walletUuid == wallet.uuid && !it.isDeleted && (asOf == null || !it.date.isAfter(asOf)) }
            .sumOf { it.signedAmount }

    /**
     * What really became available in a currency each month: income from outside + transfers in −
     * transfers out. A month that ends below 0 shows 0 and carries the minus into the next month
     * that has activity, so over time every unit counts once (plan §5, Q4 = (b)).
     */
    fun netAvailable(inflow: Map<YearMonth, Long>, outflow: Map<YearMonth, Long>): Map<YearMonth, Long> {
        if (outflow.isEmpty()) return inflow
        val out = linkedMapOf<YearMonth, Long>()
        var carry = 0L
        for (month in (inflow.keys + outflow.keys).sorted()) {
            val value = (inflow[month] ?: 0) - (outflow[month] ?: 0) + carry
            if (value < 0) {
                out[month] = 0
                carry = value
            } else {
                out[month] = value
                carry = 0
            }
        }
        return out
    }

    /** Money that arrived per month (incomes and transfers in), before what went back to Main. */
    fun incomeByMonth(entries: List<WalletEntry>): Map<YearMonth, Long> =
        entries.filter { !it.isDeleted && (it.kind == WalletEntryKind.Income || it.kind == WalletEntryKind.TransferIn) }
            .groupBy { it.monthAnchor }.mapValues { (_, list) -> list.sumOf { it.amountMinor } }

    /** Money sent back to Main per month. */
    fun transfersOutByMonth(entries: List<WalletEntry>): Map<YearMonth, Long> =
        entries.filter { !it.isDeleted && it.kind == WalletEntryKind.TransferOut }
            .groupBy { it.monthAnchor }.mapValues { (_, list) -> list.sumOf { it.amountMinor } }

    /** Money available per month in a wallet currency, from its live entries. */
    fun availableByMonth(entries: List<WalletEntry>): Map<YearMonth, Long> {
        val inflow = mutableMapOf<YearMonth, Long>()
        val outflow = mutableMapOf<YearMonth, Long>()
        for (e in entries) {
            if (e.isDeleted) continue
            when (e.kind) {
                WalletEntryKind.Income, WalletEntryKind.TransferIn -> inflow[e.monthAnchor] = (inflow[e.monthAnchor] ?: 0) + e.amountMinor
                WalletEntryKind.TransferOut -> outflow[e.monthAnchor] = (outflow[e.monthAnchor] ?: 0) + e.amountMinor
                WalletEntryKind.Expense, WalletEntryKind.Adjustment -> Unit
            }
        }
        return netAvailable(inflow, outflow)
    }

    /**
     * Reais sent to wallets per budget month: the main legs of main → wallet transfers. They lower
     * the main follows-income (Q4 = (b)); reais received from a wallet are already income rows.
     */
    fun mainTransfersOutByMonth(rows: List<Transaction>): Map<YearMonth, Long> =
        rows.filter { it.isWalletTransfer && it.type == TransactionType.Expense }
            .groupBy { it.budgetMonth }.mapValues { (_, list) -> list.sumOf { it.amount } }

    /** Wallet expenses of one currency's entries in a month, by category key ("miscellaneous" when none). */
    fun usage(entries: List<WalletEntry>, month: YearMonth): Map<String, Long> =
        entries.filter { !it.isDeleted && it.kind == WalletEntryKind.Expense && it.monthAnchor == month }
            .groupBy { it.category ?: TransactionCategory.Miscellaneous.key }
            .mapValues { (_, list) -> list.sumOf { it.amountMinor } }

    /**
     * The month's budget: `percent × money available` when the month follows income (the switch, or its own link),
     * otherwise the amount set for that month or, if none, the last amount set before it.
     */
    fun budgetAmount(
        month: YearMonth,
        settings: WalletFollowSettings,
        budgets: List<CurrencyBudgetRow>,
        entries: List<WalletEntry>,
    ): Long? {
        val start = settings.startMonth
        val isLinked = month in settings.linkedMonths
        if (isLinked || (settings.isEnabled && (start == null || month >= start) && month !in settings.optedOutMonths)) {
            return BudgetFollowsIncome.budget(availableByMonth(entries)[month] ?: 0, if (isLinked) 100 else settings.percent)
        }
        return budgets.filter { !it.isDeleted && it.month <= month }.maxByOrNull { it.month }?.amount
    }

    data class CategoryLine(val categoryKey: String, val allocated: Long, val used: Long)

    /**
     * Allocations that apply to [month]: for each category, the month's own row, else the latest
     * repeating row up to it ([WalletAllocationPlan]). Plus every category with spending but no
     * allocation (allocated 0).
     */
    fun categoryLines(month: YearMonth, allocations: List<CurrencyAllocationRow>, entries: List<WalletEntry>): List<CategoryLine> {
        val allocated = linkedMapOf<String, Long>()
        allocations.filter { !it.isDeleted && it.month <= month }
            .sortedWith(compareByDescending<CurrencyAllocationRow> { it.month }.thenBy { it.isRecurring }.thenByDescending { it.id })
            .forEach { row ->
                if (row.categoryKey in allocated) return@forEach
                if (row.month == month || row.isRecurring) allocated[row.categoryKey] = row.amount
            }
        val used = usage(entries, month)
        val keys = allocated.filterValues { it > 0 }.keys + used.keys
        return keys.map { CategoryLine(it, allocated[it] ?: 0, used[it] ?: 0) }
            .sortedWith(compareByDescending<CategoryLine> { it.allocated }.thenByDescending { it.used }.thenBy { it.categoryKey })
    }

    fun installmentAmount(total: Long, count: Int, number: Int): Long {
        val each = total / count
        return if (number == 1) total - each * (count - 1) else each
    }

    /** The picked day of month in [month] (31 falls back to the month's last day), and where the rule moves it. */
    fun pair(picked: LocalDate, month: YearMonth, rule: BusinessDayRule): Pair<LocalDate, LocalDate> {
        val unadjusted = OccurrenceDates.occurrence(picked.dayOfMonth, month)
        return unadjusted to BusinessDayAdjuster.adjust(unadjusted, rule)
    }

    /** The wallet's fixed fee to receive money in its own currency. Zero when it is in the main currency. */
    fun receiveFee(wallet: Wallet): Long =
        if ((wallet.costs.fixedFeeCurrency ?: wallet.currency) == wallet.currency) wallet.costs.fixedFeeMinor else 0

    /** Same order as iOS `WalletLedger.category`: a stored key, else salary for income and miscellaneous otherwise. */
    fun category(key: String?, isIncome: Boolean): TransactionCategory =
        if (key.isNullOrEmpty()) (if (isIncome) TransactionCategory.Salary else TransactionCategory.Miscellaneous)
        else TransactionCategory.fromKey(key)
}

/**
 * Name-based uuids for generated rows, the same as iOS `DeterministicIdentity` (RFC 4122 v5,
 * SHA-1, the app's fixed namespace), so two devices make the same row and a re-run never duplicates.
 */
object DeterministicIdentity {
    private val namespace: UUID = UUID.fromString("6E9C1B7A-4F3D-4A21-9E62-8D5C0A17B3F4")

    fun v5(name: String): String {
        val sha = MessageDigest.getInstance("SHA-1")
        val ns = java.nio.ByteBuffer.allocate(16).putLong(namespace.mostSignificantBits).putLong(namespace.leastSignificantBits).array()
        sha.update(ns)
        sha.update(name.toByteArray(Charsets.UTF_8))
        val bytes = sha.digest().copyOf(16)
        bytes[6] = ((bytes[6].toInt() and 0x0F) or 0x50).toByte()
        bytes[8] = ((bytes[8].toInt() and 0x3F) or 0x80).toByte()
        val hex = bytes.joinToString("") { "%02X".format(it) }
        return listOf(hex.substring(0, 8), hex.substring(8, 12), hex.substring(12, 16), hex.substring(16, 20), hex.substring(20, 32)).joinToString("-")
    }

    /** iOS keys months by the month's first second (local time); the same month here gives the same value. */
    fun monthKey(month: YearMonth): Long =
        month.atDay(1).atStartOfDay(java.time.ZoneId.systemDefault()).toEpochSecond()

    fun walletRecurringInstance(seriesUuid: String, month: YearMonth): String = v5("walletinstance|$seriesUuid|${monthKey(month)}")

    fun walletInstallment(seriesUuid: String, installmentNumber: Int): String = v5("walletinstallment|$seriesUuid|$installmentNumber")
}
