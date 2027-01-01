//
//  BudgetCard.swift
//  Finova
//
//  Created by Arthur Rios on 02/02/26.
//

import UIKit
import SwiftUI

final class BudgetCard: UIView {

    /// Accessibility identifiers for the two projection corner blocks. Named so layout tests can
    /// single them out from the header and footer stacks, which are also direct `UIStackView`
    /// subviews of this card.
    static let balanceBlockIdentifier = "budgetCard.balanceBlock"
    static let projectionBlockIdentifier = "budgetCard.projectionBlock"
    static let unallocatedValueIdentifier = "budgetCard.unallocatedValue"
    static let usedValueIdentifier = "budgetCard.usedValue"
    static let headlineValueIdentifier = "budgetCard.headlineValue"
    static let noBudgetStateIdentifier = "budgetCard.noBudgetState"

    // MARK: - Properties

    private var allocations: [BudgetAllocation] = []
    private var unallocatedSummary: UnallocatedBudgetSummary?
    /// The month's total budget, for the collapsed bar on a short screen. Nil before the card has data.
    var collapsedTotal: Int? { unallocatedSummary?.totalBudget }
    private var unallocatedSpending: [UnallocatedCategorySpending] = []
    weak var delegate: MonthCardFlipDelegate?

    /// Tapping the "If fully used" block opens the sheet that itemises it. The caption carries an
    /// info glyph so the tap is discoverable; before, the only way in was a header button below.
    var onProjectionTapped: (() -> Void)?
    /// A foreign wallet's currency. Nil = the main currency.
    var currencyCode: String?
    /// "All wallets": money of another currency is in the sums, so every amount gets "≈".
    var isApproximate = false
    private func approx(_ text: String) -> String {
        isApproximate && !ValueVisibilityStore.shared.isHidden ? "≈ " + text : text
    }
    /// A family member who does not manage the budget: no gear and nothing to define.
    var isMemberCard = false {
        didSet {
            guard isMemberCard != oldValue else { return }
            configButton.isHidden = isMemberCard
            defineBudgetButton.isHidden = isMemberCard
            noBudgetLabel.text = (isMemberCard ? "family.card.noLimits" : "budget.noBudget.message").localized
        }
    }
    private let gradientLayer = Colors.gradientBlack
    private var chartHostingController: UIViewController?
    private var currentMonthAnchor: Int = 0
    private var visibilityObservation: ValueVisibilityObservation?
    /// Readable so the explainer sheet can itemise the same arithmetic this card renders. Rebuilding
    /// it there from the same inputs would be a second construction site of one formula, and the two
    /// would drift the first time either changed.
    private(set) var projection: AllocationBalanceProjection?
    private var tagBreakdown: AllocationTagBreakdown = .empty
    private var selectedTagId: String?
    /// Readable for the same reason as `projection` - the sheet needs the day the balance is anchored
    /// to, and deriving it a second time would be a second definition of "end of this month".
    private(set) var balanceBasis: BalanceBasis?
    private var currentUsedValue: Int?
    private var currentBudgetLimit: Int?


    /// Which balance the leading block is showing, and the day it is anchored to.
    ///
    /// Both numbers on this card are end-of-period figures, so the caption has to name the day
    /// or "Balance" is ambiguous - the transaction face has the same problem and solves it the
    /// same way, with "Balance on the 31st".
    struct BalanceBasis {
        let amount: Int
        /// Day of the displayed month the amount refers to.
        let dayOfMonth: Int
    }

    // MARK: - UI Components

    // Header - matching MonthBudgetCard style
    private lazy var headerHorizontalStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var headerDateStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = Metrics.spacing2
        stack.alignment = .center
        return stack
    }()

    private lazy var monthLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.textColor = Colors.textOnColor
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }()

    private lazy var yearLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.titleXS.font
        label.textColor = Colors.OnDark.secondary
        return label
    }()

    private let hideValuesButton = HideValuesButton(style: .onCard)

    private lazy var flipBackButton: UIButton = {
        let button = UIButton(type: .system)
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        button.setImage(UIImage(systemName: "creditcard.fill", withConfiguration: config), for: .normal)
        button.tintColor = Colors.textOnColor
        button.addTarget(self, action: #selector(flipBack), for: .touchUpInside)
        button.accessibilityIdentifier = CoachMarkTarget.dashboardFlipBack.rawValue
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let headerSeparator: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.opaqueWhite
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return view
    }()

    private lazy var configButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(named: "settingsIcon")?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.tintColor = Colors.textOnColor
        button.addTarget(self, action: #selector(configTapped), for: .touchUpInside)
        button.accessibilityIdentifier = CoachMarkTarget.dashboardConfig.rawValue
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Metrics.spacing6),
            button.heightAnchor.constraint(equalToConstant: Metrics.spacing6)
        ])
        return button
    }()

    private lazy var chartContainerView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    // Footer - matching MonthBudgetCard style (two vertical stacks)
    private lazy var footerStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var unallocatedStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing2
        stack.alignment = .leading
        return stack
    }()

    private lazy var unallocatedTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.OnDark.secondary
        return label
    }()

    private lazy var unallocatedValueLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.textOnColor
        label.accessibilityIdentifier = BudgetCard.unallocatedValueIdentifier
        return label
    }()

    private lazy var usedStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing2
        stack.alignment = .trailing
        return stack
    }()

    private lazy var usedTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        // Same word the transaction face uses for the same quantity.
        label.text = "monthCard.usedBudget".localized
        label.textColor = Colors.OnDark.secondary
        return label
    }()

    private lazy var usedValueLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.textOnColor
        label.accessibilityIdentifier = BudgetCard.usedValueIdentifier
        return label
    }()

    // Projection blocks - occupy the empty top corners either side of the donut.
    // The donut is a circle inscribed in a 170pt square, so its top corners are dead space.
    private lazy var balanceBlock: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing1
        stack.alignment = .leading
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.isHidden = true
        // Backstop: nothing may bleed over the donut even if a future label is added.
        stack.clipsToBounds = true
        stack.accessibilityIdentifier = BudgetCard.balanceBlockIdentifier
        return stack
    }()

    private lazy var balanceTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.title2XS.font
        label.textColor = Colors.OnDark.secondary
        return label
    }()

    private lazy var balanceValueLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSMBold.font
        label.textColor = Colors.textOnColor
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }()

    private lazy var projectionBlock: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing1
        stack.alignment = .trailing
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.isHidden = true
        stack.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(projectionBlockTapped)))
        // Backstop: nothing may bleed over the donut even if a future label is added.
        stack.clipsToBounds = true
        stack.accessibilityIdentifier = BudgetCard.projectionBlockIdentifier
        return stack
    }()

    private lazy var projectionTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.title2XS.font
        label.textColor = Colors.OnDark.secondary
        label.textAlignment = .right
        return label
    }()

    private lazy var projectionValueLabel: UILabel = {
        let label = UILabel()
        label.accessibilityIdentifier = BudgetCard.headlineValueIdentifier
        label.font = Fonts.textSMBold.font
        label.textColor = Colors.textOnColor
        label.textAlignment = .right
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }()

    private lazy var projectionBar: SegmentedBarView = {
        let bar = SegmentedBarView()
        bar.trackTintColor = Colors.OnDark.track
        bar.cornerRadius = 2.0
        bar.translatesAutoresizingMaskIntoConstraints = false
        return bar
    }()

    // Progress bar - edge to edge like MonthBudgetCard
    private lazy var progressBar: RoundedProgressBar = {
        let bar = RoundedProgressBar()
        bar.trackTintColor = Colors.OnDark.track
        bar.progressTintColor = Colors.OnDark.magenta
        bar.cornerRadius = 4.0
        bar.translatesAutoresizingMaskIntoConstraints = false
        return bar
    }()

    // No budget state view
    private lazy var noBudgetStateView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        view.accessibilityIdentifier = BudgetCard.noBudgetStateIdentifier
        return view
    }()

    private lazy var noBudgetStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = Metrics.spacing4
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var noBudgetIconView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(systemName: "chart.pie")
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.OnDark.tertiary
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private lazy var noBudgetLabel: UILabel = {
        let label = UILabel()
        label.text = "budget.noBudget.message".localized
        label.font = Fonts.textSM.font
        label.textColor = Colors.OnDark.secondary
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }()

    private lazy var defineBudgetButton: Button = {
        let button = Button(variant: .outlined, label: "monthCard.defineBudget".localized)
        button.addTarget(self, action: #selector(defineBudgetTapped), for: .touchUpInside)
        button.accessibilityIdentifier = CoachMarkTarget.dashboardDefineBudget.rawValue
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    // MARK: - Initialization

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        // The token deregisters itself on deinit, which the hand-rolled observer this replaces
        // never did.
        visibilityObservation = ValueVisibilityStore.shared.observe { [weak self] _ in
            self?.updateValuesDisplay()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        // Apply gradient background like MonthBudgetCard
        layer.insertSublayer(gradientLayer, at: 0)
        onAppearanceChange { [gradientLayer] traits in Colors.applyGradientBlack(to: gradientLayer, traits: traits) }
        applyDarkCardEdge()
        layer.cornerRadius = CornerRadius.extraLarge
        clipsToBounds = true

        // Set low content hugging/compression so this view adapts to MonthBudgetCard's size
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        // Header setup - matching MonthBudgetCard
        headerDateStackView.addArrangedSubview(monthLabel)
        headerDateStackView.addArrangedSubview(yearLabel)

        headerHorizontalStackView.addArrangedSubview(headerDateStackView)
        headerHorizontalStackView.addArrangedSubview(UIView()) // Spacer
        headerHorizontalStackView.addArrangedSubview(hideValuesButton)
        headerHorizontalStackView.addArrangedSubview(flipBackButton)
        headerHorizontalStackView.addArrangedSubview(configButton)
        headerHorizontalStackView.setCustomSpacing(Metrics.spacing2, after: hideValuesButton)
        headerHorizontalStackView.setCustomSpacing(Metrics.spacing3, after: flipBackButton)

        // Footer setup - two columns: Remaining (potential savings), Saved (actual performance)
        unallocatedStackView.addArrangedSubview(unallocatedTextLabel)
        unallocatedStackView.addArrangedSubview(unallocatedValueLabel)

        usedStackView.addArrangedSubview(usedTextLabel)
        usedStackView.addArrangedSubview(usedValueLabel)

        footerStackView.addArrangedSubview(unallocatedStackView)
        footerStackView.addArrangedSubview(usedStackView)

        // Projection blocks setup - two corner columns flanking the donut
        balanceBlock.addArrangedSubview(balanceTextLabel)
        balanceBlock.addArrangedSubview(balanceValueLabel)

        projectionBlock.addArrangedSubview(projectionTextLabel)
        projectionBlock.addArrangedSubview(projectionValueLabel)
        projectionBlock.addArrangedSubview(projectionBar)

        addSubview(headerHorizontalStackView)
        addSubview(headerSeparator)
        addSubview(chartContainerView)
        addSubview(footerStackView)
        addSubview(progressBar)

        // Added last so they sit above the chart in z-order
        addSubview(balanceBlock)
        addSubview(projectionBlock)

        // No budget state setup
        noBudgetStackView.addArrangedSubview(noBudgetIconView)
        noBudgetStackView.addArrangedSubview(noBudgetLabel)
        noBudgetStackView.addArrangedSubview(defineBudgetButton)
        noBudgetStateView.addSubview(noBudgetStackView)
        addSubview(noBudgetStateView)

        setupConstraints()
    }

    /// Separator under the header (the normal card) or at the card's top (header collapsed).
    private lazy var separatorBelowHeaderConstraint = headerSeparator.topAnchor.constraint(
        equalTo: headerHorizontalStackView.bottomAnchor, constant: Metrics.spacing3)
    private lazy var separatorAtTopConstraint = headerSeparator.topAnchor.constraint(equalTo: topAnchor)

    private lazy var chartTopToSeparator = chartContainerView.topAnchor.constraint(
        equalTo: headerSeparator.bottomAnchor, constant: Metrics.spacing5)
    private lazy var chartBottomToProgressBar = chartContainerView.bottomAnchor.constraint(
        equalTo: progressBar.topAnchor, constant: -Metrics.spacing6)
    /// The space between the header line and the bottom bar; the donut centres in it when the card fills.
    private let chartArea = UILayoutGuide()
    private lazy var fillConstraints: [NSLayoutConstraint] = {
        addLayoutGuide(chartArea)
        return [
            chartArea.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            chartArea.bottomAnchor.constraint(equalTo: progressBar.topAnchor),
            chartContainerView.centerYAnchor.constraint(equalTo: chartArea.centerYAnchor),
            chartContainerView.topAnchor.constraint(
                greaterThanOrEqualTo: headerSeparator.bottomAnchor, constant: Metrics.spacing5),
            chartContainerView.bottomAnchor.constraint(
                lessThanOrEqualTo: progressBar.topAnchor, constant: -Metrics.spacing6),
        ]
    }()

    /// The open iPhone Duo stretches the card to the screen's bottom. The donut then keeps its own
    /// size and centres between the header line and the bottom bar, instead of being pinned to both
    /// (a square donut cannot stretch, and the header was pushed down). Off: exactly as before.
    func setFillsHeight(_ fills: Bool) {
        guard chartTopToSeparator.isActive == fills else { return }
        if fills {
            NSLayoutConstraint.deactivate([chartTopToSeparator, chartBottomToProgressBar])
            NSLayoutConstraint.activate(fillConstraints)
        } else {
            NSLayoutConstraint.deactivate(fillConstraints)
            NSLayoutConstraint.activate([chartTopToSeparator, chartBottomToProgressBar])
        }
    }

    /// Wide screens stack this card right under the month card, which already shows the month and the
    /// same buttons, so the header and its divider line are dropped there to give the chart the room.
    func setHeaderCollapsed(_ collapsed: Bool) {
        guard headerHorizontalStackView.isHidden != collapsed else { return }
        headerHorizontalStackView.isHidden = collapsed
        headerSeparator.isHidden = collapsed
        if collapsed {
            separatorBelowHeaderConstraint.isActive = false
            separatorAtTopConstraint.isActive = true
        } else {
            separatorAtTopConstraint.isActive = false
            separatorBelowHeaderConstraint.isActive = true
        }
    }

    /// Extra space on the right of the header buttons, so they stay clear of a corner camera.
    /// 0 (the default) leaves the header as it always was.
    func setHeaderTrailingInset(_ inset: CGFloat) {
        guard headerHorizontalStackView.directionalLayoutMargins.trailing != inset else { return }
        headerHorizontalStackView.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 0, leading: 0, bottom: 0, trailing: inset)
        headerHorizontalStackView.isLayoutMarginsRelativeArrangement = inset > 0
    }

    private func setupConstraints() {
        // Chart preferred height - extends downward from separator, may overlap footer
        let chartPreferredHeight = chartContainerView.heightAnchor.constraint(equalToConstant: 170)
        chartPreferredHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            // Header
            headerHorizontalStackView.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing6),
            headerHorizontalStackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing6),
            headerHorizontalStackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing6),

            // Separator - matches MonthBudgetCard spacing
            separatorBelowHeaderConstraint,
            headerSeparator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing6),
            headerSeparator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing6),

            // Chart container - top-anchored below separator, extends downward (may overlap footer)
            chartTopToSeparator,
            chartContainerView.centerXAnchor.constraint(equalTo: centerXAnchor),
            chartContainerView.widthAnchor.constraint(equalTo: chartContainerView.heightAnchor),
            // Hard limit: don't extend past the progress bar
            chartBottomToProgressBar,
            chartPreferredHeight,

            // Footer - above progress bar
            footerStackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing6),
            footerStackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing6),
            footerStackView.bottomAnchor.constraint(equalTo: progressBar.topAnchor, constant: -Metrics.spacing4),

            // Progress bar - edge to edge at bottom
            progressBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 8),

            // No budget state view - centered in the card
            noBudgetStateView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            noBudgetStateView.leadingAnchor.constraint(equalTo: leadingAnchor),
            noBudgetStateView.trailingAnchor.constraint(equalTo: trailingAnchor),
            noBudgetStateView.bottomAnchor.constraint(equalTo: bottomAnchor),

            noBudgetStackView.centerXAnchor.constraint(equalTo: noBudgetStateView.centerXAnchor),
            noBudgetStackView.centerYAnchor.constraint(equalTo: noBudgetStateView.centerYAnchor),
            noBudgetStackView.leadingAnchor.constraint(
                greaterThanOrEqualTo: noBudgetStateView.leadingAnchor, constant: Metrics.spacing6),
            noBudgetStackView.trailingAnchor.constraint(
                lessThanOrEqualTo: noBudgetStateView.trailingAnchor, constant: -Metrics.spacing6),

            noBudgetIconView.widthAnchor.constraint(equalToConstant: 48),
            noBudgetIconView.heightAnchor.constraint(equalToConstant: 48),

            // Set budget button needs explicit width to prevent compression
            defineBudgetButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),

            // Projection blocks - top corners, flanking the donut.
            //
            // The card has no external height constraint: its height is its own fitting size,
            // fixed by the required chain top -> header -> separator -> chart -> progressBar ->
            // bottom. These blocks must not join that chain, so they declare ONLY a top anchor
            // plus constant width/height. No bottom anchor, no relation to progressBar, and no
            // relation to chartContainerView (whose width == height, so a horizontal squeeze
            // there would make the chart shorter and shrink the card).
            //
            // The constant heights are load-bearing rather than defensive: Fonts.font returns a
            // UIFontMetrics-scaled font, so a content-sized block would grow with Dynamic Type.
            balanceBlock.topAnchor.constraint(
                equalTo: headerSeparator.bottomAnchor, constant: Metrics.spacing3),
            balanceBlock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing6),
            // 72pt: at the narrowest card (343pt) this leaves ~5pt of clearance to the inscribed
            // donut, the same margin the previous 64pt/58pt block had. The trailing block afforded
            // it by losing a row - 3 rows fit in 45pt where 4 needed 58.
            balanceBlock.widthAnchor.constraint(equalToConstant: 72),
            balanceBlock.heightAnchor.constraint(equalToConstant: 32),

            projectionBlock.topAnchor.constraint(
                equalTo: headerSeparator.bottomAnchor, constant: Metrics.spacing3),
            projectionBlock.trailingAnchor.constraint(
                equalTo: trailingAnchor, constant: -Metrics.spacing6),
            // 3 rows in either tense now, so 72pt fits with ~5pt of donut clearance at the
            // narrowest card - matching the leading block and easing the currency labels.
            projectionBlock.widthAnchor.constraint(equalToConstant: 72),
            projectionBlock.heightAnchor.constraint(equalToConstant: 45),

            projectionBar.heightAnchor.constraint(equalToConstant: 4),
            projectionBar.widthAnchor.constraint(equalTo: projectionBlock.widthAnchor),

            // Each label is pinned to its block's width. Without this the stacks' .leading /
            // .trailing alignment leaves the opposite edge free, so a label wider than the block
            // expands outwards past the block's bounds and over the donut. Pinning the width also
            // gives adjustsFontSizeToFitWidth a real width to shrink into.
            balanceTextLabel.widthAnchor.constraint(equalTo: balanceBlock.widthAnchor),
            balanceValueLabel.widthAnchor.constraint(equalTo: balanceBlock.widthAnchor),
            projectionTextLabel.widthAnchor.constraint(equalTo: projectionBlock.widthAnchor),
            projectionValueLabel.widthAnchor.constraint(equalTo: projectionBlock.widthAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
    }

    /// Wide screens show this card under the month card, so there is nothing to flip back to.
    func setFlipBackHidden(_ hidden: Bool) {
        flipBackButton.isHidden = hidden
    }

    @objc private func flipBack() {
        delegate?.didRequestFlip(isShowingBudgetView: false)
    }

    @objc private func configTapped() {
        delegate?.didTapBudgetsConfig(forMonth: currentMonthAnchor)
    }

    @objc private func defineBudgetTapped() {
        delegate?.didTapDefineBudget(forMonth: currentMonthAnchor)
    }

    // MARK: - Value Visibility

    /// Re-renders every masked surface from the current data. `showBudgetMetrics` now masks inline,
    /// so this is a plain "render again" — it no longer has to overwrite text that was just written
    /// unmasked.
    private func updateValuesDisplay() {
        // Ahead of the guard: the projection blocks have their own data and must still mask when
        // there is no unallocated summary, or they'd freeze at their pre-mask text.
        renderProjection()

        guard let summary = unallocatedSummary else { return }
        showBudgetMetrics(unallocatedSummary: summary)
        // Re-embed chart to update center value visibility
        embedChart()
    }

    // MARK: - Configuration

    func configure(
        month: String,
        year: String,
        allocations: [BudgetAllocation],
        unallocatedSummary: UnallocatedBudgetSummary,
        unallocatedSpending: [UnallocatedCategorySpending],
        monthAnchor: Int,
        monthData: MonthBudgetCardType? = nil,
        tagBreakdown: AllocationTagBreakdown = .empty,
        deferredCardSpending: Int = 0,
        reservedPlan: Int? = nil
    ) {
        self.allocations = allocations
        self.unallocatedSummary = unallocatedSummary
        self.unallocatedSpending = unallocatedSpending
        self.currentMonthAnchor = monthAnchor

        // Always hand the donut a populated breakdown, even when there are no tags: it drives slice
        // order from it, so leaving it empty would mean a second rendering path to keep in step. A
        // caller that passes none - the layout tests - gets a tagless one built from the same values.
        self.tagBreakdown =
            tagBreakdown.segments.isEmpty
            ? AllocationTagBreakdown(
                allocations: allocations,
                unallocatedSpending: unallocatedSpending,
                unallocatedHeadroom: unallocatedSummary.unallocatedAmount,
                totalBudget: unallocatedSummary.totalBudget,
                tags: [],
                categoryTagIds: [:])
            : tagBreakdown

        // Retained so `updateValuesDisplay()` can refresh the spend gauge and the footer without
        // `monthData` in scope.
        self.currentUsedValue = monthData?.usedValue
        self.currentBudgetLimit = monthData?.budgetLimit

        // The closing balance is meaningful for any month, so the leading block follows only the
        // ledger row's availability. A nil row hides it rather than rendering a zero, which would
        // read as a real balance of nothing.
        self.balanceBasis = monthData.flatMap { balanceBasis(for: $0, monthAnchor: monthAnchor) }

        // The trailing block reports a forecast while the month is open and what the allocations
        // actually consumed once it has closed - `base - unspentAllocations` would be a
        // counterfactual on a closed month.
        //
        // `deferredCardSpending` comes off the base rather than the leading block's: card purchases
        // consumed the plan but leave the account on a later statement, so without it the projection
        // *rose* when a card expense was added. The leading block stays the real closing balance and
        // must not move. `reservedPlan` carries the plans of the open months before this one.
        self.projection = balanceBasis.map {
            AllocationBalanceProjection(
                base: $0.amount,
                allocations: allocations,
                unallocatedSpending: unallocatedSummary.totalUsedInUnallocatedCategories,
                unallocatedHeadroom: unallocatedSummary.unallocatedAmount,
                deferredCardSpending: deferredCardSpending,
                reservedPlan: reservedPlan,
                tense: isPastMonth ? .actual : .projected
            )
        }

        // Header - matching MonthBudgetCard format with "/ " prefix on year
        monthLabel.text = month
        monthLabel.applyStyle()
        yearLabel.text = "/ " + year

        // Check if there is anything to show. Allocations alone are enough: a ledger can hold real
        // allocations with no budget total for the month (a group that never set one, or an
        // allocation created before the budget), and gating purely on the total threw away the
        // donut, the footer metrics and the projection blocks in favour of "define your budget".
        // The donut already treats a zero total as "no remaining slice" rather than dividing by it.
        let hasContent = unallocatedSummary.totalBudget > 0 || !allocations.isEmpty

        if hasContent {
            // Show chart and metrics. Masking happens inside, so there is no second pass.
            showBudgetMetrics(unallocatedSummary: unallocatedSummary)
        } else {
            // Show "define budget" state
            showNoBudgetState()
        }
    }

    private func showBudgetMetrics(unallocatedSummary: UnallocatedBudgetSummary) {
        // Hide no budget state
        noBudgetStateView.isHidden = true

        // Show chart and metrics
        chartContainerView.isHidden = false
        footerStackView.isHidden = false
        progressBar.isHidden = false

        // Footer slot 1 - Unallocated: budget cap not yet earmarked to any category. A plan-
        // structure number, deliberately not "left to spend": framing leftover budget as available
        // to spend nudges the opposite of what a budgeting app is for. Amber when negative, which is
        // the card's only warning that more has been allocated than the cap allows.
        let unallocated = unallocatedSummary.unallocatedAmount
        let isHidden = ValueVisibilityStore.shared.isHidden
        unallocatedTextLabel.text = "budget.unallocated".localized
        if isHidden {
            // The amber-and-minus treatment is suppressed along with the digits: a warning-coloured
            // "-••••••" still tells the reader they have over-allocated.
            unallocatedValueLabel.text = ValueMask.placeholder
            unallocatedValueLabel.textColor = Colors.textOnColor
        } else if unallocated >= 0 {
            unallocatedValueLabel.text = approx(unallocated.currencyString(in: currencyCode))
            unallocatedValueLabel.textColor = Colors.textOnColor
        } else {
            unallocatedValueLabel.text = approx("-" + abs(unallocated).currencyString(in: currencyCode))
            unallocatedValueLabel.textColor = Colors.OnDark.amber
        }

        // Footer slot 2 - Used: everything spent this month, planned or not. Names the progress
        // bar's numerator directly above it, so the bar stops being an unlabelled graphic.
        usedValueLabel.text = approx((currentUsedValue ?? 0).maskedCurrencyString(hidden: isHidden, in: currencyCode))
        usedValueLabel.textColor = Colors.textOnColor

        updateSpendGauge()

        // Projected end-of-month balance in the top corners
        renderProjection()

        // Embed donut chart
        embedChart()
    }

    private var isPastMonth: Bool {
        DateUtils.isPastMonth(date: Date.fromMonthAnchor(currentMonthAnchor))
    }

    /// The bottom bar is a spend gauge: how far through the month's budget the user actually is.
    ///
    /// It used to plot `totalAllocated / totalBudget` - allocation *coverage* - while the
    /// transaction face plots `usedValue / budgetLimit` through an identical 8pt magenta bar in the
    /// identical position. Flipping the card silently changed the bar's meaning, and a nearly-full
    /// bar read as "budget nearly spent" when it meant "budget nearly finished being planned".
    ///
    /// The denominator is `monthData.budgetLimit`, not `unallocatedSummary.totalBudget`: the
    /// summary is personal-scoped today while `usedValue` is scope-aware, so pairing them would
    /// render group spend over a personal budget - a meaningless ratio carrying status colours.
    private func updateSpendGauge() {
        guard let used = currentUsedValue, let limit = currentBudgetLimit, limit > 0 else {
            // Mirrors the transaction face, which hides its bar when no limit is set. The bar keeps
            // its required 8pt height, so the card's height chain is untouched.
            progressBar.isHidden = true
            return
        }

        progressBar.isHidden = false
        let rawFraction = Float(used) / Float(limit)
        progressBar.setProgress(min(max(rawFraction, 0), 1), animated: true)

        // Thresholds copied from MonthBudgetCard so both faces read alike. Set synchronously - a
        // deferred write can land after the next configure and paint a stale status colour, and
        // this card reconfigures on cell reuse and on .allocationDataChanged.
        if rawFraction > 1.0 {
            progressBar.progressTintColor = Colors.OnDark.red
        } else if rawFraction >= 0.75 {
            progressBar.progressTintColor = Colors.OnDark.amber
        } else {
            progressBar.progressTintColor = Colors.OnDark.magenta
        }
    }

    /// Resolves which balance to project from: always the month's closing balance.
    ///
    /// `BalanceDisplayMode` is deliberately not consulted. Its only writer - the balance toggle in
    /// `MonthBudgetCard` - is commented out, so `getBalanceDisplayMode()` can never return anything
    /// but `.final`; branching on it would be dead code pretending to be a feature. If that toggle
    /// is ever revived, this is the single place that has to learn about it.
    private func balanceBasis(
        for monthData: MonthBudgetCardType,
        monthAnchor: Int
    ) -> BalanceBasis? {
        guard let amount = monthData.finalBalance else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let monthDate = Date.fromMonthAnchor(monthAnchor)
        // `.count`, not `.upperBound` - the range is 1..<32 for a 31-day month.
        let lastDay = calendar.range(of: .day, in: .month, for: monthDate)?.count ?? 31

        return BalanceBasis(amount: amount, dayOfMonth: lastDay)
    }

    /// Renders the two corner blocks. Single formatting site for both the normal and masked paths.
    ///
    /// The blocks hide independently: the leading one needs only a ledger row, the trailing one
    /// needs an open month. Cells are reused, so every path must set `isHidden` explicitly.
    private func renderProjection() {
        let isHidden = ValueVisibilityStore.shared.isHidden

        // Leading block - the month's closing balance. Name the day, or "Balance" is ambiguous:
        // every figure on this card is end-of-period, not "right now".
        if let basis = balanceBasis {
            balanceBlock.isHidden = false
            balanceTextLabel.text = "budget.projection.byDay.format".localized(
                shortMonthDayString(day: basis.dayOfMonth))
            // Compact notation is mandatory: the blocks are 72pt wide, and a full
            // "R$ 12.345,67" cannot fit at any acceptable minimumScaleFactor.
            balanceValueLabel.text = approx(basis.amount.maskedSignedCompactString(hidden: isHidden, in: currencyCode))
            // Colour stays neutral when masked - red bullets would still say "overdrawn".
            balanceValueLabel.textColor =
                (!isHidden && basis.amount < 0) ? Colors.brightRed : Colors.OnDark.text
        } else {
            balanceBlock.isHidden = true
        }

        // Trailing block - the projection. Absent on closed months.
        guard let projection else {
            projectionBlock.isHidden = true
            return
        }
        projectionBlock.isHidden = false

        // Open month: the two corner blocks bracket one outcome rather than reporting two unrelated
        // balances - the leading one is the balance if nothing more is drawn from the plan, this one
        // if all of it is. The truth lands between, and the gap narrows on its own as
        // `unspentAllocations` falls. It closes to `deferredCardSpending`, not to zero: card purchases
        // already made settle on a later statement, so they are outstanding here even once the plan is
        // fully drawn. A month ahead also carries the plans of the open months before it. No room for a
        // connector with the donut between them, so the caption carries the assumption.
        //
        // Closed month: the verdict. This used to read "Budget used" over `usedWithinAllocations`,
        // which was two lies at once - the figure is capped per category, so it excluded overruns
        // and off-plan spending, and it disagreed with the footer's `Used` on the same card. The
        // month's actual result was relegated to 12pt underneath. It leads now.
        let caption: String
        let valueText: String

        switch projection.tense {
        case .projected:
            caption = "budget.projection.afterBudget.label".localized
            valueText = approx(projection.projected.maskedSignedCompactString(hidden: isHidden, in: currencyCode))

        case .actual:
            let net = projection.netSaved
            caption = (net < 0
                ? "budget.projection.overspent.label"
                : "budget.projection.saved.label").localized
            // The caption carries the direction, so the amount is unsigned.
            valueText = approx(abs(net).maskedCompactCurrencyString(hidden: isHidden, in: currencyCode))
        }

        // An open month's figure has a breakdown behind it; the glyph says so. A closed month's
        // verdict has none, so it gets no glyph and no tap.
        if projection.tense == .projected {
            let text = NSMutableAttributedString(string: caption + " ")
            if let glyph = UIImage(systemName: "info.circle")?
                .withConfiguration(UIImage.SymbolConfiguration(font: projectionTextLabel.font))
                .withTintColor(Colors.OnDark.secondary, renderingMode: .alwaysOriginal) {
                text.append(NSAttributedString(attachment: NSTextAttachment(image: glyph)))
            }
            projectionTextLabel.attributedText = text
        } else {
            projectionTextLabel.text = caption
        }
        projectionBlock.isUserInteractionEnabled = projection.tense == .projected
        if projection.tense == .projected {
            projectionBlock.accessibilityTraits = .button
            projectionBlock.accessibilityHint = "projection.explainer.tapHint".localized
        } else {
            projectionBlock.accessibilityTraits = .none
            projectionBlock.accessibilityHint = nil
        }

        // Three quantities, compared: what the balance ends up with, what is being saved, what broke out
        // of the plan. Proportions, not amounts, so the bar survives value-hiding; with nothing to
        // divide every share is zero and the bare grey track shows through.
        //
        // The projected slice is magenta, not green. It is what remains *after* savings come out of it,
        // so it is not the saved figure, and green here would claim the whole balance is being kept -
        // which is exactly what the two earlier versions of this bar wrongly said. Magenta matches the
        // spend gauge along the card's bottom edge, which plots the same idea.
        let shares = projection.barShares
        projectionBar.setSegments([
            SegmentedBarView.Segment(share: shares.projected, color: Colors.OnDark.magenta),
            SegmentedBarView.Segment(share: shares.saved, color: Colors.brightGreen),
            SegmentedBarView.Segment(share: shares.overspent, color: Colors.brightRed),
        ])

        guard !isHidden else {
            // Also skips the spoken breakdown below, which names the saved and overspent amounts.
            projectionValueLabel.text = valueText
            projectionValueLabel.textColor = Colors.textOnColor
            projectionBlock.isAccessibilityElement = true
            projectionBlock.accessibilityLabel = "\(caption), \(ValueMask.accessibilityLabel)"
            return
        }

        projectionValueLabel.text = valueText

        // Red on either of two independent problems, green only when neither holds:
        //
        //   net negative        the month let more slip than it kept
        //   balance negative    the plan runs the account past zero
        //
        // Deliberately not "anything broke its plan" - a month can leak R$180 and still come out
        // well ahead - and deliberately not the sign of the value's own digits either, which is what
        // it used to be. `isOverCommitted` is already "projected < 0 on an open month".
        let isBadNews = projection.netSaved < 0 || projection.isOverCommitted
        projectionValueLabel.textColor = isBadNews ? Colors.brightRed : Colors.brightGreen

        var spokenParts = [caption, valueText]

        // The bar carries no visible legend at this width, so name its green and red sides. The magenta
        // side is the headline immediately above, so repeating it would only pad.
        if projection.totalSaved > 0 {
            spokenParts.append(
                "budget.projection.saved.format".localized(
                    projection.totalSaved.compactCurrencyString(in: currencyCode)))
        }
        if projection.overspent > 0 {
            spokenParts.append(
                "budget.plan.over.format".localized(
                    projection.overspent.compactCurrencyString(in: currencyCode)))
        }
        if projection.isOverCommitted {
            // The value turns red for this, but red alone cannot say by how much.
            spokenParts.append(
                "budget.projection.overcommitted.format".localized(
                    projection.shortfall.compactCurrencyString(in: currencyCode)))
        }
        projectionBlock.isAccessibilityElement = true
        projectionBlock.accessibilityLabel = spokenParts.joined(separator: ", ")
    }

    /// "Aug 31" - abbreviated month plus the localized day, short enough for a 72pt block.
    private func shortMonthDayString(day: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        let monthStart = Date.fromMonthAnchor(currentMonthAnchor)
        // English reads "Sep 30th". Other languages put the day where they put it ("30 de set.")
        // instead of an English-ordered "set. 30".
        guard Locale.current.language.languageCode?.identifier == "en" else {
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            let date = Calendar.current.date(byAdding: .day, value: day - 1, to: monthStart) ?? monthStart
            return formatter.string(from: date)
        }
        formatter.setLocalizedDateFormatFromTemplate("MMM")
        let month = formatter.string(from: monthStart)
        return "\(month) \(day.localizedDayOfMonth)"
    }

    private func showNoBudgetState() {
        // Hide chart and metrics
        chartContainerView.isHidden = true
        footerStackView.isHidden = true
        progressBar.isHidden = true

        // Hide the projection blocks too - they'd float over the "define budget" empty state,
        // which is anchored to the same headerSeparator.bottom region.
        balanceBlock.isHidden = true
        projectionBlock.isHidden = true

        // Remove existing chart
        chartHostingController?.view.removeFromSuperview()
        chartHostingController = nil

        // Show no budget state
        noBudgetStateView.isHidden = false
    }

    @available(iOS 17.0, *)
    private func makeChartView() -> BudgetDonutChartView {
        BudgetDonutChartView(
            allocations: allocations,
            totalBudget: unallocatedSummary?.totalBudget ?? 0,
            unallocatedAmount: unallocatedSummary?.unallocatedAmount ?? 0,
            unallocatedSpending: unallocatedSpending,
            breakdown: tagBreakdown,
            selectedTagId: selectedTagId,
            isValuesHidden: ValueVisibilityStore.shared.isHidden,
            onSegmentTapped: { [weak self] category in
                self?.delegate?.didSelectAllocationCategory(category)
            },
            onUnallocatedSpendingTapped: { [weak self] spending in
                self?.delegate?.didTapUnallocatedSpending(spending)
            },
            onTagSelected: { [weak self] tagId in
                self?.delegate?.didSelectAllocationTag(tagId)
            },
            currencyCode: currencyCode
        )
    }

    /// Applies a tag selection without tearing the chart down.
    ///
    /// Mutates `rootView` rather than calling `embedChart()`: re-embedding replaces the
    /// `UIHostingController` on every chip tap, which flickers the donut and throws away the SwiftUI
    /// `@State` holding the drilled-in slice.
    func setSelectedTag(_ tagId: String?) {
        guard selectedTagId != tagId else { return }
        selectedTagId = tagId

        guard #available(iOS 17.0, *) else { return }
        if let hosting = chartHostingController as? UIHostingController<BudgetDonutChartView> {
            hosting.rootView = makeChartView()
        } else {
            embedChart()
        }
    }

    private func embedChart() {
        // Remove existing chart if any
        chartHostingController?.view.removeFromSuperview()
        chartHostingController = nil

        guard #available(iOS 17.0, *) else { return }

        let hostingController = UIHostingController(rootView: makeChartView())
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false

        chartContainerView.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: chartContainerView.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: chartContainerView.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: chartContainerView.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: chartContainerView.bottomAnchor)
        ])

        chartHostingController = hostingController
    }
}

extension BudgetCard {
    @objc fileprivate func projectionBlockTapped() { onProjectionTapped?() }
}
