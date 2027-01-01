package com.arthurrios.finova.data.db

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import java.time.YearMonth

/**
 * Puts months of a repeating group allocation that have no link back in their series (iOS
 * `DBHelper.relinkAllocationMonths`).
 *
 * Until 2027-01-01 an iPhone sent a group's generated months with no link to their series. Here each of
 * them was the first month of a series of its own: told as "added", and it grew 36 more months.
 *
 * A generated month's uuid is made from its series and month, so the series is found again with no
 * guess. Every phone finds the same link, so nothing is sent (`applying`).
 */
object GroupAllocationLinks {
    private class Loose(val id: Long, val uuid: String, val month: YearMonth, val repeats: Boolean)

    /** Call inside a transaction. Returns how many months were linked. */
    fun relink(db: SupportSQLiteDatabase, groupId: String): Int {
        val loose = linkedMapOf<String, MutableList<Loose>>()
        db.query(
            """SELECT id, uuid, category, month, is_recurring FROM budget_allocations
                WHERE shared_group_id = ? AND parent_allocation_id IS NULL AND uuid IS NOT NULL AND is_deleted = 0
                ORDER BY month, id""",
            arrayOf(groupId),
        ).use { c ->
            while (c.moveToNext()) {
                val month = c.getInt(3)
                loose.getOrPut(c.getString(2)) { mutableListOf() } +=
                    Loose(c.getLong(0), c.getString(1), YearMonth.of(month / 100, month % 100), c.getInt(4) != 0)
            }
        }
        val links = mutableListOf<Pair<Long, Long>>()
        for (rows in loose.values) {
            if (rows.size < 2) continue
            // Earliest month first, so a month made from a wrongly started series goes to the first one.
            val root = mutableMapOf<String, Long>()
            val heads = mutableListOf<String>()
            for (row in rows) {
                val first = if (!row.repeats) null else
                    heads.firstOrNull { DeterministicIdentity.allocationInstance(it, row.month) == row.uuid }?.let(root::get)
                if (first != null) links += row.id to first
                root[row.uuid] = first ?: row.id
                heads += row.uuid
            }
        }
        if (links.isEmpty()) return 0
        db.execSQL("UPDATE SyncClock SET applying = 1 WHERE id = 1")
        try {
            for ((id, parent) in links) db.execSQL("UPDATE budget_allocations SET parent_allocation_id = ? WHERE id = ?", arrayOf<Any>(parent, id))
        } finally {
            db.execSQL("UPDATE SyncClock SET applying = 0 WHERE id = 1")
        }
        return links.size
    }
}
