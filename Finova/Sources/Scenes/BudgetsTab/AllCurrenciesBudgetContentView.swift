//
//  AllCurrenciesBudgetContentView.swift
//  Finova
//
//  "All wallets" (docs/plans/all-wallets-budget-tab-2.0.md §6): the chart card - the selected month
//  in figures, the stacked chart, its legend and the rate line - and the selected month by currency.
//  The cards look like the budget history screen's, so switching currency in the header keeps the
//  same page.
//

import SwiftUI
import UIKit

struct AllCurrenciesBudgetContentView: View {
    @ObservedObject var viewModel: AllCurrenciesBudgetViewModel

    @State private var contentWidth: CGFloat = 0
    /// Chart and breakdown side by side from 700 pt (plan §7), and only while the chart's column
    /// keeps room for twelve month labels side by side. A narrower window (an iPad app beside
    /// another, at two thirds) stacks the cards as on the phone.
    private var isWide: Bool {
        LayoutMetrics.isWide(contentWidth)
            && contentWidth * LayoutMetrics.leadingColumnFraction >= Self.minChartColumnWidth
    }

    /// The chart column's narrowest width in the two-column layout. Full-screen iPad portrait gives
    /// it about 396 pt; an iPad window at two thirds of a landscape screen about 325 pt, where the
    /// twelve month labels run into each other.
    static let minChartColumnWidth: CGFloat = 360

    var body: some View {
        Group {
            if viewModel.isEmpty {
                emptyState
            } else if isWide {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(spacing: Metrics.spacing4) {
                            missingRateBanner
                            chartCard
                        }
                        .padding(.vertical, Metrics.spacing4)
                    }
                    .frame(width: contentWidth * LayoutMetrics.leadingColumnFraction)
                    ScrollView {
                        breakdownCard.padding(.vertical, Metrics.spacing4)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: Metrics.spacing4) {
                        missingRateBanner
                        chartCard
                        breakdownCard
                    }
                    .padding(.vertical, Metrics.spacing4)
                }
            }
        }
        .scrollIndicators(.hidden)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
    }

    private var hidden: Bool { viewModel.isValuesHidden }
    private var main: String { viewModel.summary.mainCurrency }

    private func select(month anchor: Int) {
        guard anchor != viewModel.selectedAnchor else { return }
        Haptics.play(.selection)
        withAnimation(.easeInOut(duration: 0.15)) { viewModel.select(month: anchor) }
    }

    // MARK: - Banner

    @ViewBuilder private var missingRateBanner: some View {
        if !viewModel.missingRates.isEmpty {
            HStack(alignment: .top, spacing: Metrics.spacing2) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 12, weight: .semibold))
                Text(String(
                    format: "budgetsTab.all.noRate".localized,
                    viewModel.missingRates.map(AllCurrenciesBudgetViewModel.label).joined(separator: ", ")))
                    .font(Font(Fonts.textXS.font))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color(Colors.gray600))
            .padding(Metrics.spacing3)
            .background(RoundedRectangle(cornerRadius: CornerRadius.large).fill(Color(Colors.warningAmber).opacity(0.12)))
            .padding(.horizontal, Metrics.spacing4)
        }
    }

    // MARK: - Chart card

    private var chartCard: some View {
        AllCurrenciesCard(
            title: String(format: "budgetsTab.all.chartTitle".localized, AllCurrenciesBudgetViewModel.symbol(main))
        ) {
            if viewModel.offersLongerRange { rangePicker }
        } content: {
            VStack(alignment: .leading, spacing: Metrics.spacing4) {
                if let month = viewModel.selectedMonth { readout(month) }
                AllCurrenciesBudgetChartView(
                    months: viewModel.visibleMonths,
                    pastCount: viewModel.pastMonths.count,
                    selectedAnchor: viewModel.selectedMonth?.monthAnchor,
                    isValuesHidden: hidden,
                    mainCurrency: main,
                    color: viewModel.color(for:),
                    onSelect: select(month:))
                    .frame(height: 210)
                legend
                rateNote
            }
            .padding(Metrics.spacing5)
        }
        .padding(.horizontal, Metrics.spacing4)
    }

    private var rangePicker: some View {
        HStack(spacing: 2) {
            ForEach(BudgetHistoryViewModel.Span.allCases) { range in
                let isSelected = range == viewModel.range
                SwiftUI.Button {
                    Haptics.play(.selection)
                    withAnimation(.snappy(duration: 0.3)) { viewModel.select(range: range) }
                } label: {
                    Text(range.label)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isSelected ? Color.white : Color(Colors.gray500))
                        .frame(width: 40, height: 28)
                        .background(Capsule().fill(isSelected ? Color(Colors.accentFill) : Color.clear))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color(Colors.gray100)))
        .overlay(Capsule().stroke(Color(Colors.gray300), lineWidth: 1))
    }

    private func readout(_ month: AllCurrenciesMonth) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing1) {
            HStack(spacing: Metrics.spacing1) {
                stepButton(by: -1)
                Text(BudgetHistoryViewModel.longMonth(month.monthAnchor))
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(Colors.gray600))
                    .contentTransition(.numericText())
                stepButton(by: 1)
                Spacer(minLength: Metrics.spacing2)
                if month.isForecast {
                    pill("budgetHistory.forecast.badge".localized, tint: Colors.gray600, fill: Colors.gray200)
                } else if month.isCurrent {
                    pill("budgetHistory.status.inProgress".localized, tint: Colors.mainMagenta,
                         fill: Colors.mainMagenta.withAlphaComponent(0.1))
                }
            }
            Text((month.isForecast ? "budgetsTab.all.expected" : "budgetsTab.all.spent").localized)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(Colors.gray500))
                .padding(.top, Metrics.spacing1)
            Text(viewModel.money(month.totalUsed, approximate: month.isApproximate))
                .font(.custom(Fonts.titleLG.font.fontName, size: 24))
                .foregroundStyle(Color(month.isForecast ? Colors.gray500 : Colors.gray700))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(planLine(month))
                .font(Font(Fonts.textXS.font))
                .foregroundStyle(Color(month.isOver && !hidden ? Colors.mainRed : Colors.gray500))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func planLine(_ month: AllCurrenciesMonth) -> String {
        guard month.hasPlan else { return "budgetHistory.hero.noPlan".localized }
        var line = String(
            format: "budgetHistory.hero.of.format".localized,
            viewModel.money(month.totalBudget, approximate: month.isApproximate))
        if let percent = month.percentUsed {
            line += " · " + String(format: "budgetHistory.percent.format".localized, percent)
        }
        return line
    }

    private func pill(_ text: String, tint: UIColor, fill: UIColor) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color(tint))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color(fill)))
    }

    private func stepButton(by offset: Int) -> some View {
        let target = viewModel.neighbour(by: offset)
        return SwiftUI.Button {
            if let target { select(month: target) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(target == nil ? Color(Colors.gray300) : Color(Colors.mainMagenta))
                .frame(width: offset < 0 ? 20 : 28, height: 28, alignment: offset < 0 ? .leading : .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .accessibilityLabel(
            (offset < 0 ? "budgetHistory.a11y.previousMonth" : "budgetHistory.a11y.nextMonth").localized)
    }

    private var legend: some View {
        let currencies = viewModel.summary.currencies.filter { code in
            viewModel.visibleMonths.contains { $0.segment(code) != nil }
        }
        // Wraps onto a second line when the card is narrow, instead of cutting the names short.
        return LegendFlowLayout(spacing: Metrics.spacing4, lineSpacing: Metrics.spacing2) {
            ForEach(currencies, id: \.self) { code in
                HStack(spacing: Metrics.spacing1 + 2) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(viewModel.color(for: code))).frame(width: 10, height: 10)
                    Text(code == main || BudgetKey.isMainWallets(code) || code == BudgetKey.total
                        || BudgetKey.walletUuid(code) != nil
                        ? AllCurrenciesBudgetViewModel.label(code)
                        : String(format: "budgetsTab.all.legend.converted".localized,
                                 AllCurrenciesBudgetViewModel.symbol(code), AllCurrenciesBudgetViewModel.symbol(main)))
                }
            }
            HStack(spacing: Metrics.spacing1 + 2) {
                Rectangle().fill(Color(Colors.gray600)).frame(width: 12, height: 2)
                Text("budgetsTab.all.legend.plan".localized)
            }
            if !viewModel.forecastMonths.isEmpty {
                HStack(spacing: Metrics.spacing1 + 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(Color(Colors.mainMagenta), style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                        .frame(width: 10, height: 10)
                    Text("budgetHistory.forecast.badge".localized)
                }
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(Color(Colors.gray500))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }

    /// Which rate each month uses (plan §5), in words.
    @ViewBuilder private var rateNote: some View {
        let lines = viewModel.rateLines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.spacing1) {
                Text(String(
                    format: "budgetsTab.all.rates.today".localized,
                    AllCurrenciesBudgetViewModel.monthName(viewModel.summary.currentAnchor),
                    lines.joined(separator: "\n")))
                Text("budgetsTab.all.rates.past".localized)
                if viewModel.hasStandInRates {
                    Text("budgetsTab.all.rates.approx".localized)
                }
            }
            .font(Font(Fonts.textXS.font))
            .foregroundStyle(Color(Colors.gray600))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Metrics.spacing3)
            .background(RoundedRectangle(cornerRadius: CornerRadius.large).fill(Color(Colors.mainMagenta).opacity(0.07)))
        }
    }

    // MARK: - By currency

    @ViewBuilder private var breakdownCard: some View {
        if let month = viewModel.selectedMonth {
            AllCurrenciesCard(
                title: String(format: "budgetsTab.all.byCurrency".localized,
                              BudgetHistoryViewModel.longMonth(month.monthAnchor))
            ) {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(month.segments, id: \.id) { segment in
                        currencyRow(segment, month: month)
                        Rectangle().fill(Color(Colors.gray300)).frame(height: 1)
                    }
                    ForEach(month.missing, id: \.self) { code in
                        missingRow(code, month: month)
                        Rectangle().fill(Color(Colors.gray300)).frame(height: 1)
                    }
                    totalRow(month)
                }
            }
            .padding(.horizontal, Metrics.spacing4)
        }
    }

    private func currencyRow(_ segment: AllCurrenciesMonth.Segment, month: AllCurrenciesMonth) -> some View {
        SwiftUI.Button {
            Haptics.play(.selection)
            viewModel.onOpenCurrency?(segment.id, month.monthAnchor)
        } label: {
            VStack(alignment: .leading, spacing: Metrics.spacing1) {
                HStack(spacing: Metrics.spacing2) {
                    Circle().fill(Color(viewModel.color(for: segment.id))).frame(width: 10, height: 10)
                    Text(AllCurrenciesBudgetViewModel.label(segment.id))
                        .font(Font(Fonts.textSMBold.font))
                        .foregroundStyle(Color(Colors.gray700))
                    Spacer(minLength: Metrics.spacing2)
                    if let percent = segment.percentUsed {
                        Text(verbatim: "\(percent)%")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(percent > 100 ? Colors.mainRed : Colors.gray500))
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(Colors.gray500))
                }
                (Text(viewModel.plainMoney(segment.usedOriginal, segment.currency)).font(Font(Fonts.textSMBold.font))
                    + Text(" ")
                    + Text(segment.budgetOriginal > 0
                        ? String(format: "budgetsTab.all.of".localized,
                                 viewModel.plainMoney(segment.budgetOriginal, segment.currency))
                        : "budgetsTab.all.noLimit".localized))
                    .font(Font(Fonts.textSM.font))
                    .foregroundStyle(Color(Colors.gray700))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if segment.isConverted {
                    Text(segment.budgetMain > 0
                        ? String(
                            format: "budgetsTab.all.ofPlain".localized,
                            viewModel.money(segment.usedMain, approximate: true),
                            viewModel.money(segment.budgetMain, approximate: true))
                        : viewModel.money(segment.usedMain, approximate: true))
                        .font(Font(Fonts.textXS.font))
                        .foregroundStyle(Color(Colors.gray500))
                }
                progress(segment)
                    .padding(.top, Metrics.spacing1)
            }
            .padding(.horizontal, Metrics.spacing5)
            .padding(.vertical, Metrics.spacing3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func progress(_ segment: AllCurrenciesMonth.Segment) -> some View {
        let ratio = segment.budgetOriginal > 0
            ? min(1, Double(segment.usedOriginal) / Double(segment.budgetOriginal)) : 0
        let over = segment.budgetOriginal > 0 && segment.usedOriginal > segment.budgetOriginal
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(Colors.gray300))
                Capsule().fill(Color(over ? Colors.mainRed : viewModel.color(for: segment.id)))
                    .frame(width: geometry.size.width * ratio)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private func missingRow(_ code: String, month: AllCurrenciesMonth) -> some View {
        HStack(spacing: Metrics.spacing2) {
            Circle().fill(Color(viewModel.color(for: code))).frame(width: 10, height: 10)
            Text(AllCurrenciesBudgetViewModel.label(code))
                .font(Font(Fonts.textSMBold.font))
                .foregroundStyle(Color(Colors.gray700))
            Text("budgetsTab.all.noRateRow".localized)
                .font(Font(Fonts.textXS.font))
                .foregroundStyle(Color(Colors.gray500))
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(Colors.gray500))
        }
        .padding(.horizontal, Metrics.spacing5)
        .padding(.vertical, Metrics.spacing3)
        .contentShape(Rectangle())
        .onTapGesture { viewModel.onOpenCurrency?(code, month.monthAnchor) }
    }

    private func totalRow(_ month: AllCurrenciesMonth) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing2) {
            HStack(alignment: .firstTextBaseline) {
                Text("budgetsTab.all.total".localized)
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(Colors.gray700))
                Spacer(minLength: Metrics.spacing2)
                (Text(viewModel.money(month.totalUsed, approximate: month.isApproximate)).font(Font(Fonts.textSMBold.font))
                    + Text(" ")
                    + Text(String(format: "budgetsTab.all.of".localized,
                                  viewModel.money(month.totalBudget, approximate: month.isApproximate))))
                    .font(Font(Fonts.textSM.font))
                    .foregroundStyle(Color(Colors.gray700))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Text("budgetsTab.all.tapHint".localized)
                .font(Font(Fonts.textXS.font))
                .foregroundStyle(Color(Colors.gray500))
        }
        .padding(.horizontal, Metrics.spacing5)
        .padding(.vertical, Metrics.spacing4)
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: Metrics.spacing3) {
            Image(systemName: "square.stack")
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(Color(Colors.gray500))
            Text("budgetsTab.all.empty.title".localized)
                .font(Font(Fonts.titleMD.font))
                .foregroundStyle(Color(Colors.gray700))
            Text("budgetsTab.all.empty.message".localized)
                .font(Font(Fonts.textSM.font))
                .foregroundStyle(Color(Colors.gray500))
                .multilineTextAlignment(.center)
        }
        .padding(Metrics.spacing8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Lays its items out left to right and starts a new line when the next one does not fit. Each
/// item keeps its own size.
private struct LegendFlowLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty && needed > width {
                rows.append(current)
                current = Row(indices: [index], width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// The light, bordered card with an uppercase header, as on the budget history screen.
private struct AllCurrenciesCard<Accessory: View, Content: View>: View {
    let title: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Metrics.spacing2) {
                Text(title)
                    .font(Font(Fonts.title2XS.font))
                    .textCase(.uppercase)
                    .foregroundStyle(Color(Colors.gray500))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: Metrics.spacing2)
                accessory()
            }
            .padding(.leading, Metrics.spacing5)
            .padding(.trailing, Metrics.spacing4)
            .frame(height: Metrics.cardHeaderHeight)
            Rectangle().fill(Color(Colors.gray300)).frame(height: 1)
            content()
        }
        .background(RoundedRectangle(cornerRadius: CornerRadius.extraLarge, style: .continuous).fill(Color(Colors.gray100)))
        .overlay(RoundedRectangle(cornerRadius: CornerRadius.extraLarge, style: .continuous).stroke(Color(Colors.gray300), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.extraLarge, style: .continuous))
    }
}
