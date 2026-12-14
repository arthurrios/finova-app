//
//  Colors.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import UIKit

/// The app's colours. Every colour that changes with light and dark mode has a value for each mode,
/// listed in `Colors.Role`. UIKit picks the value from the view's trait collection, so screens follow
/// the phone's system setting with no extra code.
///
/// Rules (WCAG AA, checked by `ColorRolesTests` and `tools/contrast/contrast_report.py`):
/// - Text and amounts: at least 4.5:1 on `gray100`, `gray200` and `surface` in both modes.
/// - Icons, bars and control borders: at least 3:1.
/// - Dark mode is not inverted light mode: dark grey backgrounds, lighter surfaces for elevation,
///   lighter and slightly less saturated accents.
///
/// Mirrors `android/.../ui/theme/Color.kt`. Change both together.
enum Colors {
    /// One colour role with its light and dark value (hex, no alpha).
    struct Role: Equatable {
        let name: String
        let light: String
        let dark: String

        var color: UIColor {
            let light = UIColor(hex: light), dark = UIColor(hex: dark)
            return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
        }
    }

    enum Roles {
        // Neutrals. The names keep the old scale: 100 is the page, 700 is the main text.
        static let gray100 = Role(name: "gray100 (background)", light: "#F9FBF9", dark: "#1A1C1A")
        static let gray200 = Role(name: "gray200 (subtle fill)", light: "#EFF0EF", dark: "#111211")
        static let gray300 = Role(name: "gray300 (separator)", light: "#E5E6E5", dark: "#333533")
        static let gray400 = Role(name: "gray400 (disabled, placeholder)", light: "#A1A2A1", dark: "#808280")
        static let gray500 = Role(name: "gray500 (secondary text)", light: "#676767", dark: "#A3A5A3")
        static let gray600 = Role(name: "gray600 (strong secondary text)", light: "#494A49", dark: "#C6C8C6")
        static let gray700 = Role(name: "gray700 (primary text)", light: "#0F0F0F", dark: "#F2F4F2")
        /// Unchecked boxes and radios, muted status icons and bars that carry meaning (3:1).
        /// Plain gray400 is only for placeholders, disabled states and decoration.
        static let controlMuted = Role(name: "controlMuted (unchecked controls, muted icons)", light: "#7E807E", dark: "#8A8C8A")
        /// The "untagged" chip: a dot on the page and a fill under `textOnColor` when selected.
        static let untaggedInk = Role(name: "untaggedInk (untagged chip)", light: "#676767", dark: "#727472")
        static let surface = Role(name: "surface (cards, cells)", light: "#FFFFFF", dark: "#1C1E1C")
        /// Sheets, modals, dialogs and menus: the highest layer, so the lightest grey in dark mode.
        static let sheetSurface = Role(name: "sheetSurface (sheets, dialogs)", light: "#F9FBF9", dark: "#242724")
        /// A dark card on any page: the budget cards, tooltips, the dark wallet card.
        static let inverseSurface = Role(name: "inverseSurface (dark card)", light: "#0F0F0F", dark: "#2C302C")
        static let inverseSurfaceEnd = Role(name: "inverseSurfaceEnd (dark card gradient end)", light: "#2D2D2D", dark: "#303330")

        // Brand and status.
        /// The brand magenta for fills, icons, bars and selection. Not for small text.
        static let mainMagenta = Role(name: "mainMagenta (accent fill, icons)", light: "#DA4BDD", dark: "#CF62D2")
        /// Magenta text and links.
        static let accentText = Role(name: "accentText (magenta text)", light: "#B723BA", dark: "#E38FE5")
        /// Magenta icons in rows and lists. Light: same as mainMagenta. Dark: brighter, about 7:1 on rows.
        static let iconAccent = Role(name: "iconAccent (magenta icons)", light: "#DA4BDD", dark: "#E38FE5")
        /// A magenta fill that holds `textOnColor` (buttons, chips, badges).
        static let accentFill = Role(name: "accentFill (magenta under text)", light: "#B52EB8", dark: "#A63AA9")
        /// Money in. Text, amounts and icons.
        static let mainGreen = Role(name: "mainGreen (money in)", light: "#187C32", dark: "#4FC46F")
        /// Money out. Text, amounts and icons.
        static let mainRed = Role(name: "mainRed (money out)", light: "#CE2838", dark: "#FF7E89")
        static let warningAmber = Role(name: "warningAmber (warning text)", light: "#956006", dark: "#F2A93B")

        static let all: [Role] = [
            gray100, gray200, gray300, gray400, gray500, gray600, gray700, controlMuted, untaggedInk, surface, sheetSurface,
            inverseSurface, inverseSurfaceEnd, mainMagenta, accentText, iconAccent, accentFill, mainGreen, mainRed, warningAmber,
        ]
    }

    static let gray100 = Roles.gray100.color
    static let gray200 = Roles.gray200.color
    static let gray300 = Roles.gray300.color
    static let gray400 = Roles.gray400.color
    static let gray500 = Roles.gray500.color
    static let gray600 = Roles.gray600.color
    static let gray700 = Roles.gray700.color
    static let controlMuted = Roles.controlMuted.color
    static let untaggedInk = Roles.untaggedInk.color
    static let surface = Roles.surface.color
    static let sheetSurface = Roles.sheetSurface.color
    /// Rows of a list inside a sheet: white in light mode (as before), the sheet colour in dark mode.
    static let sheetRow = UIColor { $0.userInterfaceStyle == .dark ? sheetSurface.resolvedColor(with: $0) : surface.resolvedColor(with: $0) }
    static let inverseSurface = Roles.inverseSurface.color

    static let mainMagenta = Roles.mainMagenta.color
    static let accentText = Roles.accentText.color
    static let iconAccent = Roles.iconAccent.color
    static let accentFill = Roles.accentFill.color
    static let mainRed = Roles.mainRed.color
    static let mainGreen = Roles.mainGreen.color
    static let warningAmber = Roles.warningAmber.color

    /// Text and icons on a coloured or dark fill (buttons, swipe actions, the dark cards).
    /// The same in both modes: the fills under it stay dark or saturated.
    static let textOnColor = UIColor(hex: "#F9FBF9")
    /// Green and red fills that hold `textOnColor`. The same in both modes.
    static let positiveFill = UIColor(hex: "#187C32")
    static let negativeFill = UIColor(hex: "#C42433")

    /// Red, green and amber for text on `inverseSurface` (the dark cards). The same in both modes.
    static let brightRed = UIColor(hex: "#FF6B6B")
    static let brightGreen = UIColor(hex: "#34D399")
    static let brightAmber = UIColor(hex: "#F59E0B")

    /// Content on `inverseSurface` (the dark budget, month and wallet cards, tooltips). These cards
    /// are dark in both modes, so their content keeps one value.
    enum OnDark {
        static let text = textOnColor
        static let secondary = UIColor(hex: "#A1A2A1")
        // tertiary, magenta and red: light mode keeps the tones the card had before dark mode
        // (restored 2026-12-12: dark mode had made light mode lighter by mistake); dark mode uses brighter ones.
        static let tertiary = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#8C8E8C") : UIColor(hex: "#676767") }
        /// Progress tracks and idle bars on the dark cards.
        static let track = UIColor(hex: "#494A49")
        static let magenta = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#E37BE5") : UIColor(hex: "#DA4BDD") }
        static let red = UIColor { $0.userInterfaceStyle == .dark ? brightRed : UIColor(hex: "#D93A4A") }
        /// The donut's "Allocated" caption: gray500 in light (as before), secondary in dark.
        static let caption = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#A1A2A1") : UIColor(hex: "#676767") }
        /// The donut's small segment labels: gray300 in light (as before), text in dark.
        static let softText = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#F9FBF9") : UIColor(hex: "#E5E6E5") }
        static let green = brightGreen
        static let amber = brightAmber
    }

    /// The colour of an amount in a place that shows a positive amount green.
    ///
    /// Arthur's rule (2026-12-10): wherever a positive amount is green, a negative amount in the
    /// same place is red, never black or grey. Zero is `neutral`. Places whose amounts are neutral
    /// for both signs do not use this. The sign stays on the amount, so colour is never the only signal.
    static func signedAmount<T: BinaryInteger>(_ value: T, neutral: UIColor = Colors.gray700) -> UIColor {
        if value > 0 { return mainGreen }
        if value < 0 { return mainRed }
        return neutral
    }

    // Tints at 5-12% for soft backgrounds. They take the mode's accent, so they stay visible on dark.
    static let lowAmber = UIColor { warningAmber.resolvedColor(with: $0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.14 : 0.05) }
    static let lowMagenta = UIColor { mainMagenta.resolvedColor(with: $0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.16 : 0.05) }
    static let lightGreen = UIColor { mainGreen.resolvedColor(with: $0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.14 : 0.05) }
    static let lightRed = UIColor { mainRed.resolvedColor(with: $0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.14 : 0.05) }
    /// A faint light layer on the dark cards.
    /// Thin edge around dark cards. Dark mode only: there a shadow does not show on the dark page,
    /// so the edge marks where the card ends. Clear in light mode.
    static let cardEdge = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : .clear }

    /// Tint of the bottom bar's Liquid Glass. Light: near-solid page colour, as before. Dark: thin,
    /// so the glass stays see-through instead of a dark slab.
    static let glassBarTint = UIColor { gray100.resolvedColor(with: $0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.35 : 0.92) }
    /// Same idea for the blur used before iOS 26.
    static let glassBarFallbackTint = UIColor { gray100.resolvedColor(with: $0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.25 : 0.6) }

    static let opaqueWhite = UIColor(red: 249/255, green: 251/255, blue: 249/255, alpha: 0.05)

    /// The dark card gradient. CALayer colours do not follow the mode on their own: call
    /// `applyGradientBlack(to:traits:)` again from `traitCollectionDidChange` or a trait registration.
    static var gradientBlack: CAGradientLayer {
        let gradient = CAGradientLayer()
        applyGradientBlack(to: gradient, traits: UITraitCollection.current)

        let degrees: CGFloat = 102
        let radians = degrees * .pi / 180
        let dx = sin(radians)
        let dy = cos(radians)

        gradient.startPoint = CGPoint(x: 0.5 - dx/2, y: 0.5 - dy/2)
        gradient.endPoint = CGPoint(x: 0.5 + dx/2, y: 0.5 + dy/2)

        return gradient
    }

    static func applyGradientBlack(to gradient: CAGradientLayer, traits: UITraitCollection) {
        gradient.colors = [
            inverseSurface.resolvedColor(with: traits).cgColor,
            Roles.inverseSurfaceEnd.color.resolvedColor(with: traits).cgColor,
        ]
    }
}

extension UIColor {
    convenience init(hex: String) {
        var hexFormatted: String = hex.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        hexFormatted = hexFormatted.replacingOccurrences(of: "#", with: "")
        
        var rgb: UInt64 = 0
        Scanner(string: hexFormatted).scanHexInt64(&rgb)
        
        let red: CGFloat = CGFloat((rgb & 0xFF0000) >> 16) / 255.0
        let green: CGFloat = CGFloat((rgb & 0x00FF00) >> 8) / 255.0
        let blue: CGFloat = CGFloat(rgb & 0x0000FF) / 255.0
        
        self.init(red: red, green: green, blue: blue, alpha: 1.0)
    }
}
