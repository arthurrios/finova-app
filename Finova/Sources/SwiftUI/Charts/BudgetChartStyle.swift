//
//  BudgetChartStyle.swift
//  Finova
//
//  What the budget history chart and the "All wallets" chart share, so the two read as one family
//  (docs/plans/all-wallets-budget-tab-2.0.md §6): the amount axis, the hatched projection, the month
//  axis with its year marks, the projection badge, and the tap-to-column mapping.
//

import SwiftUI
import UIKit

enum BudgetChartStyle {

    /// A scale label, in `compactCurrencyString`'s own shape - symbol, no space, number - so "R$0" and
    /// "R$15.0k" read as one scale. Below a thousand that function falls back to the full amount with
    /// cents, which only widens the axis: gridlines sit on round numbers anyway.
    static func axisLabel(_ amountMinor: Int, currencyCode: String? = nil) -> String {
        let code = currencyCode ?? AppConfig.currencyCode
        let major = Double(amountMinor) / pow(10, Double(CurrencyUtils.fractionDigits(for: code)))
        guard major < 1000 else { return amountMinor.compactCurrencyString(in: code) }
        return currencySymbol(for: code) + String(Int(major.rounded()))
    }

    static func currencySymbol(for code: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = .autoupdatingCurrent
        formatter.currencyCode = code
        return formatter.currencySymbol ?? code
    }

    /// The month whose column contains `x`, in the chart's own coordinates. Columns on a categorical
    /// axis are equal bands, so the column under a finger is plain arithmetic.
    static func anchor(atX x: CGFloat, in plotRect: CGRect, anchors: [Int]) -> Int? {
        guard plotRect.width > 0, !anchors.isEmpty else { return nil }
        let band = plotRect.width / CGFloat(anchors.count)
        let index = Int(((x - plotRect.minX) / band).rounded(.down))
        guard anchors.indices.contains(index) else { return nil }
        return anchors[index]
    }

    /// The font of the percent over a bar.
    static let percentFont = UIFont.systemFont(ofSize: 10, weight: .semibold)

    /// Whether "`percent`%" fits over its column with a gap to the next one. Decided by measuring the
    /// text against the column, never by counting columns: twelve columns on an iPad are wide, six on
    /// a narrow phone are not, and "1250%" needs more room than "98%". Nothing fits before the plot is
    /// measured.
    static func percentLabelFits(_ percent: Int, in plotRect: CGRect, columns: Int) -> Bool {
        guard plotRect.width > 0, columns > 0 else { return false }
        let column = plotRect.width / CGFloat(columns)
        let text = ("\(percent)%" as NSString).size(withAttributes: [.font: percentFont]).width
        return text.rounded(.up) + percentLabelGap <= column
    }

    /// The least space between two percent labels side by side.
    static let percentLabelGap: CGFloat = 6

    /// Diagonal lines on a pale fill. Drawn for the current appearance, because an image cannot follow
    /// a dynamic colour by itself.
    static func hatch(_ color: UIColor, colorScheme: ColorScheme) -> ImagePaint {
        let resolved = color.resolvedColor(
            with: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light))
        let side: CGFloat = 6
        let tile = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            resolved.withAlphaComponent(0.22).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            resolved.withAlphaComponent(0.8).setStroke()
            context.cgContext.setLineWidth(1.5)
            for offset in [-side, 0, side] {
                context.cgContext.move(to: CGPoint(x: offset, y: side))
                context.cgContext.addLine(to: CGPoint(x: offset + side, y: 0))
            }
            context.cgContext.strokePath()
        }
        return ImagePaint(image: Image(uiImage: tile), scale: 1)
    }
}

/// One month on the month axis: its short name, magenta and bold when selected, and the year under
/// January (or the first column).
struct BudgetChartMonthLabel: View {
    let anchor: Int
    let columns: Int
    let isSelected: Bool
    var isCompact: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Three letters at twelve columns: "Maio" beside "Abr" and "Jun" leaves no gap between
            // labels. One past that, where three no longer fit.
            Text(columns > 6
                ? String(BudgetHistoryViewModel.shortMonth(anchor).prefix(columns > 12 ? 1 : 3))
                : BudgetHistoryViewModel.shortMonth(anchor))
                .font(.system(size: isCompact ? 9 : 11, weight: isSelected ? .bold : .regular))
                .foregroundStyle(isSelected ? Color(Colors.mainMagenta) : Color(Colors.gray500))
            if !isCompact, let year = BudgetHistoryViewModel.yearMark(anchor) {
                Text(year)
                    .font(.system(size: 9))
                    .foregroundStyle(Color(Colors.gray400))
            }
        }
    }
}

/// Names the projection band at its left edge, in the head room above the tallest bar.
struct BudgetChartForecastBadge: View {
    let plotRect: CGRect
    /// Columns before the band.
    let pastColumns: Int
    let columns: Int

    var body: some View {
        Text("budgetHistory.forecast.badge".localized)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color(Colors.gray500))
            .lineLimit(1)
            .fixedSize()
            .offset(
                x: plotRect.minX + plotRect.width * CGFloat(pastColumns) / CGFloat(max(columns, 1)) + 4,
                y: plotRect.minY + 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
