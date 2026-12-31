package com.arthurrios.finova.data.repo

import androidx.room.withTransaction
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.series.RepeatRule

/**
 * Gives a generated row the uuid every device derives for it (sync plan step 3d), so two devices
 * that each make March of a series hold the same row. Statements get theirs in `StatementDao.insert`,
 * budgets in `Budget.toEntity`.
 *
 * A row made again for a slot whose old row became a tombstone takes the tombstone's uuid over: the
 * tombstone is removed and the new row's clocks are newer, so on every device the row comes back.
 * A uuid a live row already holds is never given twice (the DAO write is guarded).
 */
internal class SyncIdentity(private val db: FinovaDatabase) {

    /** An installment gets (parent, number); a recurring month gets (series, month). */
    suspend fun assignTransaction(id: Long, row: Transaction) {
        val parentId = row.parentTransactionId ?: return
        if (parentId == id) return
        val parentUuid = db.transactions().uuidOf(parentId) ?: return
        val uuid = row.installmentNumber?.let { DeterministicIdentity.installment(parentUuid, it) }
            ?: DeterministicIdentity.recurringInstance(parentUuid, row.slot)
        db.withTransaction {
            SyncFieldClocks.dropTombstone(db.openHelper.writableDatabase, "transactions", uuid, id)
            db.transactions().setUuid(id, uuid)
        }
    }

    /** A row of a repeat with a rule gets (repeat, day of the repeat, date), as iOS `RepeatSeries.insert`. */
    suspend fun assignRepeat(id: Long, row: Transaction) {
        val rule = row.repeat ?: return
        val uuid = DeterministicIdentity.repeatInstance(rule.group, rule.lane, RepeatRule.number(row.unadjusted))
        db.withTransaction {
            SyncFieldClocks.dropTombstone(db.openHelper.writableDatabase, "transactions", uuid, id)
            db.transactions().setUuid(id, uuid)
        }
    }

    suspend fun assignTransactions(ids: List<Long>, rows: List<Transaction>) =
        ids.zip(rows).forEach { (id, row) -> assignTransaction(id, row) }

    /** A month of an allocation series gets (series, month), or (repeat, month) with a rule. */
    suspend fun assignAllocations(ids: List<Long>, rows: List<AllocationRow>) {
        val dao = db.allocations()
        ids.zip(rows).forEach { (id, row) ->
            val group = row.repeat?.group
            val uuid = if (group != null) DeterministicIdentity.allocationRepeat(group, row.month) else {
                val parentUuid = dao.uuidOf(row.parentId ?: return@forEach) ?: return@forEach
                DeterministicIdentity.allocationInstance(parentUuid, row.month)
            }
            db.withTransaction {
                SyncFieldClocks.dropTombstone(db.openHelper.writableDatabase, "budget_allocations", uuid, id)
                dao.setUuid(id, uuid)
            }
        }
    }
}
