package com.arthurrios.finova.notifications

import android.content.Context
import android.util.Log
import androidx.room.InvalidationTracker
import com.arthurrios.finova.AppContainer
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.domain.notifications.NotificationPlanner
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Keeps the reminders in the notification shade true to the data. Android sends reminders from the
 * 08:00 [DailyNotificationWorker], which reads the data at that moment, so nothing is scheduled per
 * row ahead of time; what can go stale is a reminder ALREADY showing when its row is deleted or
 * edited (here, on another device through Drive sync, or by a restore). This one sweep covers every
 * such path: it runs at app start/foreground, after each sync apply, before the morning send, and a
 * moment after any local write to the tables a reminder is built from.
 */
class ReminderSweep(private val context: Context, private val container: AppContainer) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Mutex()
    private var pending: Job? = null
    private var watched: Pair<FinovaDatabase, InvalidationTracker.Observer>? = null

    /** Now. Cheap when no reminder is showing: one read of the shade, no database read. */
    suspend fun run(): Int = lock.withLock {
        val notifier = FinovaNotifier(context)
        if (!notifier.hasShownReminders()) return 0
        val repo = container.financeRepository(com.arthurrios.finova.data.db.DataSpace.PERSONAL)
        val rows = repo.everyRow.first()
        val mainRows = repo.ledgerRows.first()
        val statements = repo.statements.first()
        val cards = repo.allCards.first()
        val offset = repo.balanceOffset.first()
        val prefs = container.notificationSettings.preferences.value
        val remindersOff = personalRemindersOff(container)
        val groups = groupReminders(container)
        notifier.reconcile(container.settings.currencyCode) { day ->
            NotificationPlanner.plan(day, rows, statements, cards, offset, prefs, forSweep = true, balanceRows = mainRows, personalRemindersOff = remindersOff, groups = groups)
        }.also { if (it > 0) Log.i(TAG, "Reminder sweep fixed $it reminder(s)") }
    }

    /** Soon, once a burst of writes settles. Never throws. */
    fun runSoon(delayMillis: Long = DEBOUNCE_MILLIS) {
        synchronized(this) {
            pending?.cancel()
            pending = scope.launch {
                delay(delayMillis)
                runCatching { run() }.onFailure { Log.w(TAG, "Reminder sweep failed", it) }
            }
        }
    }

    /** Sweeps after any write to the signed-in account's reminder tables, from any path. */
    @Synchronized
    fun watchCurrentAccount() {
        // Signed out (login screen): no account to watch, and no local database is opened for it.
        val noFirebase = com.google.firebase.FirebaseApp.getApps(context).isEmpty()
        if (!noFirebase && container.authRepository.currentUser() == null) return
        val db = container.currentDatabase()
        if (watched?.first === db) return
        watched?.let { (old, observer) -> runCatching { old.invalidationTracker.removeObserver(observer) } }
        val observer = object : InvalidationTracker.Observer(WATCHED_TABLES) {
            override fun onInvalidated(tables: Set<String>) = runSoon()
        }
        db.invalidationTracker.addObserver(observer)
        watched = db to observer
    }

    companion object {
        /**
         * The login's synced personal "Reminders" switch (SyncedSettings). The morning send and this
         * sweep both read it here, so they apply the same rule. Unreadable → on (iOS default).
         */
        fun personalRemindersOff(container: AppContainer): Boolean = runCatching {
            com.arthurrios.finova.data.sync.SyncedSettings.personalRemindersOff(container.currentDatabase().openHelper.readableDatabase)
        }.getOrDefault(false)

        /** The rows of every family group of this login whose "Reminders" switch is on (iOS `ReminderEligibility`). */
        suspend fun groupReminders(container: AppContainer): List<NotificationPlanner.GroupReminders> = runCatching {
            val account = container.groups.account() ?: return emptyList()
            val db = container.currentDatabase().openHelper.readableDatabase
            val appCurrency = container.settings.currencyCode
            container.groups.groups(account).filter { it.activeMember(account) != null }
                .filterNot { com.arthurrios.finova.data.sync.SyncedSettings.groupRemindersOff(db, it.id) }
                .map { group ->
                    NotificationPlanner.GroupReminders(
                        group.id, group.currency.takeIf { !it.equals(appCurrency, ignoreCase = true) },
                        container.financeRepository(com.arthurrios.finova.data.db.DataSpace(group.id, account)).everyRow.first(),
                    )
                }
        }.onFailure { Log.w(TAG, "Group reminders not read", it) }.getOrDefault(emptyList())

        private const val TAG = "NituvaReminders"
        private const val DEBOUNCE_MILLIS = 1_500L
        /** What a reminder's text and day come from. */
        private val WATCHED_TABLES = arrayOf("transactions", "recurring_exclusions", "credit_card_statements", "credit_cards", "user_settings")
    }
}
