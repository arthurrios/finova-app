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
