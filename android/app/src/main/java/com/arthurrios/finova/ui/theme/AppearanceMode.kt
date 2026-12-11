package com.arthurrios.finova.ui.theme

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** The theme choice in Settings. [System] (the default) follows the phone, like iOS. */
enum class AppearanceMode(val key: String) {
    System("system"),
    Light("light"),
    Dark("dark");

    fun isDark(systemDark: Boolean): Boolean = when (this) {
        System -> systemDark
        Light -> false
        Dark -> true
    }

    companion object {
        /** A missing or unknown value is [System]. Same keys as iOS `AppearanceMode`. */
        fun fromKey(key: String?): AppearanceMode = entries.firstOrNull { it.key == key } ?: System
    }
}

/** The live choice. MainActivity loads it at start; Settings changes it. FinovaTheme reads it. */
object AppearancePreference {
    var mode by mutableStateOf(AppearanceMode.System)
}
