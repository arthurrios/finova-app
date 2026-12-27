package com.arthurrios.finova.debug

import com.arthurrios.finova.data.repo.AllocationRepository
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.fx.ForeignAmount
import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.fx.FxDay
import com.arthurrios.finova.domain.fx.FxQuote
import com.arthurrios.finova.domain.fx.FxSource
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.TransactionDraft
import java.time.LocalDate
import java.time.YearMonth

/**
 * Debug builds only (MainActivity checks): fills an empty database with seven months of plain
 * transactions, budgets, repeating allocations and a starting balance, so screens (the budget
 * history most of all) can be checked on the emulator. Some months deliberately go over plan. The
 * iOS counterpart is DemoSeedGenerator.
 */
object DebugSeeder {
    suspend fun seedIfEmpty(
        repository: FinanceRepository,
        allocations: AllocationRepository? = null,
        today: LocalDate = LocalDate.now(),
        fx: com.arthurrios.finova.data.fx.ForeignCurrencyService? = null,
        categories: com.arthurrios.finova.data.repo.CategoryRepository? = null,
    ) {
        if (!repository.isEmpty()) return
        // A user-made category, as on iOS (DemoSeedGenerator.insertPetsCategory). Android has no paw
        // icon yet, so it takes the donations heart.
        categories?.let {
            it.ensureBuiltIns()
            it.upsertSeeded(Pets, name = "Pets", iconAsset = "lucide_iconDonations", colorIndex = 2, language = "en")
        }
        val thisMonth = YearMonth.from(today)
        // Spending that moves from month to month, so the history has hits and misses.
        val groceries = listOf(598_40, 702_15, 655_80, 612_35, 731_90, 580_10, 640_00)
        val meals = listOf(162_00, 184_00, 251_50, 140_00, 199_90, 236_00, 120_00)
        val rows = (-6..1).flatMap { offset ->
            val month = thisMonth.plusMonths(offset.toLong())
            val index = (offset + 6).coerceAtMost(groceries.lastIndex)
            listOf(
                row("Salary", TransactionCategory.Salary, TransactionType.Income, 8_500_00, month, 5),
                row("Rent", TransactionCategory.HomeMaintenance, TransactionType.Expense, 2_400_00, month, 10),
                row("Supermarket", TransactionCategory.Groceries, TransactionType.Expense, groceries[index].toLong(), month, 12),
                row("Electricity", TransactionCategory.Utilities, TransactionType.Expense, 238_90, month, 15),
                row("Dinner out", TransactionCategory.Meals, TransactionType.Expense, meals[index].toLong(), month, 21),
                row("Gym", TransactionCategory.Fitness, TransactionType.Expense, 129_00, month, 25),
            ) + listOfNotNull(
                categories?.let { row("Pet food – Biscuit", Pets, TransactionType.Expense, 189_90, month, 8) },
            )
        }
        repository.addAll(rows)
        repository.addRecurring(
            TransactionDraft("Netflix", TransactionCategory.Subscriptions, TransactionType.Expense, 55_90, thisMonth.minusMonths(3).atDay(8)),
            today,
        )
        repository.addInstallments(
            TransactionDraft("Smart TV", TransactionCategory.Entertainment, TransactionType.Expense, 3_600_00, thisMonth.minusMonths(1).atDay(20)),
            count = 10,
        )
        (-6..1).forEach { repository.setBudget(Budget(thisMonth.plusMonths(it.toLong()), 5_000_00)) }
        allocations?.let { repo ->
            val start = thisMonth.minusMonths(6)
            repo.create(TransactionCategory.Groceries, 650_00, start, repeating = true, endMonth = null, today = today)
            repo.create(TransactionCategory.Meals, 200_00, start, repeating = true, endMonth = null, today = today)
            repo.create(TransactionCategory.Utilities, 250_00, start, repeating = true, endMonth = null, today = today)
        }
        repository.setBalanceOffset(1_250_00, userEdit = false)
        fx?.let { seedForeignSalary(repository, it, today) }
    }

    /**
     * One US$ income two days ahead, so it is live and shows the % badge. The rates are seeded too,
     * so the screenshot needs no network: entry 5.3381, newest 5.7651 (+8.0%). BRL only, like iOS.
     */
    private suspend fun seedForeignSalary(
        repository: FinanceRepository,
        fx: com.arthurrios.finova.data.fx.ForeignCurrencyService,
        today: LocalDate,
    ) {
        if (fx.appCurrency != "BRL") return
        val now = System.currentTimeMillis() / 1000
        val latest = FxQuote("USD", "BRL", today.toString(), 5_765_100, FxSource.Market, quotedAt = now)
        fx.store.store(latest, "latest", fetchedAt = now)
        val foreign = ForeignAmount(
            currency = "USD", amount = 500_000, entryRateMicros = 5_338_100,
            entryRateDate = FxDay.epoch(today.minusDays(14).toString()),
        )
        val payday = today.plusDays(2)
        repository.add(
            Transaction(
                title = "Salary – Acme Inc.",
                category = TransactionCategory.Salary,
                type = TransactionType.Income,
                amount = FxConversion.convert(foreign, latest.rateMicros, "BRL"),
                date = payday,
                budgetMonth = YearMonth.from(payday),
                foreign = foreign,
            )
        )
    }

    /**
     * `--ez finova.debug.wallets true`: a US$ wallet and a € wallet with transfers, expenses, a
     * repeating income, budgets and saved rates (today and each month close), so the Wallets and
     * Budgets tabs can be checked offline. Only when there is no wallet yet. BRL main only.
     */
    suspend fun seedWallets(
        wallets: com.arthurrios.finova.domain.wallet.WalletService,
        fx: com.arthurrios.finova.data.fx.ForeignCurrencyService,
        today: LocalDate = LocalDate.now(),
    ) {
        if (fx.appCurrency != "BRL" || wallets.hasWallets()) return
        val now = System.currentTimeMillis() / 1000
        val thisMonth = YearMonth.from(today)
        val rates = mapOf("USD" to 5_420_000L, "EUR" to 6_150_000L)
        for ((code, rate) in rates) {
            fx.store.store(FxQuote(code, "BRL", today.toString(), rate, FxSource.Market, quotedAt = now), "latest", fetchedAt = now)
            (1..6).forEach { back ->
                val month = thisMonth.minusMonths(back.toLong())
                val day = month.atEndOfMonth().toString()
                val close = rate - back * 40_000L
                fx.store.store(FxQuote(code, "BRL", day, close, FxSource.Market, quotedAt = now), "close:$day", fetchedAt = now)
            }
        }
        val usd = wallets.createWallet("Dollar account", "USD", 300_00, thisMonth.minusMonths(5).atDay(1))
        val eur = wallets.createWallet("Euro trip", "EUR", 0, thisMonth.minusMonths(2).atDay(1))
        val main = com.arthurrios.finova.domain.wallet.WalletTransferSide.Main
        val toUsd = com.arthurrios.finova.domain.wallet.WalletTransferSide.Of(usd.uuid)
        val toEur = com.arthurrios.finova.domain.wallet.WalletTransferSide.Of(eur.uuid)
        (5 downTo 0).forEach { back ->
            val month = thisMonth.minusMonths(back.toLong())
            wallets.transfer(main, toUsd, 2_000_00, 365_00 + back * 3_00L, month.atDay(3), marketRateMicros = rates.getValue("USD"))
            listOf(
                Triple("Coffee & lunch", TransactionCategory.Meals, 180_00L + back * 11_00),
                Triple("Groceries", TransactionCategory.Groceries, 140_00L + (back % 3) * 25_00),
                Triple("Spotify", TransactionCategory.Subscriptions, 11_99L),
            ).forEachIndexed { i, (title, category, amount) ->
                wallets.addEntry(usd.uuid, com.arthurrios.finova.domain.wallet.WalletEntryKind.Expense, amount, month.atDay(6 + i * 5), title, category.key)
            }
        }
        wallets.addRecurring(
            com.arthurrios.finova.domain.wallet.WalletService.SeriesDraft(
                usd.uuid, com.arthurrios.finova.domain.wallet.WalletEntryKind.Income, 250_00, thisMonth.minusMonths(3).atDay(15),
                title = "Freelance", category = TransactionCategory.Salary.key,
            )
        )
        wallets.transfer(toUsd, main, 100_00, 538_00, thisMonth.atDay(2), marketRateMicros = rates.getValue("USD"))
        (2 downTo 0).forEach { back ->
            val month = thisMonth.minusMonths(back.toLong())
            wallets.transfer(main, toEur, 1_500_00, 238_00, month.atDay(4), marketRateMicros = rates.getValue("EUR"))
            wallets.addEntry(eur.uuid, com.arthurrios.finova.domain.wallet.WalletEntryKind.Expense, 95_00 + back * 20_00L, month.atDay(12), "Hotel", TransactionCategory.Travel.key)
        }
        wallets.setBudget("USD", thisMonth.minusMonths(5), 600_00)
        wallets.setBudget("EUR", thisMonth.minusMonths(2), 200_00)
        wallets.createAllocation("USD", thisMonth.minusMonths(5), TransactionCategory.Meals.key, 250_00, repeating = true)
        wallets.createAllocation("USD", thisMonth.minusMonths(5), TransactionCategory.Groceries.key, 180_00, repeating = true)
    }

    /** The demo custom category; same key as the iOS demo seed. */
    private val Pets = TransactionCategory.fromKey("custom_demo_pets")

    private fun row(title: String, category: TransactionCategory, type: TransactionType, amount: Long, month: YearMonth, day: Int) =
        Transaction(
            title = title,
            category = category,
            type = type,
            amount = amount,
            date = month.atDay(day.coerceAtMost(month.lengthOfMonth())),
            budgetMonth = month,
        )
}
