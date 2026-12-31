package com.arthurrios.finova.domain.series

import com.arthurrios.finova.domain.fx.ForeignAmount
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.time.SeriesMonths
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** The same cases as iOS `LooseSeriesLinkerTests`, on an in-memory list that takes the plans. */
class LooseSeriesTest {
    private val today = LocalDate.of(2027, 1, 5)
    private var stored = listOf<Transaction>()
    private var hidden = setOf<Long>()
    private var splits = setOf<Long>()
    private var locked = setOf<Long>()

    private fun add(
        month: Int, day: Int = 10, amount: Long = 5_000, title: String = "Phone", category: TransactionCategory = TransactionCategory.Utilities,
        parent: Long? = null, recurring: Boolean = false, foreign: ForeignAmount? = null, change: (Transaction) -> Transaction = { it },
    ): Long {
        val slot = YearMonth.from(today).plusMonths(month.toLong())
        val id = (stored.maxOfOrNull { it.id } ?: 0) + 1
        stored = stored + change(
            Transaction(
                id, title, category, TransactionType.Expense, amount, slot.atDay(day), slot, isRecurring = recurring,
                parentTransactionId = if (recurring) id else parent, foreign = foreign,
            ),
        )
        return id
    }

    private fun repeating(months: IntRange, day: Int = 10, amount: Long = 5_000, title: String = "Phone"): List<Long> {
        val head = add(months.first, day, amount, title, recurring = true)
        return listOf(head) + months.drop(1).map { add(it, day, amount, title, parent = head) }
    }

    private fun rows() = LooseSeriesRows(stored, splits, hidden, mayEdit = { it !in locked }, mayDelete = { it !in locked })
    private fun link(id: Long) = LooseSeriesPlan.make(id, rows(), today)
    private fun besides(id: Long) = OldCopiesPlan.besides(id, rows(), today)
    private fun from(id: Long) = OldCopiesPlan.from(id, rows(), today)
    private fun row(id: Long) = stored.single { it.id == id }
    private fun ids() = stored.map { it.id }.toSet()

    /** What `FinanceRepository.linkLooseSeries` writes. */
    private fun doLink(plan: LooseSeriesPlan, repeats: Boolean) {
        val all = plan.memberIds + plan.headId
        stored = stored.map {
            if (it.id !in all) it
            else it.copy(parentTransactionId = plan.headId, isRecurring = if (it.id == plan.headId) repeats else it.isRecurring)
        }
    }

    /** What `FinanceRepository.deleteOldCopies` writes. */
    private fun doDelete(plan: OldCopiesPlan, keepOld: Boolean = false) {
        val before = stored
        if (keepOld) {
            val new = plan.rowsWithOldAmounts(before).associateBy { it.id }
            stored = stored.map { new[it.id] ?: it }
        }
        val deletion = plan.deletion(before)
        stored = stored.filter { it.id !in deletion.deleteIds }.map { r -> deletion.newParents[r.id]?.let { r.copy(parentTransactionId = it) } ?: r }
    }

    // ---- Link ---------------------------------------------------------------------------

    @Test fun thePlanTakesTheOpenedMonthAndLaterOnesOnly() {
        add(-2)
        val head = add(1)
        val later = listOf(2, 3, 4).map { add(it, amount = 5_000L + it) }
        add(2, title = "Rent")
        add(2, category = TransactionCategory.Market)
        val plan = link(head)!!
        assertEquals(later, plan.memberIds)
        assertEquals(LooseSeriesPlan.Overlap.None, plan.overlap)
        assertEquals(SeriesRepair.Link(plan), SeriesRepair.of(head, rows(), today))
    }

    @Test fun aSecondCopyInAMonthNeverJoins() {
        val head = add(1)
        add(2, day = 20)
        val sameDay = add(2)
        assertEquals(listOf(sameDay), link(head)!!.memberIds)
        assertEquals(1, link(head)!!.extraCopies)
    }

    @Test fun pastRowsWithOneNameAreNotOffered() {
        val first = add(-4, title = "Taxi")
        add(-3, title = "Taxi")
        add(-2, title = "Taxi")
        assertNull(SeriesRepair.of(first, rows(), today))
    }

    @Test fun rowsOfALiveSeriesTransfersAndInstallmentsAreNotOffered() {
        val live = repeating(1..2)
        assertNull(link(live[0]))
        assertNull(link(live[1]))
        val head = add(1, title = "Gym")
        add(2, title = "Gym") { it.copy(walletTransferUuid = "t") }
        add(3, title = "Gym") { it.copy(isStatementPayment = true) }
        add(4, title = "Gym") { it.copy(installmentNumber = 1, totalInstallments = 2) }
        assertNull(link(head))
    }

    @Test fun linkingChangesOnlyTheLinkAndCanRepeat() {
        val head = add(1)
        listOf(2, 3, 5).forEach { add(it) }
        val before = stored
        val plan = link(head)!!
        assertEquals(SeriesMonths.HORIZON_MONTHS.toInt() - 3, plan.monthsToAdd)
        doLink(plan, repeats = false)
        assertEquals(before, stored.map { it.copy(parentTransactionId = null) })
        assertTrue(stored.all { it.parentTransactionId == head && SeriesRules.kindOf(it) == SeriesKind.Recurring })
        assertEquals(emptyList<Transaction>(), SeriesRules.missingOccurrences(stored, emptySet(), today))
        stored = before
        doLink(plan, repeats = true)
        assertEquals(plan.monthsToAdd, SeriesRules.missingOccurrences(stored, emptySet(), today).size)
    }

    /** A salary paid twice a month: the 15th lost its first row, the 27th still repeats. */
    @Test fun aSecondSeriesOnAnotherDayKeepsItsOwnMonths() {
        repeating(1..3, day = 27, title = "Salary")
        val lost = listOf(1, 2, 3).map { add(it, day = 15 - it % 2, title = "Salary", parent = 90_100) }
        val old = add(2, day = 26, title = "Salary")
        val plan = link(lost[0])!!
        assertEquals(lost.drop(1), plan.memberIds)
        assertEquals(LooseSeriesPlan.Overlap.OtherDay, plan.overlap)
        assertNull("It must not borrow the months of the 15th", link(old))
    }

    @Test fun aMemberLinksOnlyRowsTheyMayEdit() {
        val head = add(1)
        val other = add(2)
        val own = add(3)
        locked = setOf(other)
        assertEquals(listOf(own), link(head)!!.memberIds)
        locked = setOf(head)
        assertNull(link(head))
    }

    // ---- Old copies ----------------------------------------------------------------------

    @Test fun oldCopiesAreOfferedFromEveryMonthOfTheNewRepeat() {
        val past = add(-2)
        val kept = repeating(1..4)
        val old = listOf(1, 2, 3).map { add(it, day = 11) }
        val later = add(6)
        val other = add(2, title = "Water")
        kept.forEach { assertEquals(old, besides(it)!!.ids) }
        val plan = besides(kept[3])!!
        assertTrue(plan.otherAmounts.isEmpty())
        doDelete(plan)
        assertEquals((kept + listOf(past, later, other)).toSet(), ids())
        assertNull(besides(kept[0]))
    }

    @Test fun theCleanUpCanStartFromAnOldCopy() {
        val past = add(-1)
        val old = listOf(1, 2, 3).map { add(it) }
        assertNull("No repeat yet: these can be linked", from(old[0]))
        val kept = repeating(1..4)
        for (opened in old + past) assertEquals(old, (SeriesRepair.of(opened, rows(), today) as SeriesRepair.DeleteCopies).plan.ids)
        doDelete(from(old[2])!!)
        assertEquals((kept + past).toSet(), ids())
    }

    @Test fun aCopyOnAnotherDayIsStillLinked() {
        val old = listOf(1, 2, 3).map { add(it, day = 12) }
        repeating(1..4)
        assertNull(from(old[0]))
        assertEquals(LooseSeriesPlan.Overlap.OtherDay, link(old[0])!!.overlap)
    }

    @Test fun copiesOnAnotherDayOrOfARealRepeatStay() {
        val kept = repeating(1..3, day = 15, title = "Salary")
        add(1, day = 27, title = "Salary")
        repeating(1..3, day = 14, title = "Salary")
        assertNull(besides(kept[0]))
    }

    @Test fun oneCopyAMonthGoesAndTheMonthCanTakeTheOldAmount() {
        val kept = repeating(1..2)
        val near = add(1, amount = 7_000)
        val same = add(1)
        val changed = add(2, amount = 6_000)
        val plan = besides(kept[0])!!
        assertEquals(listOf(same, changed), plan.ids)
        assertEquals(listOf(OldCopiesPlan.OtherAmount(changed, kept[1])), plan.otherAmounts)
        assertEquals(1, plan.extraCopies)
        doDelete(plan, keepOld = true)
        assertEquals(mapOf(kept[0] to 5_000L, kept[1] to 6_000L, near to 7_000L), stored.associate { it.id to it.amount })
        assertEquals(kept[0], row(kept[1]).parentTransactionId)
    }

    @Test fun aTypedFinalValueOnACopyIsAskedAboutAndKept() {
        val money = ForeignAmount("USD", 1_000)
        val typed = money.copy(rateMicros = 5_500_000, lockedAt = 1, isReceivedAmount = true)
        val kept = repeating(1..2)
        stored = stored.map { it.copy(foreign = money) }
        add(1, amount = 5_100, foreign = money) // only the rate moved
        add(2, amount = 5_500, foreign = typed)
        val plan = besides(kept[0])!!
        assertEquals(listOf(kept[1]), plan.otherAmounts.map { it.rowId })
        doDelete(plan, keepOld = true)
        assertEquals(typed, row(kept[1]).foreign)
        assertEquals(5_500L, row(kept[1]).amount)
        assertEquals(5_000L, row(kept[0]).amount)
    }

    /** The old months were linked first ("Only link"): a stopped series. */
    @Test fun aStoppedOldSeriesLosesOnlyItsCopiesAndStaysLinked() {
        val head = add(1)
        val rest = listOf(2, 3, 8, 9).map { add(it) }
        doLink(link(head)!!, repeats = false)
        val kept = repeating(1..3)
        val plan = besides(kept[0])!!
        assertEquals(listOf(head) + rest.take(2), plan.ids)
        doDelete(plan)
        rest.takeLast(2).forEach { assertEquals(rest[2], row(it).parentTransactionId) }
    }

    /** Android keeps a deleted first month as a hidden row. It never stands in for a copy. */
    @Test fun aHiddenFirstMonthKeepsItsCopyAndItsSeries() {
        val kept = repeating(1..3)
        val old = listOf(1, 2, 3).map { add(it) }
        hidden = setOf(kept[0])
        assertEquals(old.drop(1), besides(kept[1])!!.ids)
        assertNull("The rows of a live series are not loose", link(kept[1]))
    }

    @Test fun aRepeatWithItsOwnRuleCountsAsARepeat() {
        val rule = RepeatRule("G", RepeatPattern(days = listOf(RepeatDay.day(10))), LocalDate.of(2027, 2, 10), "10").text
        val head = add(1) { it.copy(parentTransactionId = it.id, repeatRule = rule) }
        val next = add(2, parent = head) { it.copy(repeatRule = rule) }
        val old = listOf(1, 2).map { add(it) }
        assertEquals(old, besides(next)!!.ids)
    }

    @Test fun splitIncomesAndRowsAMemberMayNotDeleteStay() {
        val kept = repeating(1..3)
        val old = listOf(1, 2, 3).map { add(it) }
        splits = setOf(old[0])
        locked = setOf(old[1])
        assertEquals(listOf(old[2]), besides(kept[0])!!.ids)
        locked = old.toSet()
        assertNull(besides(kept[0]))
    }
}
