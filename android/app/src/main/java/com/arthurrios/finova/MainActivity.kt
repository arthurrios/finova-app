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

    override fun onCreate(savedInstanceState: Bundle?) {
        // Drop the system launch screen the moment the app draws, with no fade: the Compose
        // splash shows the same picture, and a fade would dim the logo for a moment.
        installSplashScreen().setOnExitAnimationListener { it.remove() }
        super.onCreate(savedInstanceState)
        // The app is light only: keep dark bar icons even when the phone is in dark mode, or
        // the status bar's white icons vanish on the light screens.
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.light(LIGHT_NAV_SCRIM, LIGHT_NAV_SCRIM),
        )
        if (isDebuggable() && savedInstanceState == null) DebugEntry.applyLaunchExtras(intent, appContainer)
        // A debug route opens a screen without signing in: start the local account's catalog too.
        if (debugStartRoute() != null) appContainer.categoryRepository()
        if (isDebuggable() && intent.getBooleanExtra("finova.debug.seed", false)) {
            lifecycleScope.launch { DebugSeeder.seedIfEmpty(appContainer.financeRepository(), appContainer.allocationRepository(), fx = appContainer.fx, categories = appContainer.categoryRepository()) }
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
        if (savedInstanceState == null) readNotificationTap(intent)
        setContent {
            FinovaTheme {
                FinovaNavHost(
                    startRoute = debugStartRoute(),
                    notificationTarget = notificationTarget.value,
                    onNotificationTargetOpened = { notificationTarget.value = null },
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Foreign-currency income: lock what reached payday (with that day's rate, even after days
        // closed) and move live rows to the newest rate. Also runs on a cold launch.
        lifecycleScope.launch { appContainer.fx.refresh() }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        readNotificationTap(intent)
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
    }
}
