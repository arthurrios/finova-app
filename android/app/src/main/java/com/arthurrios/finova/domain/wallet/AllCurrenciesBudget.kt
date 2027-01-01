package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.fx.FxMath
import com.arthurrios.finova.domain.history.BudgetForecast
import com.arthurrios.finova.domain.history.BudgetHistory
import com.arthurrios.finova.domain.history.BudgetHistoryFilter
import java.time.YearMonth
import kotlin.math.roundToInt

/**
 * "All" in the Budgets tab: every currency's budget, month by month, converted to the main currency
 * and stacked. Port of AllCurrenciesBudget.swift. It only reads, converts and sums: the past from
 * [BudgetHistory.wholeMonth], the months ahead from [BudgetForecast.figures]. Pure.
 */
data class CurrencyBudgetHistory(
    val currency: String,
    val history: BudgetHistory,
    val forecast: BudgetForecast,
    /** The Budgets tab key ([BudgetKey]) when it is not the currency: the main-currency wallets. */
    val key: String? = null,
) {
    val id: String get() = key ?: currency
}

/**
 * What the Budgets tab keys a budget by: a currency code, or the wallets in the main currency (2.0:
 * wallets in any currency). Those wallets keep their own budget under the plain currency code, so only
 * the screen layer needs the second key.
 */
object BudgetKey {
    const val WALLETS_SUFFIX = "+wallets"

    fun mainWallets(mainCurrency: String) = mainCurrency + WALLETS_SUFFIX
    fun isMainWallets(key: String) = key.endsWith(WALLETS_SUFFIX)
    /** The currency a key's money is in. */
    fun currency(key: String) = if (isMainWallets(key)) key.dropLast(WALLETS_SUFFIX.length) else key
}

/** The rate each currency is converted at, per month. */
data class RateBook(
    val mainCurrency: String,
    val current: YearMonth,
    /** Today's rate per currency (main per 1 unit × 1,000,000). */
    val today: Map<String, Long> = emptyMap(),
    /** Closing rate per currency and past month. */
    val closes: Map<String, Map<YearMonth, Long>> = emptyMap(),
) {
    enum class Source {
        /** The main currency: nothing to convert. */
        SameCurrency,
        /** Today's rate: the open month and the months ahead. */
        Today,
        /** A past month's closing rate (its last day), saved forever. */
        MonthClose,
        /** A past month whose closing rate is not downloaded yet: today's rate stands in, shown "≈". */
        TodayForPast,
    }

    data class Rate(val rateMicros: Long, val source: Source)

    /** Null when there is no rate at all for that currency. */
    fun rate(currency: String, month: YearMonth): Rate? {
        if (currency == mainCurrency) return Rate(FxMath.MICROS_PER_UNIT, Source.SameCurrency)
        if (month >= current) return today[currency]?.let { Rate(it, Source.Today) }
        closes[currency]?.get(month)?.let { return Rate(it, Source.MonthClose) }
        return today[currency]?.let { Rate(it, Source.TodayForPast) }
    }

    companion object {
        /** The day whose close a past month is converted at: its last day, "yyyy-MM-dd". */
        fun closeDay(month: YearMonth): String = month.atEndOfMonth().toString()
    }
}

/** One month of every currency, in the main currency. */
data class AllCurrenciesMonth(
    val month: YearMonth,
    /** A month ahead: its figures are the projection. */
    val isForecast: Boolean,
    val isCurrent: Boolean,
    /** Main currency first, then the others A→Z. Only currencies with a budget or spending. */
    val segments: List<Segment>,
    /** Currencies with a budget or spending this month but no rate: left out of the totals. */
    val missing: List<String>,
    /** The [missing] currencies' figures in their own money. Their own line needs no rate. */
    val unconverted: List<OwnFigures> = emptyList(),
) {
    data class Segment(
        val currency: String,
        val usedOriginal: Long,
        val budgetOriginal: Long,
        /** Converted and rounded to whole main minor units. */
        val usedMain: Long,
        val budgetMain: Long,
        val rate: RateBook.Rate,
        /** [BudgetKey] when it is not the currency (the main-currency wallets). */
        val key: String? = null,
    ) {
        val id: String get() = key ?: currency
        val isConverted: Boolean get() = rate.source != RateBook.Source.SameCurrency
        val percentUsed: Int? get() = if (budgetOriginal > 0) (usedOriginal.toDouble() / budgetOriginal * 100).roundToInt() else null
    }

    data class OwnFigures(val currency: String, val used: Long, val budget: Long, val key: String? = null) {
        val id: String get() = key ?: currency
    }

    /** The sum of the rounded segments, so the breakdown always adds up to the bar. */
    val totalUsed: Long get() = segments.sumOf { it.usedMain }
    val totalBudget: Long get() = segments.sumOf { it.budgetMain }
    val hasPlan: Boolean get() = totalBudget > 0
    val isOver: Boolean get() = hasPlan && totalUsed > totalBudget
    /** Some money was converted, so the totals are approximate ("≈"). */
    val isApproximate: Boolean get() = segments.any { it.isConverted }
    val percentUsed: Int? get() = if (hasPlan) (totalUsed.toDouble() / totalBudget * 100).roundToInt() else null
    val isEmpty: Boolean get() = segments.isEmpty() && missing.isEmpty()

    /** By [BudgetKey] (a currency code, or the main-currency wallets). */
    fun segment(id: String): Segment? = segments.firstOrNull { it.id == id }

    /** A key's figures in its own money, with or without a rate. Null when it had nothing this month. */
    fun ownFigures(id: String): OwnFigures? =
        segment(id)?.let { OwnFigures(it.currency, it.usedOriginal, it.budgetOriginal, it.key) }
            ?: unconverted.firstOrNull { it.id == id }
}

data class AllCurrenciesBudgetSummary(
    val mainCurrency: String,
    val current: YearMonth,
    /** [BudgetKey]s: main first, then A→Z (the main-currency wallets right after it). */
    val currencies: List<String>,
    /** Past months then months ahead, oldest first. */
    val months: List<AllCurrenciesMonth>,
) {
    val pastMonths: List<AllCurrenciesMonth> get() = months.filter { !it.isForecast }
    val forecastMonths: List<AllCurrenciesMonth> get() = months.filter { it.isForecast }
    val isEmpty: Boolean get() = months.all { it.segments.isEmpty() }
    fun month(month: YearMonth): AllCurrenciesMonth? = months.firstOrNull { it.month == month }

    /** Currencies left out of some month for want of a rate. */
    val missingRates: List<String> get() = currencies.filter { code -> months.any { code in it.missing } }

    companion object {
        val Empty = AllCurrenciesBudgetSummary("", YearMonth.of(2000, 1), emptyList(), emptyList())

        /**
         * [totals]: what was set for every account together, by month. What no account has of it yet is
         * a segment of its own ([PlanKey.ALL]), with nothing spent.
         */
        fun of(histories: List<CurrencyBudgetHistory>, rates: RateBook, mainCurrency: String, totals: Map<YearMonth, Long> = emptyMap()): AllCurrenciesBudgetSummary {
            val ordered = histories.sortedWith(compareBy<CurrencyBudgetHistory> { it.id != mainCurrency }.thenBy { it.id })
            val current = rates.current
            // The union of every currency's window, the newest MAXIMUM_WINDOW_MONTHS.
            val past = ordered.flatMap { it.history.months }.toSet().filter { it <= current }.sorted()
                .takeLast(BudgetHistory.MAXIMUM_WINDOW_MONTHS)
            val ahead = ordered.flatMap { h -> h.forecast.months.map { it.month } }.toSet().filter { it > current }.sorted()

            fun build(month: YearMonth, isForecast: Boolean): AllCurrenciesMonth {
                val segments = mutableListOf<AllCurrenciesMonth.Segment>()
                val missing = mutableListOf<String>()
                val unconverted = mutableListOf<AllCurrenciesMonth.OwnFigures>()
                for (item in ordered) {
                    val figures: Pair<Long, Long>? = if (isForecast) {
                        item.forecast.figures(BudgetHistoryFilter.WholeMonth).firstOrNull { it.month == month }?.let { it.expected to it.planned }
                    } else {
                        item.history.wholeMonth.month(month)?.let { it.spent to it.planned }
                    }
                    if (figures == null || (figures.first <= 0 && figures.second <= 0)) continue
                    val rate = rates.rate(item.currency, month)
                    if (rate == null) {
                        missing += item.id
                        unconverted += AllCurrenciesMonth.OwnFigures(item.currency, figures.first, figures.second, item.key)
                        continue
                    }
                    segments += AllCurrenciesMonth.Segment(
                        item.currency, figures.first, figures.second,
                        convert(figures.first, item.currency, rate, mainCurrency),
                        convert(figures.second, item.currency, rate, mainCurrency), rate, item.key,
                    )
                }
                val left = (totals[month] ?: 0) - segments.sumOf { it.budgetMain }
                if (left > 0) segments += AllCurrenciesMonth.Segment(
                    mainCurrency, 0, left, 0, left, RateBook.Rate(FxMath.MICROS_PER_UNIT, RateBook.Source.SameCurrency), PlanKey.ALL,
                )
                return AllCurrenciesMonth(month, isForecast, month == current, segments, missing, unconverted)
            }

            return AllCurrenciesBudgetSummary(
                mainCurrency, current, ordered.map { it.id } + (if (totals.isEmpty()) emptyList() else listOf(PlanKey.ALL)),
                past.map { build(it, false) } + ahead.map { build(it, true) },
            )
        }

        /** No fee and no spread: this is a view, not a transfer. */
        fun convert(amount: Long, currency: String, rate: RateBook.Rate, main: String): Long {
            if (rate.source == RateBook.Source.SameCurrency || amount == 0L) return amount
            return FxConversion.convert(amount, currency, rate.rateMicros, main)
        }
    }
}
