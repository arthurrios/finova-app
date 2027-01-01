package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.fx.FxConversion
import com.arthurrios.finova.domain.fx.FxCurrency
import java.math.BigDecimal
import java.math.RoundingMode

/**
 * A ready-made way to split a total between the accounts ("Don't split", one wallet, equal parts, by
 * percentage). It only fills in the split form: what is saved are ordinary parts. An id is a wallet's
 * uuid, or [AllWallets.MAIN].
 */
sealed interface WalletSplit {
    data object None : WalletSplit
    data class One(val id: String) : WalletSplit
    data object Equal : WalletSplit
    data class Percent(val shares: Map<String, Int>) : WalletSplit

    /** The setting's text. */
    val text: String
        get() = when (this) {
            None -> ""
            is One -> "one:$id"
            Equal -> "equal"
            is Percent -> shares.filterValues { it > 0 }.toSortedMap().entries.joinToString(",", "percent:") { "${it.key}=${it.value}" }
        }

    /** One slider of the form: an account, or a budget several wallets share. */
    data class Account(val ids: List<String>, val currency: String, /** Main currency per unit. Null: not known yet. */ val rateMicros: Long? = null)

    companion object {
        /** Anything unknown or broken is "Don't split". */
        fun parse(text: String?): WalletSplit {
            val value = text.orEmpty().trim()
            return when {
                value == "equal" -> Equal
                value.startsWith("one:") -> value.removePrefix("one:").takeIf { it.isNotBlank() }?.let(::One) ?: None
                value.startsWith("percent:") -> {
                    val pairs = value.removePrefix("percent:").split(",").map { it.split("=") }
                    val shares = pairs.mapNotNull { p -> if (p.size == 2 && p[0].isNotBlank()) p[1].toIntOrNull()?.takeIf { it > 0 }?.let { p[0] to it } else null }.toMap()
                    if (shares.isEmpty() || shares.size != pairs.size || shares.values.sumOf { it.toLong() } > 100) None else Percent(shares)
                }
                else -> None
            }
        }

        /** Each account's part of [total] (main currency, cents), in its own money. */
        fun parts(choice: WalletSplit, accounts: List<Account>, total: Long, main: String): List<Long> {
            val ids = accounts.flatMap { it.ids }
            val weights: Map<String, Int>
            val whole: Int
            when (choice) {
                None -> return accounts.map { 0L }
                is One -> { weights = mapOf(choice.id to 1); whole = 1 }
                Equal -> { weights = ids.associateWith { 1 }; whole = ids.size }
                is Percent -> { weights = choice.shares; whole = 100 }
            }
            if (total <= 0) return accounts.map { 0L }
            val shares = ids.associateWith { total * (weights[it] ?: 0) / whole }.toMutableMap()
            val sharing = ids.filter { (weights[it] ?: 0) > 0 }
            if (sharing.sumOf { weights.getValue(it) } == whole) {
                var left = total - shares.values.sum()
                for (id in sharing) { if (left <= 0) break; shares[id] = shares.getValue(id) + 1; left-- }
            }
            val mine = accounts.map { a -> a.ids.sumOf { shares.getValue(it) } }.toMutableList()
            var rest = 0L
            accounts.forEachIndexed { i, a ->
                if (a.currency == main) return@forEachIndexed
                val share = mine[i]
                if (a.rateMicros == null) { mine[i] = 0; return@forEachIndexed }
                mine[i] = floorTo(share, a.currency, a.rateMicros, main)
                rest += share - FxConversion.convert(mine[i], a.currency, a.rateMicros, main)
            }
            accounts.indices.firstOrNull { accounts[it].currency == main && mine[it] > 0 }?.let { mine[it] += rest }
            return mine
        }

        /** The most of [currency] that is worth no more than [minor] of the main currency. */
        fun floorTo(minor: Long, currency: String, rateMicros: Long, main: String): Long {
            if (currency == main) return minor
            if (rateMicros <= 0 || minor <= 0) return 0
            var own = BigDecimal.valueOf(minor).movePointLeft(FxCurrency.digits(main)).movePointRight(6 + FxCurrency.digits(currency))
                .divide(BigDecimal.valueOf(rateMicros), 0, RoundingMode.DOWN).toLong()
            while (own > 0 && FxConversion.convert(own, currency, rateMicros, main) > minor) own--
            return own
        }

        /**
         * Are [parts] what [choice] gives for [total]? Then nobody moved them by hand. Equal parts also
         * hold among only the accounts that have one: a wallet added later doesn't make them hand-made.
         */
        fun follows(choice: WalletSplit, accounts: List<Account>, total: Long, parts: List<Long>, main: String): Boolean {
            if (parts(choice, accounts, total, main) == parts) return true
            if (choice != Equal) return false
            val with = accounts.indices.filter { parts[it] > 0 }
            return with.isNotEmpty() && parts(choice, with.map { accounts[it] }, total, main) == with.map { parts[it] }
        }

        /** The choice as it works now: one wallet that is gone splits nothing. */
        fun current(choice: WalletSplit, ids: Collection<String>): WalletSplit = if (choice is One && choice.id !in ids) None else choice
    }
}
