package com.arthurrios.finova.data.groups

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.os.Build
import com.arthurrios.finova.R

/** The "Family group" notification channel of group alerts and group runs. */
object GroupNoticeChannel {
    const val ID = "family_group"

    fun ensure(context: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(ID) != null) return
        manager.createNotificationChannel(
            NotificationChannel(ID, context.getString(R.string.groups_push_channel), NotificationManager.IMPORTANCE_DEFAULT),
        )
    }
}

/** Posts group alerts on the "Family group" channel. Title "Nituva" when the notice has none. */
class GroupNoticePoster(private val context: Context) {
    private val canPost: Boolean
        get() = Build.VERSION.SDK_INT < 33 || androidx.core.content.ContextCompat.checkSelfPermission(
            context, android.Manifest.permission.POST_NOTIFICATIONS,
        ) == android.content.pm.PackageManager.PERMISSION_GRANTED

    fun show(notice: com.arthurrios.finova.domain.groups.IncomingNotice.Show) = post(
        id = notice.id, groupId = notice.groupId, title = notice.title, body = notice.body,
        extras = android.os.Bundle().apply {
            putString(com.arthurrios.finova.domain.groups.GroupActivityNotifier.GROUP_ID_KEY, notice.groupId)
            putString("type", com.arthurrios.finova.domain.groups.GroupActivityNotifier.CATEGORY_IDENTIFIER)
            putString("noticeId", notice.id)
            if (notice.details.isNotEmpty()) putStringArray(com.arthurrios.finova.domain.groups.GroupActivityNotifier.DETAILS_KEY, notice.details.toTypedArray())
            putStringArray(com.arthurrios.finova.domain.groups.GroupActivityNotifier.ROWS_KEY, notice.rows.toTypedArray())
        },
    )

    /** The box did not open: the same generic text as the iPhone. */
    fun generic() = post(id = "generic", groupId = null, title = "", body = context.getString(R.string.groups_push_alert_body), extras = android.os.Bundle())

    /** A local text (the owner's code check of a new phone). */
    fun local(groupId: String, id: String, body: String) = post(id, groupId, "", body, android.os.Bundle().apply {
        putString(com.arthurrios.finova.domain.groups.GroupActivityNotifier.GROUP_ID_KEY, groupId)
    })

    /** Takes an alert away whose reason is over. */
    fun clear(id: String) {
        runCatching {
            androidx.core.app.NotificationManagerCompat.from(context)
                .cancel(com.arthurrios.finova.domain.groups.GroupActivityNotifier.IDENTIFIER_PREFIX + id, 0)
        }
    }

    private fun post(id: String, groupId: String?, title: String, body: String, extras: android.os.Bundle) {
        if (!canPost) return
        GroupNoticeChannel.ensure(context)
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)?.apply { putExtras(extras) }
        val tap = open?.let {
            android.app.PendingIntent.getActivity(
                context, id.hashCode(), it,
                android.app.PendingIntent.FLAG_UPDATE_CURRENT or android.app.PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val notice = androidx.core.app.NotificationCompat.Builder(context, GroupNoticeChannel.ID)
            .setSmallIcon(R.drawable.ic_bell)
            .setContentTitle(title.ifEmpty { APP_NAME })
            .setContentText(body)
            .setStyle(androidx.core.app.NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .addExtras(extras)
            .apply { if (groupId != null) setGroup("group-activity.$groupId") }
            .apply { if (tap != null) setContentIntent(tap) }
            .build()
        runCatching {
            androidx.core.app.NotificationManagerCompat.from(context)
                .notify(com.arthurrios.finova.domain.groups.GroupActivityNotifier.IDENTIFIER_PREFIX + id, 0, notice)
        }
    }

    private companion object {
        const val APP_NAME = "Nituva"
    }
}
