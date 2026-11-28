package com.arthurrios.finova.ads

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AdsPolicyTest {
    private val day = 24L * 60 * 60 * 1000
    private val on = AdsRemoteValues(enabled = true)

    @Test fun defaultsFollowTheOneConstant() {
        assertEquals(ADS_ENABLED_BY_DEFAULT, AdsRemoteValues.DEFAULTS.enabled)
        assertEquals(ADS_ENABLED_BY_DEFAULT, AdsRemoteValues.defaultsMap()[AdsRemoteValues.KEY_ENABLED])
    }

    @Test fun remoteSwitchOffKeepsAdsOff() {
        val off = AdsRemoteValues(enabled = false)
        assertFalse(AdsPolicy.adsAllowed(off, forced = false, firstLaunchMillis = 0, nowMillis = 100 * day))
    }

    @Test fun graceDaysHoldAdsBackForNewInstalls() {
        assertFalse(AdsPolicy.adsAllowed(on, false, firstLaunchMillis = 0, nowMillis = 3 * day - 1))
        assertTrue(AdsPolicy.adsAllowed(on, false, firstLaunchMillis = 0, nowMillis = 3 * day))
        assertTrue(AdsPolicy.adsAllowed(on.copy(graceDays = 0), false, firstLaunchMillis = 5, nowMillis = 5))
    }

    @Test fun forcedSkipsSwitchAndGrace() {
        assertTrue(AdsPolicy.adsAllowed(AdsRemoteValues(enabled = false), forced = true, firstLaunchMillis = 10, nowMillis = 10))
        assertTrue(AdsPolicy.placementAllowed(AdPlacement.DASHBOARD, on.copy(dashboardEnabled = false), forced = true))
    }

    @Test fun placementsFollowTheirSwitch() {
        assertFalse(AdsPolicy.placementAllowed(AdPlacement.DASHBOARD, on.copy(dashboardEnabled = false), false))
        assertTrue(AdsPolicy.placementAllowed(AdPlacement.SETTINGS, on.copy(dashboardEnabled = false), false))
        assertFalse(AdsPolicy.placementAllowed(AdPlacement.SETTINGS, on.copy(settingsEnabled = false), false))
    }

    @Test fun dashboardAdOnlyUnderTheThirdRow() {
        assertNull(AdsPolicy.dashboardAdAfterRow(0))
        assertNull(AdsPolicy.dashboardAdAfterRow(2))
        assertEquals(2, AdsPolicy.dashboardAdAfterRow(3))
        assertEquals(2, AdsPolicy.dashboardAdAfterRow(40))
    }

    @Test fun loadedAdIsReusedForTheRefreshWindow() {
        assertTrue(AdsPolicy.needsReload(null, 0, 60))
        assertFalse(AdsPolicy.needsReload(1_000, 60_999, 60))
        assertTrue(AdsPolicy.needsReload(1_000, 61_000, 60))
    }

    @Test fun adFreeListMatchesTheSignedInUidOnly() {
        val list = " uidA , uidB,uidC "
        assertTrue(AdsPolicy.isAdFree("uidB", list))
        assertTrue(AdsPolicy.isAdFree("uidA", list))
        assertFalse(AdsPolicy.isAdFree("uidD", list))
        assertFalse(AdsPolicy.isAdFree("uid", list)) // no partial matches
        assertFalse(AdsPolicy.isAdFree(null, list))
        assertFalse(AdsPolicy.isAdFree("", ""))
        assertFalse(AdsPolicy.isAdFree("uidA", AdsRemoteValues.DEFAULTS.disabledUids))
        assertEquals("", AdsRemoteValues.defaultsMap()[AdsRemoteValues.KEY_DISABLED_UIDS])
    }
}
