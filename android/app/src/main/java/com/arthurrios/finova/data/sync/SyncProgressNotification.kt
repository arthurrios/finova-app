package com.arthurrios.finova.data.sync

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.arthurrios.finova.MainActivity
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.sync.SyncNotificationPlan.Content
import com.arthurrios.finova.domain.sync.SyncNotificationPlan.Kind
import com.arthurrios.finova.domain.sync.SyncNotificationPlan.Step
import java.text.NumberFormat

/**
 * The Android version of the iOS sync Live Activity: an ongoing notification with a progress bar.
 *
 * - Android 16 and newer: a Live Update (`Notification.ProgressStyle`, promoted ongoing). It shows at
 *   the top of the lock screen and as a chip in the status bar, like a Live Activity.
 * - Android 8 to 15: an ongoing notification with a plain progress bar (`NotificationCompat`).
 *
 * The same words as the iOS Live Activity (en + pt-BR).
 */
class SyncProgressNotification(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    fun ensureChannel() {
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        // Default importance: a Live Update must not be "min" or "low"; no sound for progress (onlyAlertOnce).
        val channel = NotificationChannel(CHANNEL_ID, context.getString(R.string.sync_channel_name), NotificationManager.IMPORTANCE_DEFAULT)
        channel.description = context.getString(R.string.sync_channel_description)
        channel.setSound(null, null)
        channel.enableVibration(false)
        manager.createNotificationChannel(channel)
    }

    private val canPost: Boolean
        get() = Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    /** The notification for [content]. Also used as the foreground-work notification. */
    fun build(content: Content): Notification {
        ensureChannel()
        val title = context.getString(
            when {
                content.step == Step.DONE -> R.string.sync_title_done
                content.step == Step.FAILED -> R.string.sync_title_failed
                content.kind == Kind.FIRST -> R.string.sync_title_first
                else -> R.string.sync_title_catch_up
            },
        )
        val text = detail(content)
        val open = PendingIntent.getActivity(
            context, 0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return if (Build.VERSION.SDK_INT >= 36) liveUpdate(content, title, text, open) else classic(content, title, text, open)
    }

    @SuppressLint("NewApi")
    private fun liveUpdate(content: Content, title: String, text: String, open: PendingIntent): Notification {
        val percent = content.percent
        val style = Notification.ProgressStyle()
            .setProgressSegments(listOf(Notification.ProgressStyle.Segment(100).setColor(ACCENT)))
            .setStyledByProgress(true)
        if (percent == null) style.setProgressIndeterminate(true) else style.setProgress(percent)
        val builder = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_sync)
            .setContentTitle(title)
            .setContentText(text)
            .setSubText(context.getString(R.string.sync_place_drive))
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setStyle(style)
        if (content.isEnd) {
            builder.setOngoing(false).setAutoCancel(true).setTimeoutAfter(END_VISIBLE_MILLIS)
        } else {
            // A Live Update: ongoing, promoted, with the percent as the status-bar chip text.
            // "Request promoted ongoing" (Android 16): the extra NotificationCompat.setRequestPromotedOngoing
            // sets; the platform builder of compileSdk 36 has no setter for it yet.
            builder.setOngoing(true).addExtras(android.os.Bundle().apply { putBoolean(EXTRA_REQUEST_PROMOTED_ONGOING, true) })
            percent?.let { builder.setShortCriticalText("$it%") }
        }
        return builder.build()
    }

    private fun classic(content: Content, title: String, text: String, open: PendingIntent): Notification {
        val percent = content.percent
        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_sync)
            .setContentTitle(title)
            .setContentText(text)
            .setSubText(context.getString(R.string.sync_place_drive))
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setColor(ACCENT)
        if (content.isEnd) {
            builder.setOngoing(false).setAutoCancel(true).setTimeoutAfter(END_VISIBLE_MILLIS)
        } else {
            builder.setOngoing(true).setProgress(100, percent ?: 0, percent == null)
        }
        return builder.build()
    }

    private fun detail(content: Content): String {
        val number = NumberFormat.getIntegerInstance()
        val count = number.format(content.count)
        val total = number.format(content.total)
        return when (content.step) {
            Step.CONNECTING -> context.getString(R.string.sync_step_connecting)
            Step.RECEIVING -> context.getString(R.string.sync_step_receiving, count)
            Step.SAVING -> context.getString(R.string.sync_step_saving, count, total)
            Step.SENDING -> context.getString(R.string.sync_step_sending, count, total)
            Step.DONE -> context.getString(R.string.sync_step_done, context.getString(R.string.sync_place_drive))
            Step.FAILED -> context.getString(R.string.sync_step_failed)
        }
    }

    @SuppressLint("MissingPermission")
    fun show(content: Content) {
        if (canPost) manager.notify(NOTIFICATION_ID, build(content))
    }

    /**
     * The last state ("Sync done", "Sync stopped"), for a few seconds. Its own id: the progress one
     * belongs to the worker's foreground job, which the system removes when the job ends.
     */
    @SuppressLint("MissingPermission")
    fun showEnd(content: Content) {
        manager.cancel(NOTIFICATION_ID)
        if (canPost) manager.notify(END_NOTIFICATION_ID, build(content))
    }

    fun cancel() = manager.cancel(NOTIFICATION_ID)

    companion object {
        const val CHANNEL_ID = "nituva_sync_progress"
        const val NOTIFICATION_ID = 7301
        const val END_NOTIFICATION_ID = 7302
        private const val EXTRA_REQUEST_PROMOTED_ONGOING = "android.requestPromotedOngoing"
        /** The "done" state stays a few seconds, like the iOS activity, then goes. */
        const val END_VISIBLE_MILLIS = 4_000L
        /** Nituva magenta (Colors.mainMagenta). */
        private const val ACCENT = 0xFFDA4BDD.toInt()
    }
}
