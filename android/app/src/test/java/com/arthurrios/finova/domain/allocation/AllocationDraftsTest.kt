package com.arthurrios.finova.domain.allocation

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.RepeatDay
import com.arthurrios.finova.domain.series.RepeatPattern
import com.arthurrios.finova.domain.series.RepeatRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** A repeating or installment expense filled into a new allocation. */
class AllocationDraftsTest {
    private val jan = YearMonth.of(2027, 1)
    private val today = LocalDate.of(2027, 1, 5)
    private fun tx(id: Long, date: LocalDate, amount: Long, type: TransactionType = TransactionType.Expense) =
        Transaction(id = id, title = "Cleaning", category = TransactionCategory.Market, type = type, amount = amount, date = date, budgetMonth = YearMonth.from(date))

    @Test fun aRuleIsCopied() {
        val pattern = RepeatPattern(every = 2, days = listOf(RepeatDay.day(10), RepeatDay.LastWorkday))
        val rule = RepeatRule("T", pattern, LocalDate.of(2027, 1, 10))
        val rows = listOf(
            tx(1, LocalDate.of(2027, 1, 10), 100).copy(repeatRule = rule.copy(lane = "10").text),
            tx(2, LocalDate.of(2027, 1, 29), 100).copy(repeatRule = rule.copy(lane = "W").text),
        )
        val drafts = AllocationDrafts.missing(emptyList(), rows, jan, today)
        assertEquals(1, drafts.size)
        assertEquals(RepeatPattern(every = 2, days = listOf(RepeatDay.day(1))), drafts[0].pattern)
        assertEquals(200, drafts[0].perTime)
        val new = AllocationDrafts.repeating(TransactionCategory.Market, 100, pattern, LocalDate.of(2027, 1, 10), today)!!
        assertEquals(200L to drafts[0].pattern, new.perTime to new.pattern)
        assertEquals(200, drafts[0].spent)
    }

    @Test fun installmentsEndWithTheLastOne() {
        val rows = (0L..2).map {
            tx(it + 1, LocalDate.of(2027, 1, 10).plusMonths(it), if (it == 0L) 34 else 33)
                .copy(parentTransactionId = 1, hasInstallments = true, installmentNumber = it.toInt() + 1, totalInstallments = 3)
        }
        val draft = AllocationDrafts.missing(emptyList(), rows, jan, today).single()
        assertEquals(34, draft.perTime)
        assertEquals(LocalDate.of(2027, 3, 31), draft.pattern.until)
    }

    @Test fun onlyRepeatingExpensesWithoutAnAllocationAreListed() {
        val plain = tx(1, LocalDate.of(2027, 1, 10), 100)
        val monthly = plain.copy(id = 2, isRecurring = true)
        assertEquals(emptyList<AllocationDraft>(), AllocationDrafts.missing(emptyList(), listOf(plain), jan, today))
        assertEquals(1, AllocationDrafts.missing(emptyList(), listOf(plain, monthly), jan, today).size)
        assertEquals(emptyList<AllocationDraft>(), AllocationDrafts.missing(emptyList(), listOf(monthly.copy(type = TransactionType.Income)), jan, today))
        val covered = AllocationRow(1, jan, TransactionCategory.Market, 5)
        assertEquals(emptyList<AllocationDraft>(), AllocationDrafts.missing(listOf(covered), listOf(monthly), jan, today))
        assertFalse(AllocationDrafts.isFree(listOf(covered), TransactionCategory.Market, jan))
        assertTrue(AllocationDrafts.isFree(listOf(covered), TransactionCategory.Market, jan.plusMonths(1)))
        assertTrue(AllocationDrafts.isFree(listOf(covered.copy(isDeleted = true)), TransactionCategory.Market, jan))
    }

    @Test fun aStoppedSeriesEndsAndARunningOneDoesNot() {
        fun series(months: Int) = (0L until months).map { tx(it + 1, LocalDate.of(2027, 1, 10).plusMonths(it), 100).copy(parentTransactionId = 1L.takeIf { _ -> it > 0 }, isRecurring = it == 0L) }
        assertEquals(LocalDate.of(2027, 6, 30), AllocationDrafts.missing(emptyList(), series(6), jan, today).single().pattern.until)
        assertEquals(null, AllocationDrafts.missing(emptyList(), series(30), jan, today).single().pattern.until)
    }

    @Test fun aNewRepeatStartsThisMonthOrLater() {
        val every2 = RepeatPattern(every = 2, days = listOf(RepeatDay.day(10)))
        // Started in December: its next month is February.
        val late = AllocationDrafts.repeating(TransactionCategory.Market, 100, every2, LocalDate.of(2026, 12, 10), today)!!
        assertEquals(YearMonth.of(2027, 2), late.month)
        val parts = AllocationDrafts.installments(TransactionCategory.Market, 100, 3, LocalDate.of(2027, 1, 10), today)!!
        assertEquals(34, parts.perTime)
        assertEquals(LocalDate.of(2027, 3, 31), parts.pattern.until)
        assertEquals(null, AllocationDrafts.installments(TransactionCategory.Market, 100, 3, LocalDate.of(2026, 1, 10), today))
    }

    @Test fun aCategoryCoveredByItsRepeatsIsNotListedTwice() {
        val drafts = AllocationDrafts.missing(emptyList(), listOf(tx(1, LocalDate.of(2027, 1, 10), 100).copy(isRecurring = true)), jan, today)
        val same = UnallocatedSpending(TransactionCategory.Market, 100)
        assertEquals(emptyList<UnallocatedSpending>(), AllocationDrafts.withoutCovered(listOf(same), drafts))
        assertEquals(1, AllocationDrafts.withoutCovered(listOf(same.copy(spent = 130)), drafts).size)
    }
}
