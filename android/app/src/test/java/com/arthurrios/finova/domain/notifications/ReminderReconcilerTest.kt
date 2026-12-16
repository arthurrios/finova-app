package com.arthurrios.finova.domain.notifications

import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/**
 * The shade sweep: a reminder already showing must go when its transaction is gone (deleted here,
 * deleted on another device and synced in, moved, paid) and must show the new text when it changed.
 */
class ReminderReconcilerTest {
    private val today = LocalDate.of(2026, 12, 16)
    private val card = CreditCard(id = 7, name = "Nubank", lastFourDigits = "1", closingDay = 15, dueDay = 22)

    private fun tx(id: Long, date: LocalDate = today, amount: Long = 1_000, title: String = "T$id", build: (Transaction) -> Transaction = { it }) =
        build(Transaction(id = id, title = title, category = TransactionCategory.Market, type = TransactionType.Expense, amount = amount, date = date, budgetMonth = YearMonth.from(date)))

    /** Stands in for the notifier's text: whatever a reminder shows depends on these fields. */
    private fun render(item: PlannedNotification): RenderedReminder = when (item) {
        is PlannedNotification.TransactionDue -> RenderedReminder(item.id, item.title, "${item.amount}")
        is PlannedNotification.SeriesMonth -> RenderedReminder(item.id, item.kind.name, "${item.count} ${item.total}")
        is PlannedNotification.StatementClosed -> RenderedReminder(item.id, item.cardName, "${item.amount}")
        is PlannedNotification.StatementDue -> RenderedReminder(item.id, item.cardName, "${item.amount}")
        is PlannedNotification.StatementPaymentCheck -> RenderedReminder(item.id, item.cardName, "${item.amount}")
        is PlannedNotification.NegativeBalanceTomorrow -> RenderedReminder(item.id, "negative", "${item.day}")
    }

    private fun planner(rows: List<Transaction>, statements: List<CreditCardStatement> = emptyList(), offset: Long = 10_000_000): (LocalDate) -> List<RenderedReminder> =
        { day -> NotificationPlanner.plan(day, rows, statements, listOf(card), offset, NotificationPreferences(), forSweep = true).map(::render) }

    /** What the 08:00 run posted, as the shade gives it back. */
    private fun sentThisMorning(rows: List<Transaction>, statements: List<CreditCardStatement> = emptyList(), day: LocalDate = today, offset: Long = 10_000_000) =
        NotificationPlanner.plan(day, rows, statements, listOf(card), offset, NotificationPreferences()).map(::render)
            .map { PostedReminder(it.id.hashCode(), it.id, day, it.title, it.body) }

    @Test fun unchangedRemindersAreLeftAlone() {
        val rows = listOf(tx(1), tx(2))
        assertTrue(ReminderReconciler.fixes(sentThisMorning(rows), planner(rows)).isEmpty())
    }

    @Test fun aDeletedTransactionLosesItsReminder() {
        // The real bug: deleted on another device; the sync apply leaves only row 2.
        val posted = sentThisMorning(listOf(tx(1), tx(2)))
        val fixes = ReminderReconciler.fixes(posted, planner(listOf(tx(2))))
        assertEquals(listOf(ReminderFix.Cancel("transaction_1_$today".hashCode())), fixes)
    }

    @Test fun aTransactionMovedToAnotherDayLosesItsReminder() {
        val posted = sentThisMorning(listOf(tx(1)))
        val fixes = ReminderReconciler.fixes(posted, planner(listOf(tx(1, date = today.plusDays(3)))))
        assertEquals(listOf(ReminderFix.Cancel("transaction_1_$today".hashCode())), fixes)
    }

    @Test fun anEditedTitleOrAmountIsShownAgainWithTheNewText() {
        val posted = sentThisMorning(listOf(tx(1)))
        val fix = ReminderReconciler.fixes(posted, planner(listOf(tx(1, amount = 2_500, title = "Rent")))).single()
        fix as ReminderFix.Update
        assertEquals("Rent", fix.reminder.title)
        assertEquals("2500", fix.reminder.body)
        assertEquals(today, fix.day)
    }

    @Test fun aSettledEarlyTransactionLosesItsReminder() {
        val posted = sentThisMorning(listOf(tx(1)))
        val fixes = ReminderReconciler.fixes(posted, planner(listOf(tx(1) { it.copy(settledByTransactionId = 99) })))
        assertEquals(1, fixes.filterIsInstance<ReminderFix.Cancel>().size)
    }

    @Test fun yesterdaysReminderIsCheckedAgainstYesterdaysPlan() {
        // Still in the shade a day later: valid while the row is unchanged, gone once deleted.
        val yesterday = today.minusDays(1)
        val rows = listOf(tx(1, date = yesterday))
        val posted = sentThisMorning(rows, day = yesterday)
        assertTrue(ReminderReconciler.fixes(posted, planner(rows)).isEmpty())
        assertEquals(1, ReminderReconciler.fixes(posted, planner(emptyList())).filterIsInstance<ReminderFix.Cancel>().size)
    }

    @Test fun deletingOneInstallmentUpdatesTheMonthReminderInsteadOfDroppingIt() {
        fun inst(id: Long, date: LocalDate, amount: Long) = tx(id, date, amount) {
            it.copy(hasInstallments = true, parentTransactionId = 100 + id, installmentNumber = 1, totalInstallments = 3)
        }
        val rows = listOf(inst(1, today, 5_000), inst(2, today.plusDays(4), 3_000))
        val posted = sentThisMorning(rows).filter { it.reminderId!!.startsWith("installment_month_") }
        assertEquals(1, posted.size)
        // Today's installment deleted: the month still has one, so the count and total change.
        val fix = ReminderReconciler.fixes(posted, planner(listOf(inst(2, today.plusDays(4), 3_000)))).single()
        fix as ReminderFix.Update
        assertEquals("1 3000", fix.reminder.body)
        // Every installment of the month deleted: the reminder goes.
        assertEquals(listOf(ReminderFix.Cancel(posted.single().key)), ReminderReconciler.fixes(posted, planner(emptyList())))
    }

    @Test fun aPaidStatementLosesItsDueReminder() {
        val statement = CreditCardStatement(id = 3, creditCardId = 7, closingDate = today.minusDays(7), dueDate = today)
        val purchase = tx(1, today.minusDays(10), 20_000) { it.copy(creditCardId = 7, statementId = 3) }
        val posted = sentThisMorning(listOf(purchase), listOf(statement)).filter { it.reminderId == "statement_pay_3" }
        assertEquals(1, posted.size)
        val fixes = ReminderReconciler.fixes(posted, planner(listOf(purchase), listOf(statement.copy(isPaid = true))))
        assertEquals(listOf(ReminderFix.Cancel(posted.single().key)), fixes)
    }

    @Test fun aReminderPostedBeforeIdsWereStoredIsMatchedByItsNotificationId() {
        val legacy = sentThisMorning(listOf(tx(1), tx(2))).map { it.copy(reminderId = null) }
        val fixes = ReminderReconciler.fixes(legacy, planner(listOf(tx(2))))
        assertEquals(listOf(ReminderFix.Cancel("transaction_1_$today".hashCode())), fixes)
    }

    @Test fun thePlanIsBuiltOncePerDayNotOncePerReminder() {
        val rows = (1L..20L).map { tx(it) }
        val posted = sentThisMorning(rows)
        var calls = 0
        ReminderReconciler.fixes(posted) { day -> calls++; planner(rows)(day) }
        assertEquals(1, calls)
        calls = 0
        assertTrue(ReminderReconciler.fixes(emptyList()) { calls++; emptyList() }.isEmpty())
        assertEquals(0, calls)
    }

    @Test fun switchingPersonalRemindersOffRemovesTheShownOnes() {
        val rows = listOf(tx(1), tx(2))
        val posted = sentThisMorning(rows)
        val off: (LocalDate) -> List<RenderedReminder> = { day ->
            NotificationPlanner.plan(day, rows, emptyList(), listOf(card), 10_000_000, NotificationPreferences(), forSweep = true, personalRemindersOff = true).map(::render)
        }
        val fixes = ReminderReconciler.fixes(posted, off)
        assertEquals(posted.map { ReminderFix.Cancel(it.key) }, fixes)
        // Switched on again: the sweep leaves them alone (it never disagrees with the morning send).
        assertTrue(ReminderReconciler.fixes(posted, planner(rows)).isEmpty())
    }
}
