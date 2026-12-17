package com.arthurrios.finova.data.groups

import com.arthurrios.finova.appContainer
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Family group alerts through Firebase Cloud Messaging. Not exported: only Google Play services
 * delivers to it. The relay (functions/notice.js) sends data-only messages; nothing here trusts
 * them before the box opens with a key of this login's groups.
 */
class NituvaMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        applicationContext.appContainer.groups.onNewToken(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        applicationContext.appContainer.groups.onMessage(message.data)
    }
}
