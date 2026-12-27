//
//  BudgetHistoryContentView.swift
//  Finova
//
//  Created by Arthur Rios on 17/10/26.
//

import SwiftUI
import UIKit

/// Everything under the header: what is shown and over how long, the selected month with the chart,
/// what the selection saved, and three insight tiles.
///
/// Every control that changes the readout sits in or above the card it changes. An earlier version had
/// a month list far below the chart that also selected months, and selecting in one place moved
/// something out of sight in the other.
struct BudgetHistoryContentView: View {
    @ObservedObject var viewModel: BudgetHistoryViewModel
    private var code: String? { viewModel.currencyCode }

    @State private var isPickerPresented = false
    private let selectionFeedback = UISelectionFeedbackGenerator()

    var body: some View {
        if viewModel.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                Group {
                    if usesTwoColumns {
                        // Open iPhone Duo (Arthur's balanced layout): the chart and its controls on the
                        // left, what the selection saved and why on the right, each scrolling alone.
                        HStack(alignment: .top, spacing: 0) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: Metrics.spacing4) {
                                    headerControls
                                    chartCard
                                }
                                .padding(.vertical, Metrics.spacing4)
                            }
                            .frame(width: contentWidth * LayoutMetrics.leadingColumnFraction)
                            ScrollView {
                                VStack(alignment: .leading, spacing: Metrics.spacing4) {
                                    resultCards
                                    insights
                                }
                                .padding(.vertical, Metrics.spacing4)
                            }
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: Metrics.spacing4) {
                                headerControls
                                chartCard
                                resultCards
                                insights
                            }
                            .padding(.vertical, Metrics.spacing4)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                // Drilling in shows the chart of what was opened; going back returns to the card it was
                // opened from.
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(target, anchor: .top) }
                    scrollTarget = nil
                }
            }
            .sheet(isPresented: $isPickerPresented) {
                FilterPickerSheet(viewModel: viewModel) { filter in
                    selectionFeedback.selectionChanged()
                    isPickerPresented = false
                    withAnimation(.snappy(duration: 0.3)) { viewModel.choose(filter: filter) }
                }
                .environment(\.budgetCurrencyCode, code)
            }
            .environment(\.budgetCurrencyCode, code)
        }
    }

    /// Width of the screen's content, read without wrapping it in a GeometryReader.
    @State private var contentWidth: CGFloat = 0
    private var usesTwoColumns: Bool {
        LayoutMetrics.showsOneCard(width: contentWidth, idiom: UIDevice.current.userInterfaceIdiom)
    }

    /// Grouped so a hidden back button leaves no gap above the controls.
    private var headerControls: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing3) {
            backButton
            controls
        }
        .id(Self.topID)
    }

    /// A month ahead has saved nothing, so its card replaces the two that read results.
    @ViewBuilder private var resultCards: some View {
        if let forecast = viewModel.selectedForecast {
            forecastCard(forecast)
                .coachMarkTarget(.budgetHistoryForecastCard, inset: Metrics.spacing4)
        } else {
            savingsCard
                .coachMarkTarget(.budgetHistorySavings, inset: Metrics.spacing4)
            contributorsCard
                .id(Self.whyID)
        }
    }

    private var hidden: Bool { viewModel.isValuesHidden }

    private static let topID = "budgetHistory.top"
    private static let whyID = "budgetHistory.why"
    @State private var scrollTarget: String?

    /// Opens a part of the "Why" card as its own view, remembering where it came from.
    private func drill(into filter: BudgetHistoryFilter) {
        selectionFeedback.selectionChanged()
        withAnimation(.snappy(duration: 0.3)) { viewModel.drill(into: filter) }
        scrollTarget = Self.topID
    }

    /// "‹ Back to Whole month": shown only after drilling in, so the summary is one tap away.
    @ViewBuilder
    private var backButton: some View {
        if let previous = viewModel.filterTrail.last {
            SwiftUI.Button {
                selectionFeedback.selectionChanged()
                withAnimation(.snappy(duration: 0.3)) { viewModel.goBack() }
                scrollTarget = Self.whyID
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .bold))
                    Text(String(format: "budgetHistory.back.format".localized,
                        BudgetHistoryViewModel.title(for: previous)))
                        .font(Font(Fonts.textSMBold.font))
                }
                .foregroundStyle(Color(Colors.accentText))
                .padding(.horizontal, Metrics.spacing3)
                .frame(height: 32)
                .background(Capsule().fill(Color(Colors.mainMagenta).opacity(0.1)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Metrics.spacing4)
        }
    }

    private func select(month anchor: Int) {
        guard anchor != viewModel.selectedAnchor else { return }
        selectionFeedback.selectionChanged()
        withAnimation(.easeInOut(duration: 0.15)) {
            viewModel.select(month: anchor)
        }
    }

    // MARK: - Controls

    /// What is shown, and over how long. One button opens the full list, so reaching the last of 26
    /// categories is a tap and a glance rather than a long sideways scroll.
    private var controls: some View {
        HStack(spacing: Metrics.spacing3) {
            SwiftUI.Button {
                isPickerPresented = true
            } label: {
                HStack(spacing: Metrics.spacing2) {
                    FilterIcon(filter: viewModel.filter)
                        .frame(width: 16, height: 16)
                    Text(BudgetHistoryViewModel.title(for: viewModel.filter))
                        .font(Font(Fonts.textSMBold.font))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(Color(Colors.gray700))
                .padding(.horizontal, Metrics.spacing4)
                .frame(height: 36)
                .background(Capsule().fill(Color(Colors.gray100)))
                .overlay(Capsule().stroke(Color(Colors.gray300), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("budgetHistory.a11y.chooseFilter".localized)
            .accessibilityValue(BudgetHistoryViewModel.title(for: viewModel.filter))
            .coachMarkTarget(.budgetHistoryFilter)

            Spacer(minLength: 0)

            if viewModel.offersLongerRange {
                rangePicker
                    .coachMarkTarget(.budgetHistoryRange)
            }
        }
        .padding(.horizontal, Metrics.spacing4)
    }

    // MARK: - Chart card

    private var chartCard: some View {
        SectionCard(title: "budgetHistory.section.chart".localized) {
            VStack(alignment: .leading, spacing: Metrics.spacing4) {
                if let forecast = viewModel.selectedForecast {
                    forecastReadout(for: forecast)
                } else if let month = viewModel.selectedMonth {
                    readout(for: month)
                }

                BudgetHistoryChartView(
                    months: viewModel.series.months,
                    forecast: viewModel.forecastMonths,
                    selectedAnchor: viewModel.displayedAnchor,
                    isValuesHidden: hidden,
                    currencyCode: code,
                    onSelect: select(month:)
                )
                .frame(height: 210)
                .coachMarkTarget(.budgetHistoryChart)
                .coachMarkTarget(.budgetHistoryProjected, when: !viewModel.forecastMonths.isEmpty)

                legend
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
                    selectionFeedback.selectionChanged()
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

    /// The selected month in words and figures. Updates as a finger scrubs the chart - the pattern
    /// the donut's centre readout uses for a selected slice.
    private func readout(for month: BudgetHistoryMonth) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing1) {
            HStack(spacing: Metrics.spacing1) {
                stepButton(by: -1)
                Text(BudgetHistoryViewModel.longMonth(month.monthAnchor))
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(Colors.gray600))
                    .contentTransition(.numericText())
                stepButton(by: 1)
                Spacer(minLength: Metrics.spacing2)
                // Right-aligned, in the same column as the status pill under it.
                if month.isCurrent {
                    Text("budgetHistory.status.inProgress".localized)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(Colors.accentText))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(Colors.mainMagenta).opacity(0.1)))
                }
            }

            // Names the big number, which otherwise reads as a total of something unknown.
            Text(spentLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(Colors.gray500))
                .padding(.top, Metrics.spacing1)
            HStack(alignment: .firstTextBaseline) {
                Text(month.spent.maskedCurrencyString(hidden: hidden, in: code))
                    .font(.custom(Fonts.titleLG.font.fontName, size: 24))
                    .foregroundStyle(Color(Colors.gray700))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Spacer(minLength: Metrics.spacing2)
                StatusPill(month: month, hidden: hidden)
            }

            Text(planLine(for: month))
                .font(Font(Fonts.textXS.font))
                .foregroundStyle(Color(Colors.gray500))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A projected month, in the shape of `readout` with its own words: a "Projected" badge where the
    /// open month says "In progress", and expected costs where a past month says spent. A whole month
    /// with a balance leads with it instead: its costs stay in the projected month card below.
    private func forecastReadout(for month: BudgetForecastFigures) -> some View {
        let balance = viewModel.forecastBalance(for: month)
        return VStack(alignment: .leading, spacing: Metrics.spacing1) {
            HStack(spacing: Metrics.spacing1) {
                stepButton(by: -1)
                Text(BudgetHistoryViewModel.longMonth(month.monthAnchor))
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(Colors.gray600))
                    .contentTransition(.numericText())
                stepButton(by: 1)
                Spacer(minLength: Metrics.spacing2)
                Text("budgetHistory.forecast.badge".localized)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(Colors.gray600))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color(Colors.gray200)))
            }

            Text(balance == nil ? expectedLabel : "budgetHistory.forecast.readout.balance".localized)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(Colors.gray500))
                .padding(.top, Metrics.spacing1)
            HStack(alignment: .firstTextBaseline) {
                Text((balance ?? month.expected).maskedSignedCurrencyString(hidden: hidden, in: code))
                    .font(.custom(Fonts.titleLG.font.fontName, size: 24))
                    .foregroundStyle(Color(Colors.gray500))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Spacer(minLength: Metrics.spacing2)
                ForecastStatusPill(month: month, hidden: hidden)
            }

            Text(forecastPlanLine(for: month, underBalance: balance != nil))
                .font(Font(Fonts.textXS.font))
                .foregroundStyle(Color(Colors.gray500))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(BudgetHistoryViewModel.longMonth(month.monthAnchor))
        .accessibilityValue(
            BudgetHistoryViewModel.forecastAccessibilityValue(
                for: month, hidden: hidden, balance: balance, in: code))
    }

    private var expectedLabel: String {
        switch viewModel.filter {
        case .wholeMonth: return "budgetHistory.forecast.expected.whole".localized
        case .category(let category):
            return String(format: "budgetHistory.forecast.expected.category.format".localized, category.displayName)
        case .outsideAllocations: return "budgetHistory.forecast.line.outside".localized
        }
    }

    /// - Parameter underBalance: the big number is a balance, so "of the plan" has to name the costs
    ///   it is about.
    private func forecastPlanLine(for month: BudgetForecastFigures, underBalance: Bool) -> String {
        guard month.hasPlan else { return BudgetHistoryViewModel.noPlanText(for: month.filter) }
        if underBalance {
            return String(
                format: "budgetHistory.forecast.a11y.expectedOf.format".localized,
                month.expected.maskedCurrencyString(hidden: hidden, in: code),
                month.planned.maskedCurrencyString(hidden: hidden, in: code))
        }
        var line = String(
            format: "budgetHistory.hero.of.format".localized,
            month.planned.maskedCurrencyString(hidden: hidden, in: code))
        if !hidden, let percent = month.percentExpected {
            line += " · " + String(format: "budgetHistory.percent.format".localized, percent)
        }
        return line
    }

    private var spentLabel: String {
        switch viewModel.filter {
        case .wholeMonth: return "budgetHistory.readout.spent.whole".localized
        case .category(let category):
            return String(format: "budgetHistory.readout.spent.category.format".localized, category.displayName)
        case .outsideAllocations: return "budgetHistory.readout.spent.outside".localized
        }
    }

    /// One month back or forward, within the bars on screen. Next to the month name so the month being
    /// read and the way to change it are in one place.
    private func stepButton(by offset: Int) -> some View {
        let target = viewModel.neighbour(by: offset)
        return SwiftUI.Button {
            if let target { select(month: target) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(target == nil ? Color(Colors.gray300) : Color(Colors.accentText))
                // The back arrow's glyph sits on the card's left edge, in line with the amount
                // under it; the tap area still extends 28pt to the right of it.
                .frame(width: offset < 0 ? 20 : 28, height: 28, alignment: offset < 0 ? .leading : .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .accessibilityLabel(
            (offset < 0 ? "budgetHistory.a11y.previousMonth" : "budgetHistory.a11y.nextMonth").localized)
    }

    private func planLine(for month: BudgetHistoryMonth) -> String {
        guard month.hasPlan else {
            // Outside allocations has no plan when the categories took the whole budget - say so, with
            // by how much, instead of a bare "nothing planned".
            if viewModel.filter == .outsideAllocations {
                let split = viewModel.budgetSplit(month.monthAnchor)
                if split.budget == 0 { return "budgetHistory.readout.noBudget".localized }
                let over = split.inCategories - split.budget
                return over > 0 && !hidden
                    ? String(format: "budgetHistory.readout.categoriesOver.format".localized, over.currencyString(in: code))
                    : "budgetHistory.readout.categoriesFull".localized
            }
            return "budgetHistory.hero.noPlan".localized
        }
        var line = String(
            format: "budgetHistory.hero.of.format".localized,
            month.planned.maskedCurrencyString(hidden: hidden, in: code))
        if let percent = month.percentUsed {
            line += " · " + String(format: "budgetHistory.percent.format".localized, percent)
        }
        return line
    }

    /// One row when it fits. With the forecast items a pt-BR row does not, and a squeezed label
    /// breaks mid-word, so they drop to a second row.
    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.spacing4) {
                recordedLegendItems
                forecastLegendItems
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: Metrics.spacing2) {
                HStack(spacing: Metrics.spacing4) { recordedLegendItems }
                HStack(spacing: Metrics.spacing4) { forecastLegendItems }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.system(size: 10))
        .foregroundStyle(Color(Colors.gray500))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var recordedLegendItems: some View {
        legendItem(color: Color(Colors.mainMagenta), label: "budgetHistory.legend.spent".localized)
        legendItem(color: Color(Colors.mainRed), label: "budgetHistory.legend.over".localized)
        HStack(spacing: Metrics.spacing1 + 2) {
            ZStack {
                RoundedRectangle(cornerRadius: 2).fill(Color(Colors.gray300))
                    .frame(width: 10, height: 10)
                Rectangle().fill(Color(Colors.gray600)).frame(width: 12, height: 2)
                    .offset(y: -4)
            }
            .frame(width: 12, height: 10)
            Text("budgetHistory.legend.plan".localized)
        }
    }

    @ViewBuilder private var forecastLegendItems: some View {
        if !viewModel.forecastMonths.isEmpty {
            HStack(spacing: Metrics.spacing1 + 2) {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(
                        Color(Colors.mainMagenta), style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                    .frame(width: 10, height: 10)
                Text("budgetHistory.forecast.badge".localized)
            }
        }
        if viewModel.forecastMonths.contains(where: { $0.hasPlan && $0.inside > 0 && $0.outsideWithinPlan > 0 }) {
            HStack(spacing: Metrics.spacing1 + 2) {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(
                        Color(Colors.warningAmber), style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                    .frame(width: 10, height: 10)
                Text("budgetHistory.forecast.legend.outside".localized)
            }
        }
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: Metrics.spacing1 + 2) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(label)
        }
    }

    // MARK: - Projected month

    /// The month's sum, then its place in the balance, then the rows already dated in it. Every line
    /// is a forecast, and the note under the sum says so in words.
    @ViewBuilder
    private func forecastCard(_ figures: BudgetForecastFigures) -> some View {
        if let detail = viewModel.forecastDetail(figures) {
            SectionCard(title: "budgetHistory.forecast.card.title".localized) {
                VStack(alignment: .leading, spacing: 0) {
                    forecastSum(detail)
                        .padding(.horizontal, Metrics.spacing5)
                        .padding(.vertical, Metrics.spacing3)

                    if figures.filter == .wholeMonth, let projection = detail.month.projection {
                        Separator()
                        VStack(alignment: .leading, spacing: 0) {
                            if detail.month.statementsDue > 0 {
                                detailLine(
                                    "budgetHistory.forecast.statements".localized,
                                    (-detail.month.statementsDue).maskedSignedCurrencyString(hidden: hidden, in: code))
                            }
                            detailLine(
                                "budgetHistory.forecast.balance".localized,
                                projection.projected.maskedSignedCurrencyString(hidden: hidden, in: code),
                                bold: true)
                            note("budgetHistory.forecast.balance.note".localized)
                            if detail.month.statementsDue > 0 {
                                note("budgetHistory.forecast.statements.note".localized)
                            }
                        }
                        .padding(.horizontal, Metrics.spacing5)
                        .padding(.vertical, Metrics.spacing3)
                    }

                    if !detail.biggest.isEmpty {
                        Separator()
                        GroupLabel(text: "budgetHistory.forecast.line.scheduled".localized, tint: Colors.gray500)
                        ForEach(Array(detail.biggest.enumerated()), id: \.offset) { _, transaction in
                            Separator()
                            ExpenseRow(transaction: transaction, hidden: hidden) {
                                viewModel.onOpenTransaction?(transaction)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.spacing4)
        }
    }

    @ViewBuilder
    private func forecastSum(_ detail: BudgetHistoryViewModel.ForecastDetail) -> some View {
        let figures = detail.figures
        VStack(alignment: .leading, spacing: 0) {
            switch figures.filter {
            case .wholeMonth:
                planLine(figures)
                detailLine(
                    "budgetHistory.forecast.line.inside".localized,
                    (-figures.inside).maskedSignedCurrencyString(hidden: hidden, in: code))
                detailLine(
                    "budgetHistory.forecast.line.outside".localized,
                    (-figures.outside).maskedSignedCurrencyString(hidden: hidden, in: code))
            case .category:
                planLine(figures)
                detailLine(
                    "budgetHistory.forecast.line.scheduled".localized,
                    (-figures.expected).maskedSignedCurrencyString(hidden: hidden, in: code))
            case .outsideAllocations:
                if detail.month.budget > 0 {
                    detailLine(
                        "budgetHistory.explain.plan.wholeMonth".localized,
                        detail.month.budget.maskedCurrencyString(hidden: hidden, in: code))
                    detailLine(
                        "budgetHistory.explain.inCategories".localized,
                        (-detail.month.allocated).maskedSignedCurrencyString(hidden: hidden, in: code))
                }
                planLine(figures)
                detailLine(
                    "budgetHistory.forecast.line.outside".localized,
                    (-figures.outside).maskedSignedCurrencyString(hidden: hidden, in: code))
            }
            if figures.hasPlan {
                detailLine(
                    (figures.difference < 0 ? "budgetHistory.forecast.short" : "budgetHistory.forecast.left").localized,
                    abs(figures.difference).maskedCurrencyString(hidden: hidden, in: code),
                    tint: hidden || figures.difference >= 0 ? nil : Colors.warningAmber,
                    bold: true)
            }
            note(forecastNote(figures))
        }
    }

    /// The plan line, or the words for having none: a month with no plan never shows a zero.
    private func planLine(_ figures: BudgetForecastFigures) -> some View {
        detailLine(
            planLabel,
            figures.hasPlan
                ? figures.planned.maskedCurrencyString(hidden: hidden, in: code)
                : BudgetHistoryViewModel.noPlanText(for: figures.filter))
    }

    private func forecastNote(_ figures: BudgetForecastFigures) -> String {
        figures.filter == .wholeMonth
            ? "budgetHistory.forecast.note.whole".localized
            : "budgetHistory.forecast.note.rows".localized
    }

    // MARK: - Insights

    private var insights: some View {
        SectionCard(title: "budgetHistory.section.insights".localized) {
            BudgetHistoryInsightsRow(series: viewModel.series)
        }
        .padding(.horizontal, Metrics.spacing4)
    }

    // MARK: - Savings

    /// What the chosen filter saved in closed months: from a start month the user picks up to the
    /// selected month, or the selected month alone. The start menu only applies to the first.
    private var savingsCard: some View {
        let savings = viewModel.savings
        let saved = viewModel.savedSplit
        let total = saved?.total ?? savings.net
        return SectionCard(title: "budgetHistory.savings.title".localized, accessory: {
            if viewModel.savingsScope == .upTo { savingsStartMenu }
        }) {
          VStack(alignment: .leading, spacing: Metrics.spacing2) {
            if let month = viewModel.selectedMonth {
                savingsScopePicker(month: month.monthAnchor)
                    .padding(.bottom, Metrics.spacing2)
            }
            if savings.months == 0 {
                Text(savingsNoneText)
                    .font(Font(Fonts.textSM.font))
                    .foregroundStyle(Color(Colors.gray500))
            } else {
                Text(total.maskedSignedCurrencyString(hidden: hidden, in: code))
                    .font(.custom(Fonts.titleLG.font.fontName, size: 24))
                    .foregroundStyle(Color(amountTint(total)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                VStack(alignment: .leading, spacing: 2) {
                    // With money in investments the two lines below explain the figure instead.
                    if saved == nil, let split = savingsSplit(savings) {
                        Text(split)
                    }
                    Text(savingsPeriod(savings))
                }
                .font(Font(Fonts.textXS.font))
                .foregroundStyle(Color(Colors.gray500))
                if let saved { savedSplitLines(saved) }
            }
          }
          .padding(Metrics.spacing5)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Metrics.spacing4)
        .accessibilityElement(children: .contain)
    }

    /// The Saved figure in two, always shown with it: money in investments is saved but not free to
    /// spend, so it is never read as what the budget had left.
    private func savedSplitLines(_ split: BudgetHistoryViewModel.SavedSplit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Separator().padding(.vertical, Metrics.spacing2)
            detailLine(
                "budgetHistory.savings.investments".localized,
                split.investments.net.maskedSignedCurrencyString(hidden: hidden, in: code),
                tint: Colors.gray700)
            detailLine(
                "budgetHistory.savings.leftOver".localized,
                split.leftOver.maskedSignedCurrencyString(hidden: hidden, in: code),
                tint: amountTint(split.leftOver))
            if split.investments.rescued > 0 {
                note("budgetHistory.savings.investments.note".localized)
            }
        }
    }

    /// Green for saved and red for over. What the open month has left so far is grey: it is not saved
    /// yet, and the days left can still use it. An overspend stays red - it cannot be undone.
    private func amountTint(_ net: Int) -> UIColor {
        if hidden { return Colors.gray700 }
        if net < 0 { return Colors.mainRed }
        return viewModel.isSoFar ? Colors.gray700 : Colors.mainGreen
    }

    /// "R$ 5.119,06 saved · R$ 1.350,09 over", leaving out a side that is zero. Nil while values are
    /// hidden, or when only one side has anything - the net above already says it.
    private func savingsSplit(_ savings: BudgetHistorySeries.Savings) -> String? {
        guard !hidden, savings.saved > 0, savings.overspent > 0 else { return nil }
        return String(
            format: (viewModel.isSoFar
                ? "budgetHistory.savings.soFarDetail.format" : "budgetHistory.savings.detail.format").localized,
            savings.saved.currencyString(in: code), savings.overspent.currencyString(in: code))
    }

    /// "Up to Sep | Only Sep": the running total, or the selected month on its own. Named after the
    /// month so it reads as a choice about that month, and it changes as the chart is scrubbed.
    private func savingsScopePicker(month anchor: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(BudgetHistoryViewModel.SavingsScope.allCases, id: \.self) { scope in
                let isSelected = scope == viewModel.savingsScope
                SwiftUI.Button {
                    guard !isSelected else { return }
                    selectionFeedback.selectionChanged()
                    withAnimation(.snappy(duration: 0.3)) { viewModel.select(savingsScope: scope) }
                } label: {
                    Text(BudgetHistoryViewModel.savingsScopeTitle(scope, month: anchor))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(isSelected ? Color.white : Color(Colors.gray500))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(Capsule().fill(isSelected ? Color(Colors.accentFill) : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color(Colors.gray100)))
        .overlay(Capsule().stroke(Color(Colors.gray300), lineWidth: 1))
    }

    /// With nothing counted: under "only" it is that one month that had no plan.
    private var savingsNoneText: String {
        guard viewModel.savingsScope == .only, let month = viewModel.selectedMonth else {
            return "budgetHistory.savings.none".localized
        }
        return String(format: "budgetHistory.savings.onlyNone.format".localized,
            BudgetHistoryViewModel.longMonth(month.monthAnchor))
    }

    private var savingsStartMenu: some View {
        Menu {
            startOption(nil)
            Divider()
            ForEach(viewModel.savingsStartOptions.reversed(), id: \.self) { anchor in
                startOption(anchor)
            }
        } label: {
            HStack(spacing: 4) {
                Text(BudgetHistoryViewModel.savingsStartTitle(viewModel.savingsStart))
                    .font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(Color(Colors.accentText))
        }
    }

    @ViewBuilder
    private func startOption(_ anchor: Int?) -> some View {
        let title = anchor.map(BudgetHistoryViewModel.longMonth)
            ?? "budgetHistory.savings.since.start".localized
        SwiftUI.Button {
            selectionFeedback.selectionChanged()
            withAnimation(.snappy(duration: 0.3)) { viewModel.select(savingsStart: anchor) }
        } label: {
            if viewModel.savingsStart == anchor {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    /// "Up to September 2026 · 5 closed months": which months the figure above adds up, so it is clear
    /// that it moves with the month selected on the chart.
    private func savingsPeriod(_ savings: BudgetHistorySeries.Savings) -> String {
        if viewModel.isSoFar, let month = viewModel.selectedMonth {
            return String(format: "budgetHistory.savings.soFar.format".localized,
                BudgetHistoryViewModel.longMonth(month.monthAnchor))
        }
        if viewModel.savingsScope == .only, let end = viewModel.savingsEndMonth {
            return BudgetHistoryViewModel.longMonth(end)
        }
        let months = savings.months == 1
            ? "budgetHistory.savings.months.one".localized
            : String(format: "budgetHistory.savings.months.format".localized, savings.months)
        guard let end = viewModel.savingsEndMonth else { return months }
        return BudgetHistoryViewModel.savingsEndTitle(end) + " · " + months
    }

    /// A short name that fits one row, and the detail for the grey line under it - the transaction
    /// rows' title-and-subtitle shape, so a long reason never gets cut.
    private func differenceLabel(_ difference: BudgetHistory.OutsideDifference) -> (title: String, subtitle: String) {
        let months = BudgetHistoryViewModel.monthList(difference.months)
        switch difference.reason {
        case .categoriesAboveBudget:
            return ("budgetHistory.outside.diff.aboveBudget.title".localized,
                    String(format: "budgetHistory.outside.diff.aboveBudget.format".localized, months))
        case .spentOutsideWithNoRoom:
            return ("budgetHistory.outside.diff.spentNoRoom.title".localized,
                    String(format: "budgetHistory.outside.diff.spentNoRoom.format".localized, months))
        case .noMonthBudget:
            return ("budgetHistory.outside.diff.noBudget.title".localized,
                    String(format: "budgetHistory.outside.diff.noBudget.format".localized, months))
        case .otherMonth:
            return ("budgetHistory.outside.diff.otherMonth.title".localized,
                    "budgetHistory.outside.timing".localized)
        }
    }

    // MARK: - What made Saved

    @State private var expandedPart: SavingsContributors.Part?
    @State private var showsOthers = false

    /// What made the Saved figure: the few parts that moved it most, then everything else in one line,
    /// then the total - which is the Saved figure. Categories for the whole month, months otherwise.
    @ViewBuilder
    private var contributorsCard: some View {
        if let contributors = viewModel.contributors {
            SectionCard(
                title: hidden
                    ? "budgetHistory.explain.header.hidden".localized
                    : String(format: "budgetHistory.explain.header.format".localized,
                        contributors.total.maskedSignedCurrencyString(hidden: false, in: code))
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    if !contributors.savers.isEmpty {
                        GroupLabel(
                            text: (viewModel.isSoFar ? "budgetHistory.contrib.leftSoFar" : "budgetHistory.contrib.saved").localized,
                            tint: viewModel.isSoFar ? Colors.gray500 : Colors.mainGreen)
                        ForEach(contributors.savers, id: \.part) { item in
                            Separator()
                            contributorRow(item)
                        }
                    }
                    if !contributors.overspenders.isEmpty {
                        if !contributors.savers.isEmpty { Separator() }
                        GroupLabel(text: "budgetHistory.contrib.over".localized, tint: Colors.mainRed)
                        ForEach(contributors.overspenders, id: \.part) { item in
                            Separator()
                            contributorRow(item)
                        }
                    }
                    if contributors.othersCount > 0 {
                        Separator()
                        // Opens to the parts it sums, biggest effect first, so nothing stays hidden.
                        ContributorRow(
                            icon: Image(systemName: "ellipsis"),
                            title: String(format: "budgetHistory.contrib.others.format".localized,
                                contributors.othersCount),
                            amount: contributors.others.maskedSignedCurrencyString(hidden: hidden, in: code),
                            // Coloured by direction like every named line, so it is clear which way
                            // the remainder moved Saved.
                            tint: amountTint(contributors.others),
                            accessory: showsOthers ? "chevron.up" : "chevron.down"
                        ) {
                            withAnimation(.easeInOut(duration: 0.2)) { showsOthers.toggle() }
                        }
                        if showsOthers {
                            ForEach(contributors.rest, id: \.part) { item in
                                Separator()
                                contributorRow(item)
                            }
                        }
                    }
                    CardFooter(
                        label: (viewModel.isSoFar ? "budgetHistory.contrib.total.soFar" : "budgetHistory.contrib.total").localized,
                        caption: contributors.firstMonth.flatMap { first in
                            contributors.lastMonth.map { BudgetHistoryViewModel.periodTitle(first, $0) }
                        },
                        value: contributors.total.maskedSignedCurrencyString(hidden: hidden, in: code),
                        tint: hidden ? nil : amountTint(contributors.total))
                }
            }
            .padding(.horizontal, Metrics.spacing4)
            .onChange(of: viewModel.filter) { _, _ in
                expandedPart = nil
                showsOthers = false
            }
        }
    }

    /// A category opens that category; a month opens its three biggest expenses in place.
    @ViewBuilder
    private func contributorRow(_ item: SavingsContributors.Item) -> some View {
        let tint = amountTint(item.net)
        let amount = item.net.maskedSignedCurrencyString(hidden: hidden, in: code)
        switch item.part {
        case .category(let category):
            ContributorRow(icon: FilterIcon(filter: .category(category)),
                title: category.displayName, amount: amount, tint: hidden ? Colors.gray700 : tint,
                accessory: "chevron.right") {
                selectionFeedback.selectionChanged()
                drill(into: .category(category))
            }
        case .outsideAllocations:
            ContributorRow(icon: FilterIcon(filter: .outsideAllocations),
                title: "budgetHistory.outside.title".localized, amount: amount,
                tint: hidden ? Colors.gray700 : tint, accessory: "chevron.right") {
                selectionFeedback.selectionChanged()
                drill(into: .outsideAllocations)
            }
        case .difference(let reason):
            let isOpen = expandedPart == item.part
            let difference = viewModel.outsideDifferences.first { $0.reason == reason }
            ContributorRow(icon: Image(systemName: "square.dashed"),
                title: difference.map { differenceLabel($0).title } ?? "",
                subtitle: difference.map { differenceLabel($0).subtitle }, amount: amount,
                tint: hidden ? Colors.gray700 : tint, accessory: isOpen ? "chevron.up" : "chevron.down") {
                withAnimation(.easeInOut(duration: 0.2)) { expandedPart = isOpen ? nil : item.part }
            }
            if isOpen, let difference {
                differenceDetail(difference)
            }
        case .investments:
            let isOpen = expandedPart == item.part
            ContributorRow(icon: FilterIcon(filter: .category(.investments)),
                title: "budgetHistory.savings.investments".localized, amount: amount,
                tint: Colors.gray700, accessory: isOpen ? "chevron.up" : "chevron.down") {
                withAnimation(.easeInOut(duration: 0.2)) { expandedPart = isOpen ? nil : item.part }
            }
            if isOpen, let move = viewModel.wholeMonthSplit?.investments {
                VStack(alignment: .leading, spacing: 0) {
                    detailLine("budgetHistory.savings.investments.in".localized,
                        move.invested.maskedSignedCurrencyString(hidden: hidden, in: code))
                    detailLine("budgetHistory.savings.investments.out".localized,
                        (-move.rescued).maskedSignedCurrencyString(hidden: hidden, in: code))
                }
                .modifier(DetailBand())
            }
        case .month(let anchor):
            let isOpen = expandedPart == item.part
            ContributorRow(icon: Image(systemName: "calendar"),
                title: BudgetHistoryViewModel.longMonth(anchor), amount: amount,
                tint: hidden ? Colors.gray700 : tint, accessory: isOpen ? "chevron.up" : "chevron.down") {
                withAnimation(.easeInOut(duration: 0.2)) { expandedPart = isOpen ? nil : item.part }
            }
            if isOpen {
                monthDetail(anchor)
            }
        }
    }

    private var planLabel: String {
        switch viewModel.filter {
        case .wholeMonth: return "budgetHistory.explain.plan.wholeMonth".localized
        case .category(let category):
            return String(format: "budgetHistory.explain.plan.category.format".localized, category.displayName)
        case .outsideAllocations: return "budgetHistory.explain.plan.outside".localized
        }
    }

    /// The month's own sum first - plan, spent, result - so its number adds up on the spot, then only
    /// the three biggest expenses: enough to see what drove it, without repeating the dashboard list.
    @ViewBuilder
    private func monthDetail(_ anchor: Int) -> some View {
        if let detail = viewModel.monthDetail(anchor) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    if let split = detail.budgetSplit {
                        detailLine(
                            "budgetHistory.explain.plan.wholeMonth".localized,
                            split.budget.maskedCurrencyString(hidden: hidden, in: code))
                        detailLine(
                            "budgetHistory.explain.inCategories".localized,
                            (-split.inCategories).maskedSignedCurrencyString(hidden: hidden, in: code))
                        detailLine(
                            "= " + planLabel, detail.month.planned.maskedCurrencyString(hidden: hidden, in: code),
                            bold: true)
                    } else {
                        detailLine(planLabel, detail.month.planned.maskedCurrencyString(hidden: hidden, in: code))
                    }
                    detailLine(
                        String(format: "budgetHistory.explain.spent.format".localized, detail.expenseCount),
                        (-detail.month.spent).maskedSignedCurrencyString(hidden: hidden, in: code))
                    detailLine(
                        "= " + BudgetHistoryViewModel.longMonth(anchor),
                        detail.month.difference.maskedSignedCurrencyString(hidden: hidden, in: code),
                        tint: hidden ? nil : amountTint(detail.month.difference),
                        bold: true)
                    if detail.budgetSplit != nil && detail.month.difference > 0 {
                        // The question this answers: which expense made this number? None did.
                        note("budgetHistory.explain.outside.unspent".localized)
                    }
                }
                .modifier(DetailBand())

                if !detail.biggest.isEmpty {
                    Separator()
                    GroupLabel(text: "budgetHistory.contrib.topExpenses".localized, tint: Colors.gray500)
                    ForEach(Array(detail.biggest.enumerated()), id: \.offset) { _, transaction in
                        Separator()
                        ExpenseRow(transaction: transaction, hidden: hidden) {
                            viewModel.onOpenTransaction?(transaction)
                        }
                    }
                }
            }
        }
    }

    /// What a named difference is made of: the subtraction for months whose categories took the budget,
    /// the very expenses for spending outside categories, a sentence for month timing.
    @ViewBuilder
    private func differenceDetail(_ difference: BudgetHistory.OutsideDifference) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch difference.reason {
            case .categoriesAboveBudget, .noMonthBudget:
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(difference.months, id: \.self) { anchor in
                        let split = viewModel.budgetSplit(anchor)
                        detailLine(BudgetHistoryViewModel.longMonth(anchor), "", bold: true)
                        detailLine("budgetHistory.explain.plan.wholeMonth".localized,
                            split.budget.maskedCurrencyString(hidden: hidden, in: code))
                        detailLine("budgetHistory.explain.inCategories".localized,
                            (-split.inCategories).maskedSignedCurrencyString(hidden: hidden, in: code))
                        detailLine("=", (split.budget - split.inCategories).maskedSignedCurrencyString(hidden: hidden, in: code),
                            tint: hidden ? nil : Colors.mainRed, bold: true)
                    }
                    note("budgetHistory.diff.note.aboveBudget".localized)
                }
                .modifier(DetailBand())
            case .spentOutsideWithNoRoom:
                VStack(alignment: .leading, spacing: 0) {
                    note("budgetHistory.diff.note.spentNoRoom".localized)
                }
                .modifier(DetailBand())
                ForEach(Array(viewModel.outsideExpenses(in: difference.months).enumerated()), id: \.offset) {
                    _, transaction in
                    Separator()
                    ExpenseRow(transaction: transaction, hidden: hidden) {
                        viewModel.onOpenTransaction?(transaction)
                    }
                }
            case .otherMonth:
                VStack(alignment: .leading, spacing: 0) {
                    note("budgetHistory.diff.note.otherMonth".localized)
                }
                .modifier(DetailBand())
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Font(Fonts.textXS.font))
            .foregroundStyle(Color(Colors.gray500))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Metrics.spacing1)
    }

    private func detailLine(_ label: String, _ value: String, tint: UIColor? = nil, bold: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(Font(bold ? Fonts.textSMBold.font : Fonts.textSM.font))
                .foregroundStyle(Color(Colors.gray700))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: Metrics.spacing2)
            Text(value)
                .font(Font(bold ? Fonts.textSMBold.font : Fonts.textSM.font))
                .foregroundStyle(Color(tint ?? Colors.gray600))
                .fixedSize()
        }
        .padding(.vertical, Metrics.spacing1)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: Metrics.spacing3) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(Color(Colors.gray500))
            Text("budgetHistory.empty.title".localized)
                .font(Font(Fonts.titleMD.font))
                .foregroundStyle(Color(Colors.gray700))
            Text("budgetHistory.empty.message".localized)
                .font(Font(Fonts.textSM.font))
                .foregroundStyle(Color(Colors.gray500))
                .multilineTextAlignment(.center)
            if let onSetBudget = viewModel.onSetBudget {
                SwiftUI.Button(action: onSetBudget) {
                    Text("budgetsTab.setBudget".localized)
                        .font(Font(Fonts.textSMBold.font))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, Metrics.spacing5)
                        .frame(height: 40)
                        .background(Capsule().fill(Color(Colors.accentFill)))
                }
                .buttonStyle(.plain)
                .padding(.top, Metrics.spacing2)
            }
        }
        .padding(Metrics.spacing8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Pieces

/// The amount left or over, coloured by outcome. Words instead of amounts while values are hidden.
private struct StatusPill: View {
    @Environment(\.budgetCurrencyCode) private var code
    let month: BudgetHistoryMonth
    let hidden: Bool

    private var tint: Color {
        switch month.status {
        case .within, .inProgress: return Color(Colors.mainGreen)
        case .over: return Color(Colors.mainRed)
        case .noPlan, .empty: return Color(Colors.gray500)
        }
    }

    private var icon: String {
        switch month.status {
        case .within: return "checkmark"
        case .inProgress: return "clock"
        case .over: return "arrow.up.right"
        case .noPlan, .empty: return "minus"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(BudgetHistoryViewModel.statusText(for: month, hidden: hidden, in: code))
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, Metrics.spacing2)
        .frame(height: 22)
        .background(Capsule().fill(tint.opacity(0.1)))
        .fixedSize()
    }
}

/// What a projected month has left or is short. Grey and amber, never the green and red of a result,
/// and no check mark: nothing here has happened yet.
private struct ForecastStatusPill: View {
    @Environment(\.budgetCurrencyCode) private var code
    let month: BudgetForecastFigures
    let hidden: Bool

    private var tint: Color {
        month.status == .short ? Color(Colors.warningAmber) : Color(Colors.gray500)
    }

    private var icon: String {
        switch month.status {
        case .fits: return "calendar"
        case .short: return "exclamationmark.triangle"
        case .noPlan, .empty: return "minus"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(BudgetHistoryViewModel.forecastStatusText(for: month, hidden: hidden, in: code))
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, Metrics.spacing2)
        .frame(height: 22)
        .background(Capsule().fill(tint.opacity(0.1)))
        .fixedSize()
    }
}

/// The three insight tiles - months on plan, usage range, streak - for a series. Shared by the full
/// history screen and the wide dashboard's history card, so both read the same.
struct BudgetHistoryInsightsRow: View {
    let series: BudgetHistorySeries

    var body: some View {
        let scored = series.scoredMonths.count
        let none = "budgetHistory.insight.none".localized

        let onPlanValue = scored > 0
            ? String(format: "budgetHistory.insight.onPlan.value.format".localized, series.monthsOnPlan, scored)
            : none
        let rangeValue: String = series.usageRange.map { range in
            range.low == range.high ? "\(range.low)%" : "\(range.low)–\(range.high)%"
        } ?? none
        let streak = series.streak
        let streakValue = scored == 0
            ? none
            : streak == 1
                ? "budgetHistory.insight.streak.value.one".localized
                : String(format: "budgetHistory.insight.streak.value.format".localized, streak)

        HStack(spacing: 0) {
            InsightTile(
                icon: "checkmark.seal.fill",
                tint: Color(Colors.mainGreen),
                title: "budgetHistory.insight.onPlan.title".localized,
                value: onPlanValue,
                caption: "budgetHistory.insight.onPlan.caption".localized)
            VerticalSeparator()
            InsightTile(
                icon: "arrow.left.and.right",
                tint: Color(Colors.mainMagenta),
                title: "budgetHistory.insight.range.title".localized,
                value: rangeValue,
                caption: "budgetHistory.insight.range.caption".localized)
            VerticalSeparator()
            InsightTile(
                icon: "flame.fill",
                tint: streak > 0 ? Color(Colors.warningAmber) : Color(Colors.controlMuted),
                title: "budgetHistory.insight.streak.title".localized,
                value: streakValue,
                caption: "budgetHistory.insight.streak.caption".localized)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct InsightTile: View {
    let icon: String
    let tint: Color
    let title: String
    let value: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing1) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(Colors.gray500))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(value)
                .font(Font(Fonts.titleMD.font))
                .foregroundStyle(Color(Colors.gray700))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(caption)
                .font(.system(size: 10))
                .foregroundStyle(Color(Colors.gray500))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.spacing4)
        .padding(.vertical, Metrics.spacing3)
        .accessibilityElement(children: .combine)
    }
}

/// One named contributor: an icon, a name, and how much it saved (green) or overspent (red).
private struct ContributorRow<Icon: View>: View {
    /// The transaction list's row height, so these rows read as the same kind of table.
    static var rowHeight: CGFloat { 60 }

    let icon: Icon
    let title: String
    var subtitle: String? = nil
    let amount: String
    let tint: UIColor
    let accessory: String
    let onTap: () -> Void

    var body: some View {
        SwiftUI.Button(action: onTap) {
            HStack(spacing: Metrics.spacing3) {
                IconBox { icon }
                VStack(alignment: .leading, spacing: Metrics.spacing1) {
                    Text(title)
                        .font(Font(Fonts.textSMBold.font))
                        .foregroundStyle(Color(Colors.gray700))
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(Font(Fonts.textXS.font))
                            .foregroundStyle(Color(Colors.gray500))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                Spacer(minLength: Metrics.spacing2)
                Text(amount)
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(tint))
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: accessory)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(Colors.gray500))
            }
            .padding(.horizontal, Metrics.spacing5)
            .frame(minHeight: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A card in the app's table style: the `CardHeader` band - 44pt, small uppercase grey title, optional
/// count badge - over a body, all inside one bordered card with a separator under the header.
private struct SectionCard<Accessory: View, Content: View>: View {
    let title: String
    var count: String? = nil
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
                Spacer(minLength: Metrics.spacing2)
                if let count {
                    Text(count)
                        .font(Font(Fonts.titleXS.font))
                        .foregroundStyle(Color(Colors.gray600))
                        .padding(.horizontal, Metrics.spacing2)
                        .frame(height: 18)
                        .background(Capsule().fill(Color(Colors.gray300)))
                }
                accessory()
            }
            .padding(.leading, Metrics.spacing5)
            .padding(.trailing, Metrics.spacing4)
            .frame(height: Metrics.cardHeaderHeight)
            Separator()
            content()
        }
        .cardBackground()
    }
}

extension SectionCard where Accessory == EmptyView {
    init(title: String, count: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, count: count, accessory: { EmptyView() }, content: content)
    }
}

/// The app's table separator: full width, 1pt, gray300.
private struct Separator: View {
    var body: some View {
        Rectangle().fill(Color(Colors.gray300)).frame(height: 1)
    }
}

private struct VerticalSeparator: View {
    var body: some View {
        Rectangle().fill(Color(Colors.gray300)).frame(width: 1)
    }
}

/// The transaction cell's icon container: 32pt, gray200, gray300 border, magenta glyph.
private struct IconBox<Icon: View>: View {
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        icon()
            .frame(width: 16, height: 16)
            .foregroundStyle(Color(Colors.accentText))
            .frame(width: Metrics.spacing8, height: Metrics.spacing8)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.medium).fill(Color(Colors.gray200)))
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.medium).stroke(Color(Colors.gray300), lineWidth: 1))
    }
}

/// The tinted band an opened row shows its arithmetic in, indented to the row title.
private struct DetailBand: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.leading, Metrics.spacing5 + Metrics.spacing8 + Metrics.spacing3)
            .padding(.trailing, Metrics.spacing5)
            .padding(.vertical, Metrics.spacing3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(Colors.gray200).opacity(0.5))
    }
}

/// One expense in the transaction cell's style: category icon box, bold title, date and category,
/// bold amount. A tap opens its details.
private struct ExpenseRow: View {
    @Environment(\.budgetCurrencyCode) private var code
    let transaction: Transaction
    let hidden: Bool
    let onTap: () -> Void

    private static let dateFormatter = DateFormatter.displayDate

    var body: some View {
        SwiftUI.Button(action: onTap) {
            HStack(spacing: Metrics.spacing3) {
                IconBox {
                    if let icon = CategoryIconImage.image(transaction.category.iconName(for: transaction.type)) {
                        Image(uiImage: icon).resizable().renderingMode(.template).scaledToFit()
                            .foregroundStyle(Color(transaction.category.color))
                    }
                }
                VStack(alignment: .leading, spacing: Metrics.spacing1) {
                    Text(transaction.title)
                        .font(Font(Fonts.textSMBold.font))
                        .foregroundStyle(Color(Colors.gray700))
                        .lineLimit(1)
                    Text(Self.dateFormatter.string(from: transaction.date) + " · " + transaction.category.displayName)
                        .font(Font(Fonts.textXS.font))
                        .foregroundStyle(Color(Colors.gray500))
                        .lineLimit(1)
                }
                Spacer(minLength: Metrics.spacing2)
                Text((-transaction.amount).maskedSignedCurrencyString(hidden: hidden, in: code))
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(Colors.gray700))
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(Colors.gray500))
            }
            .padding(.horizontal, Metrics.spacing5)
            .frame(minHeight: ContributorRow<EmptyView>.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A small band naming a group of rows, like a table section header.
private struct GroupLabel: View {
    let text: String
    let tint: UIColor

    var body: some View {
        Text(text)
            .font(Font(Fonts.title2XS.font))
            .textCase(.uppercase)
            .foregroundStyle(Color(tint))
            .padding(.horizontal, Metrics.spacing5)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(Color(Colors.gray200).opacity(0.5))
    }
}

/// The card's closing total, set off from the rows above like the details screens' footer.
private struct CardFooter: View {
    let label: String
    var caption: String? = nil
    let value: String
    var tint: UIColor? = nil

    var body: some View {
        VStack(spacing: 0) {
            Separator()
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(Font(Fonts.textSMBold.font))
                        .foregroundStyle(Color(Colors.gray700))
                    if let caption {
                        Text(caption)
                            .font(Font(Fonts.textXS.font))
                            .foregroundStyle(Color(Colors.gray500))
                    }
                }
                Spacer(minLength: Metrics.spacing2)
                Text(value)
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(tint ?? Colors.gray700))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, Metrics.spacing5)
            .frame(minHeight: ContributorRow<EmptyView>.rowHeight)
            .background(Color(Colors.gray200).opacity(0.5))
            .accessibilityElement(children: .combine)
        }
    }
}

/// The icon a filter is shown with: a calendar for the whole month, the category's own otherwise.
private struct FilterIcon: View {
    let filter: BudgetHistoryFilter

    var body: some View {
        switch filter {
        case .wholeMonth:
            Image(systemName: "calendar")
                .resizable()
                .scaledToFit()
        case .outsideAllocations:
            Image(systemName: "square.dashed")
                .resizable()
                .scaledToFit()
        case .category(let category):
            if let icon = CategoryIconImage.image(category.iconName) {
                Image(uiImage: icon).resizable().renderingMode(.template).scaledToFit()
                    .foregroundStyle(Color(category.color))
            }
        }
    }
}

/// Every filter in one vertical list, each with what it saved since the chosen start month - so the
/// list that picks a category also compares them.
private struct FilterPickerSheet: View {
    @Environment(\.budgetCurrencyCode) private var code
    @ObservedObject var viewModel: BudgetHistoryViewModel
    let onPick: (BudgetHistoryFilter) -> Void

    /// The months the amounts below count, in the words the Saved card uses.
    private var period: String {
        if viewModel.savingsScope == .only, let month = viewModel.selectedMonth {
            let name = BudgetHistoryViewModel.longMonth(month.monthAnchor)
            return viewModel.isSoFar ? String(format: "budgetHistory.savings.soFar.format".localized, name) : name
        }
        return BudgetHistoryViewModel.savingsStartTitle(viewModel.savingsStart)
            + (viewModel.savingsEndMonth.map { " · " + BudgetHistoryViewModel.savingsEndTitle($0) } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Metrics.spacing1) {
                Text("budgetHistory.picker.title".localized)
                    .font(Font(Fonts.titleMD.font))
                    .foregroundStyle(Color(Colors.gray700))
                Text("budgetHistory.savings.title".localized + " · " + period)
                    .font(Font(Fonts.textXS.font))
                    .foregroundStyle(Color(Colors.gray500))
            }
            .padding(.horizontal, Metrics.spacing5)
            .padding(.top, Metrics.spacing6)
            .padding(.bottom, Metrics.spacing3)

            ScrollView {
                LazyVStack(spacing: 0) {
                    Separator()
                    ForEach(viewModel.filters, id: \.self) { filter in
                        row(for: filter)
                        Separator()
                    }
                    if let outside = viewModel.outsideAllocations {
                        outsideRow(outside)
                        Separator()
                    }
                    if let split = viewModel.wholeMonthSplit {
                        investmentsRow(split.investments.net)
                        Separator()
                    }
                }
            }
        }
        .background(Color(Colors.gray100))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(CornerRadius.bottomSheet)
    }

    /// The remainder, so the category rows plus this one add up to the whole month. Tapping it shows
    /// it like a category: unallocated budget as the plan, unplanned spending as what was spent.
    private func outsideRow(_ amount: Int) -> some View {
        let hidden = viewModel.isValuesHidden
        let isSelected = viewModel.filter == .outsideAllocations
        return SwiftUI.Button {
            onPick(.outsideAllocations)
        } label: {
            HStack(spacing: Metrics.spacing3) {
                IconBox { FilterIcon(filter: .outsideAllocations) }
                VStack(alignment: .leading, spacing: Metrics.spacing1) {
                    Text("budgetHistory.outside.title".localized)
                        .font(Font(Fonts.textSMBold.font))
                        .foregroundStyle(Color(Colors.gray700))
                    Text("budgetHistory.outside.caption".localized)
                        .font(Font(Fonts.textXS.font))
                        .foregroundStyle(Color(Colors.gray500))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Metrics.spacing2)
                Text(amount.maskedSignedCurrencyString(hidden: hidden, in: code))
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(
                        hidden ? Color(Colors.gray500)
                            : amount < 0 ? Color(Colors.mainRed)
                            : Color(viewModel.isSoFar ? Colors.gray700 : Colors.mainGreen))
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(Colors.accentText))
                    .opacity(isSelected ? 1 : 0)
            }
            .padding(.horizontal, Metrics.spacing5)
            .padding(.vertical, Metrics.spacing3)
            .frame(minHeight: ContributorRow<EmptyView>.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Money moved to investments: the last part of the whole month's figure. Not a filter - it has no
    /// plan of its own to chart - so it takes no tap.
    private func investmentsRow(_ amount: Int) -> some View {
        let hidden = viewModel.isValuesHidden
        return HStack(spacing: Metrics.spacing3) {
            IconBox { FilterIcon(filter: .category(.investments)) }
            Text("budgetHistory.savings.investments".localized)
                .font(Font(Fonts.textSMBold.font))
                .foregroundStyle(Color(Colors.gray700))
                .lineLimit(1)
            Spacer(minLength: Metrics.spacing2)
            Text(amount.maskedSignedCurrencyString(hidden: hidden, in: code))
                .font(Font(Fonts.textSMBold.font))
                .foregroundStyle(Color(hidden ? Colors.gray500 : Colors.gray700))
                .lineLimit(1)
                .fixedSize()
            // Keeps the amount in line with the rows above, which end in a checkmark.
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).hidden()
        }
        .padding(.horizontal, Metrics.spacing5)
        .padding(.vertical, Metrics.spacing3)
        .frame(minHeight: ContributorRow<EmptyView>.rowHeight)
        .accessibilityElement(children: .combine)
    }

    private func row(for filter: BudgetHistoryFilter) -> some View {
        let isSelected = filter == viewModel.filter
        let savings = viewModel.savings(for: filter)
        // The whole month's row is the Saved card's figure, investments included.
        let net = (filter == .wholeMonth ? viewModel.wholeMonthSplit?.total : nil) ?? savings.net
        let hidden = viewModel.isValuesHidden
        return SwiftUI.Button {
            onPick(filter)
        } label: {
            HStack(spacing: Metrics.spacing3) {
                IconBox { FilterIcon(filter: filter) }
                Text(BudgetHistoryViewModel.title(for: filter))
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(Color(Colors.gray700))
                    .lineLimit(1)
                Spacer(minLength: Metrics.spacing2)
                Text(savings.months == 0
                    ? "budgetHistory.insight.none".localized
                    : net.maskedSignedCurrencyString(hidden: hidden, in: code))
                    .font(Font(Fonts.textSMBold.font))
                    .foregroundStyle(
                        savings.months == 0 || hidden ? Color(Colors.gray500)
                            : net < 0 ? Color(Colors.mainRed)
                            : Color(viewModel.isSoFar ? Colors.gray700 : Colors.mainGreen))
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(Colors.accentText))
                    .opacity(isSelected ? 1 : 0)
            }
            .padding(.horizontal, Metrics.spacing5)
            .padding(.vertical, Metrics.spacing3)
            .frame(minHeight: ContributorRow<EmptyView>.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private extension View {
    /// The white, bordered card every section on the light screens uses.
    func cardBackground() -> some View {
        background(
            RoundedRectangle(cornerRadius: CornerRadius.extraLarge, style: .continuous)
                .fill(Color(Colors.gray100))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.extraLarge, style: .continuous)
                .stroke(Color(Colors.gray300), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.extraLarge, style: .continuous))
    }
}

// MARK: - Coach mark targets

/// A real view behind a SwiftUI one, because coach marks find their targets in the UIKit tree and a
/// SwiftUI identifier does not reach it. It takes no touches.
private struct CoachMarkAnchor: UIViewRepresentable {
    let target: CoachMarkTarget

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = target.rawValue
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

private extension View {
    /// `inset` is the view's own side margin, which is not part of what the ring should go around.
    @ViewBuilder func coachMarkTarget(
        _ target: CoachMarkTarget, when isPresent: Bool = true, inset: CGFloat = 0
    ) -> some View {
        if isPresent {
            background(CoachMarkAnchor(target: target).padding(.horizontal, inset))
        } else {
            self
        }
    }
}

/// The currency every amount of the budget history is written in. Nil is the main currency.
private struct BudgetCurrencyCodeKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var budgetCurrencyCode: String? {
        get { self[BudgetCurrencyCodeKey.self] }
        set { self[BudgetCurrencyCodeKey.self] = newValue }
    }
}
