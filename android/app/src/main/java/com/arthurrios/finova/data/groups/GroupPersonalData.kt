package com.arthurrios.finova.data.groups

import android.database.Cursor
import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.Migration13To14
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.groups.GroupChangeLog
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.series.RepeatRule
import com.arthurrios.finova.domain.wallet.CardAccountHistory
import com.arthurrios.finova.domain.wallet.PlanKey
import java.time.YearMonth
import java.util.UUID

/*
 * A family group and the personal space of the same login, one copy each way (iOS
 * `GroupPersonalCopy`, `GroupPersonalMerge` and `GroupCategoryCopies`).
 *
 * Plain SQL on the open database, inside ONE transaction made by the caller. The clock triggers stamp
 * every copy like a row the user typed, so the group's sync and the personal sync send them. Nothing
 * is ever deleted, and the space that is read is never written.
 */

/** A row could not be written: the caller's transaction undoes the whole copy. */
class GroupCopyException(message: String) : IllegalStateException(message)

/** Small reads and writes over the open database, shared by both directions. */
private class CopySql(val db: SupportSQLiteDatabase) {
    fun rows(query: String, vararg args: Any?): List<Map<String, Any?>> = db.query(query, args).use { c ->
        buildList {
            while (c.moveToNext()) {
                add((0 until c.columnCount).associate { i ->
                    c.getColumnName(i) to when (c.getType(i)) {
                        Cursor.FIELD_TYPE_NULL -> null
                        Cursor.FIELD_TYPE_INTEGER -> c.getLong(i)
                        Cursor.FIELD_TYPE_FLOAT -> c.getDouble(i)
                        else -> c.getString(i)
                    }
                })
            }
        }
    }

    fun one(query: String, vararg args: Any?): Any? = rows(query, *args).firstOrNull()?.values?.firstOrNull()
    fun exists(query: String, vararg args: Any?): Boolean = rows(query, *args).isNotEmpty()
    fun exec(query: String, vararg args: Any?) = db.execSQL(query, args)

    fun columns(table: String): Set<String> = SyncFieldClocks.columnNames(db, table)
    fun value(table: String, column: String, row: Long): Any? = one("SELECT `$column` FROM $table WHERE rowid = ?", row)
    fun text(table: String, column: String, row: Long): String? = value(table, column, row) as? String
    fun set(table: String, column: String, value: Any?, row: Long) = exec("UPDATE $table SET `$column` = ? WHERE rowid = ?", value, row)
    fun rowOf(table: String, uuid: String): Long? = one("SELECT rowid FROM $table WHERE uuid = ?", uuid) as? Long

    /**
     * Inserts a copy of [source]: [kept] columns as they are, [overrides] with new values (the uuid
     * is one of them). Returns the new rowid.
     */
    fun copyRow(table: String, source: Long, kept: List<String>, overrides: Map<String, Any?>): Long {
        val names = kept + overrides.keys
        val values = kept.map { "`$it`" } + overrides.keys.map { "?" }
        exec(
            "INSERT INTO $table (${names.joinToString { "`$it`" }}) SELECT ${values.joinToString()} FROM $table WHERE rowid = ?",
            *overrides.values.toTypedArray(), source,
        )
        return rowOf(table, overrides["uuid"] as String) ?: throw GroupCopyException("no copy in $table")
    }

    /** The fixed uuid of a budget row in its new space; a random one when it is taken or has no rule. */
    fun newUuid(table: String, source: Long, account: String, groupId: String?): String {
        fun month() = (value(table, "month", source) as Long).toInt().let { YearMonth.of(it / 100, it % 100) }
        val fixed = when (table) {
            "budgets" -> DeterministicIdentity.budget(if (groupId == null) account else "", groupId ?: "", month())
            "currency_budgets" -> DeterministicIdentity.currencyBudget(groupId?.let { "group:$it" } ?: account, text(table, "currency", source) ?: "", month())
            else -> null
        }
        return fixed?.takeIf { rowOf(table, it) == null } ?: UUID.randomUUID().toString().uppercase()
    }
}

/** Which personal row each group row belongs to. On this phone only: never sent. */
internal object GroupCopyLinks {
    private const val CREATE = """CREATE TABLE IF NOT EXISTS GroupCopyLinks (
        group_id TEXT NOT NULL, tbl TEXT NOT NULL, group_uuid TEXT NOT NULL,
        personal_uuid TEXT NOT NULL, PRIMARY KEY (group_id, tbl, group_uuid)
    ) WITHOUT ROWID"""

    fun ensure(db: SupportSQLiteDatabase) = db.execSQL(CREATE)

    fun link(db: SupportSQLiteDatabase, groupId: String, table: String, groupUuid: String, personalUuid: String) = db.execSQL(
        "INSERT OR REPLACE INTO GroupCopyLinks (group_id, tbl, group_uuid, personal_uuid) VALUES (?, ?, ?, ?)",
        arrayOf(groupId, table, groupUuid, personalUuid),
    )

    /** The group is gone from this phone: its links go too. */
    fun forget(db: SupportSQLiteDatabase, groupId: String) {
        ensure(db)
        db.execSQL("DELETE FROM GroupCopyLinks WHERE group_id = ?", arrayOf(groupId))
    }
}

/** Links stored as a local row id: (table, column, the table it points at). */
private val idLinks = listOf(
    Triple("credit_card_statements", "credit_card_id", "credit_cards"),
    Triple("transactions", "credit_card_id", "credit_cards"),
    Triple("transactions", "statement_id", "credit_card_statements"),
    Triple("transactions", "parent_transaction_id", "transactions"),
    Triple("transactions", "settled_by_transaction_id", "transactions"),
    Triple("transactions", "cancelled_by_transaction_id", "transactions"),
    Triple("transactions", "statement_payment_id", "transactions"),
    Triple("budget_allocations", "parent_allocation_id", "budget_allocations"),
    Triple("wallet_entries", "split_of_transaction_id", "transactions"),
)

/** Columns that name another row. */
private val linkColumns = idLinks.map { it.second }.toSet() +
    setOf("wallet_uuid", "transfer_uuid", "wallet_transfer_uuid", "series_uuid", "credit_card_uuid", "statement_uuid", "accounts")

/** Never copied as they are: each copy gets its own. */
private val ownColumns = setOf("id", "uuid", "shared_group_id", "created_by_uid", "sync_status", "family_transfer")

/** Same month (and category or currency) in the other space: that space keeps its own row. */
private val sameSlot = mapOf(
    "budgets" to listOf("month"),
    "budget_allocations" to listOf("month", "category"),
    "currency_budgets" to listOf("month", "currency"),
)

/** The copied rows of one table: source rowid → rowid in the other space. */
private class CopiedRows {
    /** Every row that has a partner, linked ones too. */
    val all = linkedMapOf<Long, Long>()
    /** Only the rows added now: only these get new links. */
    val added = linkedMapOf<Long, Long>()
}

/** Points the added rows at rows of their own space, or at nothing. */
private fun relink(sql: CopySql, moved: Map<String, CopiedRows>, transfers: MutableMap<String, String>) {
    for ((table, column, target) in idLinks) {
        // A statement always has a card (NOT NULL): it got its new one when it was copied.
        if (table == "credit_card_statements") continue
        val targets = moved.getValue(target).all
        for ((from, to) in moved.getValue(table).added) {
            sql.set(table, column, (sql.value(table, column, from) as? Long)?.let(targets::get), to)
        }
    }
    fun uuids(table: String): Map<String, String> = buildMap {
        for ((from, to) in moved.getValue(table).all) {
            put(sql.text(table, "uuid", from) ?: continue, sql.text(table, "uuid", to) ?: continue)
        }
    }
    // Both sides of one transfer get one new id, so the copy is a transfer of its own.
    fun transfer(old: String) = transfers.getOrPut(old) { UUID.randomUUID().toString().uppercase() }
    for ((from, to) in moved.getValue("transactions").added) {
        sql.set("transactions", "wallet_transfer_uuid", sql.text("transactions", "wallet_transfer_uuid", from)?.let(::transfer), to)
    }
    val wallets = uuids("wallets")
    val entries = uuids("wallet_entries")
    val cards = uuids("credit_cards")
    val statements = uuids("credit_card_statements")
    for ((from, to) in moved.getValue("wallet_entries").added) {
        fun old(column: String) = sql.text("wallet_entries", column, from)
        fun new(column: String, value: String?) = sql.set("wallet_entries", column, value, to)
        new("wallet_uuid", old("wallet_uuid")?.let(wallets::get) ?: "")
        new("transfer_uuid", old("transfer_uuid")?.let(::transfer))
        // A series is named after its first entry.
        new("series_uuid", old("series_uuid")?.let { entries[it] ?: transfer("series:$it") })
        new("credit_card_uuid", old("credit_card_uuid")?.let(cards::get))
        new("statement_uuid", old("statement_uuid")?.let(statements::get))
    }
    // A card names the copies of the wallets it belongs to.
    for ((from, to) in moved.getValue("credit_cards").added) {
        val accounts = sql.text("credit_cards", "accounts", from) ?: continue
        sql.set("credit_cards", "accounts", CardAccountHistory.parse(accounts).rename(wallets).text, to)
    }
    // And so does a wallet's own plan. One whose wallet did not come along is deleted, and so is a
    // month the wallet already has there, deleted or not (one row per month and plan). A view is one
    // person's, so its total never comes along.
    for (table in listOf("currency_budgets", "currency_budget_allocations")) for (to in moved.getValue(table).added.values) {
        val plan = sql.text(table, "currency", to) ?: continue
        if (PlanKey.viewUuid(plan) != null) { sql.set(table, "is_deleted", 1L, to); continue }
        val wallet = PlanKey.walletUuid(plan) ?: continue
        val key = wallets[wallet]?.let(PlanKey::wallet)
        val isTaken = key != null && table == "currency_budgets" && sql.exists(
            "SELECT 1 FROM $table a JOIN $table b ON b.rowid <> a.rowid AND b.month = a.month AND b.shared_group_id IS a.shared_group_id " +
                "WHERE a.rowid = ? AND b.currency = ?", to, key,
        )
        if (key == null || isTaken) sql.set(table, "is_deleted", 1L, to) else sql.set(table, "currency", key, to)
    }
    // A repeat names its months after its group: the copy is a repeat of its own, or both would give
    // their new months the same uuid.
    for (table in Migration13To14.TABLES) for (to in moved.getValue(table).added.values) {
        val rule = RepeatRule.parse(sql.text(table, "repeat_rule", to)) ?: continue
        sql.set(table, "repeat_rule", rule.copy(group = transfer("repeat:${rule.group}")).text, to)
    }
    // The deleted months of each copied series (a table of local ids, so no clock and no link).
    for ((from, to) in moved.getValue("transactions").added) {
        sql.exec("INSERT OR IGNORE INTO recurring_exclusions (parent_id, series_period) SELECT ?, series_period FROM recurring_exclusions WHERE parent_id = ?", to, from)
    }
    // The new links are part of making the copy, not later edits: only the whole-row clock stays (it
    // sends every field), so the row's history does not begin with "changed the card".
    for ((table, rows) in moved) {
        for (to in rows.added.values) {
            val uuid = sql.text(table, "uuid", to) ?: continue
            sql.exec("DELETE FROM SyncFieldState WHERE tbl = ? AND uuid = ? AND field <> '${SyncFieldClocks.ALL_FIELDS}'", table, uuid)
            if (table == GroupChangeLog.TABLE) GroupChangeLogStore.forget(sql.db, uuid)
        }
    }
}

/**
 * "Start with a copy of my personal data": the owner's personal rows, copied into an empty group
 * (iOS `GroupPersonalCopy`).
 */
object GroupPersonalCopy {
    /** What the person sees: the deleted rows that come along are not counted. */
    data class Summary(
        val transactions: Int = 0, val budgets: Int = 0, val allocations: Int = 0,
        val cards: Int = 0, val wallets: Int = 0, val categories: Int = 0,
    )

    /** An empty group (no live transaction, no live wallet) can still take a starting copy. */
    fun isAvailable(db: SupportSQLiteDatabase, groupId: String): Boolean = !CopySql(db).exists(
        """SELECT 1 FROM transactions WHERE shared_group_id = ? AND is_deleted = 0
           UNION ALL SELECT 1 FROM wallets WHERE shared_group_id = ? AND is_deleted = 0 LIMIT 1""",
        groupId, groupId,
    )

    /** The rows. Call it inside a transaction, for the group's owner, once the group is downloaded. */
    fun copyRows(db: SupportSQLiteDatabase, groupId: String, account: String): Summary {
        val sql = CopySql(db)
        val isOwner = sql.exists("SELECT 1 FROM FamilyGroups WHERE uuid = ? AND owner_uid = ? AND is_deleted = 0", groupId, account)
        if (!isOwner) throw GroupCopyException("only the owner starts a group")
        // Copying again would double every row.
        if (!isAvailable(db, groupId)) throw GroupCopyException("the group is not empty")
        GroupCopyLinks.ensure(db)

        // Deleted rows come too, still deleted: old purchases point at deleted cards, and a deleted
        // month tells the series maker not to make it again.
        val moved = linkedMapOf<String, CopiedRows>()
        for (table in tables) moved[table] = copy(sql, table, groupId, account, moved["credit_cards"])
        relink(sql, moved, mutableMapOf())
        val categories = GroupCategoryCopies.toGroup(db, groupId, account)

        fun live(table: String) = moved.getValue(table).added.values.count { sql.value(table, "is_deleted", it) == 0L }
        return Summary(live("transactions"), live("budgets"), live("budget_allocations"), live("credit_cards"), live("wallets"), categories)
    }

    private fun copy(sql: CopySql, table: String, groupId: String, account: String, cards: CopiedRows?): CopiedRows {
        val kept = (sql.columns(table) - ownColumns).toList()
        val skip = sameSlot[table]?.let { slot ->
            // A deleted group row still holds its month: it is not brought back.
            " AND NOT EXISTS (SELECT 1 FROM $table g WHERE g.shared_group_id = ? AND ${slot.joinToString(" AND ") { "g.`$it` = s.`$it`" }})"
        }
        val rows = sql.rows(
            "SELECT s.rowid AS r, s.uuid AS u FROM $table s WHERE s.shared_group_id IS NULL${skip ?: ""} ORDER BY s.rowid",
            *(if (skip == null) emptyArray() else arrayOf<Any?>(groupId)),
        )
        val result = CopiedRows()
        for (row in rows) {
            val from = row["r"] as Long
            val overrides = linkedMapOf<String, Any?>(
                "uuid" to sql.newUuid(table, from, account, groupId), "shared_group_id" to groupId, "created_by_uid" to account,
            )
            // A statement goes only where its card went.
            if (table == "credit_card_statements") overrides["credit_card_id"] = cards?.all?.get(sql.value(table, "credit_card_id", from)) ?: continue
            val to = sql.copyRow(table, from, kept - overrides.keys, overrides)
            result.all[from] = to
            result.added[from] = to
            // Which personal row it came from: the copy back updates that row.
            (row["u"] as? String)?.let { GroupCopyLinks.link(sql.db, groupId, table, overrides["uuid"] as String, it) }
        }
        return result
    }

    /** In copy order: a statement needs its card first. */
    internal val tables = listOf(
        "credit_cards", "credit_card_statements", "transactions", "wallets", "wallet_entries",
        "currency_budgets", "currency_budget_allocations", "budgets", "budget_allocations",
    )
}

/**
 * "Copy group data to my personal account" (iOS `GroupPersonalMerge`): rows that came from personal
 * are updated, the others are added. Nothing in personal is deleted; the group does not change.
 */
object GroupPersonalMerge {
    data class Summary(val updated: Int = 0, val added: Int = 0)

    /** The rows. Call it inside a transaction, after a backup, once the group is downloaded. */
    fun mergeRows(db: SupportSQLiteDatabase, groupId: String, account: String): Summary {
        val sql = CopySql(db)
        GroupCopyLinks.ensure(db)
        val moved = linkedMapOf<String, CopiedRows>()
        for (table in GroupPersonalCopy.tables) moved[table] = move(sql, table, groupId, account, moved["credit_cards"])

        // A transfer with one side already in personal keeps the id that side has there.
        val transfers = mutableMapOf<String, String>()
        for ((table, column) in listOf("transactions" to "wallet_transfer_uuid", "wallet_entries" to "transfer_uuid")) {
            val rows = moved.getValue(table)
            for ((from, to) in rows.all) {
                if (from in rows.added) continue
                transfers[sql.text(table, column, from) ?: continue] = sql.text(table, column, to) ?: continue
            }
        }
        relink(sql, moved, transfers)
        GroupCategoryCopies.toPersonal(db, groupId, account)
        val added = moved.values.sumOf { it.added.size }
        return Summary(updated = moved.values.sumOf { it.all.size } - added, added = added)
    }

    private fun move(sql: CopySql, table: String, groupId: String, account: String, cards: CopiedRows?): CopiedRows {
        val kept = (sql.columns(table) - ownColumns).toList()
        // A personal row keeps its own links: the group's point at group rows.
        val values = kept - linkColumns - (if (table in Migration13To14.TABLES) setOf("repeat_rule") else emptySet())
        val result = CopiedRows()
        val rows = sql.rows("SELECT rowid AS r, uuid AS u FROM $table WHERE shared_group_id = ? AND is_deleted = 0 ORDER BY rowid", groupId)
        for (row in rows) {
            val from = row["r"] as Long
            val groupUuid = row["u"] as? String ?: continue
            // 1. The personal row it was copied from.
            val linked = sql.one(
                """SELECT p.rowid FROM GroupCopyLinks l JOIN $table p ON p.uuid = l.personal_uuid AND p.shared_group_id IS NULL
                    WHERE l.group_id = ? AND l.tbl = ? AND l.group_uuid = ?""",
                groupId, table, groupUuid,
            ) as? Long
            if (linked != null) {
                val set = values.joinToString { "`$it` = (SELECT `$it` FROM $table WHERE rowid = ?)" }
                sql.exec("UPDATE $table SET $set WHERE rowid = ?", *Array<Any?>(values.size) { from }, linked)
                result.all[from] = linked
                continue
            }
            // 2. Personal already has that month: personal keeps its own.
            val slot = sameSlot[table]
            if (slot != null && sql.exists(
                    "SELECT 1 FROM $table p, $table g WHERE g.rowid = ? AND p.shared_group_id IS NULL AND ${slot.joinToString(" AND ") { "p.`$it` = g.`$it`" }}",
                    from,
                )
            ) continue
            // 3. A new personal row.
            val overrides = linkedMapOf<String, Any?>(
                "uuid" to sql.newUuid(table, from, account, null), "shared_group_id" to null, "created_by_uid" to null,
            )
            if (table == "credit_card_statements") overrides["credit_card_id"] = cards?.all?.get(sql.value(table, "credit_card_id", from)) ?: continue
            val to = sql.copyRow(table, from, kept - overrides.keys, overrides)
            // A second copy back updates this row instead of adding it again.
            GroupCopyLinks.link(sql.db, groupId, table, groupUuid, overrides["uuid"] as String)
            result.all[from] = to
            result.added[from] = to
        }
        return result
    }
}

/**
 * The custom categories the copied rows use (iOS `GroupCategoryCopies`). A category keeps its key and
 * has one row per space; without that row the copy would show "unknown". An existing row, live or
 * deleted, is never written over.
 */
internal object GroupCategoryCopies {
    private const val USED = """SELECT DISTINCT k FROM (
            SELECT category AS k FROM transactions WHERE shared_group_id IS ?1 AND is_deleted = 0
            UNION SELECT category FROM budget_allocations WHERE shared_group_id IS ?1 AND is_deleted = 0
            UNION SELECT category FROM wallet_entries WHERE shared_group_id IS ?1 AND is_deleted = 0
            UNION SELECT category_key FROM currency_budget_allocations WHERE shared_group_id IS ?1 AND is_deleted = 0
        ) WHERE substr(k, 1, ${TransactionCategory.CUSTOM_PREFIX.length}) = '${TransactionCategory.CUSTOM_PREFIX}' ORDER BY k"""

    /** The uuid iOS gives the group copy of one key, so two phones of one member make one row. */
    private fun groupUuid(groupId: String, key: String) = DeterministicIdentity.v5("groupcategory|$groupId|$key")

    fun toGroup(db: SupportSQLiteDatabase, groupId: String, account: String): Int =
        copy(db, usedIn = groupId, from = null, to = groupId, creator = account) { groupUuid(groupId, it) }

    /**
     * A category made in the group. iOS shows its name only while the group is on the phone, so the
     * personal space gets its own row here, with a fixed uuid so two phones of one login make one row.
     */
    fun toPersonal(db: SupportSQLiteDatabase, groupId: String, account: String): Int =
        copy(db, usedIn = null, from = groupId, to = null, creator = null) { DeterministicIdentity.v5("personalcategory|$account|$it") }

    private fun copy(db: SupportSQLiteDatabase, usedIn: String?, from: String?, to: String?, creator: String?, uuid: (String) -> String): Int {
        val sql = CopySql(db)
        val kept = (sql.columns("categories") - ownColumns).toList()
        var added = 0
        for (key in sql.rows(USED, usedIn).mapNotNull { it["k"] as? String }) {
            if (sql.exists("SELECT 1 FROM categories WHERE `key` = ? AND shared_group_id IS ?", key, to)) continue
            val source = sql.one("SELECT rowid FROM categories WHERE `key` = ? AND shared_group_id IS ? AND is_deleted = 0", key, from) as? Long ?: continue
            sql.copyRow(
                "categories", source, kept - "is_hidden",
                linkedMapOf("uuid" to uuid(key), "shared_group_id" to to, "created_by_uid" to creator, "is_hidden" to 0, "sync_status" to "pending"),
            )
            added++
        }
        return added
    }
}
