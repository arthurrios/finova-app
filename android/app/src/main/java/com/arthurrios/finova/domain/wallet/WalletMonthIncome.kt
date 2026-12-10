package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.model.Transaction
import java.time.LocalDate
import java.time.YearMonth

/**
 * "Income this month" on the Wallets tab: every account's outside income for one month, each in its
 * own currency, and one total in the main currency. Transfers between the user's own accounts are
 * never income, and fees or IOF are not taken off. Port of WalletMonthIncome.swift.
 */
data class WalletMonthIncome(
    val month: YearMonth,
    val mainCurrency: String,
    /** Main account first, then each wallet in the user's order. */
    val rows: List<Row>,
    /** Every row that has a value in the main currency. A row with a missing rate is left out. */
    val totalMainMinor: Long,
    val isEstimate: Boolean,
    /** Currencies left out of the total because no rate is known (offline). Sorted. */
    val missingRateCurrencies: List<String>,
) {
    data class Row(
        /** Null for the main account. */
        val walletUuid: String?,
        /** Null for the main account (the screen names it). */
        val name: String?,
        val currency: String,
        /** The account's income in its own currency. */
        val ownMinor: Long,
        /** The same income in the main currency. Null while a rate it needs is missing. */
        val mainMinor: Long?,
        /** Part of [mainMinor] uses today's rate: the screen shows "≈". */
        val isEstimate: Boolean,
    ) {
        val isMain: Boolean get() = walletUuid == null
    }

    val isEmpty: Boolean get() = rows.all { it.ownMinor == 0L }

    companion object {
        /** A plain income of the wallet's own: never a transfer leg or a split part. */
        fun isCountedIncome(e: WalletEntry): Boolean =
            !e.isDeleted && e.kind == WalletEntryKind.Income && e.transferUuid == null && e.splitOfTransactionId == null

        /**
         * The main account's counted income in [month], in the main currency (a foreign-currency
         * salary counts its reais), without the main legs of wallet transfers.
         */
        fun mainIncome(rows: List<Transaction>, month: YearMonth): Long =
            rows.filter { it.budgetMonth == month && BudgetFollowsIncome.isCountedIncome(it) && !it.isWalletTransfer }
                .sumOf { it.amount }

        /**
         * The summary for [month]. [wallets] are the wallets to show, in order (one with no income
         * still gets a row). [todayRates] are main currency per 1 unit × 1,000,000. An entry dated
         * after [today] has not arrived yet.
         *
         * An entry that arrived and kept its value in the main currency on the day received uses
         * that value. Any other entry uses today's rate and makes its row an estimate.
         */
        fun summary(
            month: YearMonth,
            mainCurrency: String,
            mainIncomeMinor: Long,
            wallets: List<Wallet>,
            entries: List<WalletEntry>,
            todayRates: Map<String, Long>,
            today: LocalDate,
        ): WalletMonthIncome {
            val rows = mutableListOf(Row(null, null, mainCurrency, mainIncomeMinor, mainIncomeMinor, false))
            val byWallet = entries.filter { isCountedIncome(it) && it.monthAnchor == month }.groupBy { it.walletUuid }
            val missing = sortedSetOf<String>()
            for (wallet in wallets) {
                val incomes = byWallet[wallet.uuid].orEmpty()
                val own = incomes.sumOf { it.amountMinor }
                var main: Long? = 0L
                var estimate = false
                for (e in incomes) {
                    val kept = e.counterAmountMinor
                    if (!e.date.isAfter(today) && e.counterCurrency == mainCurrency && kept != null) {
                        main = main?.plus(kept)
                        continue
                    }
                    val rate = todayRates[wallet.currency]?.takeIf { it > 0 }
                    if (rate == null) {
                        main = null
                        break
                    }
                    estimate = true
                    main = main?.plus(FxConversion.convert(e.amountMinor, wallet.currency, rate, mainCurrency))
                }
                if (main == null) missing += wallet.currency
                rows += Row(wallet.uuid, wallet.name, wallet.currency, own, main, estimate && main != null)
            }
            return WalletMonthIncome(
                month = month,
                mainCurrency = mainCurrency,
                rows = rows,
                totalMainMinor = rows.mapNotNull { it.mainMinor }.sum(),
                isEstimate = rows.any { it.isEstimate },
                missingRateCurrencies = missing.toList(),
            )
        }

        /** Active wallets always show; an archived one only when it had income in [month]. */
        fun shownWallets(all: List<Wallet>, entries: List<WalletEntry>, month: YearMonth): List<Wallet> {
            val withIncome = entries.filter { isCountedIncome(it) && it.monthAnchor == month }.map { it.walletUuid }.toSet()
            return all.filter { !it.isDeleted && (!it.isArchived || it.uuid in withIncome) }
        }
    }
}
