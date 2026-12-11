package com.arthurrios.finova.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private fun lightScheme() = with(FinovaColors.Roles) {
    lightColorScheme(
        primary = MainMagenta.light,
        onPrimary = FinovaColors.TextOnColor,
        error = MainRed.light,
        background = Gray100.light,
        surface = Gray100.light,
        surfaceContainer = Surface.light,
        surfaceContainerHigh = Surface.light,
        surfaceContainerLow = Gray100.light,
        onBackground = Gray700.light,
        onSurface = Gray700.light,
        onSurfaceVariant = Gray500.light,
        outline = Gray300.light,
        outlineVariant = Gray300.light,
    )
}

private fun darkScheme() = with(FinovaColors.Roles) {
    darkColorScheme(
        primary = MainMagenta.dark,
        onPrimary = FinovaColors.TextOnColor,
        error = MainRed.dark,
        background = Gray100.dark,
        surface = Gray100.dark,
        surfaceContainer = Surface.dark,
        // Dialogs and menus (High) and bottom sheets (Low) are the top layer: the lightest grey.
        surfaceContainerHigh = SheetSurface.dark,
        surfaceContainerLow = SheetSurface.dark,
        surfaceContainerHighest = Gray200.dark,
        onBackground = Gray700.dark,
        onSurface = Gray700.dark,
        onSurfaceVariant = Gray500.dark,
        outline = Gray300.dark,
        outlineVariant = Gray300.dark,
        scrim = Color.Black,
    )
}

private val FinovaTypography = Typography(
    headlineLarge = FinovaType.TitleLG,
    titleMedium = FinovaType.TitleMD,
    bodyMedium = FinovaType.TextSM,
    bodySmall = FinovaType.TextXS,
    labelLarge = FinovaType.ButtonMD,
)

/** Follows the phone's light/dark setting unless the user picked Light or Dark in Settings, like iOS. */
@Composable
fun FinovaTheme(darkTheme: Boolean = AppearancePreference.mode.isDark(isSystemInDarkTheme()), content: @Composable () -> Unit) {
    // FinovaColors reads this flag. A phone mode change recreates the activity; a Settings change recomposes.
    if (FinovaColors.isDark != darkTheme) FinovaColors.isDark = darkTheme
    MaterialTheme(
        colorScheme = if (darkTheme) darkScheme() else lightScheme(),
        typography = FinovaTypography,
        content = content,
    )
}
