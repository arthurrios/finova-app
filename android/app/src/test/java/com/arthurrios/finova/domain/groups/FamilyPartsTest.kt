package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId

/** What one limited person's part holds, and what comes back from it (twin of iOS `FamilyPartsTests`). */
class FamilyPartsTest {
    private val zone = ZoneId.of("America/Sao_Paulo")
    private val groupId = "G-1"
    private var counter = 1_000L
    private fun clock(device: String = DAD) = HybridLogicalClock(++counter, 0, device)
    private fun t(value: String) = SyncValue.Text(value)
    private fun n(value: Long) = SyncValue.Int(value)
    private fun b(value: Boolean) = SyncValue.Bool(value)
    private fun key(table: String, id: String) = SyncRowKey(table, id)

    private fun row(values: Map<String, SyncValue>, device: String = DAD): SyncRowState {
        val clock = clock(device)
        val all = mapOf<String, SyncValue>(SYNC_DELETED_FIELD to b(false)) + values
        return SyncRowState(all, all.mapValues { clock })
    }

    private fun expense(title: String, category: String, amount: Long, by: String, more: Map<String, SyncValue> = emptyMap()) = row(
        mapOf(
            "title" to t(title), "category" to t(category), "type" to t("expense"), "amount" to n(amount), "date" to n(1_767_200_000),
            "budget_month_date" to n(1_767_200_000), "created_by_uid" to t(by), "credit_card_uuid" to t("CARD-SECRET"), "is_recurring" to b(true),
            "parent_transaction_uuid" to t("SERIES"), "wallet_transfer_uuid" to SyncValue.Null, "settled_by_transaction_uuid" to SyncValue.Null,
        ) + more, if (by == "dad") DAD else ANA,
    )

    private fun member(uid: String) = row(
        mapOf(
            "uid" to t(uid), "name" to t(uid), "role" to t(if (uid == "dad") "owner" else "member"), "permissions" to t("SECRET-$uid"),
            "push_tokens" to t("TOKEN-$uid"), "publishes" to n(1), "device_ids" to t("[\"${if (uid == "dad") DAD else ANA}\"]"), "cloud_id" to t("cloud-$uid"),
            "photo" to t("PHOTO-$uid"), "access" to t("ACCESS-$uid"),
        ),
    )

    private val rows = mapOf(
        key("groups", groupId) to row(
            mapOf("name" to t("Family"), "currency" to t("BRL"), "owner_uid" to t("dad"), "balance_offset" to n(987_654), "notice_key" to t("NOTICE-SECRET"), "family_visibility" to t("VISIBILITY-SECRET")),
        ),
        key("group_members", "m-dad") to member("dad"), key("group_members", "m-ana") to member("ana"),
        key("transactions", "rent") to expense("Rent", "housing", 1_200, "dad"),
        key("transactions", "weekly") to expense("Weekly", "groceries", 210, "dad"),
        key("transactions", "snack") to expense("Snack", "groceries", 30, "ana"),
        key("transactions", "salary") to expense("Salary", "salary", 3_000, "dad", mapOf("type" to t("income"))),
        key("transactions", "statement") to expense("Card bill", "groceries", 900, "dad", mapOf("is_credit_card_statement" to b(true))),
        key("budgets", "b") to row(mapOf("amount" to n(5_555))), key("budget_allocations", "a") to row(mapOf("allocated_amount" to n(4_444))),
        key("wallets", "w") to row(mapOf("opening_balance_minor" to n(3_333))), key("credit_cards", "c") to row(mapOf("name" to t("CARD-NAME"))),
        key("categories", "c-housing") to row(mapOf("key" to t("housing"), "name" to t("HOUSING-NAME"), "created_by_uid" to t("dad"))),
        key("categories", "c-groceries") to row(mapOf("key" to t("groceries"), "name" to t("Market"), "created_by_uid" to t("dad"))),
    )

    private fun ana(change: (FamilyAccess) -> FamilyAccess = { it }) =
        FamilyPerson("ana", "Ana", access = change(FamilyAccess.of(FamilyPreset.TEEN).withShare(FamilyShare.OwnLimit(200), "groceries")))
    private val open = ana { it.withOthersExpenses(true) }

    private fun part(
        person: FamilyPerson, rows: Map<SyncRowKey, SyncRowState> = this.rows, mirror: Map<SyncRowKey, SyncRowState> = emptyMap(),
        visibility: Map<String, Map<String, Boolean>> = emptyMap(), view: String = "{}",
    ) = FamilyParts.project(rows, person, visibility, view, mirror, zone) { clock() }

    private fun ids(part: Map<SyncRowKey, SyncRowState>, table: String) = part.keys.filter { it.table == table }.map { it.id }.toSet()

    @Test fun aPartHoldsOnlyTheirOwnExpensesAndNoSecret() {
        val result = part(ana())
        assertEquals(setOf("snack"), ids(result, "transactions"))
        assertEquals(setOf("c-groceries"), ids(result, "categories"))
        assertEquals(setOf("groups", "group_members", "transactions", "categories"), result.keys.map { it.table }.toSet())
        val all = result.values.flatMap { it.values.values }.joinToString(" ")
        for (secret in listOf("987654", "5555", "4444", "3333", "1200", "210", "3000", "900", "CARD-SECRET", "CARD-NAME", "HOUSING-NAME", "NOTICE-SECRET",
            "VISIBILITY-SECRET", "TOKEN-dad", "SECRET-dad", "ACCESS-dad", "cloud-dad")) assertFalse(secret, all.contains(secret))
        assertTrue(all.contains("PHOTO-dad") && all.contains("ACCESS-ana"))
    }

    @Test fun othersExpensesLoseTheirLinksAndKeepTheirClocks() {
        val result = part(open)
        assertEquals(setOf("snack", "weekly"), ids(result, "transactions"))
        val weekly = result.getValue(key("transactions", "weekly"))
        assertEquals(listOf(t("Weekly"), SyncValue.Null, b(false)), listOf("title", "credit_card_uuid", "is_recurring").map { weekly.values[it] })
        assertEquals(rows.getValue(key("transactions", "weekly")).clocks, weekly.clocks)
        val snack = result.getValue(key("transactions", "snack"))
        assertEquals(listOf(b(true), SyncValue.Null), listOf("is_recurring", "credit_card_uuid").map { snack.values[it] })
    }

    @Test fun oneExpenseCanBeShownOrHiddenAlone() {
        assertEquals(setOf("snack", "rent"), ids(part(ana(), visibility = mapOf("rent" to mapOf("ana" to true))), "transactions"))
        assertEquals(setOf("snack"), ids(part(open, visibility = mapOf("weekly" to mapOf("ana" to false))), "transactions"))
        assertTrue(part(FamilyPerson("ana", "")).isEmpty())
    }

    /** Two groups that differ only in hidden rows must give the same part, whatever was changed. */
    @Test fun hiddenChangesDoNotChangeThePart() {
        val other = rows + (key("transactions", "rent") to expense("New rent", "housing", 9_999, "dad")) +
            (key("transactions", "more") to expense("More", "housing", 1, "dad")) - key("budgets", "b")
        val first = part(ana())
        assertEquals(first, part(ana(), other, mirror = first))
    }

    @Test fun workedOutAmountsGetANewClockOnlyWhenTheyChange() {
        fun clockOf(part: Map<SyncRowKey, SyncRowState>) = part.getValue(key("groups", groupId)).clocks["part_view"]
        val first = part(ana(), view = "one")
        assertEquals(clockOf(first), clockOf(part(ana(), mirror = first, view = "one")))
        assertNotEquals(clockOf(first), clockOf(part(ana(), mirror = first, view = "two")))
    }

    @Test fun sendsOnlyNewsAndTakesOutWhatIsHiddenOrDeleted() {
        val first = part(open)
        val all = FamilyParts.changes(emptyMap(), first) { it in rows }
        assertEquals(first.size, all.send.size)
        assertEquals("groups", all.send.first().table)
        assertTrue(FamilyParts.changes(first, part(open, mirror = first)) { it in rows }.isEmpty)
        val closed = FamilyParts.changes(first, part(ana(), mirror = first)) { it in rows }
        assertEquals(listOf(key("transactions", "weekly")), closed.remove)
        assertTrue(closed.send.isEmpty())

        val mirror = part(ana()) + (key("transactions", "waiting") to expense("Waiting", "groceries", 5, "ana"))
        assertTrue("a row the group does not know stays", FamilyParts.changes(mirror, part(ana(), mirror = mirror)) { it in rows }.isEmpty)
        val snack = key("transactions", "snack")
        val deleted = rows + (snack to rows.getValue(snack).let { it.copy(values = it.values + (SYNC_DELETED_FIELD to b(true))) })
        assertEquals(listOf(snack), FamilyParts.changes(mirror, part(ana(), deleted, mirror)) { it in rows }.remove)
    }

    // What comes back

    private fun accepted(table: String, id: String, values: Map<String, SyncValue>, person: FamilyPerson, local: SyncRowState?): SyncChange? {
        val now = clock(ANA)
        val inbound = FamilyParts.inbound(SyncChange(table, id, values, values.mapValues { now }, 1, savedBy = "cloud-ana"), "m-ana", local, person.access) ?: return null
        val made = FamilyGroup(id = groupId, name = "Family", ownerUid = "dad", ownerName = "Dad", createdAtMillis = 1)
        val group = made.copy(
            members = listOf(
                made.members[0].copy(deviceIds = setOf(DAD)),
                GroupMember.create(uid = "ana", name = "Ana", permissions = person.access!!.permissions, joinedAtMillis = 2, deviceIds = setOf(ANA), cloudId = "cloud-ana"),
            ),
        )
        return GroupChangeGuard.check(inbound, local, group, "cloud-ana").accepted
    }

    @Test fun theirExpensesReachTheGroupAndOthersOnlyWhenAllowed() {
        val new = expense("Juice", "groceries", 8, "ana").values
        assertEquals(t("Juice"), accepted("transactions", "juice", new, ana(), null)?.values?.get("title"))
        assertNull(accepted("transactions", "juice", new, ana { it.withAdd(false) }, null)?.values?.get("title"))
        val weekly = rows[key("transactions", "weekly")]
        assertNull(accepted("transactions", "weekly", mapOf("amount" to n(1)), ana(), weekly))
        assertNotNull(accepted("transactions", "weekly", mapOf("amount" to n(1)), ana { it.withEdits(FamilyEditScope.ALL) }, weekly))
    }

    @Test fun theyNeverChangeTheirOwnLimitsOrTheGroup() {
        val person = ana { it.withEdits(FamilyEditScope.ALL) }
        val mine = rows[key("group_members", "m-ana")]
        for (field in listOf("access", "permissions", "place", "role", "push_tokens", "cloud_id")) assertNull(field, accepted("group_members", "m-ana", mapOf(field to t("x")), person, mine))
        assertNotNull(accepted("group_members", "m-ana", mapOf("photo" to t("new")), person, mine))
        assertNull(accepted("group_members", "m-dad", mapOf("name" to t("x")), person, rows[key("group_members", "m-dad")]))
        assertNull(accepted("groups", groupId, mapOf("part_view" to t("x")), person, rows[key("groups", groupId)]))
        for (table in listOf("budgets", "budget_allocations", "credit_cards", "wallets")) assertNull(table, accepted(table, "new", mapOf("amount" to n(1)), person, null))
        val take = FamilyTransferLink("T", groupId, to = "ana").text
        assertNull("only who sees everything takes money out", accepted("transactions", "t", expense("Out", "transfer", 5, "ana", mapOf("family_transfer" to t(take))).values, person, null))
    }

    /** The emptied fields carry the group's clocks, so sending them back changes nothing. */
    @Test fun emptiedFieldsNeverComeBack() {
        val weekly = key("transactions", "weekly")
        val sent = part(open).getValue(weekly)
        assertNull(FamilyParts.inbound(SyncChange(weekly.table, weekly.id, sent.values, sent.clocks, 1), "m-ana", rows[weekly], null))
    }

    @Test fun zoneNames() {
        val name = FamilyParts.zoneName("AB-12", "ana")
        assertEquals("AB-12", FamilyParts.groupId(name))
        assertNotEquals(name, FamilyParts.zoneName("AB-12", "leo"))
        assertNull(FamilyParts.groupId("Group-AB-12"))
        assertEquals(FamilyPlace("z", "u"), FamilyPlace.read(FamilyPlace("z", "u").text))
    }

    @Test fun workedOutAmountsSayNoMoreThanTheChoices() {
        fun entry(id: String, key: String?, amount: Long, by: String) = FamilyEntry(id, id, key, amount, authorId = by, date = LocalDate.of(2027, 1, 2))
        val snack = entry("snack", "groceries", 30, "ana")
        val ledger = FamilyLedger(
            777_777, 888_888, listOf(FamilyAllocation("groceries", "Market", 1_001), FamilyAllocation("savings", "Savings", 503), FamilyAllocation("housing", "Housing", 1_207)),
            listOf(snack, entry("weekly", "groceries", 211, "dad"), entry("saved", "savings", 203, "dad")), listOf(777_777),
        )
        val person = ana { it.withShare(FamilyShare.Progress, "savings") }
        val text = FamilyPartView.make(person, mapOf("2027-01" to ledger)).text(zone)
        for (secret in listOf("777777", "888888", "1001", "503", "1207", "211", "203", "housing", "Market", "weekly")) assertFalse(secret, text.contains(secret))
        val january = YearMonth.of(2027, 1)
        val read = FamilyPartView.read(text, zone).view(january, person, listOf(snack)) { it.uppercase() }
        assertEquals(listOf(FamilyMemberView.Limit("groceries", "GROCERIES", 200, 30)), read.limits)
        assertEquals(listOf(FamilyMemberView.Progress("savings", "SAVINGS", 40)), read.progress)
        assertNull(read.balance)
        // A new limit counts at once, before the owner's phone works the month out again.
        val raised = person.copy(access = person.access!!.withShare(FamilyShare.OwnLimit(500), "groceries"))
        assertEquals(500L, FamilyPartView.read(text, zone).view(january, raised, emptyList()) { it }.limits.first().limit)
    }

    private companion object { const val DAD = "0000000d"; const val ANA = "0000000a" }
}
