package com.arthurrios.finova.domain.wallet

import java.time.YearMonth

/**
 * The keys budgets and allocations are stored under (`currency` in `currency_budgets` and
 * `currency_budget_allocations`): a currency's shared plan ("BRL"), one wallet's own plan, the total
 * for all wallets, or the total of one of the person's own views ([WalletView]). Main's part stays in the main budget tables.
 */
object PlanKey {
    const val ALL = "all"
    private const val WALLET = "wallet:"
    const val VIEW = "view:"

    fun wallet(uuid: String) = WALLET + uuid
    fun walletUuid(key: String): String? = if (key.startsWith(WALLET)) key.removePrefix(WALLET) else null
    fun view(uuid: String) = VIEW + uuid
    fun viewUuid(key: String): String? = if (key.startsWith(VIEW)) key.removePrefix(VIEW) else null
    /** A plan over several accounts: no spending of its own, only an amount in the main currency. */
    fun isTotal(key: String) = key == ALL || key.startsWith(VIEW)
    /** A shared plan, whose key is its currency. */
    fun isShared(key: String) = !isTotal(key) && !key.startsWith(WALLET)
}

/**
 * Which plan each wallet follows in a month, and what counts in each plan. A wallet follows its own
 * plan in a month that has one (a limit or a category above 0), else its currency's shared plan.
 * With no own plans stored, every figure is the currency's, as before. Pure: a snapshot of the rows.
 */
class WalletPlans(
    wallets: List<Wallet>,
    entries: List<WalletEntry>,
    budgets: List<CurrencyBudgetRow>,
    allocations: List<CurrencyAllocationRow>,
    private val follow: (String) -> WalletFollowSettings = { WalletFollowSettings() },
    val cards: WalletCards = WalletCards.Empty,
) {
    /** Archived ones too: their spending still counts. */
    val wallets: List<Wallet> = wallets.filter { !it.isDeleted }
    private val byUuid = this.wallets.associateBy { it.uuid }
    private val entriesByWallet = entries.filter { !it.isDeleted && it.walletUuid in byUuid }.groupBy { it.walletUuid }
    private val budgetsByKey = budgets.filter { !it.isDeleted }.groupBy { it.currency }
    private val allocationsByKey = allocations.filter { !it.isDeleted }.groupBy { it.currency }
    private val owns = mutableMapOf<Pair<String, YearMonth>, Boolean>()

    /** A wallet's own rows, without its cards'. */
    fun entriesOf(walletUuid: String): List<WalletEntry> = entriesByWallet[walletUuid].orEmpty()

    /** What counts in a wallet's budget: its own rows and what was bought on its cards. */
    fun budgetEntriesOf(walletUuid: String): List<WalletEntry> = entriesOf(walletUuid) + cards.spending(walletUuid)

    /** What moves a wallet's balance: its own rows, and its cards' statements and payments. */
    fun cashEntriesOf(walletUuid: String): List<WalletEntry> = entriesOf(walletUuid) + cards.cash(walletUuid)

    fun hasOwnPlan(walletUuid: String, month: YearMonth): Boolean = owns.getOrPut(walletUuid to month) {
        val key = PlanKey.wallet(walletUuid)
        val rows = allocationsByKey[key].orEmpty()
        val settings = follow(key)
        if (key !in budgetsByKey && rows.isEmpty() && !settings.isEnabled && settings.linkedMonths.isEmpty()) return@getOrPut false
        (WalletMath.budgetAmount(month, settings, budgetsByKey[key].orEmpty(), entriesOf(walletUuid)) ?: 0) > 0 ||
            WalletMath.categoryLines(month, rows, emptyList()).isNotEmpty()
    }

    /** The plan [wallet] follows in [month]. */
    fun keyOf(wallet: Wallet, month: YearMonth): String =
        if (hasOwnPlan(wallet.uuid, month)) PlanKey.wallet(wallet.uuid) else wallet.currency

    /** The plan [wallet]'s own screen shows: the one it follows, or its own one, still empty, when there is none. */
    fun viewKey(wallet: Wallet, month: YearMonth): String =
        keyOf(wallet, month).let { if (PlanKey.isShared(it) && !exists(it, month)) PlanKey.wallet(wallet.uuid) else it }

    /** The wallets that follow a plan in a month, archived ones too. */
    fun followers(key: String, month: YearMonth): List<Wallet> {
        PlanKey.walletUuid(key)?.let { uuid -> return listOfNotNull(byUuid[uuid]) }
        return wallets.filter { it.currency == key && !hasOwnPlan(it.uuid, month) }
    }

    /** The currency a plan's money is in. Null: a wallet that is gone. */
    fun currency(key: String, main: String): String? = when {
        PlanKey.isTotal(key) -> main
        else -> PlanKey.walletUuid(key)?.let { byUuid[it]?.currency } ?: key.takeIf(PlanKey::isShared)
    }

    /** Every entry that counts in a plan, in the months its wallet follows it. Only [shown] wallets' when given. */
    fun entries(key: String, shown: ((Wallet) -> Boolean)? = null): List<WalletEntry> {
        if (PlanKey.isTotal(key)) return emptyList()
        val own = PlanKey.walletUuid(key)
        val members = if (own != null) listOfNotNull(byUuid[own]) else wallets.filter { it.currency == key }
        return members.filter { shown == null || shown(it) }.flatMap { wallet ->
            if (own != null) budgetEntriesOf(wallet.uuid) else budgetEntriesOf(wallet.uuid).filter { !hasOwnPlan(wallet.uuid, it.monthAnchor) }
        }.sortedWith(compareBy<WalletEntry> { it.date }.thenBy { it.createdAt })
    }

    fun limit(key: String, month: YearMonth): Long? =
        WalletMath.budgetAmount(month, follow(key), budgetsByKey[key].orEmpty(), entries(key))

    /** Every planned category, and every one with spending. */
    fun lines(key: String, month: YearMonth, shown: ((Wallet) -> Boolean)? = null): List<WalletMath.CategoryLine> =
        WalletMath.categoryLines(month, allocationsByKey[key].orEmpty(), entries(key, shown))

    fun used(key: String, month: YearMonth, shown: ((Wallet) -> Boolean)? = null): Long =
        WalletMath.usage(entries(key, shown), month).values.sum()

    /** How a category's amount repeats in a plan, in [month]. */
    fun repeatRule(key: String, month: YearMonth, categoryKey: String): String? =
        allocationsByKey[key].orEmpty().filter { it.categoryKey == categoryKey && it.month == month && !it.isRecurring }.maxByOrNull { it.id }?.repeatRule

    fun repeats(key: String, month: YearMonth, categoryKey: String): Boolean {
        val rows = allocationsByKey[key].orEmpty().filter { it.categoryKey == categoryKey && it.month <= month }
        val own = rows.filter { it.month == month && !it.isRecurring }.maxByOrNull { it.id }
        return if (own != null) own.repeatRule != null else rows.any { it.isRecurring }
    }

    /** An amount above 0 in [month]: the plan exists. */
    fun exists(key: String, month: YearMonth): Boolean =
        (limit(key, month) ?: 0) > 0 || WalletMath.categoryLines(month, allocationsByKey[key].orEmpty(), emptyList()).isNotEmpty()

    /**
     * The plans that count in [month]: the ones an open wallet follows, and the ones only archived
     * wallets do when they still have a budget or spending (as the Budgets tab lists them).
     */
    fun keys(month: YearMonth): List<String> {
        val open = wallets.filter { !it.isArchived }.map { keyOf(it, month) }.toMutableSet()
        for (wallet in wallets.filter { it.isArchived }) {
            val key = keyOf(wallet, month)
            if (key in open) continue
            val spent = budgetEntriesOf(wallet.uuid).filter { it.kind == WalletEntryKind.Expense }
            val counts = if (PlanKey.isShared(key)) budgetsByKey[key].orEmpty().any { it.amount > 0 } || spent.any { it.monthAnchor >= month }
            else spent.any { it.monthAnchor == month }
            if (counts) open += key
        }
        return open.sorted()
    }

    /** The plan a new amount for [wallet] goes to, and whether the person must choose between it and the shared one. */
    fun target(wallet: Wallet, month: YearMonth): Target {
        if (hasOwnPlan(wallet.uuid, month)) return Target(PlanKey.wallet(wallet.uuid), asks = false)
        if (!exists(wallet.currency, month)) return Target(PlanKey.wallet(wallet.uuid), asks = false)
        val open = wallets.count { !it.isArchived && it.currency == wallet.currency }
        return Target(wallet.currency, asks = open > 1)
    }

    data class Target(val key: String, val asks: Boolean)
}
