//
//  BudgetHistoryChartView.swift
//  Finova
//
//  Created by Arthur Rios on 17/10/26.
//

import Charts
import SwiftUI
import UIKit

/// One bar per month: what was spent, drawn over what was planned.
///
/// Each column is up to four marks on one x value, all with explicit `yStart`/`yEnd` so Charts does
/// not stack them:
/// - a grey bar to the plan - the room the month had;
/// - a red bar to what was spent, only when the month went over;
/// - a magenta bar to the smaller of spent and plan, drawn over the red one, so the red that is left
///   showing is exactly the overspend;
/// - a dark tick at the plan, so the line the month was measured against stays visible on a bar that
///   ran past it. It also covers the seam where the magenta bar ends inside the red one.
///
/// Projected months follow the past ones on a tinted band, with hatched bars, so a forecast never
/// reads as a result. They come from their own array: this view does not score anything, but it keeps
/// the two kinds of month as apart as the model does.
struct BudgetHistoryChartView: View {
    let months: [BudgetHistoryMonth]
    var forecast: [BudgetForecastFigures] = []
    let selectedAnchor: Int?
    let isValuesHidden: Bool
    /// The money on the amount axis. Nil is the main currency.
    var currencyCode: String? = nil
    /// The chart in the allocation details preview: no amount axis, no percent labels and no touch.
    /// The selected month is still named in magenta on the month axis.
    var isCompact: Bool = false
    var onSelect: ((Int) -> Void)?

    @State private var rawSelection: String?
    /// The plot area, captured so a tap can be turned into a column. Columns on a categorical axis are
    /// equal bands, so the column under a finger is plain arithmetic.
    @State private var plotRect: CGRect = .zero
    @Environment(\.colorScheme) private var colorScheme

    private var anchors: [Int] { months.map(\.monthAnchor) + forecast.map(\.monthAnchor) }

    /// A percent over a bar only where it has room: measured against the column, so it never touches
    /// the next one (see `BudgetChartStyle.percentLabelFits`).
    private func showsPercent(_ percent: Int) -> Bool {
        !isCompact && BudgetChartStyle.percentLabelFits(percent, in: plotRect, columns: anchors.count)
    }

    private var showsPercentLabels: Bool {
        months.contains { $0.percentUsed.map(showsPercent) ?? false }
    }

    private var barRatio: CGFloat { anchors.count <= 6 ? 0.5 : 0.62 }

    private var maxValue: Int {
        let past = months.map { max($0.planned, $0.spent) }.max() ?? 0
        return max(past, forecast.map { max($0.planned, $0.expected) }.max() ?? 0, 1)
    }

    /// Head room for the percent labels, which are drawn above the tallest bar.
    private var yTop: Double {
        Double(maxValue) * (showsPercentLabels || !forecast.isEmpty ? 1.2 : 1.06)
    }

    private static func key(_ month: BudgetHistoryMonth) -> String { String(month.monthAnchor) }

    private func select(_ anchor: Int) {
        guard anchor != selectedAnchor else { return }
        onSelect?(anchor)
    }

    /// The month whose column contains `x`, in the chart's own coordinates.
    private func anchor(atX x: CGFloat) -> Int? {
        BudgetChartStyle.anchor(atX: x, in: plotRect, anchors: anchors)
    }

    private func hatch(_ color: UIColor) -> ImagePaint {
        BudgetChartStyle.hatch(color, colorScheme: colorScheme)
    }

    /// One projected column: the band, the plan, then what is expected inside and outside allocations,
    /// stacked, with anything past the plan on top in red.
    @ChartContentBuilder
    private func forecastColumn(_ month: BudgetForecastFigures) -> some ChartContent {
        let x = String(month.monthAnchor)
        let inside = month.insideWithinPlan
        let within = inside + month.outsideWithinPlan

        RectangleMark(
            x: .value("Month", x),
            yStart: .value("Amount", 0),
            yEnd: .value("Amount", yTop),
            width: .ratio(month.monthAnchor == selectedAnchor ? 0.94 : 1)
        )
        .foregroundStyle(Color(Colors.gray200).opacity(month.monthAnchor == selectedAnchor ? 1 : 0.45))
        .accessibilityHidden(true)

        if month.hasPlan {
            BarMark(
                x: .value("Month", x),
                yStart: .value("Amount", 0),
                yEnd: .value("Amount", month.planned),
                width: .ratio(barRatio)
            )
            .foregroundStyle(Color(Colors.gray300).opacity(0.6))
            .cornerRadius(4)
            .accessibilityHidden(true)
        }

        BarMark(
            x: .value("Month", x),
            yStart: .value("Amount", 0),
            yEnd: .value("Amount", inside),
            width: .ratio(barRatio)
        )
        .foregroundStyle(hatch(month.hasPlan ? Colors.mainMagenta : Colors.gray500))
        .cornerRadius(4)
        .accessibilityLabel(BudgetHistoryViewModel.longMonth(month.monthAnchor))
        .accessibilityValue(
            BudgetHistoryViewModel.forecastAccessibilityValue(
                for: month, hidden: isValuesHidden, in: currencyCode))

        if month.outsideWithinPlan > 0 {
            BarMark(
                x: .value("Month", x),
                yStart: .value("Amount", inside),
                yEnd: .value("Amount", within),
                width: .ratio(barRatio)
            )
            .foregroundStyle(hatch(month.hasPlan ? Colors.warningAmber : Colors.gray500))
            .cornerRadius(4)
            .accessibilityHidden(true)
        }

        if month.overPlan > 0 {
            BarMark(
                x: .value("Month", x),
                yStart: .value("Amount", month.planned),
                yEnd: .value("Amount", month.expected),
                width: .ratio(barRatio)
            )
            .foregroundStyle(hatch(Colors.mainRed))
            .cornerRadius(4)
            .accessibilityHidden(true)
        }

        if month.hasPlan {
            RectangleMark(
                x: .value("Month", x),
                y: .value("Amount", month.planned),
                width: .ratio(min(barRatio + 0.16, 0.9)),
                height: 2
            )
            .foregroundStyle(Color(Colors.gray600))
            .accessibilityHidden(true)
        }
    }

    private func spentColor(for month: BudgetHistoryMonth) -> Color {
        guard month.hasPlan else { return Color(Colors.controlMuted) }
        // The open month is lighter: it is still filling, and a full-strength bar reads as final.
        return Color(Colors.mainMagenta).opacity(month.isCurrent ? 0.6 : 1)
    }

    var body: some View {
        Chart {
            ForEach(months) { month in
                let x = Self.key(month)

                if !isCompact && month.monthAnchor == selectedAnchor {
                    RectangleMark(
                        x: .value("Month", x),
                        yStart: .value("Amount", 0),
                        yEnd: .value("Amount", yTop),
                        width: .ratio(0.94)
                    )
                    .foregroundStyle(Color(Colors.gray200))
                    .cornerRadius(8)
                    .accessibilityHidden(true)
                }

                if month.hasPlan {
                    BarMark(
                        x: .value("Month", x),
                        yStart: .value("Amount", 0),
                        yEnd: .value("Amount", month.planned),
                        width: .ratio(barRatio)
                    )
                    .foregroundStyle(Color(Colors.gray300))
                    .cornerRadius(4)
                    .accessibilityHidden(true)
                }

                if month.spentOverPlan > 0 {
                    BarMark(
                        x: .value("Month", x),
                        yStart: .value("Amount", 0),
                        yEnd: .value("Amount", month.spent),
                        width: .ratio(barRatio)
                    )
                    .foregroundStyle(Color(Colors.mainRed))
                    .cornerRadius(4)
                    .accessibilityHidden(true)
                }

                BarMark(
                    x: .value("Month", x),
                    yStart: .value("Amount", 0),
                    yEnd: .value("Amount", month.spentWithinPlan),
                    width: .ratio(barRatio)
                )
                .foregroundStyle(spentColor(for: month))
                .cornerRadius(4)
                .accessibilityLabel(BudgetHistoryViewModel.longMonth(month.monthAnchor))
                .accessibilityValue(
                    BudgetHistoryViewModel.accessibilityValue(
                        for: month, hidden: isValuesHidden, in: currencyCode))

                if month.hasPlan {
                    RectangleMark(
                        x: .value("Month", x),
                        y: .value("Amount", month.planned),
                        width: .ratio(min(barRatio + 0.16, 0.9)),
                        height: 2
                    )
                    .foregroundStyle(Color(Colors.gray600))
                    .accessibilityHidden(true)
                }

                if let percent = month.percentUsed, showsPercent(percent) {
                    PointMark(
                        x: .value("Month", x),
                        y: .value("Amount", max(month.planned, month.spent))
                    )
                    .opacity(0)
                    .annotation(position: .top, spacing: 4) {
                        Text(verbatim: "\(percent)%")
                            .font(Font(BudgetChartStyle.percentFont))
                            .foregroundStyle(
                                month.status == .over ? Color(Colors.mainRed) : Color(Colors.gray500))
                    }
                    .accessibilityHidden(true)
                }
            }
            ForEach(forecast) { month in
                forecastColumn(month)
            }
        }
        .chartYScale(domain: 0...yTop)
        .chartXAxis {
            AxisMarks(values: anchors.map(String.init)) { value in
                AxisValueLabel {
                    if let key = value.as(String.self), let anchor = Int(key) {
                        BudgetChartMonthLabel(
                            anchor: anchor, columns: anchors.count, isSelected: anchor == selectedAnchor,
                            isCompact: isCompact)
                    }
                }
            }
        }
        .chartYAxis {
            if isCompact {
                AxisMarks { _ in }
            } else {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(Color(Colors.gray300))
                    AxisValueLabel {
                        // A scale is an amount, so it hides with the rest of them. The gridlines
                        // stay: proportions are not what the user asked to hide.
                        if !isValuesHidden, let amount = value.as(Double.self) {
                            Text(BudgetChartStyle.axisLabel(Int(amount), currencyCode: currencyCode))
                                .font(.system(size: 10))
                                .foregroundStyle(Color(Colors.gray500))
                        }
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                // Clear and without a content shape, so it takes no touches of its own.
                Color.clear
                    .onAppear { plotRect = proxy.plotFrame.map { geometry[$0] } ?? .zero }
                    .onChange(of: geometry.size) { _, _ in
                        plotRect = proxy.plotFrame.map { geometry[$0] } ?? .zero
                    }
                if !forecast.isEmpty {
                    BudgetChartForecastBadge(
                        plotRect: plotRect, pastColumns: months.count, columns: anchors.count)
                }
            }
        }
        // Press-and-drag scrubs across months - Charts' own selection gesture.
        .chartXSelection(value: isCompact ? .constant(nil) : $rawSelection)
        // A plain tap selects too, the way a tap selects a slice on the dashboard donut. Simultaneous,
        // so it neither replaces the scrub nor stops the screen from scrolling.
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .local).onEnded { event in
                guard !isCompact, let anchor = anchor(atX: event.location.x) else { return }
                select(anchor)
            }
        )
        // Charts clears its selection when the finger lifts. The screen keeps the last month touched.
        .onChange(of: rawSelection) { _, newValue in
            guard let newValue, let anchor = Int(newValue) else { return }
            select(anchor)
        }
        .animation(.snappy(duration: 0.3), value: months)
        .animation(.snappy(duration: 0.3), value: forecast)
    }
}
