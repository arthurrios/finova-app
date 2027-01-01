package com.arthurrios.finova.data.backup

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.UserDatabaseProvider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

/**
 * Real SQLite and a real Room database, on a device. Each test uses its own made-up account, so the
 * app's own data on the device is never touched.
 */
@RunWith(AndroidJUnit4::class)
class BackupServiceDeviceTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val uid = "backup-test-" + UUID.randomUUID()
    private lateinit var provider: UserDatabaseProvider
    private lateinit var service: BackupService
    private val tagPrefs get() = context.getSharedPreferences("allocation_tags", Context.MODE_PRIVATE)

    @Before fun setUp() {
        provider = UserDatabaseProvider(context)
        service = BackupService.forUser(context, uid)
    }

    @After fun tearDown() {
        provider.close()
        context.deleteDatabase(FinovaDatabase.fileName(uid))
        service.directory.deleteRecursively()
        tagPrefs.edit().remove("allocationTagBook_v1_$uid").commit()
        context.getSharedPreferences("finova_backups", Context.MODE_PRIVATE).edit().remove("lastRestoreOutcome_$uid").commit()
    }

    private fun db() = provider.forUser(uid)

    private fun insert(count: Int, title: String = "row") {
        val sql = db().openHelper.writableDatabase
        repeat(count) {
            sql.execSQL(
                "INSERT INTO transactions (title, category, type, amount, date, budget_month, is_recurring, has_installments, " +
                    "is_statement_overridden, is_early_payment, is_cancellation_refund, is_statement_payment, business_day_rule, created_at) " +
                    "VALUES (?, 'food', 'expense', 1000, 0, 202612, 0, 0, 0, 0, 0, 0, 'none', 0)",
                arrayOf(title),
            )
        }
    }

    private fun liveCount(): Int =
        db().openHelper.readableDatabase.query("SELECT count(*) FROM transactions").use { it.moveToFirst(); it.getInt(0) }

    @Test fun backupOfAnOpenDatabaseHoldsEveryRow() {
        insert(30)
        val backup = service.createBackup(db())
        assertEquals(30, backup.transactionCount)
        assertEquals(BackupNaming.MANUAL, backup.tag)
        assertTrue(File(service.directory, backup.file.nameWithoutExtension + ".json").exists())
        assertFalse(File(backup.file.path + "-wal").exists())
        BackupService.validate(backup.file, FinovaDatabase.VERSION)
        assertEquals(listOf(backup.file), service.list().map { it.file })
    }

    @Test fun stagedRestoreSwapsTheDataAndKeepsTheOldDataAsABackup() {
        insert(10)
        tagPrefs.edit().putString("allocationTagBook_v1_$uid", "tags-at-backup").commit()
        val backup = service.createBackup(db())
        insert(5)
        tagPrefs.edit().putString("allocationTagBook_v1_$uid", "tags-now").commit()
        assertEquals(15, liveCount())

        service.stageRestore(backup.file)
        assertTrue(service.hasPendingRestore)
        provider.close()

        // The next open runs the restore.
        assertEquals(10, liveCount())
        assertFalse(service.hasPendingRestore)
        assertEquals("tags-at-backup", tagPrefs.getString("allocationTagBook_v1_$uid", null))
        assertEquals(RestoreOutcome.RESTORED, service.takeLastRestoreOutcome())
        assertNull(service.takeLastRestoreOutcome())

        val before = service.list().single { it.tag == BackupNaming.PRE_RESTORE }
        assertEquals(15, before.transactionCount)

        // And back again: the undo.
        service.stageRestore(before.file)
        provider.close()
        assertEquals(15, liveCount())
        assertEquals("tags-now", tagPrefs.getString("allocationTagBook_v1_$uid", null))
    }

    @Test fun deleteRemovesTheBackupAndItsTagsButNotTheOneWaitingToRestore() {
        insert(3)
        val old = service.createBackup(db())
        val kept = service.createBackup(db())

        assertTrue(service.delete(old.file))
        assertEquals(listOf(kept.file), service.list().map { it.file })
        assertFalse(File(service.directory, old.file.nameWithoutExtension + ".json").exists())
        assertTrue(File(service.directory, kept.file.nameWithoutExtension + ".json").exists())

        service.stageRestore(kept.file)
        assertFalse(service.delete(kept.file))
        assertTrue(kept.file.exists())
        service.cancelPendingRestore()
        assertTrue(service.delete(kept.file))

        assertFalse(service.delete(context.getDatabasePath(FinovaDatabase.fileName(uid))))
        assertEquals(3, liveCount())
    }

    @Test fun aMarkerThatPointsOutsideTheFolderChangesNothing() {
        insert(4)
        provider.close()
        service.directory.mkdirs()
        File(service.directory, BackupService.MARKER).writeText("../../databases/" + FinovaDatabase.fileName(uid))
        assertEquals(4, liveCount())
        assertFalse(service.hasPendingRestore)
        assertEquals(RestoreOutcome.FAILED_KEPT_CURRENT, service.takeLastRestoreOutcome())
    }

    @Test fun aDamagedBackupIsRefusedAtStageAndAtRestore() {
        insert(3)
        val backup = service.createBackup(db())
        // Break the file after the header.
        backup.file.writeBytes(backup.file.readBytes().copyOf(200))
        try {
            service.stageRestore(backup.file)
            fail("A damaged file was staged")
        } catch (e: BackupException) {
            assertTrue(e.error == BackupError.DAMAGED || e.error == BackupError.MISSING_TABLES)
        }
        // Even with a marker written by hand, the restore keeps the current data.
        File(service.directory, BackupService.MARKER).writeText(backup.file.name)
        provider.close()
        assertEquals(3, liveCount())
        assertEquals(RestoreOutcome.FAILED_KEPT_CURRENT, service.takeLastRestoreOutcome())
    }

    @Test fun importRefusesAFileThatIsNotADatabase() {
        try {
            service.importBackup("not a database".byteInputStream())
            fail("A text file was imported")
        } catch (e: BackupException) {
            assertEquals(BackupError.NOT_A_DATABASE, e.error)
        }
        assertTrue(service.list().isEmpty())
    }

    @Test fun importRefusesABackupFromANewerApp() {
        insert(2)
        val backup = service.createBackup(db())
        val newer = File(context.cacheDir, "newer-$uid.db")
        backup.file.copyTo(newer, overwrite = true)
        android.database.sqlite.SQLiteDatabase.openDatabase(newer.path, null, 0).use { it.version = FinovaDatabase.VERSION + 1 }
        try {
            service.importBackup(newer.inputStream())
            fail("A newer backup was imported")
        } catch (e: BackupException) {
            assertEquals(BackupError.MADE_BY_NEWER_APP, e.error)
        } finally {
            newer.delete()
        }
    }

    @Test fun anImportedBackupCanBeRestored() {
        insert(6)
        val source = service.createBackup(db())
        val imported = service.importBackup(source.file.inputStream())
        assertEquals(BackupNaming.IMPORTED, imported.tag)
        assertEquals(6, imported.transactionCount)
        insert(1)
        service.stageRestore(imported.file)
        provider.close()
        assertEquals(6, liveCount())
    }

    @Test fun cancelLeavesTheDataAlone() {
        insert(2)
        val backup = service.createBackup(db())
        insert(2)
        service.stageRestore(backup.file)
        service.cancelPendingRestore()
        provider.close()
        assertEquals(4, liveCount())
        assertNull(service.takeLastRestoreOutcome())
    }
}
