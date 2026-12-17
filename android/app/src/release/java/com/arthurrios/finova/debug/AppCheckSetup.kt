package com.arthurrios.finova.debug

import com.google.firebase.appcheck.FirebaseAppCheck
import com.google.firebase.appcheck.playintegrity.PlayIntegrityAppCheckProviderFactory

/**
 * Release builds: App Check with Play Integrity. The Android app must be registered for Play
 * Integrity in the Firebase console (App Check), or the notice relay refuses every call.
 */
object AppCheckSetup {
    fun install() {
        runCatching { FirebaseAppCheck.getInstance().installAppCheckProviderFactory(PlayIntegrityAppCheckProviderFactory.getInstance()) }
    }
}
