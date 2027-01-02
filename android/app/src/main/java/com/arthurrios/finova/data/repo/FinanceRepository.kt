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
import com.arthurrios.finova.domain.series.RepeatChange
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.RepeatPlan
import com.arthurrios.finova.domain.series.LooseSeriesPlan
import com.arthurrios.finova.domain.series.LooseSeriesRows
import com.arthurrios.finova.domain.series.OldCopiesPlan
import com.arthurrios.finova.domain.series.RepeatSeries
import com.arthurrios.finova.domain.series.SeriesDeleteOption
import com.arthurrios.finova.domain.series.SeriesDeletion
import com.arthurrios.finova.domain.series.SeriesEditOption
import com.arthurrios.finova.domain.series.SeriesEdit
import com.arthurrios.finova.domain.series.SeriesExclusion
import com.arthurrios.finova.domain.series.SeriesPlanChanged
import com.arthurrios.finova.domain.series.SeriesRepair
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.series.TransactionDraft
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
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
    /** The space this repository reads and writes (personal unless a screen gives the active group). */
    val space: com.arthurrios.finova.data.db.DataSpace = com.arthurrios.finova.data.db.DataSpace.PERSONAL,
    /** Months [materializeRecurring] just made (their ids): a split series copies its parts to them. */
    private val onMonthsMade: suspend (List<Long>) -> Unit = {},
    /** Money between Personal and a family group: a delete takes the other side with it. */
    private val familyMoney: () -> com.arthurrios.finova.data.groups.FamilyMoneyService? = { null },
) {
    private val g get() = space.groupId

    private val identity = SyncIdentity(db)

    private val exclusions: Flow<Set<SeriesExclusion>> =
        db.recurringExclusions().observeAll().map { rows -> rows.map { SeriesExclusion(it.parentId, it.seriesPeriod) }.toSet() }

    /**
     * Every stored row, series parents included (iOS `fetchAllTransactions`), minus a recurring
     * parent whose own month the user deleted: that row stays in the database so the series keeps
     * generating, but it no longer shows or counts.
     */
    val transactions: Flow<List<Transaction>> =
        combine(db.transactions().observeAll(g), exclusions) { rows, excluded ->
            rows.map { it.toDomain() }.filterNot { SeriesExclusion(it.id, it.slot) in excluded }
        }

    val statements: Flow<List<CreditCardStatement>> =
        db.statements().observeAll(g).map { rows -> rows.map { it.toModel() } }

    /** Every card, deleted ones too: their statements still charge the balance. */
    val allCards: Flow<List<CreditCard>> = db.creditCards().observeAll(g).map { rows -> rows.map { it.toModel() } }

    /**
     * The stored rows plus one synthetic row per card statement, dated on its due date (iOS adds them
     * in TransactionLedgerService). Every account's cards: see [ledgerRows] for the main account's.
     */
    val everyRow: Flow<List<Transaction>> = combine(transactions, statements, allCards) { rows, stmts, cards ->
        rows + StatementBook.statementRows(cards, stmts, rows)
    }

    /**
     * What the main account's balance, budget and lists read: [everyRow] without the purchases,
     * statements and payments of a card that belongs to a wallet (`CardAccounts`).
     */
    val ledgerRows: Flow<List<Transaction>> = combine(everyRow, statements, allCards, db.wallets().observeWallets(g)) { rows, stmts, cards, wallets ->
        com.arthurrios.finova.domain.wallet.CardAccounts.of(cards, stmts, rows, wallets.map { it.toDomain() }, appCurrency()).mainRows(rows)
    }

    /** [ledgerRows] without the statement rows: what the main account's categories count. */
    val mainRows: Flow<List<Transaction>> = ledgerRows.map { rows -> rows.filterNot { it.isCreditCardStatement } }

    val budgets: Flow<List<Budget>> = db.budgets().observeAll(g).map { rows -> rows.map { it.toDomain() } }

    /**
     * The starting balance every running balance begins from. When the balance starts at a fixed
     * month (a start synced from an iPhone, iOS `BalanceHistoryStart`), the rows before it do not
     * count: their net is taken out here, so every balance in the app follows the same rule. A group
     * counts all of its own rows, from the start its owner set.
     */
    val balanceOffset: Flow<Long> = space.groupId?.let { group -> db.groupBalances().observeOffset(group).map { it ?: 0L } } ?: combine(db.userSettings().observe(), ledgerRows) { settings, rows ->
        (settings?.balanceOffset ?: 0) - LedgerCalculator.netBefore(rows, settings?.balanceHistoryStart?.let(::yearMonth))
    }

    suspend fun add(transaction: Transaction): Long = db.withTransaction {
        db.transactions().insert(transaction.toEntity(), space).also { settleCardRows() }
    }

    suspend fun addAll(transactions: List<Transaction>): List<Long> = db.transactions().insertAll(transactions.map { it.toEntity() }, space)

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
        val rows = db.transactions().getAll(g).map { it.toDomain() }.filter { it.id in wanted }
        val (plain, linked) = rows.partition {
            it.creditCardId == null && it.statementId == null && it.parentTransactionId == null && !it.isRecurring && !it.hasInstallments
        }
        db.withTransaction {
            // Nothing points at a plain row, so nothing needs releasing first.
            if (plain.isNotEmpty()) {
                releaseWalletLinks(plain)
                db.transactions().deleteByIds(plain.map { it.id }, space)
            }
        }
        linked.forEach { delete(it.id, SeriesDeleteOption.ThisOnly) }
    }

    /** Main-ledger legs of the split parts of [incomeIds] (live parts only). */
    private suspend fun splitPartLegIds(incomeIds: Collection<Long>, rows: List<Transaction>): Set<Long> =
        if (incomeIds.isEmpty()) emptySet()
        else SplitDelete.partLegIds(incomeIds.toSet(), db.wallets().entries(g).map { SplitDelete.Part(it.splitOfTransactionId, it.transferUuid, it.isDeleted) }, rows)

    /**
     * Rows about to be deleted: a wallet transfer's main leg takes its wallet leg with it (deleting
     * either leg deletes both). A deleted split income's parts were added to the delete by the caller
     * ([SplitDelete]); parts the user chose to keep were unlinked before.
     * Call inside the delete's DB transaction.
     */
    private suspend fun releaseWalletLinks(rows: List<Transaction>) {
        val transfers = rows.mapNotNull { it.walletTransferUuid }
        if (transfers.isNotEmpty()) db.wallets().deleteTransferEntries(transfers, g)
        db.wallets().releaseSplits(rows.map { it.id }, g)
    }

    /** A recurring series: the parent, linked to itself, and the months ahead. */
    suspend fun addRecurring(draft: TransactionDraft, today: LocalDate = LocalDate.now()): Long {
        val id = db.withTransaction {
            val id = db.transactions().insert(SeriesRules.recurringParent(draft).toEntity(), space)
            db.transactions().setParent(id, id, space)
            settleCardRows()
            id
        }
        materializeRecurring(today)
        return id
    }

    /** The planner of repeats with their own rule, at the newest saved rates. [draft]: the edit being saved. */
    private fun repeats(today: LocalDate, draft: TransactionDraft? = null) = RepeatSeries(
        today,
        convertForeign = { fx -> fxLatestMicros(fx.currency)?.let { com.arthurrios.finova.domain.fx.FxConversion.convert(fx, it, appCurrency()) } },
        foreignEdit = { old, new ->
            com.arthurrios.finova.domain.fx.FxEditPlanner.seriesRow(old, new, draft?.foreign, appCurrency()) { fxLatestMicros(it) }
        },
    )

    /** A repeat with its own days, interval or end. Returns its first row. Throws [com.arthurrios.finova.domain.series.RepeatHasNoDates]. */
    suspend fun addRepeat(draft: TransactionDraft, pattern: RepeatPattern, today: LocalDate = LocalDate.now()): Long = db.withTransaction {
        val ids = save(repeats(today).create(draft, pattern))
        settleCardRows()
        ids.first()
    }

    /** Saves an edit of a row whose series has a rule, or gets one ([change]). */
    suspend fun editRepeat(
        rowId: Long, draft: TransactionDraft, option: SeriesEditOption, change: RepeatChange?, today: LocalDate = LocalDate.now(),
    ) {
        val made = DeleteAct.run(db) {
            db.withTransaction {
                val rows = db.transactions().getAll(g).map { it.toDomain() }
                val target = rows.firstOrNull { it.id == rowId } ?: return@withTransaction emptyList()
                val excluded = db.recurringExclusions().getAll().map { SeriesExclusion(it.parentId, it.seriesPeriod) }.toSet()
                val gone = (excluded + db.transactions().deletedSlots(g).map { SeriesExclusion(it.parentId, it.slot) })
                    .groupBy({ it.parentId }, { it.slot }).mapValues { it.value.toSet() }
                val hidden = rows.filter { SeriesExclusion(it.id, it.slot) in excluded }.map { it.id }.toSet()
                val plan = repeats(today, draft).edit(target, draft, option, change, rows, gone, hidden)
                val ids = save(plan)
                if (plan.removeIds.isNotEmpty()) {
                    remove(SeriesDeletion(plan.removeIds, clearExclusionsFor = plan.removeIds, detach = plan.removeIds))
                }
                settleCardRows()
                ids
            }
        }
        if (made.isNotEmpty()) onMonthsMade(made)
    }

    /** Writes a plan's new and changed rows. Returns the ids of the new ones. Call inside a transaction. */
    private suspend fun save(plan: RepeatPlan): List<Long> {
        val dao = db.transactions()
        dao.requireRows(plan.updates.map { it.id }, space, delete = false)
        dao.requireRows(plan.removeIds.toList(), space, delete = true)
        val saved = mutableMapOf<Long, Long>()
        fun parentOf(row: com.arthurrios.finova.domain.model.Transaction) = row.parentTransactionId?.let { if (it < 0) saved[it] else it }
        for (row in plan.inserts) {
            val parent = parentOf(row)
            val id = dao.insert(row.copy(id = 0, parentTransactionId = parent).toEntity(), space)
            if (parent == null) dao.setParent(id, id, space)
            identity.assignRepeat(id, row)
            saved[row.id] = id
        }
        dao.updateAll(plan.updates.map { it.copy(parentTransactionId = parentOf(it)).toEntity() }, space)
        return plan.inserts.map { saved.getValue(it.id) }
    }

    /** An installment purchase: the hidden parent and every installment, created together. */
    suspend fun addInstallments(draft: TransactionDraft, count: Int): Long = db.withTransaction {
        val (parent, children) = SeriesRules.installmentSeries(draft, count)
        val parentId = db.transactions().insert(parent.toEntity(), space)
        val card = draft.creditCardId?.let { db.creditCards().getById(it, g)?.toModel() }
        val placed = if (card == null) children else chainOnStatements(card, children)
        val linked = placed.map { it.copy(parentTransactionId = parentId) }
        identity.assignTransactions(db.transactions().insertAll(linked.map { it.toEntity() }, space), linked)
        settleCardRows()
        parentId
    }

    /** The first installment of the series [parentId] (the parent itself is hidden, amount 0). */
    suspend fun firstInstallmentId(parentId: Long): Long? =
        db.transactions().getAll(g).filter { it.parentTransactionId == parentId && it.id != parentId && !it.isDeleted }
            .minByOrNull { it.installmentNumber ?: Int.MAX_VALUE }?.id

    /**
     * Puts installments on consecutive statements, as iOS does: the first routed by its picked
     * date, each next one on the cycle after. An installment is charged when its invoice is due,
     * so it takes the due date and counts in that month; its slot stays on the picked month.
     */
    private suspend fun chainOnStatements(card: CreditCard, children: List<Transaction>): List<Transaction> {
        val known = db.statements().forCard(card.id, g).map { it.toModel() }.toMutableList()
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
        val id = db.statements().insert(statement.toEntity(), space)
        return statement.copy(id = id).also { known += it }
    }

    /**
     * Gives every card row without a statement its statement (routed by the picked date, as iOS
     * `assignToStatement` and `repairOrphanedCreditCardTransactions` do), then brings every
     * statement's cached total up to date and removes statements nothing points at any more.
     * Runs inside the caller's database transaction after every change that touches card rows.
     */
    /**
     * Passes the user did not tap (statement repairs). In a family group they run only after the
     * group's first full pull, and only for the owner or a member with the "delete all" switch of
     * every kind they touch (iOS `GroupWriteGate.mayRunAutomaticPass`); elsewhere they wait for a
     * phone that may run them.
     */
    private fun mayRunPass(vararg kinds: com.arthurrios.finova.domain.groups.GroupDataKind): Boolean =
        !space.isGroup || kinds.all { space.allows(com.arthurrios.finova.domain.groups.GroupAction.AutomaticPass(it)) }

    private suspend fun settleCardRows() {
        if (!mayRunPass(com.arthurrios.finova.domain.groups.GroupDataKind.CARDS, com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS)) return
        val dao = db.transactions()
        val orphans = dao.getAll(g).filter { it.creditCardId != null && it.statementId == null }
        if (orphans.isNotEmpty()) {
            val cards = db.creditCards().getAll(g).associateBy { it.id }
            val known = db.statements().getAll(g).map { it.toModel() }.toMutableList()
            val routed = orphans.mapNotNull { row ->
                val card = cards[row.creditCardId]?.toModel() ?: return@mapNotNull null
                val statement = stored(StatementBook.route(known, card, row.unadjustedDate ?: row.date, defaultRule()), known)
                row.copy(statementId = statement.id)
            }
            dao.updateAll(routed, space)
        }
        val rows = dao.getAll(g).map { it.toDomain() }
        for (statement in db.statements().getAll(g)) {
            if (StatementBook.members(statement.id, rows).isEmpty()) {
                db.statements().delete(statement.id, space)
            } else {
                val total = StatementBook.total(statement.id, rows)
                if (total != statement.totalAmount) {
                    db.statements().update(statement.copy(totalAmount = total, updatedAt = System.currentTimeMillis()), space)
                }
            }
        }
    }

    /** Fills in recurring months missing from the horizon. iOS runs this after every dashboard load. */
    suspend fun materializeRecurring(today: LocalDate = LocalDate.now()): Int = if (space.isGroup && !(space.mayGenerateRows &&
            space.allows(com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS)))) 0
    else deleteHiddenHeads().let { materializeRecurringNow(today) }.also { ids -> if (ids.isNotEmpty()) onMonthsMade(ids) }.size

    private suspend fun materializeRecurringNow(today: LocalDate): List<Long> = db.withTransaction {
        val stored = db.transactions().getAll(g).map { it.toDomain() }
        val ruled = if (stored.none { it.repeat != null }) emptyList()
        else save(repeats(today).topUp(stored, db.transactions().deletedWithRule(g).map { it.toDomain() }))
        val rows = if (ruled.isEmpty()) stored else db.transactions().getAll(g).map { it.toDomain() }
        // A deleted month is a tombstone row now (sync plan step 3d); the stored exclusions still
        // cover the months deleted before, and a series head's own month.
        val excluded = db.recurringExclusions().getAll().map { SeriesExclusion(it.parentId, it.seriesPeriod) }.toSet() +
            db.transactions().deletedSlots(g).map { SeriesExclusion(it.parentId, it.slot) }
        val missing = SeriesRules.missingOccurrences(rows, excluded, today) { fx ->
            fxLatestMicros(fx.currency)?.let { com.arthurrios.finova.domain.fx.FxConversion.convert(fx, it, appCurrency()) }
        }
        if (missing.isEmpty()) {
            if (ruled.isNotEmpty()) settleCardRows()
            return@withTransaction ruled
        }
        val ids = db.transactions().insertAll(missing.map { it.toEntity() }, space)
        identity.assignTransactions(ids, missing)
        settleCardRows()
        ruled + ids
    }

    /** Saves an edited one-off. */
    suspend fun update(transaction: Transaction) = db.withTransaction {
        db.transactions().update(transaction.toEntity(), space)
        settleCardRows()
    }

    /** Saves an edit to part of a recurring series (and a split, when it made one). */
    suspend fun applyEdit(edit: SeriesEdit, today: LocalDate = LocalDate.now()) {
        db.withTransaction {
            if (edit.stopRepeating.isNotEmpty()) db.transactions().setRecurring(edit.stopRepeating.toList(), false, space)
            edit.moveExclusions?.let { db.recurringExclusions().move(it.fromParent, it.toParent, it.fromSlot) }
            db.transactions().updateAll(edit.updates.map { it.toEntity() }, space)
            settleCardRows()
        }
        // A new head (after a split) or a new day may leave months to fill in.
        materializeRecurring(today)
    }

    // ---- Months that lost their series ------------------------------------------------------

    /** This space's rows, and which of them this member may edit or delete. */
    private suspend fun looseRows(): LooseSeriesRows {
        val stored = db.transactions().getAll(g)
        val rows = stored.map { it.toDomain() }
        val makers = stored.associate { it.id to it.createdByUid }
        val kind = com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS
        // The rules read the group from the database: ask once per maker, not once per row.
        val edits = mutableMapOf<String?, Boolean>()
        val deletes = mutableMapOf<String?, Boolean>()
        val excluded = db.recurringExclusions().getAll().map { SeriesExclusion(it.parentId, it.seriesPeriod) }.toSet()
        return LooseSeriesRows(
            rows,
            splitIncomeIds = db.wallets().entries(g).filter { !it.isDeleted }.mapNotNull { it.splitOfTransactionId }.toSet(),
            hiddenIds = rows.filter { SeriesExclusion(it.id, it.slot) in excluded }.map { it.id }.toSet(),
            mayEdit = { id -> makers[id].let { uid -> edits.getOrPut(uid) { space.allows(com.arthurrios.finova.domain.groups.GroupAction.Edit(kind, uid)) } } },
            mayDelete = { id -> makers[id].let { uid -> deletes.getOrPut(uid) { space.allows(com.arthurrios.finova.domain.groups.GroupAction.Delete(kind, uid)) } } },
        )
    }

    /** "Link matching months" or "Delete old copies" for a row, or null when there is nothing to offer. */
    suspend fun seriesRepair(rowId: Long, today: LocalDate = LocalDate.now()): SeriesRepair? =
        withContext(Dispatchers.IO) { SeriesRepair.of(rowId, looseRows(), today) }

    /**
     * Links the rows. The plan is made again first: a different one throws [SeriesPlanChanged] and
     * changes nothing. No amount or date changes; rows are added only when it [repeats] again.
     */
    suspend fun linkLooseSeries(plan: LooseSeriesPlan, repeats: Boolean, today: LocalDate = LocalDate.now()) {
        db.withTransaction {
            if (LooseSeriesPlan.make(plan.headId, looseRows(), today) != plan || (repeats && plan.overlap == LooseSeriesPlan.Overlap.SameDay)) {
                throw SeriesPlanChanged()
            }
            val dao = db.transactions()
            val ids = listOf(plan.headId) + plan.memberIds
            dao.requireRows(ids, space, delete = false)
            ids.forEach { dao.setParentRow(it, plan.headId) }
            dao.setRecurringRows(listOf(plan.headId), repeats)
        }
        // A family group makes no rows before its first full download; a later start adds them.
        if (repeats) materializeRecurring(today)
    }

    /**
     * Deletes the copies. A plan that changed throws [SeriesPlanChanged] and changes nothing.
     * [keepOldAmounts]: a month whose copy has another amount takes that amount first.
     */
    suspend fun deleteOldCopies(plan: OldCopiesPlan, keepOldAmounts: Boolean, today: LocalDate = LocalDate.now()): Unit = DeleteAct.run(db) {
        db.withTransaction {
            val rows = looseRows()
            if (OldCopiesPlan.besides(plan.openedId, rows, today) != plan) throw SeriesPlanChanged()
            db.transactions().requireRows(plan.ids, space, delete = true)
            if (keepOldAmounts) db.transactions().updateAll(plan.rowsWithOldAmounts(rows.all).map { it.toEntity() }, space)
            remove(plan.deletion(rows.all))
        }
    }

    /**
     * Rebuilds an installment series from the edited values, like iOS
     * `updateAllInstallmentTransactions`: the old rows go and the series is created again.
     */
    suspend fun replaceInstallments(seriesId: Long, draft: TransactionDraft, count: Int): Long = db.withTransaction {
        val rows = db.transactions().getAll(g).map { it.toDomain() }
        val old = rows.filter { it.id == seriesId || it.parentTransactionId == seriesId }.map { it.id }
        db.transactions().deleteByIds(old, space)
        addInstallments(draft, count)
    }

    /** Deletes a row, or part of its series, as [option] says. */
    suspend fun delete(transactionId: Long, option: SeriesDeleteOption): Unit = DeleteAct.run(db) { deleteActed(transactionId, option) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteActed(transactionId: Long, option: SeriesDeleteOption): Unit = db.withTransaction {
        val rows = db.transactions().getAll(g).map { it.toDomain() }
        val target = rows.firstOrNull { it.id == transactionId } ?: return@withTransaction
        val series = SeriesRules.deletion(target, option, rows)
        val money = if (rows.any { it.id in series.deleteIds && it.familyTransfer != null }) familyMoney() else null
        // Before anything goes: it refuses when the other side may not be deleted.
        val otherSides = try {
            money?.alsoDelete(series.deleteIds).orEmpty()
        } catch (refused: com.arthurrios.finova.data.groups.FamilyMoneyService.MoneyException) {
            // Shown by the same alert as every refused write.
            val kind = com.arthurrios.finova.domain.groups.GroupAction.Delete(com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS, createdBy = null)
            throw com.arthurrios.finova.data.db.GroupWriteDenied(kind, com.arthurrios.finova.domain.groups.GroupDenial.NO_PERMISSION, rows.firstNotNullOfOrNull { r -> r.takeIf { it.id in series.deleteIds }?.let { com.arthurrios.finova.domain.groups.FamilyTransferLink.read(it.familyTransfer) } }?.groupId.orEmpty())
        }
        remove(series)
        if (otherSides.isNotEmpty()) money?.deleteRows(otherSides)
    }

    private suspend fun mayEditAll(ids: Collection<Long>): Boolean =
        ids.all { space.refusalOfRow(db.transactions().ownerOf(it), com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS, delete = false) == null }

    /**
     * First months deleted by an older version, which only hid them here: other phones still show and
     * count them. Only that delete ever stored a series' own first month as left out, and it never
     * synced, so each one was deleted by this person. In a group only rows this person made and may
     * delete today, and only when the rest of the repeat can go on; the others stay as they are.
     */
    private suspend fun deleteHiddenHeads() {
        val excluded = db.recurringExclusions().getAll().map { SeriesExclusion(it.parentId, it.seriesPeriod) }.toSet()
        if (excluded.isEmpty()) return
        val rows = db.transactions().getAll(g).map { it.toDomain() }
        for (row in rows.filter { SeriesExclusion(it.id, it.slot) in excluded && SeriesRules.seriesId(it) == it.id }) {
            val owner = db.transactions().ownerOf(row.id)
            if (space.isGroup && (owner?.createdBy != space.uid || !mayEditAll(rows.filter { it.parentTransactionId == row.id }.map { it.id }))) continue
            if (space.refusalOfRow(owner, com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS, delete = true) != null) continue
            runCatching { delete(row.id, SeriesDeleteOption.ThisOnly) }.onFailure { if (it is kotlinx.coroutines.CancellationException) throw it }
        }
    }

    /** Carries out a delete, with everything that must go or change with it. Call inside a transaction. */
    private suspend fun remove(series: SeriesDeletion) {
        val dao = db.transactions()
        dao.requireRows(series.deleteIds.toList(), space, delete = true)
        // Rows of other people this person may not change stay as they are, as on iOS: that repeat ends.
        val head = series.newHead?.takeIf { mayEditAll(series.newParents.keys) }
        if (series.newHead == null || head != null) series.newParents.forEach { (id, parent) -> dao.setParentRow(id, parent) }
        if (head != null) {
            dao.moveDeletedMonths(head.from, head.to, g)
            db.recurringExclusions().move(head.from, head.to, java.time.YearMonth.of(1, 1))
            dao.setRecurringRows(listOf(head.to), head.isRecurring)
        }
        series.rules.forEach { (id, rule) -> dao.setRepeatRuleRow(id, rule) }
        series.detach.chunked(500).forEach { dao.detachRows(it) }
        val rows = dao.getAll(g).map { it.toDomain() }
        // Half of a statement payment never stays behind alone: an orphan debit charges for a
        // payment the invoice no longer shows, an orphan credit discounts an invoice nobody paid.
        val partners = series.deleteIds.flatMap { id -> rows.firstOrNull { it.id == id }?.let { StatementPayments.partners(it, rows) }.orEmpty() }
        // A split income takes its parts with it (iOS `deleteBatch`): a part left behind keeps taking
        // money out of the main balance as "To <wallet>" for an income that is gone, month after
        // month for a series (Arthur 2026-12-17). "Delete the income only" unlinks the tapped
        // month's parts first (`WalletService.releaseSplit`), so those stay.
        val partLegs = splitPartLegIds(series.deleteIds + partners, rows)
        val plan = series.copy(deleteIds = series.deleteIds + partners + partLegs)
        val touchedStatements = rows.filter { it.id in plan.deleteIds }.mapNotNull { it.statementId }.toSet()
        if (plan.clearExclusionsFor.isNotEmpty()) db.recurringExclusions().deleteForParents(plan.clearExclusionsFor.toList())
        plan.addExclusions.forEach { db.recurringExclusions().add(RecurringExclusionEntity(it.parentId, it.slot)) }
        if (plan.stopRepeating.isNotEmpty()) db.transactions().setRecurring(plan.stopRepeating.toList(), false, space)
        // Deleting an early payment or a cancellation credit puts its installments back: left
        // pointing at a row that is gone, they would drop out of every total with nothing charging.
        val released = rows.filter { it.id !in plan.deleteIds && (it.settledByTransactionId in plan.deleteIds || it.cancelledByTransactionId in plan.deleteIds) }
            .map { r ->
                r.copy(
                    settledByTransactionId = r.settledByTransactionId.takeUnless { it in plan.deleteIds },
                    cancelledByTransactionId = r.cancelledByTransactionId.takeUnless { it in plan.deleteIds },
                )
            }
        if (released.isNotEmpty()) db.transactions().updateAll(released.map { it.toEntity() }, space)
        if (plan.deleteIds.isNotEmpty()) {
            releaseWalletLinks(rows.filter { it.id in plan.deleteIds })
            db.transactions().deleteByIds(plan.deleteIds.toList(), space)
        }
        settleCardRows()
        // A statement that owes money again stops reading "paid".
        if (touchedStatements.isNotEmpty()) {
            val left = db.transactions().getAll(g).map { it.toDomain() }
            val statementsLeft = db.statements().getAll(g).map { it.toModel() }
            for (id in touchedStatements) {
                val statement = db.statements().getById(id, g) ?: continue
                if (statement.isPaid && StatementPayments.remaining(id, left, statementsLeft) > 0) {
                    db.statements().update(statement.copy(isPaid = false, paidDate = null, paidAmount = null, updatedAt = System.currentTimeMillis()), space)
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
        val row = db.transactions().getById(rowId, g)?.toDomain() ?: return@withTransaction
        val card = row.creditCardId?.let { db.creditCards().getById(it, g)?.toModel() } ?: return@withTransaction
        val known = db.statements().forCard(card.id, g).map { it.toModel() }.toMutableList()
        val target = stored(StatementBook.route(known, card, CardCycle.routingDate(month), defaultRule()), known)
        db.transactions().update(row.copy(statementId = target.id, isStatementOverridden = true).toEntity(), space)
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
            val rows = db.transactions().getAll(g).map { it.toDomain() }
            val chosen = rows.filter { it.id in installmentIds && !it.isSettledEarly }
            require(chosen.size == installmentIds.size) { "An installment is gone or already paid" }
            var debit = Installments.earlyPaymentDebit(chosen.sumOf { it.amount }, date, title)
            if (toCard) {
                val card = Installments.cardId(chosen.first(), rows)?.let { db.creditCards().getById(it, g)?.toModel() }
                if (card != null) {
                    val known = db.statements().forCard(card.id, g).map { it.toModel() }.toMutableList()
                    val statement = stored(Installments.nextOpenStatement(known, card, date, defaultRule()), known)
                    debit = debit.copy(creditCardId = card.id, statementId = statement.id)
                }
            }
            val debitId = db.transactions().insert(debit.toEntity(), space)
            db.transactions().updateAll(chosen.map { it.copy(settledByTransactionId = debitId).toEntity() }, space)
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
            val rows = db.transactions().getAll(g).map { it.toDomain() }
            val row = rows.firstOrNull { it.id == rowId } ?: error("No transaction $rowId")
            val statements = db.statements().getAll(g).map { it.toModel() }
            val refundable = Installments.refundable(row, rows, statements, today)
            require(refundable.isNotEmpty()) { "Nothing left to cancel" }
            var credit = Installments.cancellationCredit(refundable.sumOf { it.amount }, today, title)
            val card = Installments.cardId(row, rows)?.let { db.creditCards().getById(it, g)?.toModel() }
            if (card != null) {
                val known = statements.filter { it.creditCardId == card.id }.toMutableList()
                val statement = stored(Installments.nextOpenStatement(known, card, today, defaultRule()), known)
                credit = credit.copy(creditCardId = card.id, statementId = statement.id)
            }
            val creditId = db.transactions().insert(credit.toEntity(), space)
            db.transactions().updateAll(refundable.map { it.row.copy(cancelledByTransactionId = creditId).toEntity() }, space)
            settleCardRows()
            creditId
        }

    /**
     * After a card's closing or due day changed: moves its open statements to the new days and
     * re-routes what they hold ([CardCycleChange]). Closed and paid statements stay as they were.
     */
    suspend fun applyCardCycleChange(cardId: Long, today: LocalDate = LocalDate.now()) = db.withTransaction {
        val card = db.creditCards().getById(cardId, g)?.toModel() ?: return@withTransaction
        val plan = CardCycleChange.plan(
            card = card,
            statements = db.statements().forCard(cardId, g).map { it.toModel() },
            rows = db.transactions().getAll(g).map { it.toDomain() },
            today = today,
            rule = defaultRule(),
        )
        val realIds = plan.created.associate { it.id to db.statements().insert(it.copy(id = 0).toEntity(), space) }
        plan.updated.forEach { db.statements().update(it.toEntity(), space) }
        db.transactions().updateAll(plan.rows.map { row -> row.copy(statementId = row.statementId?.let { realIds[it] ?: it }).toEntity() }, space)
        plan.deleted.forEach { db.statements().delete(it, space) }
        settleCardRows()
    }

    /**
     * Books a payment of [amount] against the statement on [date]: the debit and the credit, in one
     * database transaction. Once nothing is left to pay, the statement reads as paid from the
     * payment's date (a future date reads as scheduled until then). Returns the debit's id.
     */
    suspend fun payStatement(statementId: Long, amount: Long, date: LocalDate, debitTitle: String, creditTitle: String): Long =
        db.withTransaction {
            val statement = db.statements().getById(statementId, g)?.toModel() ?: error("No statement $statementId")
            val rows = db.transactions().getAll(g).map { it.toDomain() }
            val statements = db.statements().getAll(g).map { it.toModel() }
            require(amount in 1..StatementPayments.remaining(statementId, rows, statements)) { "The amount is more than the statement owes" }
            val (debit, credit) = StatementPayments.pair(statement, amount, date, debitTitle, creditTitle)
            val debitId = db.transactions().insert(debit.toEntity(), space)
            db.transactions().insert(credit.copy(statementPaymentId = debitId).toEntity(), space)
            settleCardRows()
            val after = db.transactions().getAll(g).map { it.toDomain() }
            if (StatementPayments.remaining(statementId, after, statements) == 0L) {
                db.statements().getById(statementId, g)?.let {
                    db.statements().update(
                        it.copy(isPaid = true, paidDate = date, paidAmount = StatementPayments.totalPaid(statementId, after), updatedAt = System.currentTimeMillis())
                    , space)
                }
            }
            debitId
        }

    /**
     * "Mark as Paid": the statement reads as paid from [date] on. Nothing moves in the balance;
     * the statement row already charges it on the due date (iOS `markAsPaid`).
     */
    suspend fun markStatementPaid(statementId: Long, amount: Long, date: LocalDate) {
        val statement = db.statements().getById(statementId, g) ?: return
        db.statements().update(
            statement.copy(isPaid = true, paidDate = date, paidAmount = amount, updatedAt = System.currentTimeMillis())
        , space)
    }

    suspend fun setBudget(budget: Budget) = db.budgets().upsert(budget.toEntity(db.accountId, g), space)

    /** The same amount for several months, in one transaction: a failure writes none of them. */
    suspend fun setBudgets(months: List<java.time.YearMonth>, amount: Long) = BudgetRange.write(
        months, amount,
        transaction = { block -> db.withTransaction { block() } },
        upsert = { db.budgets().upsert(it.toEntity(db.accountId, g), space) },
    )

    /** A different amount per month ("budget follows income"), all or nothing. */
    suspend fun setBudgetAmounts(amounts: Map<java.time.YearMonth, Long>) = db.withTransaction {
        amounts.forEach { (month, amount) -> db.budgets().upsert(Budget(month, amount).toEntity(db.accountId, g), space) }
    }

    suspend fun deleteBudget(month: java.time.YearMonth) = db.budgets().delete(month, space)

    /**
     * Adjust balance. [value] is the starting balance as [balanceOffset] gives it (the rows before
     * the start month already taken out), so the stored offset gets their net back. A [userEdit]
     * also writes the synced setting, with a clock (iOS `SyncedSettings.recordOffsetEdit`). The demo
     * seeder is not a user edit: it writes no synced row.
     */
    suspend fun setBalanceOffset(value: Long, userEdit: Boolean = true) {
        val group = g
        if (group != null) {
            // The group's own start (iOS AdjustBalance in a group): its owner only, once the group is
            // downloaded. The personal one is left alone.
            space.refusalOf(com.arthurrios.finova.domain.groups.GroupAction.ManageWallets)?.let { throw it }
            db.groupBalances().setOffset(group, value)
            return
        }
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

    suspend fun isEmpty(): Boolean = db.transactions().count(g) == 0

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
