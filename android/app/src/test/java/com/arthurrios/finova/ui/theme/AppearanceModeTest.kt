package com.arthurrios.finova.ui.theme

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AppearanceModeTest {
    @Test fun defaultAndUnknownFollowThePhone() {
        assertEquals(AppearanceMode.System, AppearanceMode.fromKey(null))
        assertEquals(AppearanceMode.System, AppearanceMode.fromKey("sepia"))
    }

    @Test fun keysMatchIos() {
        assertEquals(listOf("system", "light", "dark"), AppearanceMode.entries.map { it.key })
    }

    @Test fun choiceOverridesThePhone() {
        assertTrue(AppearanceMode.System.isDark(systemDark = true))
        assertFalse(AppearanceMode.System.isDark(systemDark = false))
        assertFalse(AppearanceMode.Light.isDark(systemDark = true))
        assertTrue(AppearanceMode.Dark.isDark(systemDark = false))
    }
}
