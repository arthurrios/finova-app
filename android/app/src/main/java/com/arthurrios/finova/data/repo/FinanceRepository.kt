package com.arthurrios.finova.data.repo

import androidx.room.withTransaction
import com.arthurrios.finova.data.db.DeleteAct
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.RecurringExclusionEntity
import com.arthurrios.finova.data.db.StatementEntity
import com.arthurrios.finova.data.db.UserSettingsEntity
import com.arthurrios.finova.data.sync.SyncedSettings
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.budget.BudgetRange
import com.arthurrios.finova.domain.card.CardCycle
import com.arthurrios.finova.domain.card.CardCycleChange
import com.arthurrios.finova.domain.card.Installments
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.card.StatementPayments
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesEdit
import com.arthurrios.finova.domain.series.SeriesExclusion
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.series.TransactionDraft
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import java.time.LocalDate

/**
 * The signed-in user's money data. Port of the parts of TransactionRepository, BudgetRepository,
 * RecurringTransactionManager and the balance offset in UIDUserDefaultsManager that the
 * dashboard and the add sheet use.
 */
class FinanceRepository(
    private val db: FinovaDatabase,
    /** The account's weekend rule, which new statements' due dates follow. */
    private val defaultRule: () -> BusinessDayRule = { BusinessDayRule.Exact },
    /** The newest saved rate of a currency into the app currency, for new months of a foreign income. */
    private val fxLatestMicros: (String) -> Long? = { null },
    private val appCurrency: () -> String = { "BRL" },
) {

    private val identity = SyncIdentity(db)

    private val exclusions: Flow<Set<SeriesExclusion>> =
        db.recurringExclusions().observeAll().map { rows -> rows.map { SeriesExclusion(it.parentId, it.seriesPeriod) }.toSet() }

    /**
     * Every stored row, series parents included (iOS `fetchAllTransactions`), minus a recurring
     * parent whose own month the user deleted: that row stays in the database so the series keeps
     * generating, but it no longer shows or counts.
     */
    val transactions: Flow<List<Transaction>> =
        combine(db.transactions().observeAll(), exclusions) { rows, excluded ->
            rows.map { it.toDomain() }.filterNot { SeriesExclusion(it.id, it.slot) in excluded }
        }

    val statements: Flow<List<CreditCardStatement>> =
        db.statements().observeAll().map { rows -> rows.map { it.toModel() } }

    /** Every card, deleted ones too: their statements still charge the balance. */
    val allCards: Flow<List<CreditCard>> = db.creditCards().observeAll().map { rows -> rows.map { it.toModel() } }

    /**
     * What the ledger and the dashboard list read: the stored rows plus one synthetic row per card
     * statement, dated on its due date (iOS adds them in TransactionLedgerService).
     */
    val ledgerRows: Flow<List<Transaction>> = combine(transactions, statements, allCards) { rows, stmts, cards ->
        rows + StatementBook.statementRows(cards, stmts, rows)
    }

    val budgets: Flow<List<Budget>> = db.budgets().observeAll().map { rows -> rows.map { it.toDomain() } }

    /**
     * The starting balance every running balance begins from. When the balance starts at a fixed
     * month (a start synced from an iPhone, iOS `BalanceHistoryStart`), the rows before it do not
     * count: their net is taken out here, so every balance in the app follows the same rule.
     */
    val balanceOffset: Flow<Long> = combine(db.userSettings().observe(), ledgerRows) { settings, rows ->
        (settings?.balanceOffset ?: 0) - LedgerCalculator.netBefore(rows, settings?.balanceHistoryStart?.let(::yearMonth))
    }

    suspend fun add(transaction: Transaction): Long = db.withTransaction {
        db.transactions().insert(transaction.toEntity()).also { settleCardRows() }
    }

    suspend fun addAll(transactions: List<Transaction>): List<Long> = db.transactions().insertAll(transactions.map { it.toEntity() })

    /** The weekend rule new statements' due dates follow. */
    fun statementRule(): BusinessDayRule = defaultRule()

    /**
     * Routes card rows without a statement, brings every statement total up to date and removes
     * statements nothing points at. An import runs it after its last write and after an undo.
     */
    suspend fun settle() = db.withTransaction { settleCardRows() }

    /**
     * Removes rows a statement import created, for an undo. Plain rows (what an import writes) go in
     * one statement; a row the user since put on a card or into a series takes the full delete path.
     */
    suspend fun deleteImported(ids: List<Long>): Unit = DeleteAct.run(db) { deleteImportedActed(ids) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteImportedActed(ids: List<Long>) {
        if (ids.isEmpty()) return
        val wanted = ids.toSet()
        val rows = db.transactions().getAll().map { it.toDomain() }.filter { it.id in wanted }
        val (plain, linked) = rows.partition {
            it.creditCardId == null && it.statementId == null && it.parentTransactionId == null && !it.isRecurring && !it.hasInstallments
        }
        db.withTransaction {
            // Nothing points at a plain row, so nothing needs releasing first.
            if (plain.isNotEmpty()) {
                releaseWalletLinks(plain)
                db.transactions().deleteByIds(plain.map { it.id })
            }
        }
        linked.forEach { delete(it.id, SeriesDeleteOption.ThisOnly) }
    }

    /**
     * Rows about to be deleted: a wallet transfer's main leg takes its wallet leg with it (deleting
     * either leg deletes both), and a split income's parts stay as plain transfers (iOS `deleteBatch`).
     * Call inside the delete's DB transaction.
     */
    private suspend fun releaseWalletLinks(rows: List<Transaction>) {
        val transfers = rows.mapNotNull { it.walletTransferUuid }
        if (transfers.isNotEmpty()) db.wallets().deleteTransferEntries(transfers)
        db.wallets().releaseSplits(rows.map { it.id })
    }

    /** A recurring series: the parent, linked to itself, and the months ahead. */
    suspend fun addRecurring(draft: TransactionDraft, today: LocalDate = LocalDate.now()): Long {
        val id = db.withTransaction {
            val id = db.transactions().insert(SeriesRules.recurringParent(draft).toEntity())
            db.transactions().setParent(id, id)
            settleCardRows()
            id
        }
        materializeRecurring(today)
        return id
    }

    /** An installment purchase: the hidden parent and every installment, created together. */
    suspend fun addInstallments(draft: TransactionDraft, count: Int): Long = db.withTransaction {
        val (parent, children) = SeriesRules.installmentSeries(draft, count)
        val parentId = db.transactions().insert(parent.toEntity())
        val card = draft.creditCardId?.let { db.creditCards().getById(it)?.toModel() }
        val placed = if (card == null) children else chainOnStatements(card, children)
        val linked = placed.map { it.copy(parentTransactionId = parentId) }
        identity.assignTransactions(db.transactions().insertAll(linked.map { it.toEntity() }), linked)
        settleCardRows()
        parentId
    }

    /**
     * Puts installments on consecutive statements, as iOS does: the first routed by its picked
     * date, each next one on the cycle after. An installment is charged when its invoice is due,
     * so it takes the due date and counts in that month; its slot stays on the picked month.
     */
    private suspend fun chainOnStatements(card: CreditCard, children: List<Transaction>): List<Transaction> {
        val known = db.statements().forCard(card.id).map { it.toModel() }.toMutableList()
        var previous: CreditCardStatement? = null
        return children.sortedBy { it.installmentNumber }.map { child ->
            val wanted = previous?.let { StatementBook.next(known, card, it, defaultRule()) }
                ?: StatementBook.route(known, card, child.unadjusted, defaultRule())
            val statement = stored(wanted, known)
            previous = statement
            child.copy(
                date = statement.dueDate,
                budgetMonth = java.time.YearMonth.from(statement.dueDate),
                statementId = statement.id,
            )
        }
    }

    /** Inserts [statement] if it is new, and remembers it for the next lookup. */
    private suspend fun stored(statement: CreditCardStatement, known: MutableList<CreditCardStatement>): CreditCardStatement {
        if (statement.id != 0L) return statement
        val id = db.statements().insert(statement.toEntity())
        return statement.copy(id = id).also { known += it }
    }

    /**
     * Gives every card row without a statement its statement (routed by the picked date, as iOS
     * `assignToStatement` and `repairOrphanedCreditCardTransactions` do), then brings every
     * statement's cached total up to date and removes statements nothing points at any more.
     * Runs inside the caller's database transaction after every change that touches card rows.
     */
    private suspend fun settleCardRows() {
        val dao = db.transactions()
        val orphans = dao.getAll().filter { it.creditCardId != null && it.statementId == null }
        if (orphans.isNotEmpty()) {
            val cards = db.creditCards().getAll().associateBy { it.id }
            val known = db.statements().getAll().map { it.toModel() }.toMutableList()
            val routed = orphans.mapNotNull { row ->
                val card = cards[row.creditCardId]?.toModel() ?: return@mapNotNull null
                val statement = stored(StatementBook.route(known, card, row.unadjustedDate ?: row.date, defaultRule()), known)
                row.copy(statementId = statement.id)
            }
            dao.updateAll(routed)
        }
        val rows = dao.getAll().map { it.toDomain() }
        for (statement in db.statements().getAll()) {
            if (StatementBook.members(statement.id, rows).isEmpty()) {
                db.statements().delete(statement.id)
            } else {
                val total = StatementBook.total(statement.id, rows)
                if (total != statement.totalAmount) {
                    db.statements().update(statement.copy(totalAmount = total, updatedAt = System.currentTimeMillis()))
                }
            }
        }
    }

    /** Fills in recurring months missing from the horizon. iOS runs this after every dashboard load. */
    suspend fun materializeRecurring(today: LocalDate = LocalDate.now()): Int = db.withTransaction {
        val rows = db.transactions().getAll().map { it.toDomain() }
        // A deleted month is a tombstone row now (sync plan step 3d); the stored exclusions still
        // cover the months deleted before, and a series head's own month.
        val excluded = db.recurringExclusions().getAll().map { SeriesExclusion(it.parentId, it.seriesPeriod) }.toSet() +
            db.transactions().deletedSlots().map { SeriesExclusion(it.parentId, it.slot) }
        val missing = SeriesRules.missingOccurrences(rows, excluded, today) { fx ->
            fxLatestMicros(fx.currency)?.let { com.arthurrios.finova.domain.fx.FxConversion.convert(fx, it, appCurrency()) }
        }
        if (missing.isNotEmpty()) {
            identity.assignTransactions(db.transactions().insertAll(missing.map { it.toEntity() }), missing)
            settleCardRows()
        }
        missing.size
    }

    /** Saves an edited one-off. */
    suspend fun update(transaction: Transaction) = db.withTransaction {
        db.transactions().update(transaction.toEntity())
        settleCardRows()
    }

    /** Saves an edit to part of a recurring series (and a split, when it made one). */
    suspend fun applyEdit(edit: SeriesEdit, today: LocalDate = LocalDate.now()) {
        db.withTransaction {
            if (edit.stopRepeating.isNotEmpty()) db.transactions().setRecurring(edit.stopRepeating.toList(), false)
            edit.moveExclusions?.let { db.recurringExclusions().move(it.fromParent, it.toParent, it.fromSlot) }
            db.transactions().updateAll(edit.updates.map { it.toEntity() })
            settleCardRows()
        }
        // A new head (after a split) or a new day may leave months to fill in.
        materializeRecurring(today)
    }

    /**
     * Rebuilds an installment series from the edited values, like iOS
     * `updateAllInstallmentTransactions`: the old rows go and the series is created again.
     */
    suspend fun replaceInstallments(seriesId: Long, draft: TransactionDraft, count: Int): Long = db.withTransaction {
        val rows = db.transactions().getAll().map { it.toDomain() }
        val old = rows.filter { it.id == seriesId || it.parentTransactionId == seriesId }.map { it.id }
        db.transactions().deleteByIds(old)
        addInstallments(draft, count)
    }

    /** Deletes a row, or part of its series, as [option] says. */
    suspend fun delete(transactionId: Long, option: SeriesDeleteOption): Unit = DeleteAct.run(db) { deleteActed(transactionId, option) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteActed(transactionId: Long, option: SeriesDeleteOption): Unit = db.withTransaction {
        val rows = db.transactions().getAll().map { it.toDomain() }
        val target = rows.firstOrNull { it.id == transactionId } ?: return@withTransaction
        val series = SeriesRules.deletion(target, option, rows)
        // Half of a statement payment never stays behind alone: an orphan debit charges for a
        // payment the invoice no longer shows, an orphan credit discounts an invoice nobody paid.
        val partners = series.deleteIds.flatMap { id -> rows.firstOrNull { it.id == id }?.let { StatementPayments.partners(it, rows) }.orEmpty() }
        val plan = series.copy(deleteIds = series.deleteIds + partners)
        val touchedStatements = rows.filter { it.id in plan.deleteIds }.mapNotNull { it.statementId }.toSet()
        if (plan.clearExclusionsFor.isNotEmpty()) db.recurringExclusions().deleteForParents(plan.clearExclusionsFor.toList())
        plan.addExclusions.forEach { db.recurringExclusions().add(RecurringExclusionEntity(it.parentId, it.slot)) }
        if (plan.stopRepeating.isNotEmpty()) db.transactions().setRecurring(plan.stopRepeating.toList(), false)
        // Deleting an early payment or a cancellation credit puts its installments back: left
        // pointing at a row that is gone, they would drop out of every total with nothing charging.
        val released = rows.filter { it.id !in plan.deleteIds && (it.settledByTransactionId in plan.deleteIds || it.cancelledByTransactionId in plan.deleteIds) }
            .map { r ->
                r.copy(
                    settledByTransactionId = r.settledByTransactionId.takeUnless { it in plan.deleteIds },
                    cancelledByTransactionId = r.cancelledByTransactionId.takeUnless { it in plan.deleteIds },
                )
            }
        if (released.isNotEmpty()) db.transactions().updateAll(released.map { it.toEntity() })
        if (plan.deleteIds.isNotEmpty()) {
            releaseWalletLinks(rows.filter { it.id in plan.deleteIds })
            db.transactions().deleteByIds(plan.deleteIds.toList())
        }
        settleCardRows()
        // A statement that owes money again stops reading "paid".
        if (touchedStatements.isNotEmpty()) {
            val left = db.transactions().getAll().map { it.toDomain() }
            val statementsLeft = db.statements().getAll().map { it.toModel() }
            for (id in touchedStatements) {
                val statement = db.statements().getById(id) ?: continue
                if (statement.isPaid && StatementPayments.remaining(id, left, statementsLeft) > 0) {
                    db.statements().update(statement.copy(isPaid = false, paidDate = null, paidAmount = null, updatedAt = System.currentTimeMillis()))
                }
            }
        }
    }

    /**
     * Moves a card purchase onto the statement that closes in [month] (created if needed), at the
     * user's request. Flagged as moved by hand so re-routing never undoes it; its date and budget
     * month stay, since the purchase was still made when it was made (iOS
     * `moveTransactionToStatement`).
     */
    suspend fun moveToStatement(rowId: Long, month: java.time.YearMonth) = db.withTransaction {
        val row = db.transactions().getById(rowId)?.toDomain() ?: return@withTransaction
        val card = row.creditCardId?.let { db.creditCards().getById(it)?.toModel() } ?: return@withTransaction
        val known = db.statements().forCard(card.id).map { it.toModel() }.toMutableList()
        val target = stored(StatementBook.route(known, card, CardCycle.routingDate(month), defaultRule()), known)
        db.transactions().update(row.copy(statementId = target.id, isStatementOverridden = true).toEntity())
        settleCardRows()
    }

    /**
     * Pays [installmentIds] ahead of schedule on [date]: one debit for their total, each installment
     * marked settled by it, all or nothing. With [toCard] the debit goes on that card's next open
     * statement; without, it is a plain debit on the date. Returns the debit's id.
     */
    suspend fun payInstallmentsEarly(installmentIds: List<Long>, date: LocalDate, toCard: Boolean, title: String): Long =
        db.withTransaction {
            require(installmentIds.isNotEmpty()) { "No installments chosen" }
            val rows = db.transactions().getAll().map { it.toDomain() }
            val chosen = rows.filter { it.id in installmentIds && !it.isSettledEarly }
            require(chosen.size == installmentIds.size) { "An installment is gone or already paid" }
            var debit = Installments.earlyPaymentDebit(chosen.sumOf { it.amount }, date, title)
            if (toCard) {
                val card = Installments.cardId(chosen.first(), rows)?.let { db.creditCards().getById(it)?.toModel() }
                if (card != null) {
                    val known = db.statements().forCard(card.id).map { it.toModel() }.toMutableList()
                    val statement = stored(Installments.nextOpenStatement(known, card, date, defaultRule()), known)
                    debit = debit.copy(creditCardId = card.id, statementId = statement.id)
                }
            }
            val debitId = db.transactions().insert(debit.toEntity())
            db.transactions().updateAll(chosen.map { it.copy(settledByTransactionId = debitId).toEntity() })
            settleCardRows()
            debitId
        }

    /**
     * Cancels an installment purchase: one credit today for every installment still to be billed,
     * each marked cancelled by it. The installments keep counting, so credit and charges cancel
     * out. On a card the credit goes on the next open statement. Returns the credit's id.
     */
    suspend fun cancelInstallmentPurchase(rowId: Long, title: String, today: LocalDate = LocalDate.now()): Long =
        db.withTransaction {
            val rows = db.transactions().getAll().map { it.toDomain() }
            val row = rows.firstOrNull { it.id == rowId } ?: error("No transaction $rowId")
            val statements = db.statements().getAll().map { it.toModel() }
            val refundable = Installments.refundable(row, rows, statements, today)
            require(refundable.isNotEmpty()) { "Nothing left to cancel" }
            var credit = Installments.cancellationCredit(refundable.sumOf { it.amount }, today, title)
            val card = Installments.cardId(row, rows)?.let { db.creditCards().getById(it)?.toModel() }
            if (card != null) {
                val known = statements.filter { it.creditCardId == card.id }.toMutableList()
                val statement = stored(Installments.nextOpenStatement(known, card, today, defaultRule()), known)
                credit = credit.copy(creditCardId = card.id, statementId = statement.id)
            }
            val creditId = db.transactions().insert(credit.toEntity())
            db.transactions().updateAll(refundable.map { it.row.copy(cancelledByTransactionId = creditId).toEntity() })
            settleCardRows()
            creditId
        }

    /**
     * After a card's closing or due day changed: moves its open statements to the new days and
     * re-routes what they hold ([CardCycleChange]). Closed and paid statements stay as they were.
     */
    suspend fun applyCardCycleChange(cardId: Long, today: LocalDate = LocalDate.now()) = db.withTransaction {
        val card = db.creditCards().getById(cardId)?.toModel() ?: return@withTransaction
        val plan = CardCycleChange.plan(
            card = card,
            statements = db.statements().forCard(cardId).map { it.toModel() },
            rows = db.transactions().getAll().map { it.toDomain() },
            today = today,
            rule = defaultRule(),
        )
        val realIds = plan.created.associate { it.id to db.statements().insert(it.copy(id = 0).toEntity()) }
        plan.updated.forEach { db.statements().update(it.toEntity()) }
        db.transactions().updateAll(plan.rows.map { row -> row.copy(statementId = row.statementId?.let { realIds[it] ?: it }).toEntity() })
        plan.deleted.forEach { db.statements().delete(it) }
        settleCardRows()
    }

    /**
     * Books a payment of [amount] against the statement on [date]: the debit and the credit, in one
     * database transaction. Once nothing is left to pay, the statement reads as paid from the
     * payment's date (a future date reads as scheduled until then). Returns the debit's id.
     */
    suspend fun payStatement(statementId: Long, amount: Long, date: LocalDate, debitTitle: String, creditTitle: String): Long =
        db.withTransaction {
            val statement = db.statements().getById(statementId)?.toModel() ?: error("No statement $statementId")
            val rows = db.transactions().getAll().map { it.toDomain() }
            val statements = db.statements().getAll().map { it.toModel() }
            require(amount in 1..StatementPayments.remaining(statementId, rows, statements)) { "The amount is more than the statement owes" }
            val (debit, credit) = StatementPayments.pair(statement, amount, date, debitTitle, creditTitle)
            val debitId = db.transactions().insert(debit.toEntity())
            db.transactions().insert(credit.copy(statementPaymentId = debitId).toEntity())
            settleCardRows()
            val after = db.transactions().getAll().map { it.toDomain() }
            if (StatementPayments.remaining(statementId, after, statements) == 0L) {
                db.statements().getById(statementId)?.let {
                    db.statements().update(
                        it.copy(isPaid = true, paidDate = date, paidAmount = StatementPayments.totalPaid(statementId, after), updatedAt = System.currentTimeMillis())
                    )
                }
            }
            debitId
        }

    /**
     * "Mark as Paid": the statement reads as paid from [date] on. Nothing moves in the balance;
     * the statement row already charges it on the due date (iOS `markAsPaid`).
     */
    suspend fun markStatementPaid(statementId: Long, amount: Long, date: LocalDate) {
        val statement = db.statements().getById(statementId) ?: return
        db.statements().update(
            statement.copy(isPaid = true, paidDate = date, paidAmount = amount, updatedAt = System.currentTimeMillis())
        )
    }

    suspend fun setBudget(budget: Budget) = db.budgets().upsert(budget.toEntity(db.accountId))

    /** The same amount for several months, in one transaction: a failure writes none of them. */
    suspend fun setBudgets(months: List<java.time.YearMonth>, amount: Long) = BudgetRange.write(
        months, amount,
        transaction = { block -> db.withTransaction { block() } },
        upsert = { db.budgets().upsert(it.toEntity(db.accountId)) },
    )

    /** A different amount per month ("budget follows income"), all or nothing. */
    suspend fun setBudgetAmounts(amounts: Map<java.time.YearMonth, Long>) = db.withTransaction {
        amounts.forEach { (month, amount) -> db.budgets().upsert(Budget(month, amount).toEntity(db.accountId)) }
    }

    suspend fun deleteBudget(month: java.time.YearMonth) = db.budgets().delete(month)

    /**
     * Adjust balance. [value] is the starting balance as [balanceOffset] gives it (the rows before
     * the start month already taken out), so the stored offset gets their net back. A [userEdit]
     * also writes the synced setting, with a clock (iOS `SyncedSettings.recordOffsetEdit`). The demo
     * seeder is not a user edit: it writes no synced row.
     */
    suspend fun setBalanceOffset(value: Long, userEdit: Boolean = true) {
        val rows = ledgerRows.first()
        db.withTransaction {
            val current = db.userSettings().observe().first() ?: UserSettingsEntity()
            val start = current.balanceHistoryStart?.let(::yearMonth)
            val stored = value + LedgerCalculator.netBefore(rows, start)
            db.userSettings().save(current.copy(balanceOffset = stored))
            if (userEdit) {
                SyncedSettings.recordOffsetEdit(db.openHelper.writableDatabase, stored, start, java.time.ZoneId.systemDefault())
            }
        }
    }

    private fun yearMonth(yyyymm: Int): java.time.YearMonth = java.time.YearMonth.of(yyyymm / 100, yyyymm % 100)

    suspend fun isEmpty(): Boolean = db.transactions().count() == 0

    /** Every stored row now, as [transactions] streams them: the ledger snapshot an import is planned against. */
    suspend fun storedRows(): List<Transaction> = transactions.first()

    companion object {
        /**
         * What the lists show: iOS `fetchTransactions` hides a recurring parent that is not
         * self-linked and the zero-amount installment parent.
         */
        fun isListed(t: Transaction): Boolean =
            !(t.isRecurring && t.parentTransactionId == null) && !(t.hasInstallments && t.parentTransactionId == null)
    }
}
