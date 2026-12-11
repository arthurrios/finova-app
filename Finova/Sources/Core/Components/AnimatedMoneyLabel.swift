//
//  AnimatedMoneyLabel.swift
//  FinanceApp
//
//  Created by Arthur Rios on 02/07/25.
//

import SwiftUI

struct AnimatedNumberLabel: View {
    var value: Int
    let font: UIFont
    let color: UIColor
    /// Currency code to trigger re-render when currency changes
    var currencyCode: String = AppConfig.currencyCode
    /// A wallet's currency. Nil formats in the main currency.
    var foreignCurrency: String? = nil
    /// Text before the amount, e.g. "≈ " for an estimate.
    var prefix: String = ""
    /// With Reduce Motion the digits swap at once instead of rolling.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(prefix + (foreignCurrency.map { WalletText.money(value, $0) } ?? value.currencyString))
            .font(Font(font))
            .foregroundColor(Color(color))
            .if(iOS17OrLater) { view in
                // Digits roll up when the amount grows and down when it shrinks.
                view.contentTransition(.numericText(value: Double(value)))

            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: value)
            .animation(.easeInOut(duration: 0.2), value: currencyCode)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var iOS17OrLater: Bool {
        if #available(iOS 17.0, *) {
            return true
        } else {
            return false
        }
    }
}

extension View {
    @ViewBuilder func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content)
    -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}
