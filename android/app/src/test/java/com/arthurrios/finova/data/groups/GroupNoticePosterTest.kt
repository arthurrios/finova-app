package com.arthurrios.finova.data.groups

import android.app.Notification
import android.app.NotificationManager
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class, manifest = Config.NONE)
class GroupNoticePosterTest {
    @Test fun `an alert whose reason is over goes, the others stay`() {
        val manager = RuntimeEnvironment.getApplication().getSystemService(NotificationManager::class.java)
        for (tag in listOf("group-activity.move-g", "group-activity.other")) manager.notify(tag, 0, Notification())
        GroupNoticePoster(RuntimeEnvironment.getApplication()).clear("move-g")
        assertEquals(1, shadowOf(manager).size())
        assertEquals(null, shadowOf(manager).getNotification("group-activity.move-g", 0))
    }
}
