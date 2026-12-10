//
//  AllCurrenciesBudgetChartView.swift
//  Finova
//
//  "All wallets": one stacked bar per month, one segment per currency, all in the main currency
//  (docs/plans/all-wallets-budget-tab-2.0.md §6, Q3 = A). A short dark tick marks the total budget.
//  Months ahead follow on the tinted band with hatched segments, as on the history chart, which shares
//  its axis, hatch, month labels and tap mapping through `BudgetChartStyle`.
//

import Charts
import SwiftUI
import UIKit

struct AllCurrenciesBudgetChartView: View {
    let months: [AllCurrenciesMonth]
    let pastCount: Int
    let selectedAnchor: Int?
    let isValuesHidden: Bool
    let mainCurrency: String
    let color: (String) -> UIColor
    var onSelect: ((Int) -> Void)?

    @State private var rawSelection: String?
    @State private var plotRect: CGRect = .zero
    @Environment(\.colorScheme) private var colorScheme

    private var anchors: [Int] { months.map(\.monthAnchor) }
    private var barRatio: CGFloat { anchors.count <= 6 ? 0.5 : 0.62 }

    private var maxValue: Int {
        max(months.map { max($0.totalUsed, $0.totalBudget) }.max() ?? 0, 1)
    }

    /// Head room for the badge and the over-plan percent.
    private var yTop: Double { Double(maxValue) * 1.2 }

    var body: some View {
        Chart {
            ForEach(months) { month in
                column(month)
            }
        }
        .chartYScale(domain: 0...yTop)
        .chartXAxis {
            AxisMarks(values: anchors.map(String.init)) { value in
                AxisValueLabel {
                    if let key = value.as(String.self), let anchor = Int(key), showsLabel(for: anchor) {
                        BudgetChartMonthLabel(
                            anchor: anchor, columns: anchors.count, isSelected: anchor == selectedAnchor)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(Color(Colors.gray300))
                AxisValueLabel {
                    if !isValuesHidden, let amount = value.as(Double.self) {
                        Text(BudgetChartStyle.axisLabel(Int(amount), currencyCode: mainCurrency))
                            .font(.system(size: 10))
                            .foregroundStyle(Color(Colors.gray400))
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .onAppear { plotRect = proxy.plotFrame.map { geometry[$0] } ?? .zero }
                    .onChange(of: geometry.size) { _, _ in
                        plotRect = proxy.plotFrame.map { geometry[$0] } ?? .zero
                    }
                if pastCount < months.count {
                    BudgetChartForecastBadge(plotRect: plotRect, pastColumns: pastCount, columns: months.count)
                }
            }
        }
        .chartXSelection(value: $rawSelection)
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .local).onEnded { event in
                guard let anchor = BudgetChartStyle.anchor(atX: event.location.x, in: plotRect, anchors: anchors)
                else { return }
                select(anchor)
            }
        )
        .onChange(of: rawSelection) { _, newValue in
            guard let newValue, let anchor = Int(newValue) else { return }
            select(anchor)
        }
        .animation(.snappy(duration: 0.3), value: months)
    }

    /// Narrowest column that fits a three-letter month ("Ago") with a gap to its neighbours. Below
    /// it (the open Duo, a narrow iPad window) every other month keeps its label, the selected one always.
    private static let minLabelColumnWidth: CGFloat = 26

    private func showsLabel(for anchor: Int) -> Bool {
        guard anchors.count > 6, plotRect.width > 0,
              plotRect.width / CGFloat(anchors.count) < Self.minLabelColumnWidth,
              let index = anchors.firstIndex(of: anchor)
        else { return true }
        let pivot = selectedAnchor.flatMap { anchors.firstIndex(of: $0) } ?? 0
        return (index - pivot).isMultiple(of: 2)
    }

    private func select(_ anchor: Int) {
        guard anchor != selectedAnchor else { return }
        onSelect?(anchor)
    }

    @ChartContentBuilder
    private func column(_ month: AllCurrenciesMonth) -> some ChartContent {
        let x = String(month.monthAnchor)
        let isSelected = month.monthAnchor == selectedAnchor

        if month.isForecast || isSelected {
            RectangleMark(
                x: .value("Month", x),
                yStart: .value("Amount", 0),
                yEnd: .value("Amount", yTop),
                width: .ratio(isSelected ? 0.94 : 1)
            )
            .foregroundStyle(Color(Colors.gray200).opacity(isSelected || !month.isForecast ? 1 : 0.45))
            .cornerRadius(isSelected && !month.isForecast ? 8 : 0)
            .accessibilityHidden(true)
        }

        ForEach(Array(stacked(month).enumerated()), id: \.offset) { index, piece in
            BarMark(
                x: .value("Month", x),
                yStart: .value("Amount", piece.start),
                yEnd: .value("Amount", piece.end),
                width: .ratio(barRatio)
            )
            .foregroundStyle(
                month.isForecast
                    ? AnyShapeStyle(BudgetChartStyle.hatch(color(piece.currency), colorScheme: colorScheme))
                    : AnyShapeStyle(Color(color(piece.currency))))
            .cornerRadius(index == stacked(month).count - 1 ? 4 : 0)
            .accessibilityLabel(BudgetHistoryViewModel.longMonth(month.monthAnchor))
            .accessibilityValue(accessibilityValue(month))
        }

        if month.hasPlan {
            RectangleMark(
                x: .value("Month", x),
                y: .value("Amount", month.totalBudget),
                width: .ratio(min(barRatio + 0.16, 0.9)),
                height: 2
            )
            .foregroundStyle(Color(Colors.gray600))
            .accessibilityHidden(true)
        }

        if month.isOver, let percent = month.percentUsed,
            BudgetChartStyle.percentLabelFits(percent, in: plotRect, columns: anchors.count)
        {
            PointMark(x: .value("Month", x), y: .value("Amount", max(month.totalUsed, month.totalBudget)))
                .opacity(0)
                .annotation(position: .top, spacing: 4) {
                    Text(verbatim: "\(percent)%")
                        .font(Font(BudgetChartStyle.percentFont))
                        .foregroundStyle(Color(Colors.mainRed))
                        .fixedSize()
                }
                .accessibilityHidden(true)
        }
    }

    private struct Piece {
        let currency: String
        let start: Int
        let end: Int
    }

    /// Main currency at the bottom, then the others in the summary's order.
    private func stacked(_ month: AllCurrenciesMonth) -> [Piece] {
        var running = 0
        return month.segments.filter { $0.usedMain > 0 }.map { segment in
            defer { running += segment.usedMain }
            return Piece(currency: segment.currency, start: running, end: running + segment.usedMain)
        }
    }

    private func accessibilityValue(_ month: AllCurrenciesMonth) -> String {
        var parts: [String] = []
        if month.isForecast { parts.append("budgetHistory.forecast.badge".localized) }
        if !isValuesHidden {
            parts.append(String(
                format: "budgetsTab.all.ofPlain".localized,
                month.totalUsed.currencyString(in: mainCurrency), month.totalBudget.currencyString(in: mainCurrency)))
        }
        if let percent = month.percentUsed {
            parts.append(String(format: "budgetHistory.percent.format".localized, percent))
        }
        return parts.joined(separator: ", ")
    }
}
