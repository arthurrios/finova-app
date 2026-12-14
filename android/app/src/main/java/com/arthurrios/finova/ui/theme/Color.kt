package com.arthurrios.finova.ui.theme

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color

/** One colour role with its light and dark value. Mirrors `Colors.Role` on iOS. */
data class ColorRole(val name: String, val light: Color, val dark: Color) {
    /** The value for the mode [FinovaTheme] set. Reads are snapshot state, so screens redraw on a change. */
    val current: Color get() = if (FinovaColors.isDark) dark else light
}

/**
 * The app's colours. Mirrors Finova/Sources/Core/Constants/Colors.swift on iOS: change both together.
 *
 * The app follows the phone's light/dark setting. [FinovaTheme] sets [isDark]; every role below then
 * returns its light or dark value. Reading [isDark] is snapshot state, so composition, layout and
 * drawing (Canvas) all update when the phone changes mode.
 *
 * Rules (WCAG AA, checked by ColorRolesTest and tools/contrast/contrast_report.py):
 * - Text and amounts: at least 4.5:1 on Gray100, Gray200 and Surface in both modes.
 * - Icons, bars and control borders: at least 3:1.
 * - Dark mode is not inverted light mode: dark grey backgrounds, lighter surfaces for elevation,
 *   lighter and slightly less saturated accents.
 */
object FinovaColors {
    var isDark by mutableStateOf(false)
        internal set

    object Roles {
        // Neutrals. The names keep the old scale: 100 is the page, 700 is the main text.
        val Gray100 = ColorRole("gray100 (background)", Color(0xFFF9FBF9), Color(0xFF1A1C1A))
        val Gray200 = ColorRole("gray200 (subtle fill)", Color(0xFFEFF0EF), Color(0xFF111211))
        val Gray300 = ColorRole("gray300 (separator)", Color(0xFFE5E6E5), Color(0xFF333533))
        val Gray400 = ColorRole("gray400 (disabled, placeholder)", Color(0xFFA1A2A1), Color(0xFF808280))
        val Gray500 = ColorRole("gray500 (secondary text)", Color(0xFF676767), Color(0xFFA3A5A3))
        val Gray600 = ColorRole("gray600 (strong secondary text)", Color(0xFF494A49), Color(0xFFC6C8C6))
        val Gray700 = ColorRole("gray700 (primary text)", Color(0xFF0F0F0F), Color(0xFFF2F4F2))
        /** Unchecked boxes and radios, muted status icons and bars that carry meaning (3:1). Plain Gray400 is only for placeholders, disabled states and decoration. */
        val ControlMuted = ColorRole("controlMuted (unchecked controls, muted icons)", Color(0xFF7E807E), Color(0xFF8A8C8A))
        /** The "untagged" chip: a dot on the page and a fill under [TextOnColor] when selected. */
        val UntaggedInk = ColorRole("untaggedInk (untagged chip)", Color(0xFF676767), Color(0xFF727472))
        val Surface = ColorRole("surface (cards, cells)", Color(0xFFFFFFFF), Color(0xFF1C1E1C))
        /** Sheets, dialogs and menus: the highest layer, so the lightest grey in dark mode. Same as iOS. */
        val SheetSurface = ColorRole("sheetSurface (sheets, dialogs)", Color(0xFFF9FBF9), Color(0xFF242724))
        /** A dark card on any page: the month and budget cards, tooltips. */
        val InverseSurface = ColorRole("inverseSurface (dark card)", Color(0xFF0F0F0F), Color(0xFF2C302C))
        val InverseSurfaceEnd = ColorRole("inverseSurfaceEnd (dark card gradient end)", Color(0xFF2D2D2D), Color(0xFF303330))

        /** The brand magenta for fills, icons, bars and selection. Not for small text. */
        val MainMagenta = ColorRole("mainMagenta (accent fill, icons)", Color(0xFFDA4BDD), Color(0xFFCF62D2))
        /** Magenta text and links. */
        val AccentText = ColorRole("accentText (magenta text)", Color(0xFFB723BA), Color(0xFFE38FE5))
        /** Magenta icons in rows and lists. Light: same as mainMagenta. Dark: brighter, about 7:1 on rows. */
        val IconAccent = ColorRole("iconAccent (magenta icons)", Color(0xFFDA4BDD), Color(0xFFE38FE5))
        /** A magenta fill that holds [TextOnColor] (buttons, chips, badges). */
        val AccentFill = ColorRole("accentFill (magenta under text)", Color(0xFFB52EB8), Color(0xFFA63AA9))
        /** Money in. Text, amounts and icons. */
        val MainGreen = ColorRole("mainGreen (money in)", Color(0xFF187C32), Color(0xFF4FC46F))
        /** Money out. Text, amounts and icons. */
        val MainRed = ColorRole("mainRed (money out)", Color(0xFFCE2838), Color(0xFFFF7E89))
        val WarningAmber = ColorRole("warningAmber (warning text)", Color(0xFF956006), Color(0xFFF2A93B))

        val all = listOf(
            Gray100, Gray200, Gray300, Gray400, Gray500, Gray600, Gray700, ControlMuted, UntaggedInk, Surface, SheetSurface,
            InverseSurface, InverseSurfaceEnd, MainMagenta, AccentText, IconAccent, AccentFill, MainGreen, MainRed, WarningAmber,
        )
    }

    val Gray100 get() = Roles.Gray100.current
    val Gray200 get() = Roles.Gray200.current
    val Gray300 get() = Roles.Gray300.current
    val Gray400 get() = Roles.Gray400.current
    val Gray500 get() = Roles.Gray500.current
    val Gray600 get() = Roles.Gray600.current
    val Gray700 get() = Roles.Gray700.current
    val ControlMuted get() = Roles.ControlMuted.current
    val UntaggedInk get() = Roles.UntaggedInk.current
    val Surface get() = Roles.Surface.current
    val SheetSurface get() = Roles.SheetSurface.current
    val InverseSurface get() = Roles.InverseSurface.current
    /** The end stop of the dark card gradient (iOS `Colors.gradientBlack`: InverseSurface → this, at 102°). */
    val GradientBlackEnd get() = Roles.InverseSurfaceEnd.current

    val MainMagenta get() = Roles.MainMagenta.current
    val AccentText get() = Roles.AccentText.current
    val IconAccent get() = Roles.IconAccent.current
    val AccentFill get() = Roles.AccentFill.current
    val MainGreen get() = Roles.MainGreen.current
    val MainRed get() = Roles.MainRed.current
    val WarningAmber get() = Roles.WarningAmber.current

    /** Text and icons on a coloured or dark fill. The same in both modes. */
    val TextOnColor = Color(0xFFF9FBF9)
    /** Green and red fills that hold [TextOnColor]. The same in both modes. */
    val PositiveFill = Color(0xFF187C32)
    val NegativeFill = Color(0xFFC42433)

    /** Red, green and amber for text on the dark cards. The same in both modes. */
    val BrightRed = Color(0xFFFF6B6B)
    val BrightGreen = Color(0xFF34D399)
    val BrightAmber = Color(0xFFF59E0B)

    /** Content on [InverseSurface] (the dark cards). They are dark in both modes, so this keeps one value. */
    object OnDark {
        val Text = TextOnColor
        val Secondary = Color(0xFFA1A2A1)
        // Tertiary, Magenta and Red: light mode keeps the tones the card had before dark mode
        // (restored 2026-12-12: dark mode had made light mode lighter by mistake); dark mode uses brighter ones.
        val Tertiary get() = if (isDark) Color(0xFF8C8E8C) else Color(0xFF676767)
        /** Progress tracks and idle bars on the dark cards. */
        val Track = Color(0xFF494A49)
        val Magenta get() = if (isDark) Color(0xFFE37BE5) else Color(0xFFDA4BDD)
        val Red get() = if (isDark) BrightRed else Color(0xFFD93A4A)
        /** The donut's "Allocated" caption: Gray500 in light (as before), Secondary in dark. */
        val Caption get() = if (isDark) Color(0xFFA1A2A1) else Color(0xFF676767)
        /** The donut's small segment labels: Gray300 in light (as before), Text in dark. */
        val SoftText get() = if (isDark) Color(0xFFF9FBF9) else Color(0xFFE5E6E5)
        val Green = BrightGreen
        val Amber = BrightAmber
    }

    // Tints for soft backgrounds. Stronger in dark mode so they stay visible.
    val LowAmber get() = WarningAmber.copy(alpha = if (isDark) 0.14f else 0.05f)
    val LowMagenta get() = MainMagenta.copy(alpha = if (isDark) 0.16f else 0.05f)
    val LightGreen get() = MainGreen.copy(alpha = if (isDark) 0.14f else 0.05f)
    val LightRed get() = MainRed.copy(alpha = if (isDark) 0.14f else 0.05f)
    /** A faint light layer on the dark cards. */
    /** Thin edge around dark cards, dark mode only (a shadow does not show there). Same as iOS cardEdge. */
    val CardEdge get() = if (isDark) Color.White.copy(alpha = 0.14f) else Color.Transparent

    val OpaqueWhite = Color(red = 249, green = 251, blue = 249).copy(alpha = 0.05f)

    /**
     * The colour of an amount in a place that shows a positive amount green (iOS `Colors.signedAmount`).
     *
     * Arthur's rule (2026-12-10): wherever a positive amount is green, a negative amount in the same
     * place is red, never black or grey. Zero is [neutral]. Places whose amounts are neutral for both
     * signs do not use this. The sign stays on the amount, so colour is never the only signal.
     */
    fun signedAmount(value: Long, neutral: Color = Gray700): Color = when {
        value > 0 -> MainGreen
        value < 0 -> MainRed
        else -> neutral
    }
}
