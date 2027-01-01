package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.card.CardCycle
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.ledger.MonthList
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth

/**
 * Which account each card belongs to (Arthur, 2027-01-01): a bank's card belongs to that bank's
 * wallet. Its purchases are that wallet's spending, and its statements leave that wallet's balance.
 * Twin of iOS `CardAccounts.swift`.
 *
 * Nothing is stored twice. Purchases stay rows in `transactions`; whose they are is worked out from
 * the statement they are on and from `credit_cards.accounts`, so a purchase and the statement that
 * pays for it never end in two accounts.
 *
 * The text: "202702=<wallet uuid>,202705=main". Each entry holds from the statement that closes in
 * that month on. Before the first one, the card is the main account's. Null: always the main account.
 */
data class CardAccountHistory(val entries: List<Entry> = emptyList()) {
    data class Entry(val from: Int, val account: String)

    val text: String?
        get() = entries.takeIf { it.isNotEmpty() }?.joinToString(",") { it.from.toString().padStart(6, '0') + "=" + it.account }

    /** The account of the statement that closes in [closing]. */
    fun account(closing: YearMonth): String = entries.lastOrNull { it.from <= key(closing) }?.account ?: MAIN

    /** The account of the next purchases. */
    val current: String get() = entries.lastOrNull()?.account ?: MAIN

    /** [from] null: from the start, for a new card. */
    fun move(to: String, from: YearMonth?): CardAccountHistory {
        val start = from?.let(::key) ?: START
        return CardAccountHistory(dropRepeats(entries.filter { it.from < start } + Entry(start, to)))
    }

    /**
     * The card leaves [wallet]: statements from [from] on go to the main account. [past] takes the
     * earlier ones; null leaves them where they are.
     */
    fun leave(wallet: String, from: YearMonth, past: String?): CardAccountHistory {
        val start = key(from)
        val list = if (account(from) == wallet && entries.none { it.from == start }) (entries + Entry(start, MAIN)).sortedBy { it.from } else entries
        return CardAccountHistory(dropRepeats(list.map { entry ->
            when {
                entry.account != wallet -> entry
                entry.from >= start -> entry.copy(account = MAIN)
                past != null -> entry.copy(account = past)
                else -> entry
            }
        }))
    }

    /** A copy of the card names the copies of the wallets. One that did not come along is the main account. */
    fun rename(wallets: Map<String, String>) = CardAccountHistory(
        dropRepeats(entries.map { if (it.account == MAIN || it.account == NONE) it else it.copy(account = wallets[it.account] ?: MAIN) }),
    )

    companion object {
        const val MAIN = AllWallets.MAIN
        /** The past of a deleted wallet: it counts nowhere, like that wallet's own rows. */
        const val NONE = "none"
        private const val START = 0

        private fun key(month: YearMonth) = month.year * 100 + month.monthValue

        fun parse(text: String?): CardAccountHistory = CardAccountHistory(
            text.orEmpty().split(",").mapNotNull { part ->
                val from = part.substringBefore("=", "").toIntOrNull()
                val account = part.substringAfter("=", "")
                if (from == null || account.isEmpty()) null else Entry(from, account)
            }.sortedBy { it.from },
        )

        private fun dropRepeats(list: List<Entry>): List<Entry> {
            var last = MAIN
            return list.filter { entry -> (entry.account != last).also { last = entry.account } }
        }
    }
}

/** Whose each card row is, in one space. [isEmpty]: every card is the main account's. */
class CardAccounts private constructor(
    private val cards: Set<Long>,
    private val byCard: Map<Long, String>,
    private val byStatement: Map<Long, String>,
    /** Payments and early payments, which name no card. */
    private val byDebit: Map<Long, String>,
) {
    val isEmpty: Boolean get() = cards.isEmpty()

    fun accountOf(row: Transaction): String {
        if (isEmpty) return CardAccountHistory.MAIN
        val card = row.creditCardId ?: return byDebit[row.id] ?: CardAccountHistory.MAIN
        return row.statementId?.let(byStatement::get) ?: byCard[card] ?: CardAccountHistory.MAIN
    }

    /** What the main account's sums and lists count: all but the rows on a wallet's card. */
    fun mainRows(rows: List<Transaction>): List<Transaction> =
        if (isEmpty) rows else rows.filter { accountOf(it) == CardAccountHistory.MAIN }

    companion object {
        val None = CardAccounts(emptySet(), emptyMap(), emptyMap(), emptyMap())

        /** [wallets]: the space's. One that is gone, or in another currency, can't hold a card: the main account. */
        fun of(
            cards: List<CreditCard>, statements: List<CreditCardStatement>, rows: List<Transaction>, wallets: List<Wallet>, mainCurrency: String,
        ): CardAccounts {
            val given = cards.filter { !it.accounts.isNullOrEmpty() }
            if (given.isEmpty()) return None
            val usable = wallets.filter { !it.isDeleted && it.currency == mainCurrency }.map { it.uuid }.toSet() + CardAccountHistory.NONE
            fun account(name: String) = if (name in usable) name else CardAccountHistory.MAIN
            val histories = given.associate { it.id to CardAccountHistory.parse(it.accounts) }
            val byCard = histories.mapValues { account(it.value.current) }
            val closing = statements.associate { it.id to it.closingDate }
            val byStatement = statements.mapNotNull { s -> histories[s.creditCardId]?.let { s.id to account(it.account(YearMonth.from(s.closingDate))) } }.toMap()
            val byDebit = mutableMapOf<Long, String>()
            fun of(row: Transaction) = row.statementId?.let(byStatement::get) ?: byCard[row.creditCardId]
            for (row in rows) {
                // The credit of a payment is on the statement it pays.
                if (row.creditCardId in histories && row.statementPaymentId != null) of(row)?.let { byDebit[row.statementPaymentId] = it }
            }
            // An early payment settles installments: the first statement among them decides.
            rows.filter { it.creditCardId in histories && it.settledByTransactionId != null }.groupBy { it.settledByTransactionId!! }
                .forEach { (debit, list) ->
                    of(list.minWith(compareBy(nullsLast()) { it.statementId?.let(closing::get) }))?.let { byDebit[debit] = it }
                }
            return CardAccounts(given.map { it.id }.toSet(), byCard, byStatement, byDebit)
        }

        /**
         * The first statement that goes along when a card moves: the one after the last that is due
         * or has a payment on it. `due` is null when the card has no such statement yet.
         */
        fun firstOpenStatement(
            card: CreditCard, statements: List<CreditCardStatement>, rows: List<Transaction>, today: LocalDate,
        ): Pair<YearMonth, LocalDate?> {
            val paid = rows.filter { it.creditCardId == card.id && it.statementPaymentId != null }.mapNotNull { it.statementId }.toSet()
            val mine = statements.filter { it.creditCardId == card.id }.sortedBy { it.closingDate }
            val closed = mine.indexOfLast { it.dueDate < today || it.isPaid || it.id in paid }
            mine.getOrNull(closed + 1)?.let { return YearMonth.from(it.closingDate) to it.dueDate }
            val now = YearMonth.from(CardCycle.closingDate(card.closingDay, today))
            val after = mine.getOrNull(closed)?.let { YearMonth.from(it.closingDate).plusMonths(1) }
            return (if (after != null && after > now) after else now) to null
        }
    }
}

/** What a wallet entry made from a card row stands for: it is no row of `wallet_entries`. */
data class CardEntry(val transaction: Transaction, val kind: Kind) {
    enum class Kind { Purchase, Statement, Payment, EarlyPayment }

    /** A statement and the list's whole purchase are on their day; an installment in its budget month. */
    val month: YearMonth
        get() = if (kind == Kind.Purchase && !(transaction.hasInstallments && transaction.installmentNumber == null)) transaction.budgetMonth
        else YearMonth.from(transaction.date)
}

/** Every wallet's card rows, as its views and sums read them. */
class WalletCards private constructor(
    val accounts: CardAccounts,
    /** Spending: purchases and installments in their budget month, and early payments. By wallet. */
    private val spending: Map<String, List<WalletEntry>>,
    /** What moves the balance: statements on their due day, payments and early payments on their day. */
    private val cash: Map<String, List<WalletEntry>>,
    /** What the lists show (`MonthList`): each purchase once at its full value, and the cash rows. */
    private val listed: Map<String, List<WalletEntry>>,
    /** Stored card rows, for what is still owed. */
    private val stored: Map<String, List<Transaction>>,
    private val statements: List<CreditCardStatement>,
) {
    fun spending(wallet: String): List<WalletEntry> = spending[wallet].orEmpty()
    fun cash(wallet: String): List<WalletEntry> = cash[wallet].orEmpty()
    fun listed(wallet: String): List<WalletEntry> = listed[wallet].orEmpty()

    /** The row behind a list entry. */
    fun row(entryUuid: String): CardEntry? =
        if (!entryUuid.startsWith(UUID_PREFIX)) null
        else (listed.values + spending.values).firstNotNullOfOrNull { list -> list.firstOrNull { it.uuid == entryUuid } }?.card

    /** What [wallets]' cards still owe after [month]'s balance, by the month the bill falls due. */
    fun owed(wallets: Collection<String>, month: YearMonth): List<Pair<YearMonth?, Long>> =
        if (accounts.isEmpty) emptyList() else Allocations.cardBySettlement(rows(wallets), statements, month)

    /** Purchases of a month that is over, still to leave the balance. */
    fun deferred(wallets: Collection<String>, month: YearMonth): Long =
        if (accounts.isEmpty) 0 else Allocations.deferredCardSpending(rows(wallets), statements, month)

    /** The bills [wallets] pay in [month], the early payments left out. */
    fun bills(wallets: Collection<String>, month: YearMonth): Long = wallets.toSet().sumOf { uuid ->
        cash(uuid).filter { it.card?.kind != CardEntry.Kind.EarlyPayment && YearMonth.from(it.date) == month }.sumOf { it.amountMinor }
    }

    private fun rows(wallets: Collection<String>) = wallets.toSet().flatMap { stored[it].orEmpty() }

    companion object {
        /** How a card row's entry is named: "card:" and the row's id. */
        const val UUID_PREFIX = "card:"
        /** The ledger row an entry's name stands for. Null: a row of `wallet_entries`. */
        fun rowId(entryUuid: String): Long? = if (entryUuid.startsWith(UUID_PREFIX)) entryUuid.removePrefix(UUID_PREFIX).toLongOrNull() else null
        val Empty = WalletCards(CardAccounts.None, emptyMap(), emptyMap(), emptyMap(), emptyMap(), emptyList())

        fun of(
            cards: List<CreditCard>, statements: List<CreditCardStatement>, rows: List<Transaction>, wallets: List<Wallet>, mainCurrency: String,
        ): WalletCards {
            val accounts = CardAccounts.of(cards, statements, rows, wallets, mainCurrency)
            if (accounts.isEmpty) return Empty
            fun byWallet(list: List<Transaction>) =
                list.groupBy(accounts::accountOf).filterKeys { it != CardAccountHistory.MAIN && it != CardAccountHistory.NONE }
            fun entries(list: List<Transaction>) = byWallet(list).mapValues { (wallet, mine) -> mine.map { entry(wallet, it) } }

            val own = byWallet(rows)
            val bills = StatementBook.statementRows(cards, statements, rows)
            return WalletCards(
                accounts,
                spending = entries(rows.filter(Allocations::isSpending)),
                cash = entries(rows.filter { it.creditCardId == null && !it.isSettledEarly } + bills),
                listed = entries(MonthList.listed(rows + bills)),
                stored = own.mapValues { (_, list) -> list.filter { it.creditCardId != null } },
                statements = statements,
            )
        }

        private fun entry(wallet: String, row: Transaction) = WalletEntry(
            uuid = UUID_PREFIX + row.id, walletUuid = wallet,
            kind = if (row.type == TransactionType.Income) WalletEntryKind.Income else WalletEntryKind.Expense,
            amountMinor = row.amount, date = row.date, title = row.title, category = row.category.key,
            createdAt = row.id, createdByUid = row.createdByUid,
            card = CardEntry(
                row,
                when {
                    row.isCreditCardStatement -> CardEntry.Kind.Statement
                    row.creditCardId != null -> CardEntry.Kind.Purchase
                    row.isStatementPayment -> CardEntry.Kind.Payment
                    else -> CardEntry.Kind.EarlyPayment
                },
            ),
        )
    }
}
