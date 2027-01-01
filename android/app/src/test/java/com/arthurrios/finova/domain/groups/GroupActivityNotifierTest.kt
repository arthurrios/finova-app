package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of iOS `GroupActivityNotifierTests.swift`. The iOS tests that run two real databases through
 * `GroupSyncController` have pure twins here (named after them) that feed the same run straight to
 * [GroupActivityNotifier.notices]; the text is checked in English (as the iOS test bundle runs) and
 * in Portuguese.
 */
class GroupActivityNotifierTest {
    private val a = "acct-a"
    private val b = "acct-b"
    private val c = "acct-c"
    private val g1 = "group-activity"
    private val en = GroupActivityText.en
    private val pt = GroupActivityText.ptBR

    private fun text(s: String) = SyncValue.Text(s)
    private fun int(i: Long) = SyncValue.Int(i)
    private fun bool(v: Boolean) = SyncValue.Bool(v)

    private fun casa(withC: Boolean = false): FamilyGroup {
        val base = FamilyGroup(id = g1, name = "Casa", ownerUid = a, ownerName = "Ana")
        return base.copy(members = base.members + GroupMember.create(b, "Bruno") +
            (if (withC) listOf(GroupMember.create(c, "Carla")) else emptyList()))
    }

    private val amount50: String get() = en.money(5000, "BRL")

    private data class Row(val key: SyncRowKey, val maker: String, val before: SyncRowState?, val after: SyncRowState)

    private fun run(rows: List<Row>, account: String = a, firstPull: Boolean = false) = GroupRunChanges(
        groupId = g1, account = account, changed = rows.map { it.key }.toSet(),
        makers = rows.associate { it.key to it.maker }, wasFirstPull = firstPull,
        before = rows.associate { it.key to it.before }, after = rows.associate { it.key to it.after },
    )

    private fun tx(id: String, title: String, amount: Long = 5000, maker: String = b, before: SyncRowState? = null, deleted: Boolean = false): Row {
        val values = mutableMapOf<String, SyncValue>("title" to text(title), "amount" to int(amount), GroupWire.CREATED_BY to text(b))
        if (deleted) values["_deleted"] = bool(true)
        return Row(SyncRowKey("transactions", id), maker, before, SyncRowState(values))
    }

    // ---- The app's own follow-up writes (iOS d7817168; Arthur 2026-12-17: 69 "Julia edited" lines)

    private fun usd(amount: Long, rate: Long, typed: Long = 325000) = SyncRowState(mapOf(
        "title" to text("Chargeblast"), "amount" to int(amount), "fx_currency" to text("USD"),
        "fx_amount" to int(typed), "fx_rate_micros" to int(rate), GroupWire.CREATED_BY to text(b)))

    @Test fun aRateMoveIsNotNewsButATypedAmountIs() {
        val before = usd(1_700_000, 5_230_000)
        val moved = Row(SyncRowKey("transactions", "t1"), b, before, usd(1_760_000, 5_415_000))
        assertTrue(GroupActivityNotifier.notices(run(listOf(moved)), casa(), en).isEmpty())
        val typed = Row(SyncRowKey("transactions", "t1"), b, before, usd(1_895_250, 5_415_000, typed = 350000))
        assertEquals(1, GroupActivityNotifier.notices(run(listOf(typed)), casa(), en).size)
        val final = SyncRowState(before.values + ("fx_is_received" to SyncValue.Bool(true)))
        assertFalse("a second final value is an edit", GroupActivityNotifier.onlyRateMoved(
            final, SyncRowState(final.values + ("amount" to int(1_800_000)))))
        assertFalse("a BRL row's amount is news", GroupActivityNotifier.onlyRateMoved(
            SyncRowState(mapOf("amount" to int(1))), SyncRowState(mapOf("amount" to int(2)))))
    }

    @Test fun aSplitLegsAmountIsNotNewsButAPlainTransferAndAnAddedPartAre() {
        val lookup = GroupActivityNotifier.RowLookup { table, column, value ->
            if (table != "WalletEntries" || column != "transfer_uuid") null
            else mapOf("split_of_transaction_id" to (if (value == "t-split") "income-uuid" else null))
        }
        fun leg(id: String, transfer: String, amount: Long) = SyncRowState(mapOf(
            "title" to text("To BTG Internacional"), "amount" to int(amount),
            "wallet_transfer_uuid" to text(transfer), GroupWire.CREATED_BY to text(b)))
        val split = Row(SyncRowKey("transactions", "l1"), b, leg("l1", "t-split", 277025), leg("l1", "t-split", 280293))
        assertTrue(GroupActivityNotifier.notices(run(listOf(split)), casa(), en, lookup).isEmpty())
        val plain = Row(SyncRowKey("transactions", "l2"), b, leg("l2", "t-plain", 100000), leg("l2", "t-plain", 120000))
        assertEquals(1, GroupActivityNotifier.notices(run(listOf(plain)), casa(), en, lookup).size)
        val added = Row(SyncRowKey("transactions", "l3"), b, null, leg("l3", "t-split", 277025))
        assertEquals("an added part is still news", 1,
            GroupActivityNotifier.notices(run(listOf(added)), casa(), en, lookup).size)
    }

    // ---- Twins of the iOS database tests

    @Test fun otherMembersAddGivesOneNoticeWithTheFullText() {
        val notices = GroupActivityNotifier.notices(run(listOf(tx("t1", "Groceries"))), casa(), en)
        assertEquals(1, notices.size)
        val notice = notices[0]
        assertEquals(g1, notice.groupId)
        assertEquals(b, notice.memberUid)
        assertEquals("Bruno added Groceries, $amount50 in Casa", notice.body)
        assertEquals(en.format("groups.activity.transaction.added", "Bruno", "Groceries", amount50, "Casa"), notice.body)
        assertFalse("the key resolves to text", notice.body.contains("groups.activity"))
    }

    @Test fun theMakersLanguageWordsTheNotice() {
        val notices = GroupActivityNotifier.notices(run(listOf(tx("t1", "Mercado"))), casa(), pt)
        assertEquals("Bruno adicionou Mercado, ${pt.money(5000, "BRL")} em Casa", notices.single().body)
        assertTrue(pt.money(5000, "BRL").startsWith("R$"))
        assertEquals(pt, GroupActivityText.forLanguage("pt-PT"))
        assertEquals(en, GroupActivityText.forLanguage("fr"))
    }

    @Test fun rowsTheEncryptedNoticeShowedGiveNoSecondNotice() {
        val shown = tx("t-shown", "Groceries")
        val other = tx("t-other", "Pharmacy")
        val trimmed = GroupActivityNotifier.withoutShown(run(listOf(shown, other)), setOf("transactions|t-shown"))
        assertEquals(setOf(other.key), trimmed.changed)
        assertEquals(setOf(other.key), trimmed.before.keys + trimmed.after.keys + trimmed.makers.keys)
        val notice = GroupActivityNotifier.notices(trimmed, casa(), en).single()
        assertTrue(notice.body, notice.body.contains("Pharmacy"))
        assertFalse("already shown by the extension", notice.body.contains("Groceries"))
    }

    @Test fun allRowsShownGivesNoNotice() {
        val trimmed = GroupActivityNotifier.withoutShown(run(listOf(tx("t1", "Groceries"))), setOf("transactions|t1"))
        assertTrue(trimmed.changed.isEmpty())
        assertTrue(GroupActivityNotifier.notices(trimmed, casa(), en).isEmpty())
    }

    @Test fun aMembersWalletExpenseTellsTheOthers() {
        val entry = Row(SyncRowKey("wallet_entries", "e-hotel"), b, null, SyncRowState(mapOf(
            "wallet_uuid" to text("w-trip"), "kind" to text("expense"), "amount_minor" to int(1000), "date" to int(0),
        )))
        val lookup = GroupActivityNotifier.RowLookup { table, column, value ->
            if (table == "Wallets" && column == "uuid" && value == "w-trip") mapOf("name" to "Viagem", "currency" to "USD") else null
        }
        val notices = GroupActivityNotifier.notices(run(listOf(entry)), casa(), en, lookup)
        assertEquals(listOf(en.format("groups.activity.entry.added", "Bruno", en["groups.activity.anExpense"], en.money(1000, "USD"), "Viagem", "Casa")),
            notices.map { it.body })
        assertEquals("Bruno added an expense, ${en.money(1000, "USD")} to the wallet Viagem in Casa", notices[0].body)
    }

    /** Between two wallets there is no main row: the sender's entry tells it. With one, the main row does. */
    @Test fun aTransferBetweenWalletsIsToldOnce() {
        fun leg(id: String, kind: String, wallet: String) = Row(SyncRowKey("wallet_entries", id), b, null, SyncRowState(mapOf(
            "wallet_uuid" to text(wallet), "kind" to text(kind), "amount_minor" to int(1000), "date" to int(0), "transfer_uuid" to text("t"),
        )))
        val legs = listOf(leg("e-out", "transfer_out", "w-1"), leg("e-in", "transfer_in", "w-2"))
        fun lookup(hasMain: Boolean) = GroupActivityNotifier.RowLookup { table, column, value ->
            when {
                table == "Wallets" && column == "uuid" -> mapOf("name" to value, "currency" to "BRL")
                table == "Transactions" && column == "wallet_transfer_uuid" && hasMain -> mapOf("uuid" to "m")
                else -> null
            }
        }
        assertEquals(listOf("Bruno added a transfer, ${en.money(1000, "BRL")} to the wallet w-1 in Casa"), GroupActivityNotifier.notices(run(legs), casa(), en, lookup(false)).map { it.body })
        assertTrue(GroupActivityNotifier.notices(run(legs), casa(), en, lookup(true)).isEmpty())
    }

    @Test fun aBudgetSaysWhoseItIsInItsOwnMoney() {
        fun budget(key: String) = Row(SyncRowKey("currency_budgets", "b"), b, null, SyncRowState(mapOf(
            "currency" to text(key), "amount" to int(5000), "month_date" to int(1_767_225_600))))
        val lookup = GroupActivityNotifier.RowLookup { table, _, value -> if (table == "Wallets" && value == "w") mapOf("name" to "Nubank", "currency" to "USD") else null }
        fun body(key: String) = GroupActivityNotifier.notices(run(listOf(budget(key))), casa(), en, lookup).single().body
        assertTrue(body("all"), body("all").contains("All wallets") && body("all").contains(en.money(5000, "BRL")))
        assertTrue(body("wallet:w"), body("wallet:w").contains("Nubank") && body("wallet:w").contains(en.money(5000, "USD")))
        // A person's own view is nobody else's news.
        assertTrue(GroupActivityNotifier.notices(run(listOf(budget("view:v"))), casa(), en, lookup).isEmpty())
    }

    /** Test row 22: each person hears of the other's change of one row; the maker is per run. */
    @Test fun bothEditOneRowAndEachIsTold() {
        val before = SyncRowState(mapOf("title" to text("Groceries"), "amount" to int(5000)))
        val onA = run(listOf(Row(SyncRowKey("transactions", "t1"), b, before, SyncRowState(before.values + ("title" to text("Market"))))), account = a)
        val onB = run(listOf(Row(SyncRowKey("transactions", "t1"), a, before, SyncRowState(before.values + ("amount" to int(7000))))), account = b)
        assertEquals(listOf(b), GroupActivityNotifier.notices(onA, casa(), en).map { it.memberUid })
        assertEquals(listOf(a), GroupActivityNotifier.notices(onB, casa(), en).map { it.memberUid })
    }

    @Test fun editAndDeleteAreWordedAsSuch() {
        val before = tx("t1", "Groceries").after
        val edited = tx("t1", "Market", before = before)
        assertEquals(listOf(en.format("groups.activity.transaction.edited", "Bruno", "Market", amount50, "Casa")),
            GroupActivityNotifier.notices(run(listOf(edited)), casa(), en).map { it.body })
        val deleted = tx("t1", "Market", before = edited.after, deleted = true)
        assertEquals(listOf(en.format("groups.activity.transaction.deleted", "Bruno", "Market", amount50, "Casa")),
            GroupActivityNotifier.notices(run(listOf(deleted)), casa(), en).map { it.body })
    }

    @Test fun ownChangeFromMyOtherPhoneGivesNoNotice() {
        val rent = tx("t1", "Rent", maker = a)
        assertTrue(GroupActivityNotifier.notices(run(listOf(rent), account = a), casa(), en).isEmpty())
        // Other members still hear about it.
        assertEquals(listOf(a), GroupActivityNotifier.notices(run(listOf(rent), account = b), casa(), en).map { it.memberUid })
    }

    @Test fun sixChangesByOnePersonGiveOneSummary() {
        val rows = (1..6).map { tx("t$it", "Item $it") }
        val notices = GroupActivityNotifier.notices(run(rows), casa(), en)
        assertEquals(1, notices.size)
        assertEquals(en.format("groups.activity.summary", "Bruno", "6", "Casa"), notices[0].body)
        assertEquals("Bruno made 6 changes in Casa", notices[0].body)
        assertEquals("Bruno made 6 changes", notices[0].headline)
        assertEquals("Casa", notices[0].groupName)
        assertEquals("6 added", notices[0].stack[0])
        assertTrue(notices[0].stack[1], notices[0].stack[1].endsWith(" · and 3 more"))
        assertEquals("a header and each change once", 7, notices[0].details.size)
        assertEquals(GroupNoticeLine("h", "ADDED (6)"), notices[0].details[0])
        assertTrue(notices[0].details.contains(GroupNoticeLine("a", "Item 3, $amount50", "transactions|t3")))
    }

    @Test fun twoMembersGiveOneNoticeEach() {
        val rows = listOf(tx("t1", "Groceries"), tx("t2", "Gas", maker = c), tx("t3", "Pharmacy", maker = c))
        val notices = GroupActivityNotifier.notices(run(rows), casa(withC = true), en)
        assertEquals(2, notices.size)
        assertEquals(setOf(b, c), notices.map { it.memberUid }.toSet())
        val bodies = notices.map { it.body }.toSet()
        assertTrue(bodies.contains(en.format("groups.activity.transaction.added", "Bruno", "Groceries", amount50, "Casa")))
        assertTrue(bodies.contains(en.format("groups.activity.summary", "Carla", "2", "Casa")))
    }

    @Test fun switchOffGivesNoNotice() {
        assertTrue("default ON", GroupActivityNotifier.isEnabled(null))
        assertFalse(GroupActivityNotifier.isEnabled(false))
        assertEquals("groups.activity.enabled:$a:$g1", GroupActivityNotifier.enabledKey(g1, a))
        assertTrue("the switch is per login", GroupActivityNotifier.enabledKey(g1, a) != GroupActivityNotifier.enabledKey(g1, b))
    }

    @Test fun firstPullGivesNoNotice() {
        val rows = (1..5).map { tx("t$it", "Row $it", maker = a) }
        assertTrue(GroupActivityNotifier.notices(run(rows, account = b, firstPull = true), casa(), en).isEmpty())
    }

    // ---- Pure iOS tests

    @Test fun joinAndLeaveAreOneLineEach() {
        val group = FamilyGroup(id = g1, name = "Casa", ownerUid = a, ownerName = "Ana")
        val key = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(g1, b))
        val joined = SyncRowState(mapOf(GroupWire.UID to text(b), "name" to text("Bruno"), GroupWire.IS_REMOVED to bool(false)))
        val left = SyncRowState(joined.values + (GroupWire.IS_REMOVED to bool(true)))

        val join = GroupRunChanges(g1, a, setOf(key), mapOf(key to b), false, mapOf(key to null), mapOf(key to joined))
        assertEquals(listOf(en.format("groups.activity.member.joined", "Bruno", "Casa")), GroupActivityNotifier.notices(join, group, en).map { it.body })
        assertEquals("Bruno joined Casa", GroupActivityNotifier.notices(join, group, en)[0].body)

        val leave = GroupRunChanges(g1, a, setOf(key), mapOf(key to b), false, mapOf(key to joined), mapOf(key to left))
        assertEquals(listOf(en.format("groups.activity.member.left", "Bruno", "Casa")), GroupActivityNotifier.notices(leave, group, en).map { it.body })

        val removed = GroupRunChanges(g1, c, setOf(key), mapOf(key to a), false, mapOf(key to joined), mapOf(key to left))
        assertEquals(listOf("Bruno was removed from Casa"), GroupActivityNotifier.notices(removed, group, en).map { it.body })

        // About me: nothing.
        val me = GroupRunChanges(g1, b, setOf(key), mapOf(key to a), false, mapOf(key to null), mapOf(key to joined))
        assertTrue(GroupActivityNotifier.notices(me, group, en).isEmpty())
    }

    @Test fun generatedRecurringMonthsAreNotNews() {
        val group = FamilyGroup(id = g1, name = "Casa", ownerUid = a, ownerName = "Ana")
        val month = SyncRowKey("transactions", "month-1")
        val row = SyncRowState(mapOf("title" to text("Rent"), "amount" to int(100_000), "parent_transaction_uuid" to text("series-1")))
        val run = GroupRunChanges(g1, a, setOf(month), mapOf(month to b), false, mapOf(month to null), mapOf(month to row))
        assertTrue(GroupActivityNotifier.notices(run, group, en).isEmpty())
    }

    // 2026-12-14: a repeating transaction made 37 rows and the iPad listed "added Recurring test" 37 times.
    private fun seriesRun(rows: List<Triple<String, SyncRowState?, SyncRowState>>) =
        run(rows.map { (id, old, new) -> Row(SyncRowKey("transactions", id), b, old, new) })

    private fun month(i: Long, parent: String?, amount: Long = 15_000, title: String = "Recurring test"): SyncRowState {
        val values = mutableMapOf<String, SyncValue>("title" to text(title), "amount" to int(amount), "series_period" to int(i))
        if (parent != null) values["parent_transaction_uuid"] = text(parent)
        return SyncRowState(values)
    }

    @Test fun aNewRepeatingSeriesIsOneLine() {
        val head = SyncRowState(month(0, "head").values + ("is_recurring" to bool(true)))
        val rows = listOf(Triple("head", null, head)) + (1L..36L).map { Triple("m$it", null as SyncRowState?, month(it, "head")) }
        val notices = GroupActivityNotifier.notices(seriesRun(rows), casa(), en)
        assertEquals(1, notices.size)
        assertTrue("one change, so no sublist", notices[0].details.isEmpty())
        assertEquals(en.format("groups.activity.recurring.added", "Bruno", "Recurring test", en.money(15_000, "BRL"), "Casa"), notices[0].body)
        assertEquals("Bruno added Recurring test, ${en.money(15_000, "BRL")} every month, in Casa", notices[0].body)
    }

    @Test fun monthsWithoutTheLinkFromAnOlderBuildAreStillOneLine() {
        val head = SyncRowState(month(0, null).values + ("is_recurring" to bool(true)))
        val rows = listOf(Triple("head", null, head)) + (1L..36L).map { Triple("m$it", null as SyncRowState?, month(it, null)) }
        val notices = GroupActivityNotifier.notices(seriesRun(rows), casa(), en)
        assertEquals(1, notices.size)
        assertTrue(notices[0].details.isEmpty())
    }

    @Test fun newInstallmentsAreOneLineWithTheTotal() {
        val parent = SyncRowState(mapOf("title" to text("TV - Installment Parent"), "amount" to int(0),
            "has_installments" to bool(true), "original_amount" to int(120_000), "total_installments" to int(12)))
        val rows = listOf(Triple("p", null, parent)) + (1L..12L).map { n ->
            Triple("i$n", null as SyncRowState?, SyncRowState(mapOf(
                "title" to text("TV"), "amount" to int(10_000), "parent_transaction_uuid" to text("p"),
                "installment_number" to int(n), "total_installments" to int(12))))
        }
        val notices = GroupActivityNotifier.notices(seriesRun(rows), casa(), en)
        assertEquals(1, notices.size)
        assertEquals(en.format("groups.activity.installments.added", "Bruno", "TV", en.money(120_000, "BRL"), "12", "Casa"), notices[0].body)
    }

    @Test fun editingMonthsFromHereOnIsOneLineAndOtherChangesStayApart() {
        val rows = (5L..12L).map { Triple("m$it", month(it, "head") as SyncRowState?, month(it, "head", amount = 20_000)) } +
            Triple("rent", null, SyncRowState(mapOf("title" to text("Rent"), "amount" to int(100_000))))
        val notices = GroupActivityNotifier.notices(seriesRun(rows), casa(), en)
        assertEquals(1, notices.size)
        assertEquals("the series edit and the one-time add", "1 edited · 1 added", notices[0].stack[0])
        assertEquals(
            listOf("EDITED (1)", "Recurring test (repeating, 8 months), ${en.money(20_000, "BRL")}", "ADDED (1)", "Rent, ${en.money(100_000, "BRL")}"),
            notices[0].details.map { it.x },
        )
    }

    // ---- Android only: the other sentences, so every table's text is pinned

    @Test fun budgetsAllocationsCardsAndStatementsAreWorded() {
        val anchor = 1_796_094_000L // 2026-12-01 00:00 in Sao Paulo (an iOS month anchor)
        val rows = listOf(
            Row(SyncRowKey("budgets", "b1"), b, null, SyncRowState(mapOf("month_date" to int(anchor), "amount" to int(300_000)))),
            Row(SyncRowKey("budget_allocations", "a1"), b, null, SyncRowState(mapOf("category_key" to text("market"), "allocated_amount" to int(-20_000)))),
            Row(SyncRowKey("credit_cards", "c1"), b, null, SyncRowState(mapOf("name" to text("Nubank")))),
            Row(SyncRowKey("credit_card_statements", "s1"), b, SyncRowState(mapOf("credit_card_uuid" to text("c1"), "is_paid" to bool(false))),
                SyncRowState(mapOf("credit_card_uuid" to text("c1"), "is_paid" to bool(true)))),
            Row(SyncRowKey("credit_card_statements", "s2"), b, null, SyncRowState(mapOf("credit_card_uuid" to text("c1")))),
        )
        val lookup = GroupActivityNotifier.RowLookup { table, _, value -> if (table == "CreditCards" && value == "c1") mapOf("name" to "Nubank") else null }
        // Each row alone gives its sentence (several stack into one alert).
        fun sentence(row: Row, t: GroupActivityText) = GroupActivityNotifier.notices(run(listOf(row)), casa(), t, lookup).single().body
        assertEquals(
            listOf(
                "Bruno set the December 2026 budget to ${en.money(300_000, "BRL")} in Casa",
                "Bruno set the Market category budget to ${en.money(20_000, "BRL")} in Casa",
                "Bruno added the card Nubank in Casa",
                "Bruno paid the Nubank statement in Casa",
            ),
            rows.dropLast(1).map { sentence(it, en) },
        )
        assertEquals("Bruno definiu o orçamento da categoria Mercado para ${pt.money(20_000, "BRL")} em Casa", sentence(rows[1], pt))
        assertEquals("Bruno definiu o orçamento de dezembro de 2026 para ${pt.money(300_000, "BRL")} em Casa", sentence(rows[0], pt))
        // Together: one stacked alert whose examples name each thing.
        val stacked = GroupActivityNotifier.notices(run(rows), casa(), en, lookup).single()
        assertEquals("1 edited · 3 added", stacked.stack[0])
        assertEquals(
            listOf("EDITED (1)", "Nubank statement", "ADDED (3)", "Market, ${en.money(20_000, "BRL")}",
                "Budget for December 2026, ${en.money(300_000, "BRL")}", "Nubank"),
            stacked.details.map { it.x },
        )
    }

    @Test fun unknownNamesFallBackToSomeoneAndAThing() {
        val stranger = Row(SyncRowKey("credit_cards", "c1"), "uid-gone", null, SyncRowState(mapOf("name" to text(""))))
        assertEquals("Someone added the card a card in Casa", GroupActivityNotifier.notices(run(listOf(stranger)), casa(), en).single().body)
        assertEquals("Alguém adicionou o cartão um cartão em Casa", GroupActivityNotifier.notices(run(listOf(stranger)), casa(), pt).single().body)
    }

    @Test fun goneAndAddressRequestNotices() {
        assertEquals("You no longer have access to Casa. The owner deleted the group or removed you.",
            GroupActivityNotifier.groupGone(g1, "Casa", a, en).body)
        assertEquals("Bruno pediu alertas do grupo em um celular. Abra o grupo para conferir o código.",
            GroupActivityNotifier.addressRequest(g1, b, "Bruno", pt).body)
    }

    @Test fun aLocaleOverrideChangesOnlyTheAmountFormat() {
        val enBrazil = GroupActivityText.forLanguage("en", Locale.forLanguageTag("en-BR"))
        assertEquals(en["groups.activity.summary"], enBrazil["groups.activity.summary"])
        assertEquals("en", enBrazil.language)
    }
}
