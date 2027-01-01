package com.arthurrios.finova.domain.notifications

import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesKind
import com.arthurrios.finova.domain.series.SeriesRules
import java.time.LocalDate
import java.time.YearMonth

/** Which reminders the user wants. Port of NotificationPreferencesManager (all on by default). */
data class NotificationPreferences(
    val allDisabled: Boolean = false,
    val transactions: Boolean = true,
    val appUpdates: Boolean = true,
    val negativeBalance: Boolean = true,
    val cardStatements: Boolean = true,
)

/** Where tapping a notification (or its history row) goes. */
sealed interface NotificationTarget {
    /** [groupId]: the family group the row is in, null for Personal. */
    data class Transaction(val id: Long, val groupId: String? = null) : NotificationTarget
    data class Statement(val id: Long) : NotificationTarget

    /** "transaction:12" / "transaction:12:<group>" / "statement:3", for intents and the stored history. */
    fun encode(): String = when (this) {
        is Transaction -> "transaction:$id" + groupId?.let { ":$it" }.orEmpty()
        is Statement -> "statement:$id"
    }

    companion object {
        fun decode(value: String?): NotificationTarget? {
            val parts = value?.split(":")?.takeIf { it.size in 2..3 } ?: return null
            val (kind, id) = parts
            val number = id.toLongOrNull() ?: return null
            return when (kind) {
                "transaction" -> Transaction(number, parts.getOrNull(2))
                "statement" -> Statement(number)
                else -> null
            }
        }
    }
}

/** One reminder to send today, with what its text needs. */
sealed interface PlannedNotification {
    /** Stable per event, so a second run on the same day never sends it twice. */
    val id: String
    /** What tapping it opens, as iOS does; null opens the dashboard. */
    val target: NotificationTarget? get() = null

    data class TransactionDue(override val id: String, val title: String, val amount: Long, val type: TransactionType, val transactionId: Long, val groupId: String? = null, /** The group's, when it is not the app's. */ val currency: String? = null) : PlannedNotification {
        override val target get() = NotificationTarget.Transaction(transactionId, groupId)
    }
    data class SeriesMonth(override val id: String, val kind: SeriesKind, val count: Int, val total: Long, val firstTransactionId: Long, val groupId: String? = null) : PlannedNotification {
        override val target get() = NotificationTarget.Transaction(firstTransactionId, groupId)
    }
    data class StatementClosed(override val id: String, val cardName: String, val amount: Long, val statementId: Long) : PlannedNotification {
        override val target get() = NotificationTarget.Statement(statementId)
    }
    data class StatementDue(override val id: String, val cardName: String, val amount: Long, val statementId: Long) : PlannedNotification {
        override val target get() = NotificationTarget.Statement(statementId)
    }
    /** Due yesterday and still unpaid: the balance follows the real payment date once marked paid. */
    data class StatementPaymentCheck(override val id: String, val cardName: String, val amount: Long, val statementId: Long) : PlannedNotification {
        override val target get() = NotificationTarget.Statement(statementId)
    }
    data class NegativeBalanceTomorrow(override val id: String, val day: LocalDate) : PlannedNotification
}

/**
 * What to tell the user today. Pure port of the iOS schedulers (MonthlyNotificationManager,
 * SeriesNotificationScheduler, StatementNotificationPlan, BalanceMonitorManager). iOS schedules up to
 * 64 notifications ahead; Android instead runs this once each morning (after a sync) and sends what
 * is due, so nothing is scheduled per row. Reminders already showing are checked again by the
 * shade sweep (`ReminderSweep` + [ReminderReconciler]) whenever the data changes.
 */
object NotificationPlanner {
    /** One space's rows. [currency]: null when it is the app's. */
    data class GroupReminders(val groupId: String?, val currency: String?, val rows: List<Transaction>)

    private fun listed(rows: List<Transaction>) = rows.filter { !it.isCreditCardStatement && FinanceRepository.isListed(it) }

    fun plan(
        today: LocalDate,
        rows: List<Transaction>,
        statements: List<CreditCardStatement>,
        cards: List<CreditCard>,
        balanceOffset: Long,
        prefs: NotificationPreferences,
        /**
         * For the shade sweep ([ReminderReconciler]): a month reminder already sent stays valid while
         * the month still has rows of its kind, even when its first row was deleted or moved, so
         * deleting one installment updates the count instead of dropping the whole month's reminder.
         */
        forSweep: Boolean = false,
        /**
         * The synced personal "Reminders" switch is off (iOS `SpaceReminders`, "remindersOff.personal"):
         * no transaction, installment or repeating reminder. Card statements and the balance warning
         * are not transaction reminders and still go, as on iOS. The sweep passes the same value, so
         * the two never disagree.
         */
        personalRemindersOff: Boolean = false,
        /** The family groups of this login with their own "Reminders" switch on. Only their rows: cards and balance stay Personal. */
        groups: List<GroupReminders> = emptyList(),
        /** The main account's rows, for its balance: [rows] without the cards that belong to a wallet. */
        balanceRows: List<Transaction> = rows,
    ): List<PlannedNotification> {
        if (prefs.allDisabled) return emptyList()
        val stored = listed(rows)
        val spaces = (if (personalRemindersOff) emptyList() else listOf(GroupReminders(null, null, stored))) + groups.map { it.copy(rows = listed(it.rows)) }
        val planned = mutableListOf<PlannedNotification>()

        if (prefs.transactions) for (space in spaces) {
            // One per transaction on its day (iOS "Upcoming debit/credit" at 8 AM).
            space.rows.filter { it.date == today && !it.isSettledEarly }.sortedBy { it.id }.forEach {
                planned += PlannedNotification.TransactionDue("transaction_${it.id}_$today", it.title, it.amount, it.type, it.id, space.groupId, space.currency)
            }
        }

        // One reminder per month per series kind, on the day of that month's first row, with the
        // month's count and total. iOS sends these whatever the transaction switch says.
        // Every space together, as on iOS; a group in another currency can not be in the same total.
        val together = spaces.filter { it.currency == null }.flatMap { space -> space.rows.map { it to space.groupId } }
        for (kind in listOf(SeriesKind.Installments, SeriesKind.Recurring)) {
            val month = YearMonth.from(today)
            val groupOf = together.associate { (row, group) -> row.id to group }
            val inMonth = together.map { it.first }.filter { SeriesRules.kindOf(it) == kind && YearMonth.from(it.date) == month && !it.isSettledEarly }
            val first = inMonth.minWithOrNull(compareBy<Transaction> { it.date }.thenBy { it.id })
            if (first != null && (forSweep || first.date == today)) {
                val prefix = if (kind == SeriesKind.Installments) "installment_month_" else "recurring_month_"
                planned += PlannedNotification.SeriesMonth("$prefix$month", kind, inMonth.size, inMonth.sumOf { it.amount }, first.id, groupOf[first.id])
            }
        }

        if (prefs.cardStatements) {
            val charges = statements.groupBy { it.creditCardId }.values
                .flatMap { StatementBook.charges(it, stored).entries }.associate { it.key to it.value.charged }
            statements.filter { !it.isPaid }.forEach { statement ->
                // Nothing owed: "your statement of R$ 0,00 is due" is the wrong message.
                val amount = charges[statement.id] ?: 0
                if (amount <= 0) return@forEach
                // A deleted card's statements still count in the balance but send no reminders, as on iOS.
                val card = cards.firstOrNull { it.id == statement.creditCardId && !it.isDeleted }?.name ?: return@forEach
                // The morning after the closing date. Purchases made that day are on the next statement.
                if (statement.closingDate.plusDays(1) == today) planned += PlannedNotification.StatementClosed("statement_closed_${statement.id}", card, amount, statement.id)
                if (statement.dueDate == today) planned += PlannedNotification.StatementDue("statement_pay_${statement.id}", card, amount, statement.id)
                if (statement.dueDate.plusDays(1) == today) planned += PlannedNotification.StatementPaymentCheck("statement_check_${statement.id}", card, amount, statement.id)
            }
        }

        if (prefs.negativeBalance) {
            // Warn the morning before the first day in the next 30 that ends negative, as iOS does.
            val firstNegative = (1..30).map { today.plusDays(it.toLong()) }
                .firstOrNull { LedgerCalculator.balanceOn(balanceRows, balanceOffset, it) < 0 }
            if (firstNegative == today.plusDays(1)) {
                planned += PlannedNotification.NegativeBalanceTomorrow("negative_balance_$firstNegative", firstNegative)
            }
        }
        return planned
    }
}
