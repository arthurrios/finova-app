package com.arthurrios.finova.data.db

import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupDenial
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupPermissions
import com.arthurrios.finova.domain.groups.GroupRules
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** The active space and the space rules of every data write (iOS `ActiveSpace` + `GroupWriteGate`). */
class DataSpaceTest {
    private val casa = FamilyGroup(id = "G1", name = "Casa", ownerUid = "ana", ownerName = "Ana").let { g ->
        g.copy(members = g.members + GroupMember("bruno", "Bruno") + GroupMember("carla", "Carla", permissions = GroupPermissions.viewOnly))
    }
    private var hydrated = true

    private fun space(uid: String, group: FamilyGroup? = casa) =
        DataSpace(group?.id, uid) { action -> GroupRules.decide(action, uid, group!!, hydrated) }

    private fun row(title: String, group: String? = null, by: String? = null, id: Long = 0) = TransactionEntity(
        id = id, title = title, category = "market", type = "expense", amount = 100, date = LocalDate.of(2026, 12, 1),
        budgetMonth = YearMonth.of(2026, 12), sharedGroupId = group, createdByUid = by, createdAt = 0,
    )

    // --- The data-access wrappers, on a fake table

    private class FakeTransactions : TransactionDao {
        val rows = linkedMapOf<Long, TransactionEntity>()
        private var next = 1L
        override fun observeAll(space: String?): Flow<List<TransactionEntity>> = flowOf(rows.values.filter { it.sharedGroupId == space })
        override suspend fun getAll(space: String?) = rows.values.filter { !it.isDeleted && it.sharedGroupId == space }
        override suspend fun getById(id: Long, space: String?) = rows[id]?.takeIf { it.sharedGroupId == space }
        override suspend fun deletedSlots(space: String?) = emptyList<DeletedSlot>()
        override suspend fun deletedWithRule(space: String?) = rows.values.filter { it.isDeleted && it.repeatRule != null && it.sharedGroupId == space }
        override suspend fun detachRows(ids: List<Long>) = ids.forEach { id -> rows[id]?.let { rows[id] = it.copy(parentTransactionId = id, repeatRule = null) } }
        override suspend fun setRepeatRuleRow(id: Long, rule: String?) { rows[id] = rows.getValue(id).copy(repeatRule = rule) }
        override suspend fun uuidOf(id: Long) = rows[id]?.uuid
        override suspend fun setUuid(id: Long, uuid: String) {}
        override suspend fun ownerOf(id: Long) = rows[id]?.let { RowOwner(it.sharedGroupId, it.createdByUid) }
        override suspend fun insertRow(entity: TransactionEntity): Long { val id = next++; rows[id] = entity.copy(id = id); return id }
        override suspend fun updateRow(entity: TransactionEntity) { if (entity.id in rows) rows[entity.id] = entity }
        override suspend fun deleteRows(ids: List<Long>) = ids.forEach { id -> rows[id]?.let { rows[id] = it.copy(isDeleted = true) } }
        override suspend fun setParentRow(id: Long, parentId: Long) { rows[id] = rows.getValue(id).copy(parentTransactionId = parentId) }
        override suspend fun setRecurringRows(ids: List<Long>, recurring: Boolean) {}
        override suspend fun moveDeletedMonths(from: Long, to: Long, space: String?) = Unit
        override suspend fun updateForeignRow(
            id: Long, amount: Long, currency: String?, fxAmount: Long?, rateMicros: Long?, rateDate: Long?, lockedAt: Long?,
            entryRateMicros: Long?, entryRateDate: Long?, isReceived: Boolean, rateSource: String?, feeBps: Long?, spreadMicros: Long?,
        ) = 1
        override suspend fun setAmountRow(id: Long, amount: Long) { rows[id] = rows.getValue(id).copy(amount = amount) }
        override suspend fun count(space: String?) = getAll(space).size
    }

    private fun refused(block: suspend () -> Unit): GroupWriteDenied = runBlocking {
        try { block(); fail("the write was allowed"); throw AssertionError() } catch (e: GroupWriteDenied) { e }
    }

    @Test fun thePersonalSpaceWritesExactlyAsBefore() = runBlocking {
        val dao = FakeTransactions()
        val personal = DataSpace.PERSONAL
        val id = dao.insert(row("Rent"), personal)
        assertEquals("not stamped", row("Rent", id = id), dao.rows[id])
        dao.update(row("Rent 2", id = id), personal)
        assertEquals(row("Rent 2", id = id), dao.rows[id])
        dao.deleteByIds(listOf(id), personal)
        assertTrue(dao.rows.getValue(id).isDeleted)
        // The signed-in personal space (ActiveSpace gives it the login) behaves the same.
        val mine = DataSpace(null, "ana")
        val other = dao.insert(row("Gym"), mine)
        assertEquals(row("Gym", id = other), dao.rows[other])
    }

    @Test fun aGroupWriteIsStampedAndAnEditKeepsTheRowsSpaceAndMaker() = runBlocking {
        val dao = FakeTransactions()
        val id = dao.insert(row("Market", by = "someone"), space("bruno"))
        assertEquals("G1", dao.rows[id]?.sharedGroupId)
        assertEquals("the maker is this login", "bruno", dao.rows[id]?.createdByUid)
        // The screens' mapper drops both columns; the update must not move the row out of the group.
        dao.update(row("Market 2", id = id), space("bruno"))
        assertEquals("G1", dao.rows[id]?.sharedGroupId)
        assertEquals("bruno", dao.rows[id]?.createdByUid)
        assertEquals("Market 2", dao.rows[id]?.title)
    }

    @Test fun viewOnlyAndOwnSwitchesAreKeptAtTheDataLayer() = runBlocking {
        val dao = FakeTransactions()
        val anas = dao.insert(row("Ana's"), space("ana"))
        val brunos = dao.insert(row("Bruno's"), space("bruno"))

        assertEquals(GroupDenial.NO_PERMISSION, refused { dao.insert(row("x"), space("carla")) }.denial)
        assertEquals("View only adds nothing", 2, dao.rows.size)
        assertEquals(GroupDenial.NO_PERMISSION, refused { dao.update(row("x", id = brunos), space("carla")) }.denial)

        // Bruno (the default switches) edits and deletes his own rows, never Ana's.
        dao.update(row("Bruno's 2", id = brunos), space("bruno"))
        refused { dao.update(row("x", id = anas), space("bruno")) }
        refused { dao.deleteByIds(listOf(brunos, anas), space("bruno")) }
        assertFalse("a refused batch writes nothing", dao.rows.getValue(brunos).isDeleted)
        dao.deleteByIds(listOf(brunos), space("bruno"))
        assertTrue(dao.rows.getValue(brunos).isDeleted)

        // Before the first full pull nothing is deleted, not even by the owner.
        hydrated = false
        assertEquals(GroupDenial.NOT_HYDRATED, refused { dao.deleteByIds(listOf(anas), space("ana")) }.denial)
        hydrated = true
        dao.deleteByIds(listOf(anas), space("ana"))
    }

    @Test fun aRowOfAnotherSpaceIsNeverWritten() = runBlocking {
        val dao = FakeTransactions()
        val personalRow = dao.insert(row("Mine"), DataSpace.PERSONAL)
        val groupRow = dao.insert(row("Ours"), space("ana"))
        assertEquals(GroupDenial.NOT_A_MEMBER, refused { dao.update(row("x", id = personalRow), space("ana")) }.denial)
        refused { dao.setAmount(groupRow, 5, DataSpace.PERSONAL) }
        refused { dao.deleteByIds(listOf(groupRow), DataSpace(null, "ana")) }
        assertEquals("Mine", dao.rows[personalRow]?.title)
        assertFalse(dao.rows.getValue(groupRow).isDeleted)
        assertEquals(100L, dao.rows[groupRow]?.amount)
    }

    // --- Layer 1: the screens lock a control with the same decision, before any form opens

    @Test fun refusalOfIsTheDecisionTheWriteMeets() {
        assertEquals(null, DataSpace(null, "carla").refusalOf(com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS)))
        val create = com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS)
        val locked = space("carla").refusalOf(create)
        assertEquals("View only: the + is locked", GroupDenial.NO_PERMISSION, locked?.denial)
        assertEquals("G1", locked?.groupId)
        assertEquals(create, locked?.action)
        assertEquals("Bruno may add", null, space("bruno").refusalOf(create))
        assertEquals("Bruno may not add cards", GroupDenial.NO_PERMISSION,
            space("bruno").refusalOf(com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.CARDS))?.denial)
    }

    @Test fun refusalOfRowFollowsTheOwnAndAllSwitches() {
        val kind = com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS
        val anas = RowOwner("G1", "ana")
        val brunos = RowOwner("G1", "bruno")
        assertEquals(null, space("bruno").refusalOfRow(brunos, kind, delete = true))
        assertEquals(null, space("bruno").refusalOfRow(brunos, kind, delete = false))
        val locked = space("bruno").refusalOfRow(anas, kind, delete = true)
        assertEquals(GroupDenial.NO_PERMISSION, locked?.denial)
        assertEquals(com.arthurrios.finova.domain.groups.GroupAction.Delete(kind, "ana"), locked?.action)
        assertEquals("the owner may", null, space("ana").refusalOfRow(brunos, kind, delete = true))
        assertEquals("not stored: nothing to lock", null, space("carla").refusalOfRow(null, kind, delete = true))
        hydrated = false
        assertEquals(GroupDenial.NOT_HYDRATED, space("ana").refusalOfRow(brunos, kind, delete = true)?.denial)
    }

    @Test fun thePersonalSpaceNeverLocks() {
        val kind = com.arthurrios.finova.domain.groups.GroupDataKind.CARDS
        val personal = DataSpace(null, "carla")
        assertEquals(null, personal.refusalOfRow(RowOwner(null, null), kind, delete = true))
        assertEquals(null, personal.refusalOf(com.arthurrios.finova.domain.groups.GroupAction.ManageWallets))
    }
}
