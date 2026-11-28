//
//  AmountPlaceholder.swift
//  Finova
//
//  The grey hint of an empty amount field, in the user's own number format.
//

import Foundation

extension String {
    /// "0,00" in pt-BR, "0.00" in en-US. DISPLAY ONLY: amount fields read typed digits, not this
    /// text, so parsing does not depend on it.
    static func zeroAmountPlaceholder(locale: Locale = .current, fractionDigits: Int = 2) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = fractionDigits
        formatter.maximumFractionDigits = fractionDigits
        return formatter.string(from: 0) ?? "0"
    }
}
