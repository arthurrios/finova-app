package com.arthurrios.finova.data.sync

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.arthurrios.finova.domain.sync.SyncNotificationPlan.Content
import com.arthurrios.finova.domain.sync.SyncNotificationPlan.Kind
import com.arthurrios.finova.domain.sync.SyncNotificationPlan.Step
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The sync progress notification on a real device: each step is posted and found in the shade.
 * Pass `-e holdMillis 6000` to keep each step on screen (for screenshots).
 */
@RunWith(AndroidJUnit4::class)
class SyncNotificationDeviceTest {
    private val context: Context = ApplicationProvider.getApplicationContext()

    @Test fun everyStepPostsAndTheEndReplacesTheProgress() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            instrumentation.uiAutomation.grantRuntimePermission(context.packageName, Manifest.permission.POST_NOTIFICATIONS)
        }
        val hold = InstrumentationRegistry.getArguments().getString("holdMillis")?.toLongOrNull() ?: 300L
        val notification = SyncProgressNotification(context)
        val manager = context.getSystemService(NotificationManager::class.java)
        val steps = listOf(
            Content(Kind.FIRST, Step.RECEIVING, count = 3_400),
            Content(Kind.FIRST, Step.SAVING, count = 3_120, total = 5_200),
            Content(Kind.CATCH_UP, Step.SENDING, count = 90, total = 120),
        )
        for (step in steps) {
            notification.show(step)
            Thread.sleep(hold)
            assertTrue(step.toString(), manager.activeNotifications.any { it.id == SyncProgressNotification.NOTIFICATION_ID })
        }
        notification.showEnd(Content(Kind.FIRST, Step.DONE, count = 5_200, total = 5_200))
        // The end state closes itself after 4 s: look before that.
        Thread.sleep(minOf(hold, 1_500L))
        val active = manager.activeNotifications.map { it.id }
        assertTrue(active.toString(), SyncProgressNotification.END_NOTIFICATION_ID in active)
        assertTrue(active.toString(), SyncProgressNotification.NOTIFICATION_ID !in active)
        Thread.sleep(maxOf(0L, hold - 1_500L))
    }
}
