package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatPlan
import com.arthurrios.finova.domain.allocation.AllocationRepeatPreview
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.allocation.AllocationRepeats
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.budget.BudgetFollowsIncome
import com.arthurrios.finova.domain.fx.FxCurrency
import com.arthurrios.finova.domain.fx.FxMath
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.time.SeriesMonths
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.time.LocalDate
import java.time.YearMonth
import java.util.UUID

/** The scope of an edit to a repeat series, as the main sheet asks it (iOS `RecurringEditOption`). */
enum class WalletEditScope { ThisOnly, ThisAndNext, All }

/**
 * Every wallet read and write goes through here (docs/usd-wallet-plan.md §4). Port of
 * WalletService.swift, WalletBudgets.swift and WalletSeries.swift. The wallet balance is computed in
 * ONE place, [WalletMath.balance]; the main balance code is not touched, because the main-currency
 * leg of a transfer is an ordinary `transactions` row.
 */
class WalletService(
    private val store: WalletStore,
    private val mainCurrencyProvider: () -> String,
    /** The 1.7.0 provider defaults (difference micros, fee bps) saved for a currency. */
    private val savedDefaults: (String) -> Pair<Long, Long> = { 0L to 0L },
    /** "Para Higlobe" / "De Higlobe": the main leg's title. */
    private val legTitle: (toWallet: Boolean, walletName: String) -> String = { to, name -> if (to) "To $name" else "From $name" },
    private val today: () -> LocalDate = LocalDate::now,
    private val now: () -> Long = System::currentTimeMillis,
    private val newUuid: () -> String = { UUID.randomUUID().toString().uppercase() },
) {
    val mainCurrency: String get() = mainCurrencyProvider()

    private val _changes = MutableStateFlow(0L)

    /** Bumped after every write, so the screens read again. */
    val changes: StateFlow<Long> = _changes

    private fun changed() { _changes.value = _changes.value + 1 }

    /** Another service wrote wallet rows (the rate pass, in the personal space): screens read again. */
    fun markChanged() = changed()

    /** The store now reads another space (family groups): every wallet screen reads again. */
    fun spaceChanged() = changed()

    // ---- Wallets -------------------------------------------------------------------------------

    suspend fun wallets(includeArchived: Boolean = false): List<Wallet> =
        store.wallets().filter { !it.isDeleted && (includeArchived || !it.isArchived) }
            .sortedWith(compareBy<Wallet> { it.sortOrder }.thenBy { it.createdAt }.thenBy { it.uuid })

    suspend fun wallet(uuid: String): Wallet? = store.wallets().firstOrNull { it.uuid == uuid && !it.isDeleted }

    suspend fun hasWallets(): Boolean = wallets().isNotEmpty()

    /**
     * Any currency, the main one included (2.0, Arthur 2026-12-14): a wallet in the main currency keeps
     * money apart by bank or purpose. Its balance stays out of the main balance, and the main-currency
     * wallets share one budget of their own (currency budgets), never the main budget.
     */
    suspend fun createWallet(
        name: String,
        currency: String,
        openingBalanceMinor: Long,
        date: LocalDate? = null,
        costs: WalletCosts? = null,
    ): Wallet {
        val code = currency.uppercase()
        val same = code == mainCurrency.uppercase()
        // A wallet in the main currency converts nothing: no spread, fee % or IOF.
        val (diff, fee) = if (same) 0L to 0L else savedDefaults(code)
        val wallet = Wallet(
            uuid = newUuid(), name = name.trim(), currency = code, openingBalanceMinor = openingBalanceMinor,
            openingDate = date ?: today(), sortOrder = wallets(includeArchived = true).size, isArchived = false,
            costs = (costs ?: WalletCosts.defaults(code, diff, fee)).let { if (it.fixedFeeCurrency == null) it.copy(fixedFeeCurrency = code) else it },
            createdAt = now(),
        )
        store.upsertWallet(wallet)
        changed()
        return wallet
    }

    suspend fun updateWallet(uuid: String, name: String, openingBalanceMinor: Long, openingDate: LocalDate? = null, costs: WalletCosts? = null) {
        val current = wallet(uuid) ?: throw WalletException(WalletException.Reason.NotFound)
        val c = costs ?: current.costs
        store.upsertWallet(
            current.copy(
                name = name.trim(), openingBalanceMinor = openingBalanceMinor, openingDate = openingDate ?: current.openingDate,
                costs = c.copy(fixedFeeCurrency = c.fixedFeeCurrency ?: current.currency),
            )
        )
        changed()
    }

    suspend fun setArchived(uuid: String, archived: Boolean) {
        val current = wallet(uuid) ?: throw WalletException(WalletException.Reason.NotFound)
        store.inTransaction {
            store.upsertWallet(current.copy(isArchived = archived))
            if (archived) releaseCards(uuid, isDeleted = false)
        }
        changed()
    }

    /**
     * Deletes a wallet, its entries and every transfer it took part in (both legs: the reais of a
     * transfer go back to the main balance as if it never happened). Soft delete, like the rest.
     */
    suspend fun deleteWallet(uuid: String): Unit = store.deleteAct { deleteWalletActed(uuid) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteWalletActed(uuid: String) {
        val current = wallet(uuid) ?: throw WalletException(WalletException.Reason.NotFound)
        store.inTransaction {
            val transfers = entries(uuid).mapNotNull { it.transferUuid }.toSet()
            deleteTransfersNow(transfers)
            store.upsertEntries(store.entries().filter { it.walletUuid == uuid && !it.isDeleted }.map { it.copy(isDeleted = true) })
            store.upsertWallet(current.copy(isDeleted = true))
            releaseCards(uuid, isDeleted = true)
            // Its own plan goes with it. The total for all wallets and a shared plan stay.
            val own = PlanKey.wallet(uuid)
            store.currencyBudgets().filter { it.currency == own && !it.isDeleted }.forEach { store.upsertCurrencyBudget(it.copy(isDeleted = true)) }
            store.currencyAllocations().filter { it.currency == own && !it.isDeleted }
                .forEach { store.updateCurrencyAllocation(it.copy(isDeleted = true, repeatRule = null)) }
        }
        changed()
    }

    /** How many entries and transfers a delete would remove (the confirm text). */
    suspend fun deleteImpact(walletUuid: String): Pair<Int, Int> {
        val list = entries(walletUuid)
        return list.size to list.mapNotNull { it.transferUuid }.toSet().size
    }

    // ---- Balance (the one place) ---------------------------------------------------------------

    /** Opening balance + every live entry up to [asOf] (inclusive). Null counts every entry. */
    suspend fun balance(walletUuid: String, asOf: LocalDate? = null): Long {
        val wallet = wallet(walletUuid) ?: return 0
        return WalletMath.balance(wallet, store.entries() + cards().cash(walletUuid), asOf)
    }

    data class CurrencyBalance(val currency: String, val totalMinor: Long, val wallets: List<Wallet>)

    /** One row per wallet currency; wallets of one currency are summed (the Balances screen). */
    suspend fun balancesByCurrency(asOf: LocalDate? = null): List<CurrencyBalance> {
        val all = store.entries()
        val cards = cards()
        return wallets().groupBy { it.currency }.map { (code, list) ->
            CurrencyBalance(code, list.sumOf { WalletMath.balance(it, all + cards.cash(it.uuid), asOf) }, list)
        }
    }

    // ---- Entries -------------------------------------------------------------------------------

    suspend fun entry(uuid: String): WalletEntry? = store.entries().firstOrNull { it.uuid == uuid && !it.isDeleted }

    /** A wallet's live entries, newest first. */
    suspend fun entries(walletUuid: String): List<WalletEntry> =
        store.entries().filter { it.walletUuid == walletUuid && !it.isDeleted }
            .sortedWith(compareByDescending<WalletEntry> { it.date }.thenByDescending { it.createdAt })

    /**
     * Every live entry that counts in one plan ([PlanKey]), oldest first: for a currency, its wallets'
     * (archived ones too) in the months they have no plan of their own.
     */
    suspend fun currencyEntries(currency: String, shown: ((Wallet) -> Boolean)? = null): List<WalletEntry> = plans().entries(currency, shown)

    /** Which plan each wallet follows, from the rows stored now. */
    suspend fun plans(): WalletPlans =
        WalletPlans(store.wallets(), store.entries(), store.currencyBudgets(), store.currencyAllocations(), store::followSettings, cards())

    // ---- Cards that belong to a wallet -----------------------------------------------------------

    /** The wallets' card rows. Empty while every card is the main account's. */
    suspend fun cards(): WalletCards {
        val cards = store.creditCards()
        if (cards.all { it.accounts.isNullOrEmpty() }) return WalletCards.Empty
        return WalletCards.of(cards, store.cardStatements(), store.cardRows(), store.wallets(), mainCurrency)
    }

    /** A wallet's list: its entries and its cards' rows, newest first. */
    suspend fun listEntries(walletUuid: String): List<WalletEntry> {
        val cards = cards().listed(walletUuid)
        return if (cards.isEmpty()) entries(walletUuid) else (entries(walletUuid) + cards).sortedByDescending { it.date }
    }

    /** The wallets a card can belong to: open ones in the main currency (card amounts are in it). */
    suspend fun cardWallets(): List<Wallet> = wallets().filter { it.currency == mainCurrency }

    /** The account the next purchases of each card go to: a wallet that can hold one, or [AllWallets.MAIN]. */
    suspend fun cardAccounts(): Map<Long, String> {
        val open = cardWallets().map { it.uuid }.toSet()
        return store.creditCards().associate { card -> card.id to CardAccountHistory.parse(card.accounts).current.let { if (it in open) it else AllWallets.MAIN } }
    }

    /** The cards that pay for a wallet's expenses. */
    suspend fun walletCards(walletUuid: String): List<com.arthurrios.finova.domain.model.CreditCard> {
        val owners = cardAccounts()
        return store.creditCards().filter { !it.isDeleted && owners[it.id] == walletUuid }
    }

    /**
     * The account a statement belongs to, which its payment leaves: [AllWallets.MAIN], a wallet (also an
     * archived one), or null for the past of a wallet that is gone.
     */
    suspend fun statementAccount(cardId: Long, closing: YearMonth): String? {
        val account = CardAccountHistory.parse(store.creditCards().firstOrNull { it.id == cardId }?.accounts).account(closing)
        if (account == CardAccountHistory.NONE) return null
        return account.takeIf { id -> store.wallets().any { it.uuid == id && !it.isDeleted && it.currency == mainCurrency } } ?: AllWallets.MAIN
    }

    /** From which statement a card would move, and the day it is due (null: no such statement yet). */
    suspend fun firstOpenStatement(cardId: Long): Pair<YearMonth, LocalDate?>? =
        store.creditCards().firstOrNull { it.id == cardId }?.let { CardAccounts.firstOpenStatement(it, store.cardStatements(), store.cardRows(), today()) }

    /**
     * Gives a card to an account. A new card belongs to it from the start; one that was in use takes
     * along what is not due and not paid, and leaves the rest where it was.
     */
    suspend fun setCardAccount(cardId: Long, account: String, isNew: Boolean = false) {
        val card = store.creditCards().firstOrNull { it.id == cardId } ?: return
        val history = CardAccountHistory.parse(card.accounts)
        if (history.current == account) return
        store.setCardAccounts(cardId, history.move(account, if (isNew) null else firstOpenStatement(cardId)?.first).text)
        changed()
    }

    /** The cards of a wallet that closes. [isDeleted]: its past goes with it. */
    private suspend fun releaseCards(walletUuid: String, isDeleted: Boolean) {
        for (card in store.creditCards().filter { walletUuid in it.accounts.orEmpty() }) {
            val from = firstOpenStatement(card.id)?.first ?: continue
            val past = if (isDeleted) CardAccountHistory.NONE else null
            store.setCardAccounts(card.id, CardAccountHistory.parse(card.accounts).leave(walletUuid, from, past).text)
        }
    }

    /** The currency a plan's money is in ([PlanKey]). */
    suspend fun planCurrency(key: String): String = plans().currency(key, mainCurrency) ?: mainCurrency

    /**
     * An income or expense made directly in the wallet (plan Q1-A, Q2-A). Never touches the main
     * balance. An income keeps its value in the main currency on the day received, for history only.
     */
    suspend fun addEntry(
        walletUuid: String,
        kind: WalletEntryKind,
        amountMinor: Long,
        date: LocalDate,
        title: String?,
        category: String?,
        rateMicros: Long? = null,
        counterAmountMinor: Long? = null,
        costs: WalletCosts? = null,
        businessDayRule: BusinessDayRule? = null,
        unadjustedDate: LocalDate? = null,
    ): WalletEntry {
        if (kind != WalletEntryKind.Income && kind != WalletEntryKind.Expense && kind != WalletEntryKind.Adjustment) {
            throw WalletException(WalletException.Reason.InvalidSides)
        }
        if (if (kind == WalletEntryKind.Adjustment) amountMinor == 0L else amountMinor <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        wallet(walletUuid) ?: throw WalletException(WalletException.Reason.NotFound)
        val entry = WalletEntry(
            uuid = newUuid(), walletUuid = walletUuid, kind = kind, amountMinor = amountMinor, date = date,
            title = title, category = category, rateMicros = rateMicros,
            counterCurrency = if (counterAmountMinor == null) null else mainCurrency, counterAmountMinor = counterAmountMinor,
            costs = costs, businessDayRule = businessDayRule, unadjustedDate = unadjustedDate, createdAt = now(),
        )
        store.upsertEntries(listOf(entry))
        changed()
        return entry
    }

    /**
     * Changes an income or expense made in a wallet. A transfer leg is changed with
     * [replaceTransfer]. [kind] may switch an income to an expense or back. [rule], when given,
     * moves [date] off a weekend and keeps the picked date.
     */
    suspend fun updateEntry(
        uuid: String,
        amountMinor: Long,
        date: LocalDate,
        title: String?,
        category: String?,
        kind: WalletEntryKind? = null,
        rule: BusinessDayRule? = null,
    ) {
        val e = entry(uuid)?.takeIf { it.transferUuid == null } ?: throw WalletException(WalletException.Reason.InvalidSides)
        if (if (e.kind == WalletEntryKind.Adjustment) amountMinor == 0L else amountMinor <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        val newKind = kind ?: e.kind
        val plain = setOf(WalletEntryKind.Income, WalletEntryKind.Expense)
        if (newKind != e.kind && !(e.kind in plain && newKind in plain)) throw WalletException(WalletException.Reason.InvalidSides)
        var updated = e.withAmount(amountMinor).copy(date = date, title = title, category = category, kind = newKind)
        if (rule != null) {
            val adjusted = com.arthurrios.finova.domain.time.BusinessDayAdjuster.adjust(date, rule)
            val shifts = rule != BusinessDayRule.Exact
            updated = updated.copy(date = adjusted, businessDayRule = if (shifts) rule else null, unadjustedDate = if (shifts) date else null)
        }
        store.upsertEntries(listOf(updated))
        changed()
    }

    /**
     * "Enter final value" on an income kept in a wallet of another currency: what it is worth in the
     * main currency. Only this entry changes, never the other months of its series, and no balance or
     * budget moves. Null takes the typed value back. [latestRateMicros] is the newest saved rate.
     */
    suspend fun setFinalValue(uuid: String, mainMinor: Long?, latestRateMicros: Long? = null) {
        val e = entry(uuid)?.takeIf { it.kind == WalletEntryKind.Income && it.transferUuid == null }
            ?: throw WalletException(WalletException.Reason.InvalidSides)
        val currency = wallet(e.walletUuid)?.currency?.takeIf { it != mainCurrency }
            ?: throw WalletException(WalletException.Reason.InvalidSides)
        val updated = if (mainMinor != null) {
            val implied = FxMath.impliedRateMicros(mainMinor, e.amountMinor, FxCurrency.digits(currency), FxCurrency.digits(mainCurrency))
                ?: throw WalletException(WalletException.Reason.InvalidAmount)
            e.copy(
                counterCurrency = mainCurrency, counterAmountMinor = mainMinor, rateMicros = implied,
                marketRateMicros = e.marketRateMicros ?: e.rateMicros ?: latestRateMicros ?: implied,
            )
        } else {
            val before = e.marketRateMicros?.takeIf { e.hasFinalValue } ?: return
            e.copy(
                counterCurrency = mainCurrency, rateMicros = before, marketRateMicros = null,
                counterAmountMinor = com.arthurrios.finova.domain.fx.FxConversion.convert(e.amountMinor, currency, before, mainCurrency),
            )
        }
        store.upsertEntries(listOf(updated))
        changed()
    }

    /** Deletes an entry; a transfer leg deletes the whole transfer (both sides). */
    suspend fun deleteEntry(uuid: String): Unit = store.deleteAct { deleteEntryActed(uuid) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteEntryActed(uuid: String) {
        val entry = store.entries().firstOrNull { it.uuid == uuid } ?: throw WalletException(WalletException.Reason.NotFound)
        entry.transferUuid?.let { return deleteTransfer(it) }
        store.upsertEntries(listOf(entry.copy(isDeleted = true)))
        changed()
    }

    // ---- Transfers (two legs, one DB transaction) ----------------------------------------------

    /**
     * Main ↔ wallet. [sentMinor] is in the sending side's currency, [receivedMinor] in the receiving
     * side's. Writes an ordinary `transactions` row for the main side (so balances, forecasts and the
     * negative-balance alert see the money move) and a wallet entry for the other, linked by the
     * transfer uuid, with the real rate implied from the two amounts. All or nothing.
     * Wallet → wallet: two wallet entries and no `transactions` row ([transferBetweenWallets]).
     */
    suspend fun transfer(
        from: WalletTransferSide,
        to: WalletTransferSide,
        sentMinor: Long,
        receivedMinor: Long,
        date: LocalDate,
        marketRateMicros: Long? = null,
        costs: WalletCosts? = null,
        breakdown: WalletCostBreakdown? = null,
        split: SplitLink? = null,
    ): String {
        if (sentMinor <= 0 || receivedMinor <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        if (from is WalletTransferSide.Of && to is WalletTransferSide.Of) {
            if (split != null) throw WalletException(WalletException.Reason.InvalidSides)
            return transferBetweenWallets(from.walletUuid, to.walletUuid, sentMinor, receivedMinor, date)
        }
        val (walletUuid, mainToWallet) = when {
            from == WalletTransferSide.Main && to is WalletTransferSide.Of -> to.walletUuid to true
            from is WalletTransferSide.Of && to == WalletTransferSide.Main -> from.walletUuid to false
            else -> throw WalletException(WalletException.Reason.InvalidSides)
        }
        val wallet = wallet(walletUuid) ?: throw WalletException(WalletException.Reason.NotFound)
        val mainMinor = if (mainToWallet) sentMinor else receivedMinor
        val walletMinor = if (mainToWallet) receivedMinor else sentMinor
        val rate = FxMath.impliedRateMicros(mainMinor, walletMinor, FxCurrency.digits(wallet.currency), FxCurrency.digits(mainCurrency))
        val transferUuid = newUuid()
        // A wallet in the main currency: 1 = 1, no spread, fee % or IOF (only a fixed fee can apply).
        val same = wallet.currency.uppercase() == mainCurrency.uppercase()
        val marketRateMicros = if (same) FxMath.MICROS_PER_UNIT else marketRateMicros
        val costs = if (same) costs?.withoutConversionCosts() else costs
        val breakdown = if (same) null else breakdown
        store.inTransaction {
            store.insertMainRow(
                Transaction(
                    title = legTitle(mainToWallet, wallet.name),
                    category = TransactionCategory.Transfer,
                    type = if (mainToWallet) TransactionType.Expense else TransactionType.Income,
                    amount = mainMinor,
                    date = date,
                    budgetMonth = YearMonth.from(date),
                    walletTransferUuid = transferUuid,
                )
            )
            store.upsertEntries(
                listOf(
                    WalletEntry(
                        uuid = newUuid(), walletUuid = walletUuid,
                        kind = if (mainToWallet) WalletEntryKind.TransferIn else WalletEntryKind.TransferOut,
                        amountMinor = walletMinor, date = date,
                        // A part of a split income is linked in the same DB transaction, so a stop between
                        // the two writes can never leave a part that does not know its income.
                        title = split?.title, transferUuid = transferUuid, rateMicros = rate,
                        counterCurrency = mainCurrency, counterAmountMinor = mainMinor,
                        marketRateMicros = marketRateMicros ?: breakdown?.marketRateMicros, costs = costs,
                        feeMainMinor = breakdown?.feeMainMinor, iofMainMinor = breakdown?.iofMainMinor,
                        splitOfTransactionId = split?.incomeId, splitSourceMinor = split?.sourceMinor,
                        createdAt = now(),
                    )
                )
            )
        }
        changed()
        return transferUuid
    }

    /**
     * Money from one wallet straight to another: an entry on each side with the same transfer uuid,
     * each keeping the other side's money. The rate is main currency per unit, so it exists only when
     * one of the two wallets is in the main currency.
     */
    private suspend fun transferBetweenWallets(sender: String, receiver: String, sentMinor: Long, receivedMinor: Long, date: LocalDate): String {
        if (sender == receiver) throw WalletException(WalletException.Reason.InvalidSides)
        val source = wallet(sender) ?: throw WalletException(WalletException.Reason.NotFound)
        val target = wallet(receiver) ?: throw WalletException(WalletException.Reason.NotFound)
        val main = mainCurrency
        val rate = when {
            source.currency == target.currency -> if (source.currency == main) FxMath.MICROS_PER_UNIT else null
            source.currency == main -> FxMath.impliedRateMicros(sentMinor, receivedMinor, FxCurrency.digits(target.currency), FxCurrency.digits(main))
            target.currency == main -> FxMath.impliedRateMicros(receivedMinor, sentMinor, FxCurrency.digits(source.currency), FxCurrency.digits(main))
            else -> null
        }
        val transferUuid = newUuid()
        fun leg(wallet: Wallet, kind: WalletEntryKind, amount: Long, other: Wallet, otherAmount: Long) = WalletEntry(
            uuid = newUuid(), walletUuid = wallet.uuid, kind = kind, amountMinor = amount, date = date, transferUuid = transferUuid,
            rateMicros = rate, counterCurrency = other.currency, counterAmountMinor = otherAmount, createdAt = now(),
        )
        store.inTransaction {
            store.upsertEntries(
                listOf(
                    leg(source, WalletEntryKind.TransferOut, sentMinor, target, receivedMinor),
                    leg(target, WalletEntryKind.TransferIn, receivedMinor, source, sentMinor),
                ),
            )
        }
        changed()
        return transferUuid
    }

    /** The account on the other side of a transfer's entry: another wallet, or the main account. */
    suspend fun otherSide(entry: WalletEntry): WalletTransferSide {
        val transfer = entry.transferUuid ?: return WalletTransferSide.Main
        return store.entries().firstOrNull { it.transferUuid == transfer && it.uuid != entry.uuid && !it.isDeleted }
            ?.let { WalletTransferSide.Of(it.walletUuid) } ?: WalletTransferSide.Main
    }

    /** Transfer entries whose other side is another wallet: that wallet, by entry uuid. */
    suspend fun otherWallets(): Map<String, Wallet> {
        val wallets = wallets(includeArchived = true).associateBy { it.uuid }
        return store.entries().filter { !it.isDeleted && it.transferUuid != null }.groupBy { it.transferUuid }.values
            .filter { it.size == 2 }
            .flatMap { (a, b) -> listOf(a.uuid to wallets[b.walletUuid], b.uuid to wallets[a.walletUuid]) }
            .mapNotNull { (id, wallet) -> wallet?.let { id to it } }.toMap()
    }

    /** Removes both legs. */
    suspend fun deleteTransfer(transferUuid: String): Unit = store.deleteAct { deleteTransferActed(transferUuid) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteTransferActed(transferUuid: String) {
        store.inTransaction { deleteTransfersNow(setOf(transferUuid)) }
        changed()
    }

    /** Removes several transfers (both legs) at once. */
    suspend fun deleteTransfers(transferUuids: Collection<String>): Unit = store.deleteAct { deleteTransfersActed(transferUuids) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteTransfersActed(transferUuids: Collection<String>) {
        if (transferUuids.isEmpty()) return
        store.inTransaction { deleteTransfersNow(transferUuids.toSet()) }
        changed()
    }

    private suspend fun deleteTransfersNow(transferUuids: Set<String>) {
        if (transferUuids.isEmpty()) return
        val legs = store.mainRows().filter { it.walletTransferUuid in transferUuids }.map { it.id }
        if (legs.isNotEmpty()) store.deleteMainRows(legs)
        store.upsertEntries(store.entries().filter { !it.isDeleted && it.transferUuid in transferUuids }.map { it.copy(isDeleted = true) })
    }

    /**
     * Edits a transfer: both legs change together. The old pair is removed and the new pair written.
     * A part of a split income stays linked to its income (and keeps its title).
     */
    suspend fun replaceTransfer(
        transferUuid: String,
        from: WalletTransferSide,
        to: WalletTransferSide,
        sentMinor: Long,
        receivedMinor: Long,
        date: LocalDate,
        marketRateMicros: Long?,
        costs: WalletCosts?,
        breakdown: WalletCostBreakdown?,
    ): String {
        if (sentMinor <= 0 || receivedMinor <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        val old = store.entries().firstOrNull { it.transferUuid == transferUuid && !it.isDeleted }
        val link = old?.splitOfTransactionId?.let { SplitLink(it, old.splitSourceMinor ?: 0, old.title.orEmpty()) }
        return store.inTransaction {
            deleteTransfersNow(setOf(transferUuid))
            transfer(from, to, sentMinor, receivedMinor, date, marketRateMicros, costs, breakdown, link)
        }
    }

    data class MainLeg(val id: Long, val amount: Long, val isIncome: Boolean)

    /** The main leg of a transfer (amount in the main currency and its id), for the details screen. */
    suspend fun mainLeg(transferUuid: String): MainLeg? =
        store.mainRows().firstOrNull { it.walletTransferUuid == transferUuid }
            ?.let { MainLeg(it.id, it.amount, it.type == TransactionType.Income) }

    /** The wallet entry of a transfer, by the main leg's transaction id (the Details screen). */
    suspend fun transferEntry(forTransactionId: Long): WalletEntry? {
        val uuid = store.mainRows().firstOrNull { it.id == forTransactionId }?.walletTransferUuid ?: return null
        return store.entries().firstOrNull { it.transferUuid == uuid && !it.isDeleted }
    }

    // ---- Follows income and budgets per currency -----------------------------------------------

    suspend fun availableByMonth(currency: String, shown: ((Wallet) -> Boolean)? = null): Map<YearMonth, Long> =
        WalletMath.availableByMonth(currencyEntries(currency, shown))

    fun followSettings(currency: String): WalletFollowSettings = store.followSettings(currency)

    fun setFollowSettings(currency: String, settings: WalletFollowSettings) {
        store.setFollowSettings(currency, settings.copy(percent = settings.percent.takeIf { it in BudgetFollowsIncome.PERCENT_RANGE } ?: 100))
        changed()
    }

    suspend fun budgetAmount(currency: String, month: YearMonth): Long? =
        WalletMath.budgetAmount(month, followSettings(currency), store.currencyBudgets().filter { it.currency == currency }, currencyEntries(currency))

    /** The months with a budget set, newest first. */
    suspend fun budgetRows(currency: String): List<CurrencyBudgetRow> =
        store.currencyBudgets().filter { it.currency == currency && !it.isDeleted }.sortedByDescending { it.month }

    /** Sets the budget from [month] on (later months keep it until another amount is set). */
    suspend fun setBudget(currency: String, month: YearMonth, amount: Long) {
        val existing = store.currencyBudgets().firstOrNull { it.currency == currency && it.month == month }
        // Every device derives the same uuid for (account, currency, month), in a group for (group,
        // currency, month) (iOS `WalletBudgets.setBudget`): two members setting one month write one row.
        val uuid = existing?.uuid?.takeIf { it.isNotEmpty() } ?: store.derivedCurrencyBudgetUuid(currency, month) ?: newUuid()
        store.upsertCurrencyBudget(CurrencyBudgetRow(currency, month, amount, uuid, isDeleted = false))
        changed()
    }

    /** Removes the month's own budget. The month then uses the last amount set before it. */
    suspend fun deleteBudget(currency: String, month: YearMonth) {
        val existing = store.currencyBudgets().firstOrNull { it.currency == currency && it.month == month && !it.isDeleted } ?: return
        store.upsertCurrencyBudget(existing.copy(isDeleted = true))
        changed()
    }

    suspend fun categoryLines(currency: String, month: YearMonth): List<WalletMath.CategoryLine> =
        WalletMath.categoryLines(month, store.currencyAllocations().filter { it.currency == currency }, currencyEntries(currency))

    /** One category's stored allocations in a currency, with the month rules. */
    suspend fun allocationPlan(currency: String, categoryKey: String): WalletAllocationPlan =
        planOf(allocationRows(currency).filter { it.categoryKey == categoryKey })

    /** Every category's stored allocations in a currency, by category key. */
    suspend fun allocationPlans(currency: String): Map<String, WalletAllocationPlan> =
        allocationRows(currency).groupBy { it.categoryKey }.mapValues { planOf(it.value) }

    private fun planOf(rows: List<CurrencyAllocationRow>) =
        WalletAllocationPlan(rows.map { WalletAllocationPlan.Row(it.id, it.month, it.isRecurring, it.amount, it.repeatRule) })

    /**
     * A new allocation: for [month] only, or repeating through [through] (null = always). Months that
     * already have one keep it, unless [overwrite].
     */
    suspend fun createAllocation(
        currency: String, month: YearMonth, categoryKey: String, amount: Long,
        repeating: Boolean, through: YearMonth? = null, overwrite: Boolean = false,
    ) {
        if (amount <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        changeAllocations(currency, categoryKey) {
            if (repeating) it.createRepeating(amount, month, through, overwrite) else it.createOnce(amount, month)
        }
    }

    suspend fun editAllocation(
        currency: String, month: YearMonth, categoryKey: String, amount: Long,
        scope: AllocationEditScope, through: YearMonth? = null,
    ) {
        if (amount <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        changeAllocations(currency, categoryKey, source = month) { plan ->
            val target = plan.repeatRow(month) ?: return@changeAllocations plan.edit(amount, month, scope, through)
            val own = plan.ownRows()
            val ids = Allocations.editTargets(own, target.id, scope, through)
            val amounts = own.filter { it.id in ids }.associate { it.id to AllocationRepeats.withPerTime(it, amount, scope) }
            plan.copy(rows = plan.rows.map { row -> amounts[row.id]?.let { row.copy(amount = it.amount, rule = it.repeatRule) } ?: row })
        }
    }

    suspend fun deleteAllocation(currency: String, month: YearMonth, categoryKey: String, scope: AllocationEditScope) =
        changeAllocations(currency, categoryKey, source = month, deletes = true, keepsRule = scope == AllocationEditScope.ThisOnly) { plan ->
            val target = plan.repeatRow(month) ?: return@changeAllocations plan.delete(month, scope)
            val gone = Allocations.deletePlan(plan.ownRows(), target.id, scope)
            plan.copy(rows = plan.rows.filter { it.id !in gone.tombstone && it.id !in gone.remove }.map { row -> gone.rules[row.id]?.let { row.copy(rule = it) } ?: row })
        }

    // ---- Repeats with a rule (AllocationRepeats) ----

    /** The new repeat's row changes, and the plan without the "from here on" rows it takes over. */
    private suspend fun repeatPlan(currency: String, request: AllocationRepeatRequest): Pair<AllocationRepeatPlan, WalletAllocationPlan> {
        val key = request.category.key
        val stored = store.currencyAllocations().filter { it.currency == currency && it.categoryKey == key }
        val plan = planOf(stored.filter { !it.isDeleted })
        val entries = currencyEntries(currency)
        val series = if (request.editing == null) null else plan.series(request.month)
        val from = maxOf(request.month, YearMonth.from(today()))
        val through = request.pattern.until?.let(YearMonth::from)
        val horizon = from.plusMonths(SeriesMonths.HORIZON_MONTHS)
        val rest = if (request.overwrite && (through == null || through >= from)) plan.withoutRepeating(from, through, series) else plan
        // A month of a "from here on" plan has no row of its own: one with id 0 stands for it.
        val virtual = generateSequence(from) { it.plusMonths(1) }.takeWhile { it <= horizon }
            .filter { month -> plan.rows.none { it.month == month && !it.isRecurring } && plan.repeating(month) > 0 }
        val own = (plan.ownRows() + stored.filter { it.isDeleted && it.repeatRule != null }.map {
            AllocationRow(it.id, it.month, request.category, it.amount, isDeleted = true, repeatRule = it.repeatRule)
        }).map { it.copy(category = request.category) }
        val target = if (request.editing == null) null else plan.repeatRow(request.month)?.id
        val made = AllocationRepeats(today(), newUuid).set(
            request.copy(editing = target),
            // A month deleted from the changing series (amount 0) stays without an allocation.
            own.filterNot { it.amount == 0L && !it.isDeleted } + virtual.map { AllocationRow(VIRTUAL - monthIndex(it), it, request.category, plan.repeating(it)) },
        ) { month -> WalletMath.usage(entries, month)[key] ?: 0 }
        val deletedMonths = if (series == null) emptySet() else own.filter { it.amount == 0L && !it.isDeleted && series.covers(it.month) }.map { it.month }.toSet()
        // The stand-ins are not stored: a changed one is a new row, an erased one is gone with its plan.
        val inserts = made.inserts + made.updates.filter { it.id <= VIRTUAL }.map { it.copy(id = 0) }
        fun kept(row: AllocationRow) = row.month !in deletedMonths && (row.month >= from || (request.editing == null && plan.amount(row.month) == 0L))
        // The changing plan ends with its repeat: its own months after that go too.
        val tail = if (series == null || through == null) emptyList() else own.filter { !it.isDeleted && it.month > through && it.month >= from && series.covers(it.month) }
        val erased = if (series == null || through == null) emptyList() else generateSequence(maxOf(through.plusMonths(1), from)) { it.plusMonths(1) }
            .takeWhile { it <= horizon }.filter { series.covers(it) && plan.amount(it) > 0 }.toList()
        val zeros = own.filter { it.amount == 0L && !it.isDeleted && it.month >= from && (through == null || it.month <= through) && request.overwrite }.map { it.id }
        return made.copy(
            inserts = inserts.filter(::kept),
            updates = made.updates.filter { it.id > VIRTUAL },
            removeIds = made.removeIds.filter { it > VIRTUAL }.toSet() + zeros + tail.map { it.id },
            preview = made.preview.copy(erased = (made.preview.erased + erased).distinct().sorted()),
        ) to rest
    }

    private fun monthIndex(month: YearMonth) = month.year * 12L + month.monthValue

    /** What saving [request] would replace or erase. Writes nothing. */
    suspend fun previewRepeat(currency: String, request: AllocationRepeatRequest): AllocationRepeatPreview =
        repeatPlan(currency, request).first.preview

    /** Saves a new repeat, or a changed one, in a wallet's currency. The main account's rules. */
    suspend fun saveRepeat(currency: String, request: AllocationRepeatRequest) {
        if (request.perTime <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        val key = request.category.key
        if (request.editing == null && AllocationRepeats.isPlain(request.pattern)) {
            if (!request.overwrite) return createAllocation(currency, request.month, key, request.perTime, repeating = true)
            return changeAllocations(currency, key) { plan ->
                val ended = AllocationRepeats(today()).clearLater(request.month, plan.ownRows()).updates.associate { it.id to it.repeatRule }
                val rows = plan.rows.map { if (it.id in ended) it.copy(rule = ended[it.id]) else it }
                plan.copy(rows = rows).createRepeating(request.perTime, request.month, null, overwrite = true)
            }
        }
        store.deleteAct {
            store.inTransaction {
                val (made, rest) = repeatPlan(currency, request)
                val stored = store.currencyAllocations().filter { it.currency == currency && it.categoryKey == key }.associateBy { it.id }
                val steps = rest.rows.filter { it.isRecurring }
                for (row in stored.values) if (row.isRecurring && !row.isDeleted) {
                    val now = steps.firstOrNull { it.id == row.id }
                    if (now == null) store.updateCurrencyAllocation(row.copy(isDeleted = true))
                    else if (now.amount != row.amount) store.updateCurrencyAllocation(row.copy(amount = now.amount))
                }
                for (id in made.removeIds) store.updateCurrencyAllocation(stored.getValue(id).copy(isDeleted = true, repeatRule = null))
                for (id in made.tombstoneIds) store.updateCurrencyAllocation(stored.getValue(id).copy(isDeleted = true))
                for (row in made.updates) {
                    val old = stored.getValue(row.id)
                    if (old.amount != row.amount || old.repeatRule != row.repeatRule) store.updateCurrencyAllocation(old.copy(amount = row.amount, repeatRule = row.repeatRule))
                }
                for (row in steps) if (row.id == 0L) store.insertCurrencyAllocation(
                    CurrencyAllocationRow(uuid = newUuid(), currency = currency, month = row.month, categoryKey = key, amount = row.amount, isRecurring = true),
                )
                for (row in made.inserts) insertRepeat(currency, key, row)
            }
        }
        changed()
    }

    private suspend fun insertRepeat(currency: String, categoryKey: String, row: AllocationRow) = store.insertCurrencyAllocation(
        CurrencyAllocationRow(
            uuid = row.repeat?.let { com.arthurrios.finova.domain.importer.DeterministicIdentity.allocationRepeat(it.group, row.month) } ?: newUuid(),
            currency = currency, month = row.month, categoryKey = categoryKey, amount = row.amount, isRecurring = false, repeatRule = row.repeatRule,
        ),
    )

    /** Makes the months a repeat with a rule gained since the last run. Returns how many. */
    suspend fun topUpAllocations(): Int {
        var count = 0
        store.inTransaction {
            for ((slot, rows) in store.currencyAllocations().groupBy { it.currency to it.categoryKey }) {
                val plan = planOf(rows.filter { !it.isDeleted })
                val category = TransactionCategory.fromKey(slot.second)
                val own = rows.filter { !it.isRecurring }.map { AllocationRow(it.id, it.month, category, it.amount, isDeleted = it.isDeleted, repeatRule = it.repeatRule) }
                for (row in AllocationRepeats(today()).topUp(own)) if (plan.amount(row.month) == 0L) {
                    insertRepeat(slot.first, slot.second, row)
                    count++
                }
            }
        }
        if (count > 0) changed()
        return count
    }

    /**
     * Applies a change of one category's rows and writes only what differs, all or nothing. Changing
     * one month of someone's series writes a new row, so in a group the right is also checked on the
     * row the allocation of [source] comes from, as on the main account.
     */
    private suspend fun changeAllocations(
        currency: String, categoryKey: String, source: YearMonth? = null, deletes: Boolean = false,
        /** One deleted month of a repeat keeps its rule, so it is not made again. */
        keepsRule: Boolean = false,
        change: (WalletAllocationPlan) -> WalletAllocationPlan,
    ) {
        store.deleteAct {
            store.inTransaction {
                val before = allocationRows(currency).filter { it.categoryKey == categoryKey }
                if (source != null) {
                    val from = before.filter { it.month == source && !it.isRecurring }.maxByOrNull { it.id }
                        ?: before.filter { it.isRecurring && it.month <= source }.maxWithOrNull(compareBy({ it.month }, { it.id }))
                    if (from != null) store.requireAllocationRight(from, delete = deletes)
                }
                val after = change(planOf(before)).rows
                val kept = after.associateBy { it.id }
                for (row in before) {
                    val now = kept[row.id]
                    if (now == null) store.updateCurrencyAllocation(row.copy(isDeleted = true, repeatRule = row.repeatRule.takeIf { keepsRule }))
                    else if (now.amount != row.amount || now.rule != row.repeatRule) store.updateCurrencyAllocation(row.copy(amount = now.amount, repeatRule = now.rule))
                }
                for (row in after) if (row.id == 0L) {
                    store.insertCurrencyAllocation(
                        CurrencyAllocationRow(
                            uuid = newUuid(), currency = currency, month = row.month, categoryKey = categoryKey,
                            amount = row.amount, isRecurring = row.isRecurring,
                        ),
                    )
                }
            }
        }
        changed()
    }

    suspend fun allocationRows(currency: String): List<CurrencyAllocationRow> =
        store.currencyAllocations().filter { it.currency == currency && !it.isDeleted }

    suspend fun usage(currency: String, month: YearMonth): Map<String, Long> = WalletMath.usage(currencyEntries(currency), month)

    suspend fun usedTotal(currency: String, month: YearMonth): Long = usage(currency, month).values.sum()

    /**
     * The wallet budgets the Budgets tab lists, A→Z, as [BudgetKey]s: every live wallet's currency,
     * plus an archived wallet's currency that still has a budget, or spending since [since]. Wallets in
     * the main currency give [BudgetKey.mainWallets]: their budget is apart from the main one.
     */
    suspend fun budgetCurrencies(since: YearMonth): List<String> {
        val codes = wallets().map { it.currency }.toMutableSet()
        for (code in wallets(includeArchived = true).map { it.currency }.toSet() - codes) {
            val hasBudget = budgetRows(code).any { it.amount > 0 }
            val hasSpending = currencyEntries(code).any { it.kind == WalletEntryKind.Expense && it.monthAnchor >= since }
            if (hasBudget || hasSpending) codes += code
        }
        if (codes.remove(mainCurrency)) codes += BudgetKey.mainWallets(mainCurrency)
        return codes.sorted()
    }

    /** The wallets that have a budget of their own in some month, by plan key, A→Z. */
    suspend fun ownPlans(): Map<String, Wallet> {
        val keys = (store.currencyBudgets().filter { !it.isDeleted && it.amount > 0 }.map { it.currency } +
            store.currencyAllocations().filter { !it.isDeleted && it.amount > 0 }.map { it.currency }).toSet()
        return wallets(includeArchived = true).filter { PlanKey.wallet(it.uuid) in keys }.sortedBy { it.name.lowercase() }.associateBy { PlanKey.wallet(it.uuid) }
    }

    // ---- Repeat and installments (WalletSeries.swift) -------------------------------------------

    /** What the add/edit sheet hands over for a new series. */
    data class SeriesDraft(
        val walletUuid: String,
        val kind: WalletEntryKind,
        /** Repeat: each month's amount. Installments: the full purchase amount. */
        val amountMinor: Long,
        /** The date the user picked (before the business-day rule). */
        val pickedDate: LocalDate,
        val rule: BusinessDayRule = BusinessDayRule.Exact,
        val title: String? = null,
        val category: String? = null,
        /** Income only: the main-currency value on the day received. Only the first month has it. */
        val rateMicros: Long? = null,
        val counterAmountMinor: Long? = null,
    )

    /** A monthly repeat: the picked month through the horizon. Returns every row written. */
    suspend fun addRecurring(draft: SeriesDraft): List<WalletEntry> {
        validate(draft)
        val seriesUuid = newUuid()
        val start = YearMonth.from(draft.pickedDate)
        val rows = SeriesMonths.seriesMonths(start, null, YearMonth.from(today())).map { month ->
            seriesRow(
                draft,
                uuid = if (month == start) seriesUuid else DeterministicIdentity.walletRecurringInstance(seriesUuid, month),
                info = WalletSeriesInfo(seriesUuid, WalletSeriesKind.Recurring, month),
                amount = draft.amountMinor, first = month == start,
            )
        }
        write(rows)
        return rows
    }

    /** [count] monthly installments of [SeriesDraft.amountMinor] in total; the remainder goes on the first. */
    suspend fun addInstallments(draft: SeriesDraft, count: Int): List<WalletEntry> {
        validate(draft)
        if (count < 2) throw WalletException(WalletException.Reason.InvalidAmount)
        val seriesUuid = newUuid()
        val start = YearMonth.from(draft.pickedDate)
        val rows = (1..count).map { number ->
            seriesRow(
                draft,
                uuid = if (number == 1) seriesUuid else DeterministicIdentity.walletInstallment(seriesUuid, number),
                info = WalletSeriesInfo(
                    seriesUuid, WalletSeriesKind.Installments, start.plusMonths((number - 1).toLong()),
                    installmentNumber = number, totalInstallments = count, originalAmountMinor = draft.amountMinor,
                ),
                amount = WalletMath.installmentAmount(draft.amountMinor, count, number), first = number == 1,
            )
        }
        write(rows)
        return rows
    }

    /**
     * Makes the repeat months a series is missing, up to its horizon (or its end, when it was
     * stopped). Each new month copies the latest month at or before it, so an edit to "this and next
     * months" carries forward. A month that has any row, deleted or not, is never made again.
     * Returns how many rows were written.
     */
    suspend fun topUpSeries(): Int {
        val raw = store.entries().filter { it.series?.kind == WalletSeriesKind.Recurring }
        val made = mutableListOf<WalletEntry>()
        for ((seriesUuid, rows) in raw.groupBy { it.series!!.uuid }) {
            val live = rows.filter { !it.isDeleted }.sortedBy { it.series!!.period }
            val firstLive = live.firstOrNull() ?: continue
            val taken = rows.map { it.series!!.period }.toSet()
            val start = rows.minOf { it.series!!.period }
            val end = rows.mapNotNull { it.series!!.endPeriod }.minOrNull()
            for (month in SeriesMonths.seriesMonths(start, end, YearMonth.from(today()))) {
                if (month in taken) continue
                val template = live.lastOrNull { it.series!!.period <= month } ?: firstLive
                made += copy(template, seriesUuid, month)
            }
        }
        if (made.isEmpty()) return 0
        return runCatching { write(made); made.size }.getOrDefault(0)
    }

    /**
     * Changes a series, with the main account's scopes. Repeat: this month (its own date), this and
     * next months, or all (the picked day and rule applied to each month). Installments: always all
     * of them: [amountMinor] is the new total, [pickedDate] the date of installment 1, and
     * [installmentCount] (when given) the new number of installments.
     */
    suspend fun editSeries(
        entryUuid: String,
        scope: WalletEditScope,
        amountMinor: Long,
        pickedDate: LocalDate,
        rule: BusinessDayRule,
        title: String?,
        category: String?,
        kind: WalletEntryKind,
        installmentCount: Int? = null,
    ) {
        val edited = entry(entryUuid) ?: throw WalletException(WalletException.Reason.NotFound)
        val info = edited.series ?: throw WalletException(WalletException.Reason.NotFound)
        if (amountMinor <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        if (kind != WalletEntryKind.Income && kind != WalletEntryKind.Expense) throw WalletException(WalletException.Reason.InvalidSides)
        val all = store.entries().filter { it.series?.uuid == info.uuid }
        val live = all.filter { !it.isDeleted }
        val changes = mutableListOf<WalletEntry>()
        when (info.kind) {
            WalletSeriesKind.Recurring -> for (row in live) {
                val period = row.series!!.period
                val dates = when {
                    scope == WalletEditScope.ThisOnly && row.uuid == edited.uuid ->
                        pickedDate to com.arthurrios.finova.domain.time.BusinessDayAdjuster.adjust(pickedDate, rule)
                    (scope == WalletEditScope.ThisAndNext && period >= info.period) || scope == WalletEditScope.All ->
                        WalletMath.pair(pickedDate, period, rule)
                    else -> continue
                }
                changes += row.withAmount(amountMinor).copy(
                    date = dates.second, unadjustedDate = dates.first, businessDayRule = rule,
                    title = title, category = category, kind = kind,
                )
            }
            WalletSeriesKind.Installments -> {
                val count = installmentCount ?: info.totalInstallments ?: live.size
                if (count < 2) throw WalletException(WalletException.Reason.InvalidAmount)
                val start = YearMonth.from(pickedDate)
                // Every row of the series, deleted ones too: a number that comes back reuses its own row.
                val byNumber = all.filter { it.series?.installmentNumber != null }.associateBy { it.series!!.installmentNumber!! }
                for (number in 1..count) {
                    val period = start.plusMonths((number - 1).toLong())
                    val (unadjusted, adjusted) = WalletMath.pair(pickedDate, period, rule)
                    val amount = WalletMath.installmentAmount(amountMinor, count, number)
                    val newInfo = WalletSeriesInfo(
                        info.uuid, WalletSeriesKind.Installments, period, installmentNumber = number,
                        totalInstallments = count, originalAmountMinor = amountMinor,
                    )
                    val row = byNumber[number]
                    changes += row?.withAmount(amount)?.copy(
                        date = adjusted, unadjustedDate = unadjusted, series = newInfo,
                        businessDayRule = rule, title = title, category = category, kind = kind, isDeleted = false,
                    ) ?: WalletEntry(
                        uuid = DeterministicIdentity.walletInstallment(info.uuid, number), walletUuid = edited.walletUuid,
                        kind = kind, amountMinor = amount, date = adjusted, title = title, category = category,
                        series = newInfo, businessDayRule = rule, unadjustedDate = unadjusted,
                        creditCardUuid = edited.creditCardUuid, createdAt = now(),
                    )
                }
                changes += byNumber.filter { it.key > count && !it.value.isDeleted }.values.map { it.copy(isDeleted = true) }
            }
        }
        write(changes)
    }

    /**
     * Deletes with the main account's scopes. Repeat: this month (kept as a deleted row, so it is
     * never made again), this and next months (and the series stops there), or all. Installments:
     * this one, this and the next ones, or all.
     */
    suspend fun deleteSeries(entryUuid: String, scope: SeriesDeleteOption): Unit = store.deleteAct { deleteSeriesActed(entryUuid, scope) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteSeriesActed(entryUuid: String, scope: SeriesDeleteOption) {
        val edited = entry(entryUuid) ?: throw WalletException(WalletException.Reason.NotFound)
        val info = edited.series ?: throw WalletException(WalletException.Reason.NotFound)
        val all = store.entries().filter { it.series?.uuid == info.uuid }
        val live = all.filter { !it.isDeleted }
        val doomed = when (scope) {
            SeriesDeleteOption.ThisOnly -> listOf(edited)
            SeriesDeleteOption.ThisDayAndLater, SeriesDeleteOption.ThisAndLater -> live.filter { row ->
                if (info.kind == WalletSeriesKind.Recurring) row.series!!.period >= info.period
                else (row.series!!.installmentNumber ?: 0) >= (info.installmentNumber ?: 0)
            }
            SeriesDeleteOption.All -> live
        }.map { it.uuid }.toSet()
        val stopAt: YearMonth? = if (info.kind == WalletSeriesKind.Recurring && scope != SeriesDeleteOption.ThisOnly) {
            (if (scope == SeriesDeleteOption.All) all.minOfOrNull { it.series!!.period } ?: info.period else info.period).minusMonths(1)
        } else null
        val rows = all.mapNotNull { row ->
            var next = row
            if (row.uuid in doomed) next = next.copy(isDeleted = true)
            if (stopAt != null) next = next.copy(series = next.series!!.copy(endPeriod = stopAt))
            next.takeIf { it != row }
        }
        write(rows)
    }

    /** The live rows of one series, in month order. */
    suspend fun seriesEntries(seriesUuid: String): List<WalletEntry> =
        store.entries().filter { it.series?.uuid == seriesUuid && !it.isDeleted }
            .sortedWith(compareBy<WalletEntry> { it.series!!.period }.thenBy { it.series!!.installmentNumber ?: 0 })

    private suspend fun validate(draft: SeriesDraft) {
        if (draft.kind != WalletEntryKind.Income && draft.kind != WalletEntryKind.Expense) throw WalletException(WalletException.Reason.InvalidSides)
        if (draft.amountMinor <= 0) throw WalletException(WalletException.Reason.InvalidAmount)
        wallet(draft.walletUuid) ?: throw WalletException(WalletException.Reason.NotFound)
    }

    private fun seriesRow(d: SeriesDraft, uuid: String, info: WalletSeriesInfo, amount: Long, first: Boolean): WalletEntry {
        val (unadjusted, adjusted) = WalletMath.pair(d.pickedDate, info.period, d.rule)
        return WalletEntry(
            uuid = uuid, walletUuid = d.walletUuid, kind = d.kind, amountMinor = amount, date = adjusted,
            title = d.title, category = d.category,
            rateMicros = if (first) d.rateMicros else null,
            counterCurrency = if (first && d.counterAmountMinor != null) mainCurrency else null,
            counterAmountMinor = if (first) d.counterAmountMinor else null,
            series = info, businessDayRule = d.rule, unadjustedDate = unadjusted, createdAt = now(),
        )
    }

    private fun copy(t: WalletEntry, seriesUuid: String, month: YearMonth): WalletEntry {
        val rule = t.businessDayRule ?: BusinessDayRule.Exact
        val (unadjusted, adjusted) = WalletMath.pair(t.unadjustedDate ?: t.date, month, rule)
        return WalletEntry(
            uuid = DeterministicIdentity.walletRecurringInstance(seriesUuid, month), walletUuid = t.walletUuid,
            kind = t.kind, amountMinor = t.amountMinor, date = adjusted, title = t.title, category = t.category,
            series = WalletSeriesInfo(t.series?.uuid ?: seriesUuid, WalletSeriesKind.Recurring, month, endPeriod = t.series?.endPeriod),
            businessDayRule = rule, unadjustedDate = unadjusted, creditCardUuid = t.creditCardUuid, createdAt = now(),
        )
    }

    /** All rows or none, with one change notice. */
    private suspend fun write(rows: List<WalletEntry>) {
        if (rows.isEmpty()) return
        store.inTransaction { store.upsertEntries(rows) }
        changed()
    }

    // ---- Split income (WalletSplit.swift) --------------------------------------------------------

    /** The income behind a `transactions` row: its currency, typed amount and implied rate. */
    suspend fun splitIncome(transactionId: Long): Pair<SplitIncome, Transaction>? {
        val row = store.mainRows().firstOrNull { it.id == transactionId } ?: return null
        val fx = row.foreign
        if (fx != null && fx.currency != mainCurrency) {
            val rate = FxMath.impliedRateMicros(row.amount, fx.amount, FxCurrency.digits(fx.currency), FxCurrency.digits(mainCurrency))
            return SplitIncome(fx.currency, fx.amount, rate, row.date) to row
        }
        return SplitIncome(mainCurrency, row.amount, null, row.date) to row
    }

    /**
     * The incomes' rates changed (locked on their day, or moved with the live rate): each split is
     * written again, so its main legs always add up to what the income really brought. Port of
     * WalletSplit.swift resyncSplits. One income that fails is logged and skipped.
     */
    suspend fun resyncSplits(incomeIds: Collection<Long>, cachedRate: (String) -> Long?) {
        for (id in incomeIds) {
            val parts = splitParts(id)
            if (parts.isEmpty()) continue
            try {
                saveSplit(id, parts, cachedRate = cachedRate)
            } catch (e: WalletException) {
                runCatching { android.util.Log.w("Wallet", "Split resync failed for $id: ${e.reason}") }
            }
        }
    }

    /** The saved parts of an income, oldest first. */
    suspend fun splitEntries(incomeId: Long): List<WalletEntry> =
        store.entries().filter { it.splitOfTransactionId == incomeId && !it.isDeleted }.sortedBy { it.createdAt }

    /** A part in the income's currency. */
    suspend fun splitSource(entry: WalletEntry, income: SplitIncome): Long {
        if (income.currency == mainCurrency) entry.counterAmountMinor?.let { return it }
        if (wallet(entry.walletUuid)?.currency == income.currency) return entry.amountMinor
        return entry.splitSourceMinor ?: 0
    }

    /** The saved parts as the form edits them. */
    suspend fun splitParts(incomeId: Long): List<IncomeSplitPart> {
        val income = splitIncome(incomeId)?.first ?: return emptyList()
        return splitEntries(incomeId).map { e ->
            IncomeSplitPart(e.walletUuid, splitSource(e, income), e.marketRateMicros, e.costs?.fixedFeeMinor ?: 0, e.transferUuid)
        }
    }

    /**
     * What one part moves: the main leg (main currency) and what arrives in the wallet. Null when it
     * cannot be priced (no rate). [cachedRate] is today's saved rate of a currency.
     */
    suspend fun quote(part: IncomeSplitPart, income: SplitIncome, cachedRate: (String) -> Long?): SplitQuote? {
        if (part.sourceMinor <= 0) return null
        val wallet = wallet(part.walletUuid) ?: return null
        val main = if (income.currency == mainCurrency) part.sourceMinor else {
            val rate = income.rateMicros ?: return null
            com.arthurrios.finova.domain.fx.FxConversion.convert(part.sourceMinor, income.currency, rate, mainCurrency)
        }
        // Same currency as the income: the money is never converted, so no fee, IOF or spread.
        if (wallet.currency == income.currency) return SplitQuote(main, part.sourceMinor, null)
        val rate = (part.rateMicros ?: cachedRate(wallet.currency))?.takeIf { it > 0 } ?: return null
        val breakdown = WalletCostMath.quote(
            main, true, rate, WalletCosts(fixedFeeMinor = part.feeMinor, fixedFeeCurrency = wallet.currency), wallet.currency, mainCurrency,
        )
        return SplitQuote(main, breakdown.netReceivedMinor, breakdown)
    }

    /**
     * Writes the parts of an income. Every part is quoted first, so a part that cannot be priced
     * stops the save before anything changes. A part is written again only when it changed, when the
     * income moved to another day ([previousDate]), or when its legs no longer match the income. New
     * transfers go first, removed ones last. [dayRate] is a currency's cached closing rate of a day.
     */
    suspend fun saveSplit(
        incomeId: Long,
        parts: List<IncomeSplitPart>,
        previousDate: LocalDate? = null,
        dayRate: (String, LocalDate) -> Long? = { _, _ -> null },
        cachedRate: (String) -> Long?,
    ) {
        val plan = planSplit(incomeId, parts, cachedRate, previousDate, dayRate)
        store.inTransaction { deleteTransfersNow(writeSplit(plan)) }
        changed()
    }

    private class SplitPlan(
        val incomeId: Long, val row: Transaction, val items: List<Triple<IncomeSplitPart, SplitQuote, Boolean>>, val doomed: Set<String>,
        /** Parts saved as they are now, on the same day: a rewrite of one is only a new price. */
        val samePlaceParts: List<IncomeSplitPart> = emptyList(),
    ) {
        fun inPlace(part: IncomeSplitPart) = samePlaceParts.any { it.transferUuid == part.transferUuid && it == part }
    }

    /**
     * Writes new amounts onto a part's existing legs, in one DB transaction (the caller's). False
     * when the legs are not both there, so the caller writes a new transfer as before.
     */
    private suspend fun repriceInPlace(transferUuid: String, q: SplitQuote): Boolean {
        val leg = store.mainRows().firstOrNull { it.walletTransferUuid == transferUuid } ?: return false
        val entry = store.entries().firstOrNull { it.transferUuid == transferUuid && !it.isDeleted } ?: return false
        val wallet = wallet(entry.walletUuid) ?: return false
        val rate = FxMath.impliedRateMicros(q.mainMinor, q.receivedMinor, FxCurrency.digits(wallet.currency), FxCurrency.digits(mainCurrency))
        store.setMainRowAmount(leg.id, q.mainMinor)
        store.upsertEntries(listOf(entry.copy(
            amountMinor = q.receivedMinor, counterAmountMinor = q.mainMinor, rateMicros = rate,
            marketRateMicros = q.breakdown?.marketRateMicros ?: entry.marketRateMicros,
            feeMainMinor = q.breakdown?.feeMainMinor, iofMainMinor = q.breakdown?.iofMainMinor,
        )))
        return true
    }

    /** Prices every part of one income and says which to write again. Throws before any write. */
    private suspend fun planSplit(
        incomeId: Long,
        parts: List<IncomeSplitPart>,
        cachedRate: (String) -> Long?,
        previousDate: LocalDate?,
        dayRate: (String, LocalDate) -> Long?,
    ): SplitPlan {
        val (income, row) = splitIncome(incomeId) ?: throw WalletException(WalletException.Reason.NotFound)
        if (parts.sumOf { it.sourceMinor } > income.sourceMinor) throw WalletException(WalletException.Reason.InvalidAmount)
        val moved = previousDate != null && previousDate != row.date
        val saved = splitParts(incomeId)
        val savedEntries = splitEntries(incomeId)
        val items = parts.map { original ->
            val wallet = wallet(original.walletUuid) ?: throw WalletException(WalletException.Reason.NotFound)
            // A move to another day reads that day's closing rate when it is cached; otherwise the
            // part keeps its own rate (never today's rate for a past day).
            val part = if (moved && wallet.currency != income.currency) {
                dayRate(wallet.currency, row.date)?.let { original.copy(rateMicros = it) } ?: original
            } else original
            val q = quote(part, income, cachedRate)?.takeIf { it.mainMinor > 0 && it.receivedMinor > 0 }
                ?: throw WalletException(WalletException.Reason.InvalidAmount)
            val uuid = part.transferUuid
            val unchanged = !moved && uuid != null && saved.any { it.transferUuid == uuid && it == part } &&
                mainLeg(uuid)?.amount == q.mainMinor && savedEntries.firstOrNull { it.transferUuid == uuid }?.amountMinor == q.receivedMinor
            Triple(part, q, !unchanged)
        }
        val keep = parts.mapNotNull { it.transferUuid }.toSet()
        val removed = saved.mapNotNull { it.transferUuid }.filter { it !in keep }.toSet()
        return SplitPlan(incomeId, row, items, removed, if (moved) emptyList() else saved)
    }

    /** Writes the new and changed parts; returns the transfers to remove after every write. */
    private suspend fun writeSplit(plan: SplitPlan): Set<String> {
        val doomed = plan.doomed.toMutableSet()
        for ((part, q, rewrite) in plan.items) {
            if (!rewrite) continue
            // Same part, same day: only the income's rate moved (the USD reprice at every resume).
            // Its legs are updated where they are. A new transfer here gave every reprice new rows,
            // and two devices that both repriced before syncing each sent their own copy: the part
            // counted twice. Port of iOS 3e5c0c9c (repriceInPlace).
            val uuid = part.transferUuid
            if (uuid != null && plan.inPlace(part) && repriceInPlace(uuid, q)) continue
            val wallet = wallet(part.walletUuid)!!
            transfer(
                WalletTransferSide.Main, WalletTransferSide.Of(part.walletUuid), q.mainMinor, q.receivedMinor, plan.row.date,
                marketRateMicros = q.breakdown?.marketRateMicros,
                costs = q.breakdown?.let { WalletCosts(fixedFeeMinor = part.feeMinor, fixedFeeCurrency = wallet.currency) },
                breakdown = q.breakdown, split = SplitLink(plan.incomeId, part.sourceMinor, plan.row.title),
            )
            part.transferUuid?.let(doomed::add)
        }
        return doomed
    }

    /**
     * A recurring income split for "this and later" ([futureOnly]) or "all". Port of iOS
     * applySplitToSeries: the edited month keeps [parts]; every other month of the series gets the
     * same parts, in the income's currency, at that month's cached closing rate when there is one.
     * Every month is checked before any write: one month that cannot take the parts stops it all.
     */
    suspend fun applySplitToSeries(
        editedIncomeId: Long,
        parts: List<IncomeSplitPart>,
        futureOnly: Boolean,
        cachedRate: (String) -> Long?,
        previousDate: LocalDate? = null,
        dayRate: (String, LocalDate) -> Long? = { _, _ -> null },
        /** A repeat with several days a month: only the edited one's day (the 15th, not the 31st). */
        onlyThisDay: Boolean = false,
    ) {
        val rows = store.mainRows()
        val edited = rows.firstOrNull { it.id == editedIncomeId } ?: throw WalletException(WalletException.Reason.NotFound)
        val parent = edited.parentTransactionId ?: edited.id
        val period = edited.seriesPeriod ?: edited.budgetMonth
        // A repeat with several days (`RepeatRule`): every day of it, unless the user picked one.
        val group = if (onlyThisDay) null else edited.repeat?.group
        val months = rows.filter {
            (it.parentTransactionId == parent || (group != null && it.repeat?.group == group)) &&
                it.id != editedIncomeId && it.type == TransactionType.Income &&
                (!futureOnly || (it.seriesPeriod ?: it.budgetMonth) >= period) &&
                (!futureOnly || group == null || it.unadjusted >= edited.unadjusted)
        }
        val plans = mutableListOf(planSplit(editedIncomeId, parts, cachedRate, previousDate, dayRate))
        for (month in months) {
            val template = parts.map { part ->
                val currency = wallet(part.walletUuid)?.currency
                val rate = currency?.let { dayRate(it, month.date) }
                part.copy(transferUuid = null, rateMicros = rate ?: part.rateMicros)
            }
            // The month's old parts (if any) are replaced by the new ones.
            val old = splitParts(month.id).mapNotNull { it.transferUuid }.toSet()
            val plan = planSplit(month.id, template, cachedRate, null, dayRate)
            plans += SplitPlan(plan.incomeId, plan.row, plan.items, plan.doomed + old)
        }
        store.inTransaction {
            val doomed = mutableSetOf<String>()
            for (plan in plans) doomed += writeSplit(plan)
            deleteTransfersNow(doomed)
        }
        changed()
    }

    /**
     * Months the rolling top-up just made (`FinanceRepository.materializeRecurring`) take the parts
     * of the month before them in their series, so a split repeating income stays split as the
     * series grows (plan `docs/wallet-series-plan.md`, Q2 "Left 2"). A month that already has parts,
     * or whose previous month has none, is left alone. A month that cannot take the parts (a smaller
     * amount, a rate not known) keeps none, and the others still get theirs. Returns the months split.
     */
    suspend fun copySplitToNewMonths(
        newIds: Collection<Long>,
        cachedRate: (String) -> Long?,
        dayRate: (String, LocalDate) -> Long? = { _, _ -> null },
    ): List<Long> {
        if (newIds.isEmpty()) return emptyList()
        val rows = store.mainRows()
        val wanted = newIds.toSet()
        fun slot(t: Transaction) = t.seriesPeriod ?: t.budgetMonth
        val made = rows.filter { it.id in wanted && it.type == TransactionType.Income && it.parentTransactionId != null }
            .sortedBy(::slot)
        val split = mutableListOf<Long>()
        for (month in made) {
            val parent = month.parentTransactionId ?: continue
            if (splitEntries(month.id).isNotEmpty()) continue
            val previous = rows.filter {
                (it.parentTransactionId == parent || it.id == parent) && it.id != month.id &&
                    it.type == TransactionType.Income && slot(it) < slot(month)
            }.maxByOrNull(::slot) ?: continue
            val parts = splitParts(previous.id)
            if (parts.isEmpty()) continue
            val template = parts.map { part ->
                val currency = wallet(part.walletUuid)?.currency
                part.copy(transferUuid = null, rateMicros = currency?.let { dayRate(it, month.date) } ?: part.rateMicros)
            }
            runCatching { saveSplit(month.id, template, dayRate = dayRate, cachedRate = cachedRate) }
                .onSuccess { split += month.id }
        }
        return split
    }

    /** Deleting a split income: [deleteParts] removes every part; otherwise the parts stay as plain transfers. */
    suspend fun releaseSplit(incomeId: Long, deleteParts: Boolean) {
        val parts = splitEntries(incomeId)
        if (parts.isEmpty()) return
        store.inTransaction {
            if (deleteParts) deleteTransfersNow(parts.mapNotNull { it.transferUuid }.toSet())
            else store.upsertEntries(parts.map { it.copy(splitOfTransactionId = null, splitSourceMinor = null) })
        }
        changed()
    }

    /** Ids of incomes that have at least one part (the split icon in lists). */
    suspend fun splitIncomeIds(): Set<Long> = store.entries().filter { !it.isDeleted }.mapNotNull { it.splitOfTransactionId }.toSet()

    /**
     * Main-ledger legs of split parts. The income shows once, whole, with its split icon; these legs
     * stay in the balance but out of the list.
     */
    suspend fun splitLegTransactionIds(): Set<Long> {
        val transfers = store.entries().filter { !it.isDeleted && it.splitOfTransactionId != null }.mapNotNull { it.transferUuid }.toSet()
        return store.mainRows().filter { it.walletTransferUuid in transfers }.map { it.id }.toSet()
    }

    /**
     * What each split income sent to wallets, by income id: the sum of its parts' main legs (main
     * currency) and of its parts in the income's currency. Same as iOS `WalletService.splitTotals`.
     * The main list shows the income minus these, so it shows only the part that stayed.
     */
    suspend fun splitTotals(): Map<Long, SplitSent> {
        val parts = store.entries().filter { !it.isDeleted && it.splitOfTransactionId != null && it.transferUuid != null }
        if (parts.isEmpty()) return emptyMap()
        val legs = store.mainRows().filter { it.walletTransferUuid != null }.associateBy { it.walletTransferUuid }
        return parts.filter { legs.containsKey(it.transferUuid) }
            .groupBy { it.splitOfTransactionId!! }
            .mapValues { (_, ps) ->
                SplitSent(
                    mainMinor = ps.sumOf { legs.getValue(it.transferUuid).amount },
                    sourceMinor = ps.sumOf { it.splitSourceMinor ?: 0L },
                )
            }
    }

    /** The main list's view of split incomes (iOS DashboardViewController.mergeWithStatementTransactions). */
    suspend fun splitListed(rows: List<com.arthurrios.finova.domain.model.Transaction>) =
        SplitRows.listed(rows, splitLegTransactionIds(), splitTotals())
}

/** One part, as the form edits it. [sourceMinor] is in the income's currency. */
data class IncomeSplitPart(
    val walletUuid: String,
    val sourceMinor: Long,
    /** Main per 1 unit of the destination × 1,000,000. Null when not converted or not known yet. */
    val rateMicros: Long? = null,
    /** Optional fee in the destination currency. */
    val feeMinor: Long = 0,
    /** Set for a part already saved. */
    val transferUuid: String? = null,
)

/** What one split income sent to wallets: main-currency legs and parts in the income's currency. */
data class SplitSent(val mainMinor: Long, val sourceMinor: Long)

/**
 * How split incomes show in the main list, as on iOS: the legs that carry the parts to wallets are
 * not rows (they still count in the balance, which reads the stored rows), and the income row shows
 * only what stayed in the main account. Its foreign amount is reduced the same way. Taps still open
 * the stored row by id, which keeps the whole income.
 */
object SplitRows {
    fun listed(
        rows: List<com.arthurrios.finova.domain.model.Transaction>,
        legIds: Set<Long>,
        sent: Map<Long, SplitSent>,
    ): List<com.arthurrios.finova.domain.model.Transaction> {
        if (legIds.isEmpty() && sent.isEmpty()) return rows
        return rows.filter { it.id !in legIds }.map { tx ->
            val s = sent[tx.id]
            if (tx.type != com.arthurrios.finova.domain.model.TransactionType.Income || s == null) tx
            else tx.copy(
                amount = maxOf(0L, tx.amount - s.mainMinor),
                foreign = tx.foreign?.let { it.copy(amount = maxOf(0L, it.amount - s.sourceMinor)) },
            )
        }
    }
}

/** Ids at or below this stand for months a "from here on" plan covers without a row. */
private const val VIRTUAL = -1_000_000L

/** Written with a part's transfer: the income it belongs to. */
data class SplitLink(val incomeId: Long, val sourceMinor: Long, val title: String)

/** The income a split belongs to: its currency, its typed amount, its rate (main per 1 unit). */
data class SplitIncome(val currency: String, val sourceMinor: Long, val rateMicros: Long?, val date: LocalDate)

data class SplitQuote(val mainMinor: Long, val receivedMinor: Long, val breakdown: WalletCostBreakdown?)
