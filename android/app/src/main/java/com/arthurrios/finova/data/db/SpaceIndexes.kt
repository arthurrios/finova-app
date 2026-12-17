package com.arthurrios.finova.data.db

import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * "One per space" unique keys (family groups, version 12). iOS uses one index on an expression,
 * `(key, IFNULL(shared_group_id, ''))` (`DBHelper.migrateCategoriesTable`). Room can not declare an
 * expression index, and an index Room does not know fails its schema check. So the same rule is
 * two indexes Room knows:
 *
 * - `(key, shared_group_id)` UNIQUE: one row per key in each group (personal rows have NULL there,
 *   and SQLite treats NULLs as different, so this alone lets personal rows repeat).
 * - `(key)` UNIQUE WHERE `shared_group_id IS NULL`: one personal row per key. Room declares it
 *   without the WHERE (Room has no partial index); Room reads an index by name, unique flag and
 *   columns only, so the partial one passes its check. A fresh database gets Room's plain index
 *   first: [ensure] swaps it for the partial one on every open, before anything is written.
 */
object SpaceIndexes {
    const val BUDGETS_PERSONAL = "index_budgets_month"
    const val CATEGORIES_PERSONAL = "index_categories_key"
    const val CURRENCY_BUDGETS_PERSONAL = "index_currency_budgets_currency_month"

    /** name → (table, columns). */
    private val personal = listOf(
        Triple(BUDGETS_PERSONAL, "budgets", "`month`"),
        Triple(CATEGORIES_PERSONAL, "categories", "`key`"),
        Triple(CURRENCY_BUDGETS_PERSONAL, "currency_budgets", "`currency`, `month`"),
    )

    /** The partial index SQL, one statement per entry. */
    val personalIndexSql: List<String> = personal.map { (name, table, columns) ->
        "CREATE UNIQUE INDEX IF NOT EXISTS `$name` ON `$table` ($columns) WHERE shared_group_id IS NULL"
    }

    /** Makes each personal index partial. Runs on every open; a no-op once done. */
    fun ensure(db: SupportSQLiteDatabase) {
        personal.forEachIndexed { i, (name, _, _) ->
            val sql = db.query("SELECT sql FROM sqlite_master WHERE type = 'index' AND name = ?", arrayOf(name))
                .use { if (it.moveToFirst()) it.getString(0) else null }
            if (sql != null && sql.contains("WHERE", ignoreCase = true)) return@forEachIndexed
            db.execSQL("DROP INDEX IF EXISTS `$name`")
            db.execSQL(personalIndexSql[i])
        }
    }
}
