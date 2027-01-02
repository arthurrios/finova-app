package com.arthurrios.finova.data.repo

import android.app.Application
import androidx.room.Room
import com.arthurrios.finova.data.db.DataSpace
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.GroupWriteDenied
import com.arthurrios.finova.data.sync.RoomSyncStore
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.groups.GroupDecision
import com.arthurrios.finova.domain.groups.GroupDenial
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.LooseSeriesPlan
import com.arthurrios.finova.domain.series.OldCopiesPlan
import com.arthurrios.finova.domain.series.SeriesPlanChanged
import com.arthurrios.finova.domain.series.SeriesRepair
import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncRunStatus
import com.arthurrios.finova.domain.sync.SyncSession
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId
import java.util.UUID

/**
 * Linking lost months and deleting old copies on the real Room database, with the clock triggers:
 * the personal space, a family group with its rules, and two synced phones. Made-up data only.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, manifest = Config.NONE)
class LooseSeriesRepositoryTest {
    private val today = LocalDate.of(2027, 1, 5)
    private val opened = mutableListOf<FinovaDatabase>()
    private val db = database("aaaaaaaa")

    private fun database(device: String): FinovaDatabase =
        Room.inMemoryDatabaseBuilder(RuntimeEnvironment.getApplication(), FinovaDatabase::class.java)
            .allowMainThreadQueries().addCallback(FinovaDatabase.syncClocks(device)).build()
            .also { it.accountId = "me"; opened += it }

    @After fun close() = opened.forEach { it.close() }

    /** What a member with "own rows only" may do; [generates] false = the first full download is not done. */
    private fun group(uid: String = "me", all: Boolean = false, generates: Boolean = true) = DataSpace("G1", uid) { action ->
        val allowed = when (action) {
            is GroupAction.Edit -> all || action.createdBy == uid
            is GroupAction.Delete -> all || action.createdBy == uid
            GroupAction.GenerateRows -> generates
            else -> true
        }
        if (allowed) GroupDecision.Allowed else GroupDecision.Denied(GroupDenial.NOT_A_MEMBER)
    }

    private val personal = DataSpace.PERSONAL
    private fun repo(space: DataSpace, on: FinovaDatabase = db) = FinanceRepository(on, space = space)

    private suspend fun months(space: DataSpace, months: IntRange, repeats: Boolean = false, amount: Long = 5_000, on: FinovaDatabase = db): List<Long> {
        val ids = mutableListOf<Long>()
        for (m in months) {
            val slot = YearMonth.from(today).plusMonths(m.toLong())
            val row = Transaction(
                title = "Phone", category = TransactionCategory.Utilities, type = TransactionType.Expense, amount = amount,
                date = slot.atDay(10), budgetMonth = slot, isRecurring = repeats && ids.isEmpty(), parentTransactionId = if (repeats) ids.firstOrNull() else null,
            )
            ids += repo(space, on).add(row)
            if (repeats && ids.size == 1) on.transactions().setParentRow(ids[0], ids[0])
        }
        return ids
    }

    /** Every stored row, all spaces and tombstones too. */
    private fun dump(on: FinovaDatabase = db): List<String> =
        on.openHelper.writableDatabase.query("SELECT id, parent_transaction_id, is_recurring, amount, is_deleted, shared_group_id FROM transactions ORDER BY id").use { c ->
            buildList { while (c.moveToNext()) add((0..5).joinToString("|") { c.getString(it) ?: "-" }) }
        }

    private suspend fun live(space: DataSpace, on: FinovaDatabase = db) = on.transactions().getAll(space.groupId)
    private suspend fun link(space: DataSpace, id: Long) = (repo(space).seriesRepair(id, today) as SeriesRepair.Link).plan
    private suspend fun copies(space: DataSpace, id: Long) = (repo(space).seriesRepair(id, today) as SeriesRepair.DeleteCopies).plan

    private suspend inline fun <reified E : Throwable> refused(crossinline act: suspend () -> Unit) {
        val before = dump()
        try {
            act()
        } catch (e: Throwable) {
            assertTrue("$e", e is E)
            assertEquals("Nothing may be written", before, dump())
            return
        }
        fail("Not refused")
    }

    @Test fun linkingWorksInEachSpaceAndNeverMixesThem() = runBlocking {
        for (space in listOf(personal, group())) months(space, 1..3)
        for (space in listOf(personal, group())) {
            val ids = live(space).map { it.id }.sorted()
            val plan = link(space, ids[0])
            assertEquals(ids, listOf(plan.headId) + plan.memberIds)
            repo(space).linkLooseSeries(plan, repeats = false, today)
            assertEquals(ids, live(space).map { it.id }.sorted())
            assertTrue(live(space).all { it.parentTransactionId == ids[0] && !it.isRecurring && it.amount == 5_000L })
        }
    }

    @Test fun repeatingAddsTheMissingMonthsButNotBeforeAGroupsFirstDownload() = runBlocking {
        val mine = months(personal, 1..3)
        val plan = link(personal, mine[0])
        repo(personal).linkLooseSeries(plan, repeats = true, today)
        assertEquals(3 + plan.monthsToAdd, live(personal).size)
        assertTrue(live(personal).all { it.parentTransactionId == mine[0] })

        val early = group(generates = false)
        val ids = months(early, 1..3)
        repo(early).linkLooseSeries(link(early, ids[0]), repeats = true, today)
        assertEquals(3, live(early).size)
        assertTrue(live(early).single { it.id == ids[0] }.isRecurring)
    }

    @Test fun oldCopiesInAGroupLeaveTombstonesAndTheOtherSpaceStays() = runBlocking {
        val g = group()
        val old = months(g, 1..3, amount = 7_000)
        val kept = months(g, 1..4, repeats = true)
        val own = months(personal, 1..3)
        val plan = copies(g, old[1])
        assertEquals(old, plan.ids)
        assertEquals(3, plan.otherAmounts.size)
        repo(g).deleteOldCopies(plan, keepOldAmounts = true, today)
        assertEquals(kept, live(g).map { it.id }.sorted())
        assertEquals(listOf(7_000L, 7_000L, 7_000L, 5_000L), live(g).sortedBy { it.id }.map { it.amount })
        assertEquals(3, dump().count { it.endsWith("|1|G1") })
        assertEquals(own, live(personal).map { it.id }.sorted())
        assertNull(repo(g).seriesRepair(kept[0], today))
    }

    @Test fun aMemberIsOfferedAndMayChangeOnlyTheRowsTheRulesAllow() = runBlocking {
        val bob = group("bob")
        val theirs = months(bob, 1..3)
        assertNull("Another member's rows can not be linked", repo(group()).seriesRepair(theirs[0], today))
        val kept = months(group(), 1..3, repeats = true)
        assertNull("Another member's copies are not offered", repo(group()).seriesRepair(kept[0], today))
        assertEquals(theirs, copies(group(all = true), kept[0]).ids)

        // A plan that did not come from this member's own offer is refused too.
        val forged = OldCopiesPlan(kept[0], theirs, YearMonth.of(2027, 2), YearMonth.of(2027, 4), emptyList(), 0)
        refused<SeriesPlanChanged> { repo(group()).deleteOldCopies(forged, false, today) }
        val link = LooseSeriesPlan(theirs[0], theirs.drop(1), YearMonth.of(2027, 2), YearMonth.of(2027, 4), 0, 0, LooseSeriesPlan.Overlap.SameDay)
        refused<SeriesPlanChanged> { repo(group()).linkLooseSeries(link, false, today) }
    }

    /** May delete every row but edit only their own: keeping the old amounts needs both. */
    @Test fun keepingOldAmountsOnRowsAMemberMayNotEditWritesNothing() = runBlocking {
        months(group(), 1..3, amount = 7_000)
        val kept = months(group("bob"), 1..3, repeats = true)
        val space = DataSpace("G1", "me") { a ->
            if (a is GroupAction.Edit && a.createdBy != "me") GroupDecision.Denied(GroupDenial.NOT_A_MEMBER) else GroupDecision.Allowed
        }
        val plan = copies(space, kept[0])
        refused<GroupWriteDenied> { repo(space).deleteOldCopies(plan, true, today) }
        repo(space).deleteOldCopies(plan, false, today)
        assertEquals(kept, live(space).map { it.id }.sorted())
    }

    @Test fun aChangedPlanWritesNothing() = runBlocking {
        val lost = months(personal, 1..2)
        val link = link(personal, lost[0])
        months(personal, 3..3)
        refused<SeriesPlanChanged> { repo(personal).linkLooseSeries(link, false, today) }
        val kept = months(personal, 1..4, repeats = true)
        val plan = copies(personal, kept[0])
        months(personal, 4..4)
        refused<SeriesPlanChanged> { repo(personal).deleteOldCopies(plan, false, today) }
    }

    // ---- Sync ----------------------------------------------------------------------------

    private class Folder : DriveApi {
        private val files = mutableListOf<DriveFile>()
        private val contents = mutableMapOf<String, ByteArray>()
        override fun list(properties: Map<String, String>) = files.filter { f -> properties.all { (k, v) -> f.appProperties?.get(k) == v } }
        override fun download(id: String) = contents.getValue(id)
        override fun create(name: String, properties: Map<String, String>, data: ByteArray) =
            DriveFile(UUID.randomUUID().toString(), name, properties).also { files += it; contents[it.id] = data }
        override fun delete(id: String) { files.removeAll { it.id == id } }
    }

    /** uuid → (uuid of the first row, repeats, amount) of the live rows. */
    private suspend fun links(on: FinovaDatabase): Map<String?, Triple<String?, Boolean, Long>> {
        val rows = live(personal, on)
        val uuids = rows.associate { it.id to it.uuid }
        return rows.associate { it.uuid to Triple(uuids[it.parentTransactionId], it.isRecurring, it.amount) }
    }

    @Test fun theLinkAndTheCleanUpReachAnotherPhone() = runBlocking {
        val other = database("bbbbbbbb")
        val folder = Folder()
        val lost = months(personal, 1..4)
        sync(folder, db, "aaaaaaaa"); sync(folder, other, "bbbbbbbb")
        assertEquals(4, links(other).size)

        repo(personal).linkLooseSeries(link(personal, lost[0]), repeats = false, today)
        sync(folder, db, "aaaaaaaa"); sync(folder, other, "bbbbbbbb")
        assertEquals(links(db), links(other))
        assertEquals(setOf(db.transactions().uuidOf(lost[0])), links(other).values.map { it.first }.toSet())

        // The linked rows do not repeat, so next to a new repeat they are old copies.
        val kept = months(personal, 1..3, repeats = true, amount = 6_000)
        sync(folder, db, "aaaaaaaa"); sync(folder, other, "bbbbbbbb")
        repo(personal).deleteOldCopies(copies(personal, kept[0]), keepOldAmounts = true, today)
        sync(folder, db, "aaaaaaaa"); sync(folder, other, "bbbbbbbb")
        assertEquals(links(db), links(other))
        assertEquals("Three repeats and the one old month with no repeat", 4, links(other).size)
        assertTrue(links(other).values.all { it.third == 5_000L })
    }

    private fun sync(folder: DriveApi, on: FinovaDatabase, device: String) {
        val store = RoomSyncStore(on, "me", ZoneId.of("America/Sao_Paulo"))
        val clock = HybridLogicalClockGenerator(device)
        store.currentLocalClock()?.let(clock::observe)
        assertEquals(SyncRunStatus.Ok, SyncSession(store, DriveSyncCloud(folder, "me", device), clock).run().status)
    }

    /** The emulator test, 2027-01-01: the first month stayed on everyone else's phone. */
    @Test fun deletingOnlyTheFirstMonthReachesTheOtherPhoneAndTheRepeatGoesOn() = runBlocking {
        val folder = Folder()
        val other = database("bbbbbbbb")
        val ids = months(personal, 1..4, repeats = true)
        sync(folder, db, "aaaaaaaa"); sync(folder, other, "bbbbbbbb")
        repo(personal).delete(ids[2], com.arthurrios.finova.domain.series.SeriesDeleteOption.ThisOnly)
        repo(personal).delete(ids[0], com.arthurrios.finova.domain.series.SeriesDeleteOption.ThisOnly)
        sync(folder, db, "aaaaaaaa"); sync(folder, other, "bbbbbbbb")
        fun slots(rows: List<com.arthurrios.finova.data.db.TransactionEntity>) = rows.map { it.budgetMonth }.sorted()
        val left = listOf(2L, 4L).map { YearMonth.from(today).plusMonths(it) }
        assertEquals(left, slots(live(personal)))
        assertEquals(left, slots(live(personal, other)))
        // It goes on from its new first month on both phones, and no deleted month comes back.
        repo(personal).materializeRecurring(today); repo(personal, other).materializeRecurring(today)
        sync(folder, db, "aaaaaaaa"); sync(folder, other, "bbbbbbbb")
        assertEquals(left, slots(live(personal)).take(2))
        assertTrue(live(personal).size > 2)
        assertEquals(slots(live(personal)), slots(live(personal)).distinct())
        assertEquals(slots(live(personal)), slots(live(personal, other)))
    }

    @Test fun aFirstMonthAnOlderVersionOnlyHidIsReallyDeletedWhereThisPersonMay() = runBlocking {
        suspend fun hide(space: DataSpace): Long = months(space, 1..3, repeats = true).first().also {
            db.recurringExclusions().add(com.arthurrios.finova.data.db.RecurringExclusionEntity(it, YearMonth.from(today).plusMonths(1)))
        }
        val mine = hide(personal)
        val own = hide(group())
        val theirs = hide(group(uid = "ana"))
        repo(personal).materializeRecurring(today)
        repo(group(generates = false)).materializeRecurring(today)
        assertTrue("not before a group's first download", live(group()).any { it.id == own })
        repo(group(all = true)).materializeRecurring(today)
        assertTrue(live(personal).none { it.id == mine })
        assertTrue(live(group()).none { it.id == own })
        assertTrue("someone else's row stays", live(group()).any { it.id == theirs })
        assertTrue(live(personal).any { it.isRecurring })
    }
}
