package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.BalanceCommitment
import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.allocation.UnallocatedSpending
import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth

/**
 * "All wallets" on the dashboard: the main account and every wallet added up, in the main currency.
 * Twin of iOS `AllWallets.swift`. It only reads and sums: every figure is the sum of what each
 * account's own screen shows, and the only rows it joins are the two sides of a transfer.
 */
class AllWallets(
    val main: String,
    val plans: WalletPlans,
    private val rates: RateBook,
    /** The accounts left out of this view: wallet uuids, and [MAIN] for the main account. */
    out: Set<String> = emptySet(),
    /** One of the person's own views: only its accounts count, and [out] is not used. */
    val view: WalletView? = null,
    /** The plan with the amounts set for all these accounts together. Null: none (a view of a group's wallets). */
    val totalKey: String? = view?.key ?: PlanKey.ALL,
) {
    private val open = plans.wallets.filter { !it.isArchived }
    private val out: Set<String> = if (view != null) view.leftOut(plans.wallets) else out.takeUnless { MAIN in it && open.all { w -> w.uuid in out } }.orEmpty()
    val showsMain: Boolean = MAIN !in this.out

    /** Open accounts, and how many of them this view counts. */
    val accountCount: Int = open.size + 1
    val shownCount: Int = open.count(::shows) + if (showsMain) 1 else 0

    fun shows(wallet: Wallet): Boolean = wallet.uuid !in out

    // ---- Sums ----------------------------------------------------------------------------------

    /** A sum in the main currency. */
    data class Total(
        val minor: Long = 0,
        /** Money from another currency is in it, so it is shown with "≈". */
        val isConverted: Boolean = false,
        /** Currencies left out because no rate is known yet. */
        val missing: List<String> = emptyList(),
    )

    private class Money(val currency: String, val minor: Long)

    /** Each currency's total is rounded to whole cents, then added. */
    private fun sum(items: List<Money>, rate: (String) -> Long?): Total {
        var minor = 0L
        var converted = false
        val missing = sortedSetOf<String>()
        for ((code, list) in items.groupBy { it.currency }) {
            val own = list.sumOf { it.minor }
            if (code == main) { minor += own; continue }
            val micros = rate(code)
            if (micros == null) { missing += code; continue }
            converted = true
            minor += FxConversion.convert(own, code, micros, main)
        }
        return Total(minor, converted, missing.toList())
    }

    fun rate(currency: String, month: YearMonth): Long? = rates.rate(currency, month)?.rateMicros
    private fun todayRate(currency: String): Long? = rate(currency, rates.current)

    // ---- Balance -------------------------------------------------------------------------------

    /** The balance at the end of [day], with the main account's balance then. */
    fun balance(mainBalance: Long, day: LocalDate): Total = sum(
        (if (showsMain) listOf(Money(main, mainBalance)) else emptyList()) +
            open.filter(::shows).map { Money(it.currency, WalletMath.balance(it, plans.cashEntriesOf(it.uuid), day)) },
        ::todayRate,
    )

    // ---- Budget, limit and allocations ---------------------------------------------------------

    /** The main account's month, as its own card shows it. */
    data class MainMonth(
        val used: Long = 0,
        val limit: Long? = null,
        val allocations: List<BudgetAllocation> = emptyList(),
        val offPlan: List<UnallocatedSpending> = emptyList(),
        /** Null for a month that is over. */
        val commitment: BalanceCommitment? = null,
        /** Card purchases of a month that is over, still to leave the balance. */
        val deferredCardSpending: Long = 0,
    )

    /** One account's or shared plan's share of the limit or of a category, in its own money. */
    data class Part(
        /** [MAIN], or the plan's key. */
        val key: String,
        val currency: String,
        val allocated: Long,
        /** Spending of the accounts shown. */
        val used: Long,
        /** In the main currency. Null: no rate yet. */
        val allocatedMain: Long?,
        val usedMain: Long?,
        /** The wallets that follow it, without archived ones. Empty for the main account. */
        val wallets: List<Wallet> = emptyList(),
        val isShown: Boolean = true,
    )

    /** A limit or a category: the total, its parts, and what is in no wallet yet. */
    data class Line(
        /** Null for the month's limit. */
        val category: TransactionCategory?,
        /** In the main currency, without the accounts left out. */
        val allocated: Long,
        val used: Long,
        /** Every part, also of an account left out (in a view only its own). Main first. */
        val parts: List<Part>,
        /** What the person typed for all wallets. 0: nothing. */
        val typed: Long,
        /** The total with every account in: the larger of [typed] and the parts. */
        val full: Long,
        val notInAWallet: Long,
        val isConverted: Boolean = false,
    )

    data class Month(
        val used: Total,
        /** Null when nothing has a budget. */
        val limit: Total?,
        val limitLine: Line,
        /** Planned categories first. */
        val lines: List<Line>,
        val commitment: BalanceCommitment?,
        val deferredCardSpending: Long,
    ) {
        val missing: List<String> get() = (used.missing + limit?.missing.orEmpty()).distinct().sorted()
        val isConverted: Boolean get() = used.isConverted || limit?.isConverted == true
    }

    private fun part(key: String, currency: String, allocated: Long, used: Long, month: YearMonth): Part {
        val micros = rate(currency, month)
        fun inMain(amount: Long) = if (currency == main) amount else micros?.let { FxConversion.convert(amount, currency, it, main) }
        val followers = if (key == MAIN) emptyList() else plans.followers(key, month)
        return Part(
            key, currency, allocated, used, inMain(allocated), inMain(used), followers.filter { !it.isArchived },
            // In a view only an open wallet brings its plan along.
            isShown = if (key == MAIN) showsMain else followers.any { shows(it) && (view == null || !it.isArchived) },
        )
    }

    private fun line(category: TransactionCategory?, everyPart: List<Part>, typed: Long, used: Total, month: YearMonth): Pair<Line, Total> {
        // A view's total is only for its own accounts: the parts of the others were never in it.
        val parts = if (view == null) everyPart else everyPart.filter { it.isShown }
        val rate = { code: String -> rate(code, month) }
        fun total(list: List<Part>) = sum(list.filter { it.allocated > 0 }.map { Money(it.currency, it.allocated) }, rate)
        val all = total(parts)
        val full = maxOf(typed, all.minor)
        val shown = total(parts.filter { it.isShown })
        val planned = if (typed > all.minor) full - total(parts.filter { !it.isShown }).minor else shown.minor
        return Line(
            category, maxOf(0, planned), used.minor, parts, typed, full, full - all.minor, shown.isConverted || used.isConverted,
        ) to shown.copy(minor = maxOf(0, planned))
    }

    /** [mainMonth]: the main account's figures of a month (the plan held back reads every month from now on). */
    fun month(month: YearMonth, mainMonth: (YearMonth) -> MainMonth?): Month {
        val own = mainMonth(month) ?: MainMonth()
        val keys = plans.keys(month)
        val rate = { code: String -> rate(code, month) }
        fun currency(key: String) = plans.currency(key, main) ?: main
        val spent = keys.associateWith { plans.used(it, month, ::shows) }
        val used = sum(
            (if (showsMain) listOf(Money(main, own.used)) else emptyList()) +
                spent.filterValues { it != 0L }.map { (key, minor) -> Money(currency(key), minor) },
            rate,
        )
        val limits = listOf(part(MAIN, main, own.limit ?: 0, if (showsMain) own.used else 0, month)) +
            keys.map { part(it, currency(it), plans.limit(it, month) ?: 0, spent.getValue(it), month) }
        val (limitLine, limit) = line(null, limits, maxOf(0, totalKey?.let { plans.limit(it, month) } ?: 0), used, month)
        val lines = lines(month, own, keys)
        return Month(
            used, limit.takeIf { limitLine.full > 0 || it.missing.isNotEmpty() }, limitLine, lines,
            commitment(month, mainMonth),
            (if (!showsMain) 0 else own.commitment?.outstandingCard ?: own.deferredCardSpending) +
                if (month < rates.current) plans.cards.deferred(cardWallets, month) else plans.cards.owed(cardWallets, month).sumOf { it.second },
        )
    }

    /** The wallets shown, for what their cards owe. */
    private val cardWallets: List<String> get() = open.filter(::shows).map { it.uuid }

    private fun lines(month: YearMonth, own: MainMonth, keys: List<String>): List<Line> {
        val rate = { code: String -> rate(code, month) }
        val parts = linkedMapOf<TransactionCategory, MutableList<Part>>()
        fun add(category: TransactionCategory, part: Part) { parts.getOrPut(category) { mutableListOf() } += part }
        for (a in own.allocations) add(a.category, part(MAIN, main, a.allocated, if (showsMain) a.used else 0, month))
        for (s in own.offPlan) if (showsMain) add(s.category, part(MAIN, main, 0, s.spent, month))
        for (key in keys) for (line in plans.lines(key, month, ::shows)) {
            add(WalletMath.category(line.categoryKey, isIncome = false), part(key, plans.currency(key, main) ?: main, line.allocated, line.used, month))
        }
        val typed = totalKey?.let { plans.lines(it, month) }.orEmpty().associate { WalletMath.category(it.categoryKey, isIncome = false) to it.allocated }
        return (parts.keys + typed.keys).map { category ->
            val list = parts[category].orEmpty()
            line(category, list, typed[category] ?: 0, sum(list.filter { it.used != 0L }.map { Money(it.currency, it.used) }, rate), month).first
        }.filter { it.allocated > 0 || it.used != 0L }
            .sortedWith(compareByDescending<Line> { it.allocated }.thenByDescending { it.used }.thenBy { it.category?.key })
    }

    /** What the plans still hold back, from every budget, from this month through [month], and what the cards still owe. */
    private fun commitment(month: YearMonth, mainMonth: (YearMonth) -> MainMonth?): BalanceCommitment? {
        if (month < rates.current) return null
        val last = (if (showsMain) mainMonth(month)?.commitment else null)
        val mainPlan = last?.planByMonth.orEmpty().toMap()
        val byMonth = mutableListOf<Pair<YearMonth, Long>>()
        var creditCard = 0L
        var mainCardsBefore = 0L
        var at = rates.current
        while (at <= month) {
            val own = mainMonth(at) ?: MainMonth()
            val mainCards = (if (showsMain) own.commitment?.creditCardPlan else null) ?: 0
            val mainCardsHere = mainCards - mainCardsBefore
            mainCardsBefore = mainCards
            var held = mainPlan[at] ?: 0
            var cardsHeld = mainCardsHere
            for (line in lines(at, own, plans.keys(at))) {
                val isCard = line.category == TransactionCategory.CreditCard
                val shown = line.parts.filter { it.isShown }
                // A wallet's bills take from its Credit Card plan, as the main account's do. Only main-currency wallets have cards.
                val othersLeft = shown.filter { it.key != MAIN }.map { part ->
                    val left = maxOf(0, (part.allocatedMain ?: 0) - (part.usedMain ?: 0))
                    left to if (isCard) minOf(left, plans.cards.bills(part.wallets.filter(::shows).map { it.uuid }, at)) else 0
                }
                val others = othersLeft.sumOf { (left, billed) -> left - billed }
                val mine = shown.firstOrNull { it.key == MAIN }
                // A bill already paid or due takes from the main account's Credit Card plan, without being spending.
                val mineHeld = if (isCard) mainCardsHere else maxOf(0, (mine?.allocatedMain ?: 0) - (mine?.usedMain ?: 0))
                val change = if (line.typed > 0) {
                    val billed = othersLeft.sumOf { it.second } + if (isCard && mine != null) maxOf(0, mine.allocated - mine.used - mineHeld) else 0
                    maxOf(0, line.allocated - line.used - billed) - mineHeld
                } else others
                held += change
                if (isCard) cardsHeld += change
            }
            creditCard += cardsHeld
            if (held != 0L) byMonth += at to held
            at = at.plusMonths(1)
        }
        val owed = (last?.cardBySettlement.orEmpty() + plans.cards.owed(cardWallets, month)).groupBy { it.first }
            .map { (settles, list) -> settles to list.sumOf { it.second } }.filter { it.second != 0L }.sortedWith(compareBy(nullsLast()) { it.first })
        return BalanceCommitment(
            outstandingCard = owed.sumOf { it.second }, reservedPlan = byMonth.sumOf { it.second }, planByMonth = byMonth,
            cardBySettlement = owed, creditCardPlan = creditCard,
        )
    }

    // ---- The split form ------------------------------------------------------------------------

    /**
     * Every account the total can be split between: Main, each wallet, and a shared plan as one part.
     * A wallet with no plan yet gets its own ([WalletPlans.target]). [category]: null for the limit.
     * In a view only the parts with one of its accounts.
     */
    fun formParts(month: YearMonth, category: TransactionCategory?, mainMonth: MainMonth): List<Part> {
        val everyone = AllWallets(main, plans, rates)
        val mine = if (category == null) (mainMonth.limit ?: 0L) to mainMonth.used else {
            val a = mainMonth.allocations.firstOrNull { it.category == category }
            (a?.allocated ?: 0L) to (a?.used ?: mainMonth.offPlan.firstOrNull { it.category == category }?.spent ?: 0L)
        }
        val keys = open.map { plans.target(it, month).key to it }.groupBy({ it.first }, { it.second })
        return (listOf(everyone.part(MAIN, main, mine.first, mine.second, month)) + keys.map { (key, wallets) ->
            val isNew = PlanKey.walletUuid(key) != null && !plans.hasOwnPlan(wallets.first().uuid, month)
            // A wallet about to get its own plan brings its spending of the month with it.
            val entries = if (isNew) plans.budgetEntriesOf(wallets.first().uuid) else plans.entries(key)
            val usage = WalletMath.usage(entries, month)
            val line = if (category == null) null else plans.lines(key, month).firstOrNull { it.categoryKey == category.key }
            everyone.part(
                key, wallets.first().currency,
                if (category == null) plans.limit(key, month) ?: 0 else line?.allocated ?: 0,
                if (category == null) usage.values.sum() else usage.filterKeys { WalletMath.category(it, false) == category }.values.sum(),
                month,
            ).copy(wallets = wallets)
        }).filter { part -> view == null || if (part.key == MAIN) showsMain else part.wallets.any(::shows) }
    }

    // ---- Rows ----------------------------------------------------------------------------------

    /** Money moved between two of the person's accounts: one row for both sides. */
    data class Transfer(
        val uuid: String,
        /** The wallet entry that opens the transfer. */
        val entry: WalletEntry,
        /** Null: the main account, or a wallet that is gone. */
        val from: Wallet?,
        val to: Wallet?,
        /** What the sender sent, in the sender's currency. */
        val sentMinor: Long,
        val sentCurrency: String,
        val date: LocalDate,
    )

    sealed interface Row {
        val date: LocalDate

        data class Main(val transaction: Transaction) : Row { override val date get() = transaction.date }
        data class Entry(val entry: WalletEntry, val wallet: Wallet) : Row { override val date get() = entry.date }
        data class Move(val transfer: Transfer) : Row { override val date get() = transfer.date }
    }

    /**
     * The month's list, or every month's for a search (null), newest first. [mainRows]: the main account's
     * list of the same time, a split income whole and its legs still in. [liveIncome]: an income of the main account that still exists.
     */
    fun rows(month: YearMonth?, mainRows: List<Transaction>, liveIncome: (Long) -> Boolean): List<Row> {
        val all = plans.wallets
        val byUuid = all.associateBy { it.uuid }
        val entries = all.flatMap { plans.entriesOf(it.uuid) }
        val sides = entries.filter { it.transferUuid != null }.groupBy { it.transferUuid!! }
        fun isPart(list: List<WalletEntry>) = list.any { e -> e.splitOfTransactionId?.let(liveIncome) == true }
        // What the wallets left out took from each split income.
        val gone = entries.filter { it.splitOfTransactionId != null && byUuid[it.walletUuid]?.let(::shows) == false }.groupBy { it.splitOfTransactionId!! }

        val rows = mutableListOf<Row>()
        val joined = mutableSetOf<String>()
        fun join(uuid: String) {
            if (!joined.add(uuid)) return
            val list = sides[uuid] ?: return
            if (!isPart(list)) transfer(uuid, list, byUuid)?.let { rows += Row.Move(it) }
        }
        if (showsMain) for (row in mainRows) {
            val uuid = row.walletTransferUuid
            if (uuid != null && uuid in sides) { join(uuid); continue }
            val taken = gone[row.id]
            rows += Row.Main(
                if (taken == null) row else row.copy(
                    amount = maxOf(0, row.amount - taken.sumOf { it.counterAmountMinor ?: 0 }),
                    foreign = row.foreign?.let { it.copy(amount = maxOf(0, it.amount - taken.sumOf { e -> e.splitSourceMinor ?: 0 })) },
                ),
            )
        }
        for (wallet in open.filter(::shows)) for (entry in plans.entriesOf(wallet.uuid)) {
            if (month != null && entry.monthAnchor != month) continue
            val uuid = entry.transferUuid
            when {
                uuid == null -> rows += Row.Entry(entry, wallet)
                // With the main account left out, its part of a split income is this wallet's income.
                isPart(sides.getValue(uuid)) -> if (!showsMain) rows += Row.Entry(entry, wallet)
                else -> join(uuid)
            }
        }
        for (wallet in open.filter(::shows)) for (entry in plans.cards.listed(wallet.uuid)) if (month == null || entry.monthAnchor == month) rows += Row.Entry(entry, wallet)
        // A stable order inside one day: as read (the main account first).
        return rows.sortedByDescending { it.date }
    }

    private fun transfer(uuid: String, sides: List<WalletEntry>, wallets: Map<String, Wallet>): Transfer? {
        val sender = sides.firstOrNull { it.kind == WalletEntryKind.TransferOut }
        val receiver = sides.firstOrNull { it.kind == WalletEntryKind.TransferIn }
        val any = sender ?: receiver ?: return null
        val wallet = wallets[any.walletUuid] ?: return null
        return Transfer(
            uuid, any, from = sender?.let { wallets[it.walletUuid] }, to = receiver?.let { wallets[it.walletUuid] },
            sentMinor = if (sender != null) sender.amountMinor else any.counterAmountMinor ?: any.amountMinor,
            sentCurrency = if (sender != null) wallet.currency else any.counterCurrency ?: wallet.currency,
            date = any.date,
        )
    }

    /** What the rows add up to, at today's rate. A transfer adds nothing. */
    fun total(rows: List<Row>): Total = sum(
        rows.mapNotNull { row ->
            when (row) {
                is Row.Main -> Money(main, if (row.transaction.type == TransactionType.Income) row.transaction.amount else -row.transaction.amount)
                is Row.Entry -> Money(row.wallet.currency, row.entry.signedAmount)
                is Row.Move -> null
            }
        },
        ::todayRate,
    )

    companion object {
        /** What the account picker calls this view. Never a wallet's uuid. */
        const val ACCOUNT_ID = "all"
        /** The main account, in the list of accounts left out and as a part's key. */
        const val MAIN = "main"

        /** The accounts left out, as the setting's text holds them. */
        fun parseOut(text: String?): Set<String> = text.orEmpty().split(",").map { it.trim() }.filter { it.isNotEmpty() }.toSet()
        fun outText(out: Set<String>): String = out.sorted().joinToString(",")
    }
}
