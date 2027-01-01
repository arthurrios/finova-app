package com.arthurrios.finova.data.sync

import com.arthurrios.finova.domain.sync.SyncSpace

/**
 * The row and clock filters of one sync space, as SQL (iOS `DatabaseSyncStore.scope` and
 * `unsentSQL`). Pure text, so unit tests run it on a real SQLite.
 *
 * - Personal: rows with no `shared_group_id`. A clock is personal unless it is of a group-only
 *   table or of a row that is in a group. (A group row deleted for good leaves no row to tell its
 *   space, so groups delete with tombstones only, as on iOS.)
 * - A group: rows with that group's id, whoever made them, and only the clocks of those rows.
 */
object SyncSpaceSql {
    /** One synced local table, and whether it has the `shared_group_id` column. */
    data class Table(val wire: String, val local: String, val hasGroupColumn: Boolean)

    class Filter(val sql: String, val args: List<Any?>)

    /** THE row filter of [space] for a local table. [alias] prefixes the columns ("r" → `r.shared_group_id`). */
    fun rowScope(space: SyncSpace, hasGroupColumn: Boolean, alias: String? = null): Filter {
        val p = alias?.let { "$it." } ?: ""
        return when (space) {
            SyncSpace.Personal -> Filter(if (hasGroupColumn) "${p}shared_group_id IS NULL" else "1", emptyList())
            is SyncSpace.Group -> if (hasGroupColumn) Filter("${p}shared_group_id = ?", listOf(space.id)) else Filter("0", emptyList())
        }
    }

    /** A row with this `shared_group_id` belongs to [space]. */
    fun inSpace(space: SyncSpace, group: String?): Boolean = when (space) {
        SyncSpace.Personal -> group == null
        is SyncSpace.Group -> group == space.id
    }

    /**
     * The clocks (`SyncFieldState` as `s`) of [space]. [tables] = the synced tables of the space.
     * Use as `... WHERE <other conditions> AND <sql>`.
     */
    fun clockFilter(space: SyncSpace, tables: List<Table>): Filter {
        val grouped = tables.filter { it.hasGroupColumn }
        return when (space) {
            SyncSpace.Personal -> {
                val groupOnly = SyncSpace.GROUP_ONLY_TABLES.sorted().joinToString { "'$it'" }
                val groupRows = grouped.joinToString(" OR ") {
                    "(s.tbl = '${it.wire}' AND EXISTS (SELECT 1 FROM ${it.local} g WHERE g.uuid = s.uuid AND g.shared_group_id IS NOT NULL))"
                }
                Filter("s.tbl NOT IN ($groupOnly)" + if (groupRows.isEmpty()) "" else " AND NOT ($groupRows)", emptyList())
            }
            is SyncSpace.Group -> {
                if (grouped.isEmpty()) return Filter("0", emptyList())
                val own = grouped.joinToString(" OR ") {
                    "(s.tbl = '${it.wire}' AND EXISTS (SELECT 1 FROM ${it.local} g WHERE g.uuid = s.uuid AND g.shared_group_id = ?))"
                }
                Filter("($own)", List(grouped.size) { space.id })
            }
        }
    }

    /**
     * The per-space sync state key (iOS `stateKey` + `placeKey`): personal keeps
     * "sync_<name>@drive:<account>", a group is "sync_<name>@drive:group:<id>:<account>".
     */
    fun stateKey(space: SyncSpace, name: String, account: String, place: String = "drive"): String =
        "sync_$name@$place${space.stateSuffix}:$account"

    /** Before a state name: the older folder of a group that moves ([GroupBridgeMarks]). */
    const val BRIDGE = "bridge_"
    /** Before a state name: the inbox of a limited person's part, by its Drive folder. */
    fun part(folder: String) = "part_${folder}_"
}
