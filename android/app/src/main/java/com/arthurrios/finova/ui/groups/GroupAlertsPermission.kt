package com.arthurrios.finova.ui.groups

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import com.arthurrios.finova.appContainer

/**
 * Plan step 7f: group alerts need the notification permission on Android 13+. It is asked when the
 * person makes or joins a group (the moment alerts start to matter), never at first launch for
 * groups. A person who said no is not asked again here: the system shows the sheet only when it may.
 */
object GroupAlertsPermission {
    /** Pure rule: ask on Android 13+ (API 33) only, and only while it is not granted. */
    fun shouldAsk(sdkInt: Int, granted: Boolean): Boolean = sdkInt >= 33 && !granted

    fun isGranted(context: Context): Boolean = Build.VERSION.SDK_INT < 33 ||
        ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
}

/**
 * The ask, for the make and join actions of the group screens (plan step 8): call the returned
 * function right after a group is made or joined. When the person allows it, this phone's push
 * address is written in its groups at once.
 */
@Composable
fun rememberGroupAlertsPermissionAsk(): () -> Unit {
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) context.appContainer.groups.refreshPushToken()
    }
    return remember(launcher) {
        {
            if (GroupAlertsPermission.shouldAsk(Build.VERSION.SDK_INT, GroupAlertsPermission.isGranted(context))) {
                launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }
}
