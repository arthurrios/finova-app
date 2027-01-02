package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.fx.FxCurrency
import com.arthurrios.finova.domain.model.CreditCard

/** A wallet a new income or expense can go to. [id]: [AllWallets.MAIN], or a wallet's uuid. [name] null: the main account. */
data class EntryWalletOption(val id: String, val name: String?, val currency: String)

/**
 * The wallet of a new transaction and how it is paid, as the form holds them (rules.md of "All
 * wallets", section 8). The card decides the wallet; another wallet takes the card away.
 */
data class EntryWallet(
    /** Null: the person has to choose. The wallet was deleted or archived while the form was open. */
    val walletId: String?,
    val paysWithCard: Boolean = false,
    val cardId: Long? = null,
    /** The card a change of wallet took away, for the line under the field. */
    val removedCard: Long? = null,
) {
    /** [isExpense]: only then a card is on screen, so only then its leaving is told. */
    fun pickWallet(id: String, owners: Map<Long, String>, isExpense: Boolean): EntryWallet {
        if (!paysWithCard || (cardId != null && owners[cardId] == id)) return EntryWallet(id, paysWithCard, cardId)
        return EntryWallet(id, removedCard = cardId?.takeIf { isExpense })
    }

    fun pickCard(id: Long, owners: Map<Long, String>) = EntryWallet(owners[id] ?: walletId, paysWithCard = true, cardId = id)

    /** "Credit card": the default card if it is of this wallet, else the wallet's first one, else none. */
    fun payWithCard(on: Boolean, cards: List<CreditCard>, owners: Map<Long, String>): EntryWallet {
        if (!on) return copy(paysWithCard = false, removedCard = null)
        val mine = cards.filter { owners[it.id] == walletId }
        val card = mine.firstOrNull { it.id == cardId } ?: mine.firstOrNull { it.isDefault } ?: mine.firstOrNull()
        return copy(paysWithCard = true, cardId = card?.id, removedCard = null)
    }

    companion object {
        /** Main, then the open wallets grouped by currency, as the switcher lists them. */
        fun options(mainCurrency: String, open: List<Wallet>): List<EntryWalletOption> =
            listOf(EntryWalletOption(AllWallets.MAIN, null, mainCurrency)) +
                open.groupBy { it.currency }.values.flatten().map { EntryWalletOption(it.uuid, it.name, it.currency) }

        /**
         * What the field starts with. [openAccount]: what Home shows (null: the main account). In "All
         * wallets" and in a view it is the one used last; a view that does not hold it starts with its first.
         */
        fun start(options: List<EntryWalletOption>, openAccount: String?, view: Set<String>?, usedLast: String?): String {
            val ids = options.map { it.id }
            if (openAccount == null) return AllWallets.MAIN
            if (!PlanKey.isTotal(openAccount)) return openAccount.takeIf { it in ids } ?: AllWallets.MAIN
            val last = usedLast.takeIf { it in ids } ?: AllWallets.MAIN
            if (view == null || last in view) return last
            return ids.firstOrNull { it in view } ?: AllWallets.MAIN
        }

        /** The same number in another currency, never converted. One with no cents keeps the whole number. */
        fun sameNumber(minor: Long, from: String, to: String): Long {
            var value = minor
            repeat((FxCurrency.digits(to) - FxCurrency.digits(from)).coerceAtLeast(0)) { value *= 10 }
            repeat((FxCurrency.digits(from) - FxCurrency.digits(to)).coerceAtLeast(0)) { value /= 10 }
            return value
        }

        /** Every card, the ones of the chosen wallet first. */
        fun sorted(cards: List<CreditCard>, owners: Map<Long, String>, walletId: String?): List<CreditCard> =
            cards.sortedBy { owners[it.id] != walletId }
    }
}
