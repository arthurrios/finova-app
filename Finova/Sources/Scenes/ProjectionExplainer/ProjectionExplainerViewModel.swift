//
//  ProjectionExplainerViewModel.swift
//  Finova
//
//  Created by Arthur Rios on 07/08/26.
//

import Foundation

/// One line of the itemised formula. Ordered as the sheet reads it, top to bottom.
struct ProjectionExplainerLine: Equatable {
    enum Kind: Equatable {
        /// The starting balance.
        case base
        /// Something taken off it. Rendered with a leading minus.
        case subtraction
        /// Something put back: a card credit larger than the card's debt. Rendered with a leading plus.
        case addition
        /// The figure the card shows, after a rule.
        case result
        /// One part of the line above it, indented and smaller. Never a sign: the parent carries it.
        case detail
        /// Context under the result, not part of the sum: money the formula leaves alone.
        case info
    }

    let kind: Kind
    let label: String
    /// Minor units, unsigned. `kind` decides how it reads; the view adds the sign.
    let amount: Int
}

/// One category's row in the history table.
struct ProjectionExplainerHistoryRow: Equatable {
    let categoryName: String
    /// `nil` when this category has no usable history, in which case `detail` says so.
    let range: String?
    /// What stands behind the range: a month count, or why there is no range.
    let detail: String
}

/// Explains the allocations card's projected balance: the arithmetic, itemised, plus what the user's
/// own closed months say about the assumption the arithmetic makes.
///
/// Reads a projection rather than computing one. `AllocationBalanceProjection` is the single site of
/// that formula and this sheet only relabels its terms - if the two disagreed, the explanation would
/// be worse than nothing.
final class ProjectionExplainerViewModel {

    private let projection: AllocationBalanceProjection
    private let balanceDay: Int
    private let allocations: [BudgetAllocation]
    private let monthAnchor: Int
    private let ledgerScope: LedgerScope
    private let allocationService: BudgetAllocationService
    /// The parts behind the card and plan lines. Shown only when they add up to the lines exactly;
    /// a breakdown that disagreed with its own total would be worse than none.
    private let breakdown: BalanceCommitments.Month?
    /// A wallet's currency. Nil = the main currency.
    let currencyCode: String?
    /// Where the closed months come from when it is not the main ledger (a wallet), by category key.
    private let walletHistories: (() -> [String: CategorySpendHistory])?

    /// - Parameter breakdown: defaults to the dashboard's own table for an open month, the one the
    ///   card's figure was built from. A closed month has none: its terms are its own month's.
    init(
        projection: AllocationBalanceProjection,
        balanceDay: Int,
        allocations: [BudgetAllocation],
        monthAnchor: Int,
        ledgerScope: LedgerScope,
        allocationService: BudgetAllocationService = BudgetAllocationService(),
        breakdown: BalanceCommitments.Month?? = nil,
        currencyCode: String? = nil,
        walletHistories: (() -> [String: CategorySpendHistory])? = nil
    ) {
        self.currencyCode = currencyCode
        self.walletHistories = walletHistories
        self.breakdown = breakdown ?? (projection.tense == .projected
            ? BalanceCommitmentsCache.shared.commitments(in: ledgerScope)[monthAnchor] : nil)
        self.projection = projection
        self.balanceDay = balanceDay
        self.allocations = allocations
        self.monthAnchor = monthAnchor
        self.ledgerScope = ledgerScope
        self.allocationService = allocationService
    }

    // MARK: - Formula

    var title: String { "projection.explainer.title".localized }

    var formulaHeader: String { "projection.explainer.formula.header".localized }

    /// The itemised arithmetic.
    ///
    /// A term worth zero is dropped rather than shown as `- R$ 0,00`: a line that changes nothing is
    /// noise in an explanation, and on a month with no card spending the card term is exactly that.
    /// `base` and the result always appear, even at zero, because their absence would leave the
    /// subtractions hanging off nothing.
    var formulaLines: [ProjectionExplainerLine] {
        var lines: [ProjectionExplainerLine] = [
            ProjectionExplainerLine(
                kind: .base,
                label: "projection.explainer.formula.balance.format".localized(
                    balanceDay.localizedDayOfMonth),
                amount: projection.base)
        ]

        if projection.deferredCardSpending != 0 {
            lines.append(
                ProjectionExplainerLine(
                    kind: projection.deferredCardSpending > 0 ? .subtraction : .addition,
                    label: "projection.explainer.formula.card".localized,
                    amount: abs(projection.deferredCardSpending)))
            if let parts = breakdown?.cardBySettlement,
               parts.reduce(0, { $0 + $1.amount }) == projection.deferredCardSpending {
                lines += parts.map { part in
                    ProjectionExplainerLine(
                        kind: .detail,
                        label: part.settles.map {
                            "projection.explainer.formula.card.bill.format".localized(Self.monthName($0))
                        } ?? "projection.explainer.formula.card.noBill".localized,
                        amount: part.amount)
                }
            }
        }
        if projection.reservedPlan > 0 {
            lines.append(
                ProjectionExplainerLine(
                    kind: .subtraction,
                    label: "projection.explainer.formula.unspent".localized,
                    amount: projection.reservedPlan))
            if let parts = breakdown?.planByMonth,
               parts.reduce(0, { $0 + $1.amount }) == projection.reservedPlan {
                lines += parts.map { part in
                    ProjectionExplainerLine(
                        kind: .detail,
                        label: "projection.explainer.formula.unspent.month.format".localized(
                            Self.monthName(part.month)),
                        amount: part.amount)
                }
                // Not one of the parts above (those are by month): the share of them a Credit Card
                // plan holds. Named because card purchases also sit in their own categories' plans.
                if let card = breakdown?.creditCardPlan, card > 0 {
                    lines.append(
                        ProjectionExplainerLine(
                            kind: .info,
                            label: "projection.explainer.formula.unspent.creditCard".localized,
                            amount: card))
                }
            }
        }

        lines.append(
            ProjectionExplainerLine(
                kind: .result,
                label: "projection.explainer.formula.result".localized,
                amount: projection.projected))

        // Budget never given to a category is not taken off: it is money with no plan, so the figure
        // keeps it. Said here because the card shows it beside the figure and readers expected the
        // figure to move with it.
        if projection.tense == .projected && projection.unallocatedHeadroom > 0 {
            lines.append(
                ProjectionExplainerLine(
                    kind: .info,
                    label: "projection.explainer.formula.unallocated".localized,
                    amount: projection.unallocatedHeadroom))
        }
        return lines
    }

    /// "Jan 2027", in the phone's language.
    static func monthName(_ monthAnchor: Int) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMyyyy")
        return formatter.string(from: Date.fromMonthAnchor(monthAnchor))
    }

    /// Why the figure is usually beaten. Stated plainly because the caption on the card has 72pt and
    /// cannot say it, which is the whole reason this sheet exists.
    var formulaNote: String { "projection.explainer.formula.note".localized }

    // MARK: - History

    var historyHeader: String { "projection.explainer.history.header".localized }

    /// One row per allocated category, in the order the card lists them.
    ///
    /// Computed once, on demand: `spendHistories` makes one pass per table rather than one per
    /// category, so this is two reads regardless of how many categories there are.
    lazy var historyRows: [ProjectionExplainerHistoryRow] = {
        guard !allocations.isEmpty else { return [] }

        let histories = walletHistories?() ?? allocationService.spendHistories(
            for: allocations.map(\.category), before: monthAnchor, in: ledgerScope)

        return allocations.map { allocation in
            let history = histories[allocation.category.key] ?? .none
            switch history.verdict {
            case .notEnoughHistory:
                return ProjectionExplainerHistoryRow(
                    categoryName: allocation.category.displayName,
                    range: nil,
                    detail: "projection.explainer.history.none".localized)

            case .consistent(_, _, let months):
                return ProjectionExplainerHistoryRow(
                    categoryName: allocation.category.displayName,
                    range: Self.rangeText(for: history),
                    detail: Self.monthsText(months))

            case .varied:
                // Named rather than summarised. A category whose months disagree this much has no
                // usable typical figure, and saying so is more use than a midpoint nobody should plan
                // against - the range is still shown so the reader can see how wide it is.
                return ProjectionExplainerHistoryRow(
                    categoryName: allocation.category.displayName,
                    range: Self.rangeText(for: history),
                    detail: "projection.explainer.history.varied".localized)
            }
        }
    }()

    /// Shown instead of the table when there is nothing in it yet.
    var historyEmptyText: String? {
        historyRows.contains { $0.range != nil }
            ? nil
            : "projection.explainer.history.empty".localized
    }

    // MARK: - Formatting

    /// Collapses to one value when both ends round to the same percent - `56-56%` reads as a bug.
    private static func rangeText(for history: CategorySpendHistory) -> String {
        let range = history.percentRange
        if range.low == range.high {
            return "projection.explainer.history.single.format".localized(range.low)
        }
        return "projection.explainer.history.range.format".localized(range.low, range.high)
    }

    private static func monthsText(_ months: Int) -> String {
        months == 1
            ? "projection.explainer.history.month".localized
            : "projection.explainer.history.months.format".localized(months)
    }
}
