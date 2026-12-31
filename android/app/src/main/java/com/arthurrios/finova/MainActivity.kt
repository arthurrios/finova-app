package com.arthurrios.finova

import android.content.pm.ApplicationInfo
import android.os.Bundle
import android.graphics.Color
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import com.arthurrios.finova.debug.DebugEntry
import com.arthurrios.finova.debug.DebugSeeder
import kotlinx.coroutines.launch
import com.arthurrios.finova.ui.navigation.FinovaNavHost
import com.arthurrios.finova.ui.theme.FinovaTheme

/** A FragmentActivity because BiometricPrompt needs one. */
class MainActivity : FragmentActivity() {
    /** What a tapped notification asked to open; the nav host opens it once signed in. */
    private val notificationTarget = androidx.compose.runtime.mutableStateOf<String?>(null)

    /** A family group invite link (https://nituva.com/join#d1.… or nituva://join#d1.…) to open. */
    private val joinLink = androidx.compose.runtime.mutableStateOf<String?>(null)

    /** A tapped family group alert: the group to open. */
    private val groupToOpen = androidx.compose.runtime.mutableStateOf<String?>(null)

    /** True while a restore from Settings → Backups runs. No screen opens the database until it ends. */
    private val restoring = androidx.compose.runtime.mutableStateOf(false)
    private var restoreJob: kotlinx.coroutines.Job? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Drop the system launch screen the moment the app draws, with no fade: the Compose
        // splash shows the same picture, and a fade would dim the logo for a moment.
        installSplashScreen().setOnExitAnimationListener { it.remove() }
        super.onCreate(savedInstanceState)
        // Bar icons follow the phone: dark icons on the light screens, light icons in dark mode.
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.auto(LIGHT_NAV_SCRIM, DARK_NAV_SCRIM),
        )
        // A staged restore swaps the database file. That is disk work, so it runs on a background
        // thread, and every screen waits for it (the dashboard then shows the result).
        if (appContainer.backupService().hasPendingRestore) {
            restoring.value = true
            restoreJob = lifecycleScope.launch {
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    appContainer.databases.runPendingRestore(appContainer.currentUid())
                }
                restoring.value = false
            }
        }
        if (isDebuggable() && savedInstanceState == null) DebugEntry.applyLaunchExtras(intent, appContainer)
        // A debug route opens a screen without signing in: start the local account's catalog too.
        if (debugStartRoute() != null) appContainer.categoryRepository()
        if (isDebuggable() && intent.getBooleanExtra("finova.debug.seed", false)) {
            lifecycleScope.launch { restoreJob?.join(); DebugSeeder.seedIfEmpty(appContainer.financeRepository(com.arthurrios.finova.data.db.DataSpace.PERSONAL), appContainer.allocationRepository(com.arthurrios.finova.data.db.DataSpace.PERSONAL), fx = appContainer.fx, categories = appContainer.categoryRepository()) }
        }
        if (isDebuggable() && intent.getBooleanExtra("finova.debug.wallets", false)) {
            lifecycleScope.launch { DebugSeeder.seedWallets(appContainer.wallets, appContainer.fx) }
        }
        // `--ez finova.debug.notify true` runs the morning reminder job now (debug builds).
        if (isDebuggable() && intent.getBooleanExtra("finova.debug.notify", false)) {
            androidx.work.WorkManager.getInstance(this).enqueue(
                androidx.work.OneTimeWorkRequestBuilder<com.arthurrios.finova.notifications.DailyNotificationWorker>().build(),
            )
        }
        if (savedInstanceState == null) { readNotificationTap(intent); readJoinLink(intent) }
        com.arthurrios.finova.ui.theme.AppearancePreference.mode =
            com.arthurrios.finova.ui.theme.AppearanceMode.fromKey(appContainer.settings.appearanceMode)
        setContent {
            val dark = com.arthurrios.finova.ui.theme.AppearancePreference.mode.isDark(androidx.compose.foundation.isSystemInDarkTheme())
            // The bar icons follow the app's theme, which can differ from the phone's.
            androidx.compose.runtime.LaunchedEffect(dark) {
                enableEdgeToEdge(
                    statusBarStyle = if (dark) SystemBarStyle.dark(Color.TRANSPARENT) else SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT),
                    navigationBarStyle = if (dark) SystemBarStyle.dark(DARK_NAV_SCRIM) else SystemBarStyle.light(LIGHT_NAV_SCRIM, DARK_NAV_SCRIM),
                )
            }
            FinovaTheme(darkTheme = dark) {
                if (!restoring.value) FinovaNavHost(
                    startRoute = debugStartRoute(),
                    notificationTarget = notificationTarget.value,
                    onNotificationTargetOpened = { notificationTarget.value = null },
                    joinLink = joinLink.value,
                    groupToOpen = groupToOpen.value,
                    onGroupOpened = { groupToOpen.value = null },
                    onJoinLinkOpened = { joinLink.value = null },
                )
                // Subscriptions (2.0): the paywall and the one-time Founder note, over any screen.
                if (!restoring.value) com.arthurrios.finova.ui.paywall.PaywallHost()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Subscriptions (2.0): Google's guide asks to read purchases again in onResume.
        appContainer.refreshEntitlements()
        // Foreign-currency income: lock what reached payday (with that day's rate, even after days
        // closed) and move live rows to the newest rate. Also runs on a cold launch.
        appContainer.sync.openedAt = System.currentTimeMillis()
        lifecycleScope.launch { restoreJob?.join(); appContainer.fx.refreshAtOpen() }
        // Google Drive sync: a run each time the app comes to the front, once the user is past the
        // login screen (SyncController.onUnlocked).
        lifecycleScope.launch(kotlinx.coroutines.Dispatchers.IO) { restoreJob?.join(); appContainer.sync.onAppForeground() }
        // Family groups: a group run each time the app comes to the front, and after group edits.
        lifecycleScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            restoreJob?.join()
            runCatching { appContainer.groups.onAppForeground() }.onFailure { android.util.Log.w("NituvaGroups", "Group start failed", it) }
        }
        // Reminders already in the shade: drop the ones whose transaction is gone or changed (a delete
        // on another device, a restore, an edit while the app was closed), then watch local writes.
        lifecycleScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            restoreJob?.join()
            runCatching {
                appContainer.reminderSweep.watchCurrentAccount()
                appContainer.reminderSweep.run()
            }.onFailure { android.util.Log.w("NituvaReminders", "Reminder sweep at start failed", it) }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        readNotificationTap(intent)
        readJoinLink(intent)
    }

    private fun readJoinLink(intent: android.content.Intent) {
        intent.getStringExtra(com.arthurrios.finova.domain.groups.GroupActivityNotifier.GROUP_ID_KEY)?.let { groupToOpen.value = it }
        val link = intent.dataString ?: return
        if (com.arthurrios.finova.domain.groups.DriveGroupInvite.parse(link) != null) joinLink.value = link
    }

    /** A tapped notification is read, and its target (a transaction or statement) opens. */
    private fun readNotificationTap(intent: android.content.Intent) {
        intent.getStringExtra(com.arthurrios.finova.notifications.FinovaNotifier.EXTRA_NOTIFICATION_ID)?.let {
            appContainer.notificationHistory().markRead(it)
        }
        notificationTarget.value = intent.getStringExtra(com.arthurrios.finova.notifications.FinovaNotifier.EXTRA_TARGET)
    }

    /**
     * Debug builds only: `adb shell am start -n com.arthurrios.finova/.MainActivity
     * --es finova.debug.route dashboard` opens a screen directly, for checking screens on the
     * emulator without signing in.
     */
    private fun debugStartRoute(): String? =
        if (isDebuggable()) intent.getStringExtra("finova.debug.route") else null

    /** `--ez finova.debug.seed true` fills an empty database with sample data (debug builds). */
    private fun isDebuggable(): Boolean =
        DebugEntry.ENABLED && applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0

    private companion object {
        /** The scrim enableEdgeToEdge puts behind a light three-button navigation bar. */
        val LIGHT_NAV_SCRIM = Color.argb(0xe6, 0xFF, 0xFF, 0xFF)

        /** The same scrim in dark mode: the dark page colour (gray100 dark, #1A1C1A). */
        val DARK_NAV_SCRIM = Color.argb(0xe6, 0x1A, 0x1C, 0x1A)
    }
}
