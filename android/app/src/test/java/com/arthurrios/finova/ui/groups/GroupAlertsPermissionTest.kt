package com.arthurrios.finova.ui.groups

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class GroupAlertsPermissionTest {
    @Test fun askOnlyOnAndroid13AndUpAndOnlyWhenNotGranted() {
        assertTrue(GroupAlertsPermission.shouldAsk(33, granted = false))
        assertTrue(GroupAlertsPermission.shouldAsk(36, granted = false))
        assertFalse(GroupAlertsPermission.shouldAsk(36, granted = true))
        assertFalse("Android 12 and older: granted at install", GroupAlertsPermission.shouldAsk(32, granted = false))
    }

    @Test fun theGroupAskIsNotInTheLaunchPath() {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null && !File(dir, "app/src/main").isDirectory) dir = dir.parentFile
        val main = File(requireNotNull(dir), "app/src/main/java")
        val callers = main.walk().filter { it.isFile && it.extension == "kt" && it.readText().contains("rememberGroupAlertsPermissionAsk(") }
            .map { it.name }.toSet()
        assertTrue("only the group screens call it: $callers", callers.all { it == "GroupAlertsPermission.kt" || it.startsWith("Group") })
        assertFalse(File(main, "com/arthurrios/finova/ui/navigation/FinovaNavHost.kt").readText().contains("rememberGroupAlertsPermissionAsk"))
    }
}
