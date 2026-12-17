package com.arthurrios.finova.debug

import com.google.firebase.appcheck.FirebaseAppCheck
import com.google.firebase.appcheck.debug.DebugAppCheckProviderFactory

/**
 * Debug builds: the App Check debug provider. Its token shows in logcat once; add it in the Firebase
 * console (App Check → Apps → Manage debug tokens) to call the notice relay from a debug build.
 */
object AppCheckSetup {
    fun install() {
        runCatching { FirebaseAppCheck.getInstance().installAppCheckProviderFactory(DebugAppCheckProviderFactory.getInstance()) }
    }
}
