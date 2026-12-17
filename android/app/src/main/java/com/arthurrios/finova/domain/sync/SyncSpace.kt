package com.arthurrios.finova.domain.sync

/**
 * Where a sync store reads and writes: the personal space of the login, or one family group. Port
 * of iOS `SyncSpace` (FamilyGroup.swift) without the CloudKit zone names (Android has no CloudKit).
 *
 * Personal = rows with no `shared_group_id`; a group = rows with that group's id, whoever made
 * them. Every uuid on a device lives in one space only (iOS `GroupIdentity`), so a field's clock
 * and its sent mark belong to one space too.
 */
sealed interface SyncSpace {
    data object Personal : SyncSpace
    data class Group(val id: String) : SyncSpace

    val groupId: String? get() = (this as? Group)?.id

    /**
     * Suffix for per-space sync state keys (first full pull, pull token). The personal space keeps
     * the keys it has today (no suffix), so no state of an existing install moves.
     */
    val stateSuffix: String
        get() = when (this) {
            Personal -> ""
            is Group -> ":group:$id"
        }

    /** The synced tables this space reads, writes and sends. */
    fun includes(table: String): Boolean = when (this) {
        Personal -> table !in GROUP_ONLY_TABLES
        is Group -> table in GROUP_TABLES
    }

    /**
     * Tag of this space's sent marks (iOS `sentTag(SyncPlace)`, the place's raw value: "icloud" or
     * "drive"). Personal keeps the bare place name, so no mark of an existing install moves.
     */
    fun sentTag(place: String): String = when (this) {
        Personal -> place
        is Group -> "$place:group:$id"
    }

    companion object {
        const val GROUPS_TABLE = "groups"
        const val MEMBERS_TABLE = "group_members"

        /**
         * Synced tables of a group space (docs/family-groups-build.md "Tables in a group space"). A
         * group has its own wallets and its own custom categories (copies with the same key).
         * Settings stay personal.
         */
        val GROUP_TABLES: Set<String> = setOf(
            "transactions", "budgets", "budget_allocations", "credit_cards", "credit_card_statements",
            "wallets", "wallet_entries", "currency_budgets", "currency_budget_allocations", "categories",
            GROUPS_TABLE, MEMBERS_TABLE, DeleteActCover.WIRE,
        )

        /** Tables only a group space has. Never in the personal space. */
        val GROUP_ONLY_TABLES: Set<String> = setOf(GROUPS_TABLE, MEMBERS_TABLE)
    }
}
