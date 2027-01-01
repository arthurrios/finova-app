package com.arthurrios.finova.data.repo

import androidx.room.withTransaction
import com.arthurrios.finova.data.db.DeleteAct
import com.arthurrios.finova.data.db.BudgetAllocationEntity
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.domain.allocation.AllocationEditScope
import com.arthurrios.finova.domain.allocation.AllocationRepeatPlan
import com.arthurrios.finova.domain.allocation.AllocationRepeatPreview
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.allocation.AllocationRepeats
import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.model.TransactionCategory
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import java.time.LocalDate
import java.time.YearMonth

/** Port of BudgetAllocationRepository and the write side of BudgetAllocationService. */
class AllocationRepository(
    private val db: FinovaDatabase,
    /** The space this repository reads and writes (personal unless a screen gives the active group). */
    val space: com.arthurrios.finova.data.db.DataSpace = com.arthurrios.finova.data.db.DataSpace.PERSONAL,
) {
    private val g get() = space.groupId
    private val dao = db.allocations()

    /** Every allocation, deleted series months included (the rules need them). */
    val all: Flow<List<AllocationRow>> = dao.observeAll(g).map { rows -> rows.map { it.toModel() } }

    /**
     * Adds an allocation. A repeating one also creates its months ahead; with an [endMonth] it
     * stops there and no longer repeats (a bounded series is a parent that stopped repeating but
     * still owns its months, as on iOS). Returns false when the category already has one that month.
     */
    suspend fun create(
        category: TransactionCategory,
        amount: Long,
        month: YearMonth,
        repeating: Boolean,
        endMonth: YearMonth?,
        today: LocalDate = LocalDate.now(),
    ): Boolean = db.withTransaction {
        require(amount > 0)
        val existing = dao.getAll(g).map { it.toModel() }
        if (Allocations.live(existing).any { it.month == month && it.category == category }) return@withTransaction false
        val id = dao.insert(AllocationRow(month = month, category = category, amount = amount, isRecurring = repeating).toEntity(), space)
        if (repeating) {
            val rows = dao.getAll(g).map { it.toModel() }
            val months = Allocations.missingSeriesMonths(rows, id, endMonth, YearMonth.from(today))
            SyncIdentity(db).assignAllocations(dao.insertAll(months.map { it.toEntity() }, space), months)
            if (endMonth != null) dao.setRecurring(id, false, space)
        }
        true
    }

    /** Fills in the months repeating series are missing. iOS runs this after every dashboard load. */
    suspend fun materializeAll(today: LocalDate = LocalDate.now()) = if (space.isGroup && !(space.mayGenerateRows &&
            space.allows(com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS)))) Unit
    else db.withTransaction {
        g?.let { com.arthurrios.finova.data.db.GroupAllocationLinks.relink(db.openHelper.writableDatabase, it) }
        val rows = dao.getAll(g).map { it.toModel() }
        val missing = Allocations.seriesParents(rows).flatMap { Allocations.missingSeriesMonths(rows, it.id, null, YearMonth.from(today)) }
        if (missing.isNotEmpty()) insertMade(missing)
        // After the plain series: a repeat with a rule never takes a month that has an allocation.
        val ruled = AllocationRepeats(today).topUp(if (missing.isEmpty()) rows else dao.getAll(g).map { it.toModel() })
        if (ruled.isNotEmpty()) insertMade(ruled)
    }

    private suspend fun insertMade(rows: List<AllocationRow>) =
        SyncIdentity(db).assignAllocations(dao.insertAll(rows.map { it.toEntity() }, space), rows)

    // ---- Repeats (AllocationRepeats) ----

    private suspend fun repeatPlan(request: AllocationRepeatRequest, today: LocalDate): AllocationRepeatPlan {
        val rows = dao.getAll(g).map { it.toModel() }.filter { it.category == request.category }
        val ledger = db.transactions().getAll(g).map { it.toDomain() }
        val repeats = AllocationRepeats(today)
        val spent = { month: YearMonth -> Allocations.usage(ledger, month)[request.category] ?: 0 }
        return repeats.set(request, rows, spent)
    }

    /** What saving [request] would replace or erase. Writes nothing. */
    suspend fun previewRepeat(request: AllocationRepeatRequest, today: LocalDate = LocalDate.now()): AllocationRepeatPreview =
        repeatPlan(request, today).preview

    /**
     * Saves a new repeat, or a changed one. It overrides the category's months ahead unless the
     * request says to keep them. A new plain "every month" stays a series without a rule.
     */
    suspend fun saveRepeat(request: AllocationRepeatRequest, today: LocalDate = LocalDate.now()): Unit = DeleteAct.run(db) {
        db.withTransaction {
            if (request.editing == null && AllocationRepeats.isPlain(request.pattern)) {
                if (request.overwrite) {
                    val rows = dao.getAll(g).map { it.toModel() }.filter { it.category == request.category }
                    apply(AllocationRepeats(today).clearLater(request.month, rows))
                }
                create(request.category, request.perTime, request.month, true, null, today)
            } else apply(repeatPlan(request, today))
        }
    }

    private suspend fun apply(plan: AllocationRepeatPlan) {
        if (plan.removeIds.isNotEmpty()) dao.remove(plan.removeIds.toList(), space)
        if (plan.tombstoneIds.isNotEmpty()) dao.tombstone(plan.tombstoneIds.toList(), space)
        plan.updates.forEach { dao.setRepeat(it.toEntity(), space) }
        if (plan.inserts.isNotEmpty()) insertMade(plan.inserts)
    }

    /** [amount] is the amount for one time; a month the repeat falls on twice gets it twice. */
    suspend fun edit(id: Long, amount: Long, scope: AllocationEditScope, through: YearMonth? = null) = db.withTransaction {
        require(amount > 0)
        val rows = dao.getAll(g).map { it.toModel() }
        val targets = Allocations.editTargets(rows, id, scope, through)
        for (row in rows.filter { it.id in targets }) {
            val new = AllocationRepeats.withPerTime(row, amount, scope)
            if (new != row) dao.setRepeat(new.toEntity(), space)
        }
    }

    /** Removes the given allocations one by one, as "Overwrite Future Allocations" does. */
    suspend fun deleteEach(ids: List<Long>): Unit = DeleteAct.run(db) { deleteEachActed(ids) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteEachActed(ids: List<Long>): Unit = db.withTransaction {
        ids.forEach { delete(it, AllocationEditScope.ThisOnly) }
    }

    suspend fun delete(id: Long, scope: AllocationEditScope): Unit = DeleteAct.run(db) { deleteActed(id, scope) }

    // One delete act (`DeleteAct`): a big delete sends a note that lets it through the other devices' brake.
    private suspend fun deleteActed(id: Long, scope: AllocationEditScope): Unit = db.withTransaction {
        val plan = Allocations.deletePlan(dao.getAll(g).map { it.toModel() }, id, scope)
        if (plan.remove.isNotEmpty()) dao.remove(plan.remove.toList(), space)
        if (plan.tombstone.isNotEmpty()) dao.tombstone(plan.tombstone.toList(), space)
        for ((row, rule) in plan.rules) dao.setRepeat(dao.getAll(g).first { it.id == row }.copy(repeatRule = rule), space)
        plan.stopRepeating?.let { dao.setRecurring(it, false, space) }
    }
}

internal fun BudgetAllocationEntity.toModel() = AllocationRow(
    id = id, month = month, category = TransactionCategory.fromKey(category), amount = amount,
    isRecurring = isRecurring, parentId = parentAllocationId, isDeleted = isDeleted, uuid = uuid,
    repeatRule = repeatRule,
)

internal fun AllocationRow.toEntity() = BudgetAllocationEntity(
    id = id, month = month, category = category.key, amount = amount,
    isRecurring = isRecurring, parentAllocationId = parentId, isDeleted = isDeleted,
    uuid = uuid.takeIf { id != 0L }, repeatRule = repeatRule,
)
