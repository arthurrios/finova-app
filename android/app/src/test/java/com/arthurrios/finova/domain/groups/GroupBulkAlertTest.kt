package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Bulk changes read as one thing per act (Arthur 2026-12-18, "Rios Family" 08:18-08:19: a repeating
 * edit "this and future" became "made 12 changes" with 12 identical "Investments, R$ 19.000,00" lines).
 * Each run here has the row shape the real edit, delete or import path writes (iOS twin:
 * `GroupBulkAlertTests` in GroupActivityNotifierTests.swift).
 */
class GroupBulkAlertTest {
    private val maker = "uid-arthur"
    private val me = "uid-julia"
    private val t0 = 1_797_000_000L
    private val en = GroupActivityText.en

    private val group: FamilyGroup
        get() {
            val base = FamilyGroup(id = "g-rios", name = "Rios Family", ownerUid = me, ownerName = "Julia")
            return base.copy(members = base.members + GroupMember.create(maker, "Arthur Rios"))
        }

    private data class Change(
        val id: String,
        val before: Map<String, SyncValue>?,
        val after: Map<String, SyncValue>?,
        val table: String = "transactions",
        val maker: String = "uid-arthur",
    )

    private fun clocks(values: Map<String, SyncValue>, time: Long) =
        values.mapValues { HybridLogicalClock(time * 1000, 0, "0000000b") }

    private fun run(changes: List<Change>): GroupRunChanges {
        val keys = changes.map { SyncRowKey(it.table, it.id) }
        return GroupRunChanges(
            groupId = "g-rios", account = me, changed = keys.toSet(),
            makers = changes.associate { SyncRowKey(it.table, it.id) to it.maker }, wasFirstPull = false,
            before = changes.associate { c -> SyncRowKey(c.table, c.id) to c.before?.let { SyncRowState(it, clocks(it, t0 - 600)) } },
            after = changes.associate { c ->
                val now = c.after ?: ((c.before ?: emptyMap()) + (SYNC_DELETED_FIELD to SyncValue.Bool(true)))
                SyncRowKey(c.table, c.id) to SyncRowState(now, clocks(now, t0))
            },
        )
    }

    private fun t(s: String) = SyncValue.Text(s)
    private fun i(v: Long) = SyncValue.Int(v)
    private fun yes() = SyncValue.Bool(true)
    private fun no() = SyncValue.Bool(false)

    /** One month of a repeating transaction as the app keeps it. */
    private fun month(
        n: Int, title: String = "Investments", amount: Long = 1_900_000, parent: String? = "head",
        recurring: Boolean? = null,
    ): Map<String, SyncValue> = buildMap {
        put("title", t(title)); put("amount", i(amount)); put("category", t("investments")); put("type", t("expense"))
        put("date", i(1_796_000_000L + n * 2_592_000L)); put("series_period", i(1_796_000_000L + n * 2_592_000L))
        put("budget_month_date", i(1_796_000_000L + n * 2_592_000L))
        if (parent != null) put("parent_transaction_uuid", t(parent))
        if (recurring != null) put("is_recurring", SyncValue.Bool(recurring))
    }

    private fun notice(changes: List<Change>) = GroupActivityNotifier.notices(run(changes), group, en)

    private val seriesEdited = "Arthur Rios edited the repeating Investments in Rios Family"

    // ---- Repeating transaction edits

    @Test fun iosThisAndFutureFromALaterMonthIsOneThing() {
        // iOS keeps the first row (not edited) and rewrites months 4..12 in place, keeping their link.
        val changes = (4..12).map { Change("m$it", month(it, "Investimento", 1_500_000), month(it)) }
        val notices = notice(changes)
        assertEquals(1, notices.size)
        assertEquals(seriesEdited, notices[0].body)
    }

    @Test fun iosEditAllWithTheFirstRowRenamedIsOneThing() {
        val head = Change("head", month(0, "Investimento", 1_500_000, parent = "head", recurring = true),
            month(0, parent = "head", recurring = true))
        val notices = notice(listOf(head) + (1..11).map { Change("m$it", month(it, "Investimento", 1_500_000), month(it)) })
        assertEquals(1, notices.size)
        assertEquals(seriesEdited, notices[0].body)
    }

    @Test fun androidThisAndLaterSplitIsOneThing() {
        // SeriesRules.editRecurring: the old first row stops repeating, month 4 becomes the first row of
        // a new series (its own parent) and months 5..12 point at it.
        val oldHead = Change("head", month(0, "Investimento", parent = "head", recurring = true),
            month(0, "Investimento", parent = "head", recurring = false))
        val newHead = Change("m4", month(4, "Investimento", 1_500_000), month(4, parent = "m4", recurring = true))
        val rest = (5..12).map { Change("m$it", month(it, "Investimento", 1_500_000), month(it, parent = "m4")) }
        val notices = notice(listOf(oldHead, newHead) + rest)
        assertEquals(1, notices.size)
        assertEquals(seriesEdited, notices[0].body)
    }

    @Test fun monthsWithNoLinkEditedTogetherAreOneThing() {
        // Months that lost their link (an older build, a relink still pending): each carries the
        // repeating flag, none carries a parent. They are one series, not 12 things.
        val changes = (1..12).map {
            Change("m$it", month(it, "Investimento", 1_500_000, parent = null, recurring = true),
                month(it, parent = null, recurring = true))
        }
        val notices = notice(changes)
        assertEquals(notices.map { it.body }.toString(), 1, notices.size)
        assertEquals(seriesEdited, notices[0].body)
    }

    @Test fun plainMonthsEditedWithTheirFirstRowAreOneThing() {
        // The first row says "repeating"; the months carry no link and no flag (older builds).
        val head = Change("head", month(0, "Investimento", 1_500_000, parent = null, recurring = true),
            month(0, parent = null, recurring = true))
        val months = (1..11).map { Change("m$it", month(it, "Investimento", 1_500_000, parent = null), month(it, parent = null)) }
        val notices = notice(listOf(head) + months)
        assertEquals(1, notices.size)
        assertEquals(seriesEdited, notices[0].body)
    }

    @Test fun theAppRelinkingMonthsIsNotNews() {
        // Only the link moved (a relink, a series repair): nobody edited anything.
        val changes = (1..12).map { Change("m$it", month(it, parent = "old-head"), month(it, parent = "head")) }
        assertTrue(notice(changes).isEmpty())
        // Bookkeeping only (statement, slot, month): not news either.
        val moved = Change("x", month(1) + ("statement_uuid" to t("s1")), month(1) + ("statement_uuid" to t("s2")))
        assertTrue(notice(listOf(moved)).isEmpty())
    }

    // ---- Same label and amount: one line "×N", in the examples AND in the in-app sublist

    @Test fun twoSeriesWithTheSameNameAndAmountMakeOneLineTimesTwo() {
        val a = (1..3).map { Change("a$it", month(it, "Gym", 9_000, parent = "ha"), month(it, "Gym", 9_900, parent = "ha")) }
        val b = (1..3).map { Change("b$it", month(it, "Gym", 9_000, parent = "hb"), month(it, "Gym", 9_900, parent = "hb")) }
        val rent = Change("rent", null, month(1, "Rent", 100_000, parent = null))
        val notice = notice(a + b + listOf(rent)).single()
        val lines = notice.details.filter { !it.isHeader }.map { it.x.replace(' ', ' ').replace(' ', ' ') }
        assertEquals(listOf("Gym (repeating, 3 months) ×2, ${en.money(19_800, "BRL")}".replace(' ', ' ').replace(' ', ' '),
            "Rent, ${en.money(100_000, "BRL")}".replace(' ', ' ').replace(' ', ' ')), lines)
        assertTrue(notice.stack[1], notice.stack[1].startsWith("Gym (repeating, 3 months) ×2"))
    }

    @Test fun identicalOneTimeRowsAreOneSublistLine() {
        val rows = (1..12).map { Change("r$it", month(it, parent = null), month(it, amount = 2_000_000, parent = null)) }
        val notice = notice(rows).single()
        assertEquals(2, notice.details.size)
        assertTrue(notice.details[1].x, notice.details[1].x.startsWith("Investments ×12, "))
        assertNull(notice.details.firstOrNull { it.x.startsWith("Investments, ") })
    }

    // ---- Audit of the other bulk changes (Arthur 2026-12-18): one thing per act

    private fun body(changes: List<Change>, lookup: GroupActivityNotifier.RowLookup = GroupActivityNotifier.RowLookup { _, _, _ -> null }) =
        GroupActivityNotifier.notices(run(changes), group, en, lookup)

    @Test fun seriesDeleteThisAndFutureIsOneThing() {
        val notices = body((4..12).map { Change("m$it", month(it), null) })
        assertEquals(listOf("Arthur Rios deleted the repeating Investments in Rios Family"), notices.map { it.body })
    }

    @Test fun seriesDeleteAllIsOneThing() {
        val head = Change("head", month(0, parent = "head", recurring = true), null)
        val notices = body(listOf(head) + (1..11).map { Change("m$it", month(it), null) })
        assertEquals(listOf("Arthur Rios deleted the repeating Investments in Rios Family"), notices.map { it.body })
    }

    @Test fun oneDeletedMonthOfARepeatIsToldAsThatMonth() {
        // The first month, and a later one. The app's own new last month may be in the same run.
        val head = Change("head", month(0, parent = "head", recurring = true), null)
        val later = Change("m5", month(5), null)
        val made = Change("m12", null, month(12))
        // An iPhone makes the next month the first one.
        val next = Change("m1", month(1, recurring = false), month(1, parent = "m1", recurring = true))
        val moved = (2..11).map { Change("m$it", month(it), month(it, parent = "m1")) }
        for (changes in listOf(listOf(head), listOf(later), listOf(head, made), listOf(head, next) + moved)) {
            assertEquals(listOf("Arthur Rios deleted Investments, ${en.money(1_900_000, group.currency)} in Rios Family"), body(changes).map { it.body })
        }
    }

    private fun installment(n: Int, amount: Long = 10_000): Map<String, SyncValue> = mapOf(
        "title" to t("TV"), "amount" to i(amount), "parent_transaction_uuid" to t("tv"),
        "installment_number" to i(n.toLong()), "total_installments" to i(10),
    )

    @Test fun installmentsEditAndDeleteAreOneThingEach() {
        val head = mapOf("title" to t("TV - Installment Parent"), "amount" to i(0), "has_installments" to yes(),
            "original_amount" to i(100_000), "total_installments" to i(10))
        val edit = listOf(Change("tv", head, head + ("original_amount" to i(120_000)))) +
            (1..10).map { Change("tv$it", installment(it), installment(it, 12_000)) }
        assertEquals(listOf("Arthur Rios edited the installments of TV in Rios Family"), body(edit).map { it.body })
        val delete = listOf(Change("tv", head, null)) + (1..10).map { Change("tv$it", installment(it), null) }
        assertEquals(listOf("Arthur Rios deleted the installments of TV in Rios Family"), body(delete).map { it.body })
        // "This and later" from installment 6: the first row stays, 6..10 go.
        val later = (6..10).map { Change("tv$it", installment(it), null) }
        assertEquals(listOf("Arthur Rios deleted the installments of TV in Rios Family"), body(later).map { it.body })
    }

    private fun allocation(n: Int, amount: Long, parent: String? = "food"): Map<String, SyncValue> = buildMap {
        put("category_key", t("food")); put("allocated_amount", i(amount))
        put("month_date", i(1_796_000_000L + n * 2_592_000L))
        if (parent != null) put("parent_allocation_uuid", t(parent))
    }

    @Test fun repeatingBudgetMonthsEditedOrDeletedAreOneThing() {
        val edit = (4..12).map { Change("f$it", allocation(it, 50_000), allocation(it, 60_000), table = "budget_allocations") }
        val edited = body(edit)
        assertEquals(edited.map { it.body }.toString(), 1, edited.size)
        assertNull("one thing, not a stack: ${edited[0].body}", edited[0].headline)
        val delete = (4..12).map { Change("f$it", allocation(it, 50_000), null, table = "budget_allocations") }
        assertEquals(1, body(delete).size)
        assertNull(body(delete)[0].body, body(delete)[0].headline)
    }

    /** Seen 2027-01-01: 710 changed to 600 from a month on was told with the amount of an older month. */
    @Test fun aRepeatChangedFromAMonthOnTellsTheNewAmount() {
        val older = (1..3).map { Change("a$it", allocation(it, 71_000), allocation(it, 71_000) + ("end_date" to i(1)), table = "budget_allocations") }
        val newer = (4..6).map { Change("f$it", allocation(it, 71_000), allocation(it, 60_000), table = "budget_allocations") }
        val told = body(older + newer).single().body
        assertTrue(told, "600" in told && "710" !in told)
    }

    @Test fun aStatementPaymentIsTheStatementPaidAndThePaymentRow() {
        val statement = Change("s1", mapOf("credit_card_uuid" to t("c1"), "is_paid" to no()),
            mapOf("credit_card_uuid" to t("c1"), "is_paid" to yes()), table = "credit_card_statements")
        val payment = Change("p1", null, mapOf("title" to t("Card payment"), "amount" to i(250_000), "is_statement_payment" to yes()))
        val notice = body(listOf(statement, payment)).single()
        assertEquals("2 things: the payment and the paid statement", listOf("Arthur Rios made 2 changes"), listOf(notice.headline))
    }

    @Test fun aPdfImportIsOneStackedAlertWithEachPurchaseOnce() {
        val purchases = (1..10).map { Change("p$it", null, mapOf("title" to t("Shop $it"), "amount" to i(1_000L + it),
            "import_batch_uuid" to t("batch"))) }
        val ubers = (1..5).map { Change("u$it", null, mapOf("title" to t("Uber"), "amount" to i(2_500), "import_batch_uuid" to t("batch"))) }
        // "3/10" on the card: the import makes installments 1..10 under one first row (2026-12-09).
        val tvHead = Change("tv", null, mapOf("title" to t("TV - Installment Parent"), "amount" to i(0), "has_installments" to yes(),
            "original_amount" to i(100_000), "total_installments" to i(10), "import_batch_uuid" to t("batch")))
        val tv = (1..10).map { Change("tv$it", null, installment(it) + ("import_batch_uuid" to t("batch"))) }
        val notice = body(purchases + ubers + listOf(tvHead) + tv).single()
        assertEquals("Arthur Rios made 16 changes", notice.headline)
        assertEquals("16 added", notice.stack[0])
        assertTrue(notice.details.any { it.x.startsWith("Uber ×5, ") })
        assertTrue(notice.details.any { it.x.startsWith("TV (10 installments)") })
    }

    @Test fun aMultiRowDeleteTellsIdenticalRowsOnce() {
        val rows = (1..5).map { Change("u$it", mapOf("title" to t("Uber"), "amount" to i(2_500)), null) } +
            Change("g", mapOf("title" to t("Gym"), "amount" to i(9_000)), null)
        val notice = body(rows).single()
        assertEquals("6 deleted", notice.stack[0])
        assertTrue(notice.stack[1], notice.stack[1].contains("Uber ×5"))
    }

    @Test fun aWalletTransferIsOneThing() {
        val leg = Change("leg", null, mapOf("title" to t("To BTG"), "amount" to i(100_000), "wallet_transfer_uuid" to t("tr")))
        val entry = Change("e1", null, mapOf("title" to t("From main"), "amount_minor" to i(18_000), "transfer_uuid" to t("tr"),
            "wallet_uuid" to t("w")), table = "wallet_entries")
        assertEquals(1, body(listOf(leg, entry)).size)
        assertNull(body(listOf(leg, entry))[0].headline)
    }

    @Test fun theRatePassIsSilent() {
        fun usd(rate: Long) = mapOf("title" to t("Salary"), "amount" to i(5_000 * rate / 1_000), "fx_currency" to t("USD"),
            "fx_amount" to i(100_000), "fx_rate_micros" to i(rate), "parent_transaction_uuid" to t("sal"))
        assertTrue(body((1..12).map { Change("s$it", usd(5_200_000), usd(5_400_000)) }).isEmpty())
    }

    @Test fun aSplitAppliedToASeriesIsOneThingPerSide() {
        // applySplitToSeries: each month gets a new "To BTG" leg and loses its old one.
        val lookup = GroupActivityNotifier.RowLookup { table, column, _ ->
            if (table == "WalletEntries" && column == "transfer_uuid") mapOf("split_of_tx_uuid" to "salary") else null
        }
        fun leg(n: Int, amount: Long) = mapOf("title" to t("To BTG Internacional"), "amount" to i(amount),
            "wallet_transfer_uuid" to t("t$n-$amount"))
        val added = (1..12).map { Change("new$it", null, leg(it, 30_000)) }
        val deleted = (1..12).map { Change("old$it", leg(it, 20_000), null) }
        val notice = body(added + deleted, lookup).single()
        assertTrue(notice.stack[1], notice.stack[1].contains("To BTG Internacional ×12"))
    }

    @Test fun rowsLeftFromASeriesTheBoxToldGiveNoSecondNotice() {
        val changes = listOf(Change("head", month(0, "Investimento", parent = "head", recurring = true),
            month(0, "Investimento", 2_000_000, parent = "head", recurring = true))) +
            (4..12).map { Change("m$it", month(it, "Investimento", 1_500_000), month(it)) } +
            Change("rent", null, mapOf("title" to t("Rent"), "amount" to i(100_000)))
        val left = GroupActivityNotifier.withoutShown(run(changes), (4..12).map { "transactions|m$it" }.toSet())
        assertEquals(listOf("rent"), left.changed.map { it.id }.sorted())
    }
}
