package com.arthurrios.finova.data.db

import org.junit.Assert.assertNotEquals
import org.junit.Test

/**
 * A phone kept the rows of an account deleted on another device (it only signed out), some still
 * pending. A DIFFERENT login then signs in: sync opens only that login's own database file
 * (`SyncController.runOnce` uses `databases.forUser(account)`), so the old rows can never be sent
 * to the new login's Drive space.
 */
class PerLoginDatabaseTest {
    @Test
    fun eachLoginHasItsOwnDatabaseFile() {
        assertNotEquals(FinovaDatabase.fileName("deleted-account"), FinovaDatabase.fileName("new-login"))
    }
}
