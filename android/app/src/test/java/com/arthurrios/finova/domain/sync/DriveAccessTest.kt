package com.arthurrios.finova.domain.sync

import com.arthurrios.finova.data.sync.GoogleDriveAuth
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Plan step 6: groups ask `drive.file` (only the group's files), never the whole Drive, personal sync keeps `drive.appdata`, as on iOS. */
class DriveAccessTest {
    private fun iosScope(name: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null && !File(dir, "Finova/Sources/Core/Sync/DriveRESTClient.swift").exists()) dir = dir.parentFile
        val swift = File(requireNotNull(dir) { "iOS sources not found" }, "Finova/Sources/Core/Sync/DriveRESTClient.swift").readText()
        return Regex("static let $name = \"([^\"]+)\"").find(swift)!!.groupValues[1]
    }

    @Test fun theScopesAreTheIphoneOnes() {
        assertEquals(iosScope("scope"), DriveAccess.PERSONAL.scope)
        assertEquals(iosScope("groupScope"), DriveAccess.GROUPS.scope)
        assertEquals(GoogleDriveAuth.SCOPE, DriveAccess.PERSONAL.scope)
        assertEquals(GoogleDriveAuth.GROUP_SCOPE, DriveAccess.GROUPS.scope)
    }

    @Test fun noSignInAsksForTheWholeDrive() {
        assertEquals("https://www.googleapis.com/auth/drive.file", DriveAccess.GROUPS.scope)
        assertTrue(DriveAccess.entries.none { it.scope == DriveAccess.FULL_DRIVE })
        assertEquals(iosScope("fullDriveScope"), DriveAccess.FULL_DRIVE)
    }

    @Test fun personalSyncKeepsItsSavedState() {
        assertEquals("https://www.googleapis.com/auth/drive.appdata", DriveAccess.PERSONAL.scope)
        assertEquals("the personal state stays where it was before groups", "sync_drive", DriveAccess.PERSONAL.prefsName)
        assertNotEquals(DriveAccess.PERSONAL.prefsName, DriveAccess.GROUPS.prefsName)
    }

    @Test fun eachSignInNeedsItsOwnScopeGranted() {
        val personalOnly = listOf("https://www.googleapis.com/auth/drive.appdata", "email")
        assertTrue(DriveAccess.PERSONAL.isGranted(personalOnly))
        assertFalse(DriveAccess.GROUPS.isGranted(personalOnly))
        val both = personalOnly + "https://www.googleapis.com/auth/drive.file"
        assertTrue(DriveAccess.GROUPS.isGranted(both))
        assertTrue(DriveAccess.PERSONAL.isGranted(both))
        // A login from before 2027 still works.
        assertTrue(DriveAccess.GROUPS.isGranted(listOf(DriveAccess.FULL_DRIVE)))
        assertFalse(DriveAccess.PERSONAL.isGranted(listOf(DriveAccess.FULL_DRIVE)))
    }
}
