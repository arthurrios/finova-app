package com.arthurrios.finova.notifications

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.arthurrios.finova.MainActivity
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.notifications.PlannedNotification
import com.arthurrios.finova.domain.series.SeriesKind
import com.arthurrios.finova.ui.format.Money
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Turns planned reminders into Android notifications and records each one in the history. */
class FinovaNotifier(base: Context) {
    /**
     * Strings in the language the user picked for this app (Android 13+ per-app language), not
     * the phone's: a worker's context can carry the system locale, which sent English reminders
     * from the Portuguese app.
     */
    private val context: Context = inAppLanguage(base)

    fun send(planned: List<PlannedNotification>, currencyCode: String, history: NotificationHistoryStore) {
        if (planned.isEmpty()) return
        ensureChannel()
        val allowed = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        planned.forEach { item ->
            val (title, body, type) = text(item, currencyCode)
            // Recorded first: an id already in the history was sent on an earlier run today.
            if (!history.add(item.id, title, body, type, item.target?.encode())) return@forEach
            if (!allowed) return@forEach
            val notification = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_bell)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setContentIntent(openApp(item.id, item.target?.encode()))
                .setAutoCancel(true)
                .build()
            @Suppress("MissingPermission")
            NotificationManagerCompat.from(context).notify(item.id.hashCode(), notification)
        }
    }

    private fun text(item: PlannedNotification, code: String): Triple<String, String, String> {
        fun s(id: Int, vararg args: Any) = context.getString(id, *args)
        fun money(cents: Long) = Money.format(cents, code)
        return when (item) {
            is PlannedNotification.TransactionDue -> Triple(
                s(if (item.type == TransactionType.Income) R.string.notif_transaction_title_income else R.string.notif_transaction_title_expense),
                s(R.string.notif_transaction_body, money(item.amount), item.title),
                "transaction",
            )
            is PlannedNotification.SeriesMonth -> if (item.kind == SeriesKind.Installments) Triple(
                s(R.string.notif_installment_title),
                context.resources.getQuantityString(R.plurals.notif_installment_body, item.count, item.count, money(item.total)),
                "installment",
            ) else Triple(
                s(R.string.notif_recurring_title),
                context.resources.getQuantityString(R.plurals.notif_recurring_body, item.count, item.count, money(item.total)),
                "recurring",
            )
            is PlannedNotification.StatementClosed -> Triple(
                s(R.string.notif_statement_closed_title), s(R.string.notif_statement_closed_body, item.cardName, money(item.amount)), "creditCardStatement",
            )
            is PlannedNotification.StatementDue -> Triple(
                s(R.string.notif_statement_due_title), s(R.string.notif_statement_due_body, item.cardName, money(item.amount)), "creditCardStatement",
            )
            is PlannedNotification.StatementPaymentCheck -> Triple(
                s(R.string.notif_statement_check_title), s(R.string.notif_statement_check_body, item.cardName, money(item.amount)), "creditCardStatement",
            )
            is PlannedNotification.NegativeBalanceTomorrow -> {
                // Day and month in the order of the phone's REGION (en_GB is day first), as iOS does.
                val date = item.day.format(com.arthurrios.finova.ui.format.LocaleDates.numericDayMonth())
                Triple(s(R.string.notif_negative_title), s(R.string.notif_negative_tomorrow, date), "negativeBalance")
            }
        }
    }

    /** Opens the app on what the notification is about, and marks it read in the history. */
    private fun openApp(notificationId: String, target: String?): PendingIntent = PendingIntent.getActivity(
        context, notificationId.hashCode(),
        Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_NOTIFICATION_ID, notificationId)
            .putExtra(EXTRA_TARGET, target),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        // Created again every run: Android keeps the user's settings and only updates the name,
        // so a language change also renames the channel.
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, context.getString(R.string.notif_channel_name), NotificationManager.IMPORTANCE_DEFAULT),
        )
    }

    companion object {
        /** [base] with the app's own language applied, when the user picked one. */
        fun inAppLanguage(base: Context): Context {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return base
            val locales = base.getSystemService(android.app.LocaleManager::class.java)?.applicationLocales
            if (locales == null || locales.isEmpty) return base
            val config = android.content.res.Configuration(base.resources.configuration)
            config.setLocales(locales)
            return base.createConfigurationContext(config)
        }

        private const val CHANNEL_ID = "finova_reminders"
        const val EXTRA_NOTIFICATION_ID = "finova.notification.id"
        const val EXTRA_TARGET = "finova.notification.target"
    }
}
