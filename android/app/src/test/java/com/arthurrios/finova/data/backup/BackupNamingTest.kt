package com.arthurrios.finova.data.backup

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BackupNamingTest {
    @Test fun `a name round-trips, also with a hyphen in the tag`() {
        val name = BackupNaming.fileName(BackupNaming.PRE_RESTORE, 1_796_861_979)
        assertEquals("Finova-pre-restore-1796861979.db", name)
        assertEquals(BackupNaming.Parsed("pre-restore", 1_796_861_979), BackupNaming.parse(name))
    }

    @Test fun `other files in the folder are not backups`() {
        assertNull(BackupNaming.parse("pending-restore.txt"))
        assertNull(BackupNaming.parse("Finova-manual-1796861979.json"))
        assertNull(BackupNaming.parse("Finova-manual-1796861979.db.tmp"))
        assertNull(BackupNaming.parse("Finova-manual-1796861979.db-wal"))
        assertNull(BackupNaming.parse("Finova--1796861979.db"))
    }

    @Test(expected = IllegalArgumentException::class)
    fun `a tag with a path in it is refused`() {
        BackupNaming.fileName("../x", 1)
    }

    @Test fun `the restore marker may only name a backup in the folder`() {
        assertTrue(BackupNaming.isSafeMarkerTarget("Finova-manual-1.db"))
        assertFalse(BackupNaming.isSafeMarkerTarget("../finova_abc.db"))
        assertFalse(BackupNaming.isSafeMarkerTarget("/data/data/x/Finova-manual-1.db"))
        assertFalse(BackupNaming.isSafeMarkerTarget("sub/Finova-manual-1.db"))
        assertFalse(BackupNaming.isSafeMarkerTarget(""))
    }

    @Test fun `prune keeps the newest five of each tag`() {
        val manual = (1L..7L).map { BackupNaming.fileName(BackupNaming.MANUAL, it) }
        val preRestore = (1L..3L).map { BackupNaming.fileName(BackupNaming.PRE_RESTORE, it) }
        val names = manual + preRestore + listOf("pending-restore.txt", "Finova-manual-1.json")
        assertEquals(
            setOf("Finova-manual-1.db", "Finova-manual-2.db"),
            BackupNaming.pruneCandidates(names).toSet(),
        )
    }
}
