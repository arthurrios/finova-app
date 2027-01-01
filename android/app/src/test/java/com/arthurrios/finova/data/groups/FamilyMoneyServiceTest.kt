package com.arthurrios.finova.data.groups

import com.arthurrios.finova.data.db.DeleteAct
import com.arthurrios.finova.data.db.JdbcSupportDb
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.data.groups.FamilyMoneyService.Direction
import com.arthurrios.finova.data.groups.FamilyMoneyService.Failure
import com.arthurrios.finova.data.groups.FamilyMoneyService.RequestState
import com.arthurrios.finova.domain.groups.FamilyAccess
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.FamilyMoneyItem
import com.arthurrios.finova.domain.groups.FamilyNotes
import com.arthurrios.finova.domain.groups.FamilyPreset
import com.arthurrios.finova.domain.groups.FamilySettings
import com.arthurrios.finova.domain.groups.FamilyShared
import com.arthurrios.finova.domain.groups.GroupActivityText
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupWire
import com.arthurrios.finova.domain.groups.GroupZoneTarget
import com.arthurrios.finova.domain.sync.InMemorySyncStore
import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.time.LocalDate

/** Money between Personal and a group, on a real SQLite: one database per phone (twin of the iOS family money tests). */
class FamilyMoneyServiceTest {
    private val day = LocalDate.of(2027, 1, 5)
    private val phones = mutableListOf<Phone>()
    @After fun close() = phones.forEach { it.sql.close() }

    /** One person's phone. The group's rows and the member rows go to another phone with [give]. */
    private inner class Phone(val uid: String, var currency: String = "BRL") {
        val sql = JdbcSupportDb()
        var shares: String? = null

        init {
            phones += this
            @Suppress("UNCHECKED_CAST")
            for (e in entities) {
                val t = e["tableName"] as String
                sql.exec((e["createSql"] as String).replace("\${TABLE_NAME}", t))
            }
            SyncFieldClocks.install(sql.db, "0000000a")
        }

        val local = RoomGroupLocalSpace({ sql.db }, ::within, "0000000a", { _, _, _ -> InMemorySyncStore(uid, true, null) })
        val settings = FamilySettings(local)
        val money = FamilyMoneyService(
            uid, { sql.db }, local, ::within, { currency }, { GroupActivityText.en },
            personal = { mapOf("2027-01" to FamilyShared.Month(10, 4, 6)) }, sharedText = { _, _ -> shares },
        )

        private fun within(block: () -> Unit) {
            sql.db.beginTransaction()
            try { block(); sql.db.setTransactionSuccessful() } finally { sql.db.endTransaction() }
        }

        fun rows(inGroup: Boolean) = sql.rows(
            "SELECT title, type, amount, date FROM transactions WHERE is_deleted = 0 AND shared_group_id IS ${if (inGroup) "NOT NULL" else "NULL"} ORDER BY uuid",
        ).map { Quad(it[0] as String, it[1] as String, (it[2] as Number).toLong(), LocalDate.ofEpochDay((it[3] as Number).toLong())) }

        fun id(uuid: String) = (sql.one("SELECT id FROM transactions WHERE uuid = ?", uuid) as Number).toLong()

        /** What a sync would carry: the group's rows and everyone's notes. */
        fun give(other: Phone) {
            val columns = "uuid, title, category, type, amount, date, budget_month, is_recurring, has_installments, is_statement_overridden, is_early_payment, " +
                "is_cancellation_refund, is_statement_payment, business_day_rule, created_at, family_transfer, shared_group_id, created_by_uid, is_deleted"
            for (row in sql.rows("SELECT $columns FROM transactions WHERE shared_group_id IS NOT NULL")) {
                other.sql.exec("DELETE FROM transactions WHERE uuid = ?", listOf(row[0]))
                other.sql.exec("INSERT INTO transactions ($columns) VALUES (${row.joinToString { "?" }})", row)
            }
            settings.text(GroupWire.NOTES, uid, "G")?.let { other.settings.setText(GroupWire.NOTES, it, uid, "G") }
        }
    }

    private data class Quad(val title: String, val type: String, val amount: Long, val date: LocalDate)

    @Suppress("UNCHECKED_CAST")
    private val entities: List<Map<String, Any?>> by lazy {
        val dir = listOf("schemas", "app/schemas").map { File(it, "com.arthurrios.finova.data.db.FinovaDatabase") }.first { it.exists() }
        ((SyncJson.parse(File(dir, "16.json").readText()) as Map<String, Any?>)["database"] as Map<String, Any?>)["entities"] as List<Map<String, Any?>>
    }

    private fun phone(uid: String, preset: FamilyPreset = FamilyPreset.TEEN) = Phone(uid).apply {
        val made = FamilyGroup(id = "G", name = "Casa", ownerUid = "dad", ownerName = "Dad", createdAtMillis = 1_000)
        local.save(made.copy(members = made.members + GroupMember.create("ana", "Ana", joinedAtMillis = 2_000)), uid)
        settings.save(FamilyAccess.of(preset), "ana", "G", uid)
        local.registerZone(GroupZoneTarget.drive("G", "f", if (uid == "dad") null else "g-dad"), uid)
    }

    private fun refused(failure: Failure, work: () -> Unit) {
        try { work(); fail("not refused") } catch (e: FamilyMoneyService.MoneyException) { assertEquals(failure, e.failure) }
    }

    @Test fun fromPersonalToTheGroupWritesBothSides() {
        val ana = phone("ana")
        val link = ana.money.move(Direction.PersonalToGroup, "G", 5_000, day, "  For the rent ")
        assertEquals("For the rent", link.note)
        assertEquals(listOf(Quad("From Ana", "income", 5_000, day)), ana.rows(inGroup = true))
        assertEquals(listOf(Quad("To Casa", "expense", 5_000, day)), ana.rows(inGroup = false))
        assertEquals(link, ana.money.linkOf(ana.id(link.personalRow)))
        // A change on one side reaches the other; deleting one names the other.
        ana.money.change(link, 6_000, day.plusDays(1), null)
        assertEquals(listOf(6_000L, 6_000L), listOf(true, false).flatMap { ana.rows(it) }.map { it.amount })
        assertEquals(listOf(ana.id(link.groupRow)), ana.money.alsoDelete(listOf(ana.id(link.personalRow))))
        refused(Failure.INVALID_AMOUNT) { ana.money.move(Direction.PersonalToGroup, "G", 0, day, null) }
        ana.currency = "USD"
        refused(Failure.OTHER_CURRENCY) { ana.money.move(Direction.PersonalToGroup, "G", 1, day, null) }
    }

    @Test fun onlyWhoSeesEverythingTakesMoneyOutAndOthersAsk() {
        val ana = phone("ana")
        val dad = phone("dad")
        refused(Failure.NOT_ALLOWED) { ana.money.move(Direction.GroupTo("ana"), "G", 100, day, null) }
        val request = ana.money.ask("G", 700, day, "Lunch")
        ana.give(dad)
        val asked = dad.money.waiting("G").single() as FamilyMoneyItem.Asked
        assertEquals(request, asked.request)
        assertEquals("Ana asks for R$7.00. Open Nituva to answer.", dad.money.notices("G").single().headline)
        assertEquals("told once", emptyList<Any>(), dad.money.notices("G"))

        val link = dad.money.approve(asked)
        assertEquals(emptyList<Any>(), dad.money.waiting("G"))
        assertTrue(dad.money.isWaiting(link))
        assertEquals("their Personal waits for their yes", 0, dad.rows(inGroup = false).size)
        dad.give(ana)
        assertEquals(RequestState.SENT, ana.money.requests("G").single().second)
        val incoming = ana.money.incoming("G").single()
        assertEquals(incoming, (ana.money.takeUnseen() as FamilyMoneyItem.Incoming).transfer)
        assertNull("opened by itself only once", ana.money.takeUnseen())
        ana.money.answer(incoming, add = true)
        assertEquals(listOf(Quad("From Casa", "income", 700, day)), ana.rows(inGroup = false))
        assertEquals(emptyList<Any>(), ana.money.incoming("G"))
        ana.give(dad)
        assertFalse(dad.money.isWaiting(link))

        // The owner changes and then deletes it: her Personal follows after her next sync.
        dad.money.change(link, 900, day, "Lunch")
        dad.give(ana)
        assertFalse(ana.money.settle("G"))
        assertEquals(900L, ana.rows(inGroup = false).single().amount)
        dad.money.deleteRows(listOf(dad.id(link.groupRow)))
        dad.give(ana)
        ana.money.settle("G")
        assertEquals(0, ana.rows(inGroup = false).size)
    }

    @Test fun moneySentBackLeavesTheGroup() {
        val ana = phone("ana")
        val dad = phone("dad")
        val link = dad.money.move(Direction.GroupTo("ana"), "G", 700, day, null)
        dad.give(ana)
        ana.money.answer(ana.money.incoming("G").single(), add = false)
        ana.give(dad)
        assertTrue(dad.money.settle("G"))
        assertEquals(0, dad.rows(inGroup = true).size)
        assertFalse(dad.money.settle("G"))

        // Added first, deleted from Personal later: also given back.
        val again = dad.money.move(Direction.GroupTo("ana"), "G", 300, day, null)
        dad.give(ana)
        ana.money.answer(ana.money.incoming("G").single { it.link == again }, add = true)
        assertEquals(emptyList<Long>(), ana.money.alsoDelete(listOf(ana.id(again.personalRow))))
        assertEquals(FamilyNotes.Answer.RETURNED, ana.settings.notes("ana", "G").answers?.get(again.id))
        assertEquals(FamilyNotes.Answer.RETURNED, ana.settings.notes("ana", "G").answers?.get(link.id))
    }

    @Test fun aNoIsToldAndCanBeCancelled() {
        val ana = phone("ana")
        val dad = phone("dad")
        ana.money.notices("G")
        val request = ana.money.ask("G", 700, day, null)
        assertEquals(listOf(RequestState.WAITING), ana.money.requests("G").map { it.second })
        ana.give(dad)
        dad.money.refuse(dad.money.asked("G").single())
        assertEquals(emptyList<Any>(), dad.money.asked("G"))
        dad.give(ana)
        assertEquals(1, ana.money.notices("G").size) // news once
        assertEquals(emptyList<Any>(), ana.money.notices("G"))
        assertEquals(RequestState.REFUSED, ana.money.requests("G").single().second)
        ana.money.cancel(request, "G")
        assertEquals(emptyList<Any>(), ana.money.requests("G"))
    }

    @Test fun anAdultSharesOnlyFromTheirOwnPart() {
        val ana = phone("ana", FamilyPreset.INDEPENDENT)
        refused(Failure.NOT_ALLOWED) { ana.money.share(FamilyShared.Level.TOTALS, "G") }
        ana.local.setGroupText("G", GroupWire.PART_VIEW, "{}")
        ana.money.share(FamilyShared.Level.TOTALS, "G")
        assertEquals(6L, ana.money.shared("G").months?.get("2027-01")?.balance)
        val dad = phone("dad", FamilyPreset.INDEPENDENT)
        dad.shares = ana.settings.text(GroupWire.SHARE, "ana", "G")
        assertEquals("Ana", dad.money.sharedWithMe("G").single().first.name)
        dad.money.askToSee("ana", "G")
        assertNotNull(dad.settings.member("ana", "G")?.access?.askedToSee)
        // No longer an Independent: nothing of theirs may travel.
        ana.settings.save(FamilyAccess.of(FamilyPreset.TEEN), "ana", "G", "ana")
        ana.money.refreshShared("G")
        assertEquals(FamilyShared.Level.NOTHING to null, ana.money.shared("G").let { it.level to it.months })
    }
}
