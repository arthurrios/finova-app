package com.arthurrios.finova.data.db

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import java.time.LocalDate
import java.time.YearMonth

/**
 * Version 9 (sync plan step 3c/3d): every synced row gets a uuid and deletes become tombstones.
 * Nothing is sent anywhere. The migration writes no clocks: the clock triggers are built after it,
 * when the database opens (`SyncFieldClocks.install`), so the old rows count as never sent.
 *
 * - `uuid` on transactions, budgets, cards, statements and allocations (categories have one);
 *   `is_deleted` on transactions, budgets and statements (cards and allocations have one).
 * - Old rows get a random uuid, except rows every device must name the same way: budgets
 *   (account, month), statements (card, closing month), recurring months (series, month),
 *   installments (purchase, number) and allocation months (series, month). Android never sent a
 *   row anywhere, so deriving them now is safe.
 * - A recurring month the user deleted was a row in `recurring_exclusions` and nothing else. It now
 *   also gets a tombstone row, so the delete can travel. The exclusions stay: they still hide a
 *   series head's own month, which has no row of its own to tombstone.
 *
 * [accountId] is the signed-in account (`FinovaDatabase` is one file per account).
 */
class Migration8To9(private val accountId: String) : Migration(8, 9) {

    override fun migrate(db: SupportSQLiteDatabase) {
        listOf(
            "ALTER TABLE transactions ADD COLUMN uuid TEXT",
            "ALTER TABLE transactions ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE budgets ADD COLUMN uuid TEXT",
            "ALTER TABLE budgets ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE credit_cards ADD COLUMN uuid TEXT",
            "ALTER TABLE credit_card_statements ADD COLUMN uuid TEXT",
            "ALTER TABLE credit_card_statements ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE budget_allocations ADD COLUMN uuid TEXT",
        ).forEach(db::execSQL)

        // Random first, for every row; derived names replace them below where a row has one.
        listOf("transactions", "credit_cards", "credit_card_statements", "budget_allocations").forEach {
            db.execSQL("UPDATE $it SET uuid = ${SyncFieldClocks.RANDOM_UUID_SQL} WHERE uuid IS NULL")
        }

        db.query("SELECT month FROM budgets").use { c ->
            while (c.moveToNext()) {
                val month = c.getInt(0)
                db.execSQL("UPDATE budgets SET uuid = ? WHERE month = ?", arrayOf(DeterministicIdentity.budget(accountId, "", ym(month)), month))
            }
        }

        val cardUuids = db.query("SELECT id, uuid FROM credit_cards").use { c ->
            buildMap { while (c.moveToNext()) put(c.getLong(0), c.getString(1)) }
        }
        db.query("SELECT id, credit_card_id, closing_date FROM credit_card_statements ORDER BY id").use { c ->
            while (c.moveToNext()) {
                val card = cardUuids[c.getLong(1)] ?: continue
                val closing = LocalDate.ofEpochDay(c.getLong(2))
                setGuarded(db, "credit_card_statements", c.getLong(0), DeterministicIdentity.statement(card, YearMonth.from(closing)))
            }
        }

        val txUuids = db.query("SELECT id, uuid FROM transactions").use { c ->
            buildMap { while (c.moveToNext()) put(c.getLong(0), c.getString(1)) }
        }
        db.query(
            "SELECT id, parent_transaction_id, installment_number, COALESCE(series_period, budget_month) FROM transactions " +
                "WHERE parent_transaction_id IS NOT NULL AND parent_transaction_id <> id ORDER BY id"
        ).use { c ->
            while (c.moveToNext()) {
                val parent = txUuids[c.getLong(1)] ?: continue
                val uuid = if (c.isNull(2)) DeterministicIdentity.recurringInstance(parent, ym(c.getInt(3)))
                else DeterministicIdentity.installment(parent, c.getInt(2))
                setGuarded(db, "transactions", c.getLong(0), uuid)
            }
        }

        val allocationUuids = db.query("SELECT id, uuid FROM budget_allocations").use { c ->
            buildMap { while (c.moveToNext()) put(c.getLong(0), c.getString(1)) }
        }
        db.query("SELECT id, parent_allocation_id, month FROM budget_allocations WHERE parent_allocation_id IS NOT NULL ORDER BY id").use { c ->
            while (c.moveToNext()) {
                val parent = allocationUuids[c.getLong(1)] ?: continue
                setGuarded(db, "budget_allocations", c.getLong(0), DeterministicIdentity.allocationInstance(parent, ym(c.getInt(2))))
            }
        }

        tombstonesForExclusions(db)
    }

    /** One tombstone row per deleted recurring month that has no row: a copy of its series head. */
    private fun tombstonesForExclusions(db: SupportSQLiteDatabase) {
        data class Gap(val parentId: Long, val slot: Int, val parentUuid: String, val parentDate: Long, val parentSlot: Int)
        val gaps = db.query(
            """SELECT e.parent_id, e.series_period, p.uuid, p.date, COALESCE(p.series_period, p.budget_month)
                 FROM recurring_exclusions e JOIN transactions p ON p.id = e.parent_id
                WHERE e.series_period <> COALESCE(p.series_period, p.budget_month)
                  AND NOT EXISTS (SELECT 1 FROM transactions t WHERE t.parent_transaction_id = e.parent_id
                                   AND t.id <> e.parent_id AND COALESCE(t.series_period, t.budget_month) = e.series_period)"""
        ).use { c ->
            buildList { while (c.moveToNext()) add(Gap(c.getLong(0), c.getInt(1), c.getString(2), c.getLong(3), c.getInt(4))) }
        }
        for (gap in gaps) {
            val months = ym(gap.parentSlot).until(ym(gap.slot), java.time.temporal.ChronoUnit.MONTHS)
            val date = LocalDate.ofEpochDay(gap.parentDate).plusMonths(months).toEpochDay()
            db.execSQL(
                """INSERT INTO transactions (title, category, type, amount, date, budget_month, is_recurring, has_installments,
                       parent_transaction_id, original_amount, credit_card_id, is_statement_overridden, is_early_payment,
                       is_cancellation_refund, is_statement_payment, business_day_rule, unadjusted_date, series_period, created_at,
                       fx_currency, fx_amount, fx_rate_micros, fx_rate_date, fx_locked_at, fx_entry_rate_micros, fx_entry_rate_date,
                       fx_is_received, fx_rate_source, fx_fee_bps, fx_spread_micros, uuid, is_deleted)
                   SELECT title, category, type, amount, ?, ?, 0, 0,
                       id, original_amount, credit_card_id, 0, 0,
                       0, 0, business_day_rule, ?, ?, created_at,
                       fx_currency, fx_amount, fx_rate_micros, fx_rate_date, fx_locked_at, fx_entry_rate_micros, fx_entry_rate_date,
                       fx_is_received, fx_rate_source, fx_fee_bps, fx_spread_micros, ?, 1
                     FROM transactions WHERE id = ?""",
                arrayOf(date, gap.slot, date, gap.slot, DeterministicIdentity.recurringInstance(gap.parentUuid, ym(gap.slot)), gap.parentId),
            )
        }
    }

    /** A derived uuid another row already holds stays random on the later row (two statements of one month). */
    private fun setGuarded(db: SupportSQLiteDatabase, table: String, id: Long, uuid: String) {
        db.execSQL(
            "UPDATE $table SET uuid = ? WHERE id = ? AND NOT EXISTS (SELECT 1 FROM $table WHERE uuid = ? AND id <> ?)",
            arrayOf(uuid, id, uuid, id),
        )
    }

    private fun ym(yyyymm: Int): YearMonth = YearMonth.of(yyyymm / 100, yyyymm % 100)
}
