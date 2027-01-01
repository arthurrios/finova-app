package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.sync.SyncJson

/**
 * A person's own view (all-wallets rules, section 12): a name and the accounts chosen for it, shown on
 * the same dashboard as "All wallets" with only those added up. The accounts IN it are kept, so a new
 * wallet joins no view by itself, and an account may be in several. Twin of iOS `WalletViews.swift`.
 *
 * Each is one row of the person's own settings, also for a group's wallets. A row's `name` does not
 * travel, so its uuid is random and the value says what it is: "view:" and JSON.
 */
data class WalletView(
    val uuid: String,
    val name: String,
    /** Wallet uuids, [AllWallets.MAIN] for the main account. May name wallets that are gone. */
    val accounts: Set<String>,
    /** The family group whose wallets it is about. Null: Personal. */
    val group: String? = null,
    val order: Int = 0,
) {
    /** What the account picker calls it, and its total's plan key. */
    val key: String get() = PlanKey.view(uuid)

    /** Shown while one of its accounts is there and open. */
    fun isShown(open: List<Wallet>): Boolean = AllWallets.MAIN in accounts || open.any { !it.isArchived && !it.isDeleted && it.uuid in accounts }

    /** Everyone who is not in it. */
    fun leftOut(wallets: List<Wallet>): Set<String> = (wallets.map { it.uuid } + AllWallets.MAIN).toSet() - accounts

    /** As it is saved: the name trimmed and cut. Null with no name or no account. */
    fun cleaned(): WalletView? = copy(name = name.trim().take(NAME_MAX).trim()).takeIf { it.name.isNotEmpty() && accounts.isNotEmpty() }

    val text: String
        get() = PREFIX + SyncJson.write(
            listOfNotNull("accounts" to accounts.sorted(), group?.let { "group" to it }, "name" to name, "order" to order).toMap(),
        )

    companion object {
        const val PREFIX = PlanKey.VIEW
        const val NAME_MAX = 40
        val ORDER: Comparator<WalletView> = compareBy({ it.order }, { it.name }, { it.uuid })

        /** Null: not a view, or not readable. */
        fun parse(uuid: String, text: String): WalletView? = runCatching {
            val json = SyncJson.parse(text.removePrefix(PREFIX)) as Map<*, *>
            WalletView(
                uuid, json["name"] as String, (json["accounts"] as List<*>).map { it as String }.toSet(), json["group"] as String?,
                (json["order"] as? Number)?.toInt() ?: 0,
            )
        }.getOrNull()?.takeIf { text.startsWith(PREFIX) }
    }
}
