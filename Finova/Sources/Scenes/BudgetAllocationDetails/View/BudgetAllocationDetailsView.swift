//
//  BudgetAllocationDetailsView.swift
//  Finova
//
//  Created by Arthur Rios on 02/02/26.
//

import UIKit

protocol BudgetAllocationDetailsViewDelegate: AnyObject {
    func didTapEdit()
    func didTapDelete()
    func didTapCreateAllocation()
    func didTapBack()
    func didTapTransaction(_ transaction: Transaction)
    func didRequestDeleteTransaction(_ transaction: Transaction, completion: @escaping (Bool) -> Void)
    func didTapHistory()
    /// Family groups: "Who sees this" under the people.
    func didTapWhoSees()
}

extension BudgetAllocationDetailsViewDelegate {
    func didTapWhoSees() {}
}

final class BudgetAllocationDetailsView: UIView {

    weak var delegate: BudgetAllocationDetailsViewDelegate?
    private var visibilityObservation: ValueVisibilityObservation?
    private var currentViewModel: BudgetAllocationDetailsViewModel?

    // MARK: - UI Components

    private lazy var scrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        // A short page still answers a drag, so it never feels frozen.
        scrollView.alwaysBounceVertical = true
        return scrollView
    }()

    private lazy var contentView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    // MARK: - Header

    private let headerContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setHeaderHeight()
        return view
    }()

    private let headerItemsView: UIView = {
        let view = UIView()
        view.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing4, leading: Metrics.spacing5, bottom: Metrics.spacing5,
            trailing: Metrics.spacing5)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private(set) lazy var backButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(named: "chevronLeft")?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.imageView?.contentMode = .scaleAspectFit
        button.translatesAutoresizingMaskIntoConstraints = false

        if #available(iOS 26.0, *) {
            button.tintColor = Colors.gray700
        } else {
            button.tintColor = Colors.gray500
        }

        return button
    }()

    private lazy var backButtonGlassContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }()

    private lazy var headerTextStackView: UIStackView = {
        let stack = UIStackView(
            axis: .vertical, spacing: Metrics.spacing1,
            arrangedSubviews: [headerTitleLabel, headerSubtitleLabel])
        return stack
    }()

    private let hideValuesButton = HideValuesButton(style: .onHeader)

    private let headerTitleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.textColor = Colors.gray700
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let headerSubtitleLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    // MARK: - Summary Section

    private lazy var summaryHeaderView = CardHeader(
        headerTitle: "allocation.details.summary.header".localized)

    private lazy var summaryContentView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.layer.borderWidth = 1
        view.dynamicBorderColor = Colors.gray300
        view.layer.cornerRadius = CornerRadius.extraLarge
        view.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        view.clipsToBounds = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var summaryStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = Metrics.spacing6
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var circularProgressView: CircularProgressView = {
        let view = CircularProgressView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var detailsStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing3
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private var allocatedTitleLabel: UILabel!
    private var allocatedValueLabel: UILabel!
    private var usedValueLabel: UILabel!
    private var remainingValueLabel: UILabel!

    /// Instead of the amounts, for a family member who may not see them.
    private lazy var memberNoteLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSMBold.font
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        label.isHidden = true
        return label
    }()

    private lazy var recurringBadge: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.lowMagenta
        view.layer.cornerRadius = CornerRadius.small
        view.layer.borderWidth = 1
        view.dynamicBorderColor = Colors.mainMagenta
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var recurringBadgeStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = Metrics.spacing1
        stack.alignment = .center
        stack.layoutMargins = UIEdgeInsets(
            top: Metrics.spacing1, left: Metrics.spacing2,
            bottom: Metrics.spacing1, right: Metrics.spacing2)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var recurringIcon: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "reload")
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.mainMagenta
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private lazy var recurringLabel: UILabel = {
        let label = UILabel()
        label.text = "allocation.details.summary.recurring".localized
        label.font = Fonts.textXS.font
        label.textColor = Colors.accentText
        return label
    }()

    private lazy var warningBanner: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.lowAmber
        view.layer.cornerRadius = CornerRadius.medium
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var warningStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = Metrics.spacing2
        stack.alignment = .center
        stack.layoutMargins = UIEdgeInsets(
            top: Metrics.spacing3, left: Metrics.spacing4,
            bottom: Metrics.spacing3, right: Metrics.spacing4)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var warningIcon: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(systemName: "exclamationmark.triangle.fill")
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.warningAmber
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private lazy var warningLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.warningAmber
        label.numberOfLines = 0
        return label
    }()

    // MARK: - People Section

    /// Family groups: how the allocation is divided between people. No height when there is nothing to show.
    private lazy var peopleView: AllocationPeopleView = {
        let view = AllocationPeopleView()
        view.onManageTap = { [weak self] in self?.delegate?.didTapWhoSees() }
        return view
    }()
    private lazy var peopleTopConstraint = peopleView.topAnchor.constraint(equalTo: summaryContentView.bottomAnchor)

    // MARK: - History Section

    private lazy var historyPreviewView: AllocationHistoryPreviewView = {
        let view = AllocationHistoryPreviewView()
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.onTap = { [weak self] in self?.delegate?.didTapHistory() }
        return view
    }()

    /// Pins the transactions header under the history section while it shows, and straight under the
    /// summary while it does not. Only one is active at a time.
    private var transactionsBelowHistoryConstraint: NSLayoutConstraint?
    private var transactionsBelowSummaryConstraint: NSLayoutConstraint?

    // MARK: - Transactions Section

    private lazy var transactionsHeaderView = CardHeader(
        headerTitle: "allocation.details.transactions.header".localized)

    private lazy var transactionsTableView: UITableView = {
        let tableView = UITableView()
        tableView.backgroundColor = Colors.gray100
        tableView.layer.cornerRadius = CornerRadius.extraLarge
        tableView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        tableView.layer.borderWidth = 1
        tableView.dynamicBorderColor = Colors.gray300
        tableView.separatorStyle = .singleLine
        tableView.separatorInset = UIEdgeInsets.zero
        tableView.clipsToBounds = true
        tableView.separatorColor = Colors.gray300
        // One scroll on this screen: the page. A table capped at a height and scrolling inside the
        // page scroll fought it, so a drag on the list sometimes moved neither. Swipe-to-delete is
        // the cell's own pan gesture and does not need the table to scroll.
        tableView.isScrollEnabled = false
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.register(TransactionCell.self, forCellReuseIdentifier: TransactionCell.reuseID)
        tableView.dataSource = self
        tableView.delegate = self
        return tableView
    }()

    private let groupHistoryView = GroupHistoryView()

    private var transactionsTableHeightConstraint: NSLayoutConstraint?
    private var transactionsTableMaxHeightConstraint: NSLayoutConstraint?
    private var transactions: [Transaction] = []
    private var summaryStackBottomConstraint: NSLayoutConstraint?
    private var warningBannerBottomConstraint: NSLayoutConstraint?

    /// Maximum height for transactions table to ensure it doesn't overlap with footer

    private lazy var emptyStateView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.layer.cornerRadius = CornerRadius.extraLarge
        view.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        view.layer.borderWidth = 1
        view.dynamicBorderColor = Colors.gray300
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var emptyIconView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "iconBankSlip")
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.gray400
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private lazy var emptyMessageLabel: UILabel = {
        let label = UILabel()
        label.text = "allocation.details.transactions.empty".localized
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    // MARK: - Action Buttons

    private lazy var actionButtonsContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var footerBorderView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray300
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var actionButtonsStackView: UIStackView = {
        let stackView = UIStackView(
            axis: .vertical,
            spacing: Metrics.spacing3,
            arrangedSubviews: [editButton, deleteButton]
        )
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing4, leading: Metrics.spacing4, bottom: Metrics.spacing4,
            trailing: Metrics.spacing4)
        stackView.isLayoutMarginsRelativeArrangement = true
        // The side margins skip the side safe area: the Duo's status capsule sits only at the top, so
        // the bottom buttons reach the right edge like everywhere else (Arthur).
        stackView.insetsLayoutMarginsFromSafeArea = false
        return stackView
    }()

    private lazy var editButton = Button(
        variant: .base,
        label: "allocation.details.action.edit".localized
    )

    private lazy var deleteButton = Button(
        variant: .outlined,
        label: "allocation.details.action.delete".localized
    )

    private lazy var createAllocationButton = Button(
        variant: .base,
        label: "allocation.details.action.create".localized
    )

    // MARK: - Initialization

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        setupNotificationObserver()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Value Visibility

    private func setupNotificationObserver() {
        // The token deregisters itself; the hand-rolled observer this replaces had no deinit.
        visibilityObservation = ValueVisibilityStore.shared.observe { [weak self] _ in
            self?.applyValueVisibility()
        }
    }

    /// The one place the masked labels on this screen are written.
    ///
    /// `configure`, `refreshTransactions` and the visibility observer each used to carry their own
    /// copy of this block, complete with their own `"••••••"` literal.
    private func applySummaryValues(from viewModel: BudgetAllocationDetailsViewModel) {
        let hidden = ValueMask.isActive

        allocatedValueLabel?.text = viewModel.formattedAllocated.maskedIfHidden(hidden)
        usedValueLabel?.text = viewModel.formattedUsed.maskedIfHidden(hidden)
        remainingValueLabel?.text = viewModel.formattedRemaining.maskedIfHidden(hidden)
        // Colour stays neutral when masked: red bullets still report "over budget".
        remainingValueLabel?.textColor =
            (!hidden && viewModel.status == .overBudget) ? Colors.mainRed : Colors.gray700

        applyFace(viewModel.face)

        // The ring shows a spent amount in unallocated mode, a percentage otherwise. A percentage
        // is not a monetary value, so it stays visible.
        if viewModel.isUnallocatedMode || viewModel.face?.summary == .spent {
            circularProgressView.configureForUnallocated(
                spentAmount: viewModel.usedAmount, currencyCode: viewModel.walletCurrency)
        } else {
            circularProgressView.configure(
                percentage: viewModel.usagePercentage,
                status: viewModel.status
            )
        }

        // The over-budget banner embeds the amount by which the category overran. Masking the
        // summary and leaving that visible would leak the figure that was just hidden.
        if let warningMessage = viewModel.overBudgetWarningMessage {
            warningLabel.text = hidden
                ? "allocation.details.warning.hidden".localized
                : warningMessage
        }
    }

    /// Family groups: what this person's summary and people section say. Nil is the usual screen.
    private func applyFace(_ face: AllocationDetailsFace?) {
        let summary = face?.summary ?? .group
        allocatedTitleLabel.text =
            (summary == .ownLimit ? "family.card.limit" : "allocation.details.summary.allocated").localized
        for label in [allocatedValueLabel, usedValueLabel, remainingValueLabel] {
            label?.superview?.isHidden = !summary.showsAmounts
        }
        switch summary {
        case .group, .ownLimit: memberNoteLabel.text = nil
        case .percent(let percent): memberNoteLabel.text = "family.progress.about".localized(percent)
        case .spent: memberNoteLabel.text = "family.card.spent".localized
        }
        memberNoteLabel.isHidden = summary.showsAmounts
        peopleView.configure(parts: face?.parts ?? [], managesAccess: face?.managesAccess ?? false)
        peopleTopConstraint.constant = peopleView.isHidden ? 0 : Metrics.spacing6
    }

    private func applyValueVisibility() {
        guard let viewModel = currentViewModel else { return }
        applySummaryValues(from: viewModel)
        // The rows use the shared TransactionCell, which masks at render time.
        transactionsTableView.reloadData()
    }

    // MARK: - Setup

    private func setupViews() {
        backgroundColor = Colors.gray200

        // Header
        addSubview(headerContainerView)
        headerContainerView.addSubview(headerItemsView)
        headerItemsView.addSubview(backButtonGlassContainer)
        backButtonGlassContainer.addSubview(backButton)
        setupBackButtonGlassEffect()
        headerItemsView.addSubview(hideValuesButton)
        headerItemsView.addSubview(headerTextStackView)

        // Scroll view
        addSubview(scrollView)
        scrollView.addSubview(contentView)

        // Summary section
        contentView.addSubview(summaryHeaderView)
        contentView.addSubview(summaryContentView)
        setupSummaryContent()

        // History section
        contentView.addSubview(peopleView)
        contentView.addSubview(historyPreviewView)

        // Transactions section
        contentView.addSubview(transactionsHeaderView)
        contentView.addSubview(transactionsTableView)
        contentView.addSubview(emptyStateView)
        setupEmptyState()

        // Family groups: who added the allocation and who changed it
        groupHistoryView.onToggle = { [weak self] in self?.setNeedsLayout() }
        contentView.addSubview(groupHistoryView)

        // Action buttons
        addSubview(actionButtonsContainerView)
        actionButtonsContainerView.addSubview(footerBorderView)
        actionButtonsContainerView.addSubview(actionButtonsStackView)

        // Actions
        backButtonGlassContainer.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(didTapBack)))
        backButton.addTarget(self, action: #selector(didTapBack), for: .touchUpInside)
        editButton.addTarget(self, action: #selector(didTapEdit), for: .touchUpInside)
        deleteButton.addTarget(self, action: #selector(didTapDelete), for: .touchUpInside)
        createAllocationButton.addTarget(self, action: #selector(didTapCreateAllocation), for: .touchUpInside)

        setupConstraints()
    }

    private func setupBackButtonGlassEffect() {
        backButtonGlassContainer.applyClearGlass(cornerRadius: 18)
    }

    private func setupSummaryContent() {
        summaryContentView.addSubview(summaryStackView)
        summaryStackView.addArrangedSubview(circularProgressView)
        summaryStackView.addArrangedSubview(detailsStackView)

        // Add detail rows
        detailsStackView.addArrangedSubview(
            createDetailRow(title: "allocation.details.summary.allocated".localized, isAllocated: true))
        detailsStackView.addArrangedSubview(
            createDetailRow(title: "allocation.details.summary.used".localized, isUsed: true))
        detailsStackView.addArrangedSubview(
            createDetailRow(title: "allocation.details.summary.remaining".localized, isRemaining: true))

        // Recurring badge
        recurringBadge.addSubview(recurringBadgeStackView)
        recurringBadgeStackView.addArrangedSubview(recurringIcon)
        recurringBadgeStackView.addArrangedSubview(recurringLabel)
        detailsStackView.addArrangedSubview(memberNoteLabel)
        detailsStackView.addArrangedSubview(recurringBadge)

        // Warning banner
        summaryContentView.addSubview(warningBanner)
        warningBanner.addSubview(warningStackView)
        warningStackView.addArrangedSubview(warningIcon)
        warningStackView.addArrangedSubview(warningLabel)

        // Summary stack constraints
        summaryStackBottomConstraint = summaryStackView.bottomAnchor.constraint(
            equalTo: summaryContentView.bottomAnchor, constant: -Metrics.spacing5)

        // Warning banner bottom constraint (inactive by default)
        warningBannerBottomConstraint = warningBanner.bottomAnchor.constraint(
            equalTo: summaryContentView.bottomAnchor, constant: -Metrics.spacing5)

        NSLayoutConstraint.activate([
            summaryStackView.topAnchor.constraint(equalTo: summaryContentView.topAnchor, constant: Metrics.spacing5),
            summaryStackView.leadingAnchor.constraint(equalTo: summaryContentView.leadingAnchor, constant: Metrics.spacing5),
            summaryStackView.trailingAnchor.constraint(equalTo: summaryContentView.trailingAnchor, constant: -Metrics.spacing5),

            circularProgressView.widthAnchor.constraint(equalToConstant: 120),
            circularProgressView.heightAnchor.constraint(equalToConstant: 120),

            recurringBadgeStackView.topAnchor.constraint(equalTo: recurringBadge.topAnchor),
            recurringBadgeStackView.leadingAnchor.constraint(equalTo: recurringBadge.leadingAnchor),
            recurringBadgeStackView.trailingAnchor.constraint(equalTo: recurringBadge.trailingAnchor),
            recurringBadgeStackView.bottomAnchor.constraint(equalTo: recurringBadge.bottomAnchor),

            recurringIcon.widthAnchor.constraint(equalToConstant: 14),
            recurringIcon.heightAnchor.constraint(equalToConstant: 14),

            warningBanner.topAnchor.constraint(equalTo: summaryStackView.bottomAnchor, constant: Metrics.spacing4),
            warningBanner.leadingAnchor.constraint(equalTo: summaryContentView.leadingAnchor, constant: Metrics.spacing5),
            warningBanner.trailingAnchor.constraint(equalTo: summaryContentView.trailingAnchor, constant: -Metrics.spacing5),

            warningStackView.topAnchor.constraint(equalTo: warningBanner.topAnchor),
            warningStackView.leadingAnchor.constraint(equalTo: warningBanner.leadingAnchor),
            warningStackView.trailingAnchor.constraint(equalTo: warningBanner.trailingAnchor),
            warningStackView.bottomAnchor.constraint(equalTo: warningBanner.bottomAnchor),

            warningIcon.widthAnchor.constraint(equalToConstant: 20),
            warningIcon.heightAnchor.constraint(equalToConstant: 20)
        ])

        // Default: warning banner hidden, so summary stack connects to bottom
        summaryStackBottomConstraint?.isActive = true
    }

    private func createDetailRow(
        title: String,
        isAllocated: Bool = false,
        isUsed: Bool = false,
        isRemaining: Bool = false
    ) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = Fonts.textSM.font
        titleLabel.textColor = Colors.gray500
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = UILabel()
        valueLabel.font = Fonts.textSMBold.font
        valueLabel.textColor = Colors.gray700
        valueLabel.textAlignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        // Store references
        if isAllocated {
            allocatedTitleLabel = titleLabel
            allocatedValueLabel = valueLabel
        } else if isUsed {
            usedValueLabel = valueLabel
        } else if isRemaining {
            remainingValueLabel = valueLabel
        }

        container.addSubview(titleLabel)
        container.addSubview(valueLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            valueLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            valueLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: Metrics.spacing3),

            // A hidden row has no height.
            container.heightAnchor.constraint(equalToConstant: 24).withPriority(UILayoutPriority(999))
        ])

        return container
    }

    private func setupEmptyState() {
        emptyStateView.addSubview(emptyIconView)
        emptyStateView.addSubview(emptyMessageLabel)

        NSLayoutConstraint.activate([
            emptyIconView.leadingAnchor.constraint(
                equalTo: emptyStateView.leadingAnchor, constant: Metrics.spacing5),
            emptyIconView.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
            emptyIconView.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
            emptyIconView.widthAnchor.constraint(equalToConstant: Metrics.spacing8),

            emptyMessageLabel.leadingAnchor.constraint(
                equalTo: emptyIconView.trailingAnchor, constant: Metrics.spacing5),
            emptyMessageLabel.trailingAnchor.constraint(
                equalTo: emptyStateView.trailingAnchor, constant: -Metrics.spacing4),
            emptyMessageLabel.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor)
        ])
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            // Header
            headerContainerView.topAnchor.constraint(equalTo: topAnchor),
            headerContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerItemsView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            headerItemsView.leadingAnchor.constraint(equalTo: headerContainerView.leadingAnchor),
            headerItemsView.trailingAnchor.constraint(equalTo: headerContainerView.trailingAnchor),
            headerItemsView.bottomAnchor.constraint(equalTo: headerContainerView.bottomAnchor),

            backButtonGlassContainer.topAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.topAnchor),
            backButtonGlassContainer.leadingAnchor.constraint(
                equalTo: headerItemsView.layoutMarginsGuide.leadingAnchor),
            backButtonGlassContainer.widthAnchor.constraint(equalToConstant: 36),
            backButtonGlassContainer.heightAnchor.constraint(equalToConstant: 36),

            backButton.topAnchor.constraint(equalTo: backButtonGlassContainer.topAnchor),
            backButton.leadingAnchor.constraint(equalTo: backButtonGlassContainer.leadingAnchor),
            backButton.trailingAnchor.constraint(equalTo: backButtonGlassContainer.trailingAnchor),
            backButton.bottomAnchor.constraint(equalTo: backButtonGlassContainer.bottomAnchor),

            hideValuesButton.trailingAnchor.constraint(
                equalTo: headerItemsView.layoutMarginsGuide.trailingAnchor),
            hideValuesButton.centerYAnchor.constraint(
                equalTo: backButtonGlassContainer.centerYAnchor),

            headerTextStackView.leadingAnchor.constraint(
                equalTo: backButtonGlassContainer.trailingAnchor, constant: Metrics.spacing4),
            headerTextStackView.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),
            // The title is a category name, so it can be arbitrarily long. Without this it runs
            // under the button.
            headerTextStackView.trailingAnchor.constraint(
                lessThanOrEqualTo: hideValuesButton.leadingAnchor, constant: -Metrics.spacing3),

            // Scroll view
            scrollView.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: actionButtonsContainerView.topAnchor),

            // Content view
            contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            // Summary section
            summaryHeaderView.topAnchor.constraint(
                equalTo: contentView.topAnchor, constant: Metrics.spacing4),
            summaryHeaderView.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),

            summaryContentView.topAnchor.constraint(equalTo: summaryHeaderView.bottomAnchor),
            summaryContentView.leadingAnchor.constraint(equalTo: summaryHeaderView.leadingAnchor),
            summaryContentView.trailingAnchor.constraint(equalTo: summaryHeaderView.trailingAnchor),

            // People section
            peopleTopConstraint,
            peopleView.leadingAnchor.constraint(equalTo: summaryHeaderView.leadingAnchor),
            peopleView.trailingAnchor.constraint(equalTo: summaryHeaderView.trailingAnchor),

            // History section
            historyPreviewView.topAnchor.constraint(
                equalTo: peopleView.bottomAnchor, constant: Metrics.spacing6),
            historyPreviewView.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),
            historyPreviewView.trailingAnchor.constraint(equalTo: summaryHeaderView.trailingAnchor),

            // Transactions section
            transactionsHeaderView.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),

            transactionsTableView.topAnchor.constraint(equalTo: transactionsHeaderView.bottomAnchor),
            transactionsTableView.leadingAnchor.constraint(equalTo: transactionsHeaderView.leadingAnchor),
            transactionsTableView.trailingAnchor.constraint(equalTo: transactionsHeaderView.trailingAnchor),

            emptyStateView.topAnchor.constraint(equalTo: transactionsHeaderView.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: transactionsHeaderView.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: transactionsHeaderView.trailingAnchor),
            emptyStateView.heightAnchor.constraint(equalToConstant: Metrics.tableEmptyViewHeight),

            groupHistoryView.leadingAnchor.constraint(equalTo: transactionsHeaderView.leadingAnchor),
            groupHistoryView.trailingAnchor.constraint(equalTo: transactionsHeaderView.trailingAnchor),

            // Action buttons container - extend to bottom of screen
            actionButtonsContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            actionButtonsContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            actionButtonsContainerView.bottomAnchor.constraint(equalTo: bottomAnchor),

            // Footer border (top border like header has bottom border)
            footerBorderView.topAnchor.constraint(equalTo: actionButtonsContainerView.topAnchor),
            footerBorderView.leadingAnchor.constraint(equalTo: actionButtonsContainerView.leadingAnchor),
            footerBorderView.trailingAnchor.constraint(equalTo: actionButtonsContainerView.trailingAnchor),
            footerBorderView.heightAnchor.constraint(equalToConstant: 1),

            // Action buttons stack view - bottom respects safe area
            actionButtonsStackView.topAnchor.constraint(equalTo: footerBorderView.bottomAnchor),
            actionButtonsStackView.leadingAnchor.constraint(equalTo: actionButtonsContainerView.leadingAnchor),
            actionButtonsStackView.trailingAnchor.constraint(equalTo: actionButtonsContainerView.trailingAnchor),
            actionButtonsStackView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor)
        ])
        backButtonGlassContainer.keepClearOfWindowControls()

        transactionsBelowHistoryConstraint = transactionsHeaderView.topAnchor.constraint(
            equalTo: historyPreviewView.bottomAnchor, constant: Metrics.spacing6)
        transactionsBelowSummaryConstraint = transactionsHeaderView.topAnchor.constraint(
            equalTo: peopleView.bottomAnchor, constant: Metrics.spacing6)
        transactionsBelowSummaryConstraint?.isActive = true
        NSLayoutConstraint.activate(phoneColumnConstraints)
        placePageEnd()

        // Setup dynamic table height constraint
        transactionsTableHeightConstraint = transactionsTableView.heightAnchor.constraint(equalToConstant: 0)
        transactionsTableHeightConstraint?.isActive = true
    }


    // MARK: - Configuration

    func configure(with viewModel: BudgetAllocationDetailsViewModel) {
        self.currentViewModel = viewModel

        // Header - different title format for unallocated
        if viewModel.isUnallocatedMode {
            headerTitleLabel.text = viewModel.category.displayName
            headerSubtitleLabel.text = "allocation.details.unallocated.subtitle".localized
        } else {
            headerTitleLabel.text = String(
                format: "allocation.details.title.format".localized,
                viewModel.category.displayName
            )
            headerSubtitleLabel.text = viewModel.monthYearString
        }
        headerTitleLabel.applyStyle()

        // Configure buttons based on mode
        configureButtons(isUnallocatedMode: viewModel.isUnallocatedMode)
        if let face = viewModel.face, !face.showsActions { hideActionButtons() }

        // Circular progress and the masked summary values, in one place.
        applySummaryValues(from: viewModel)

        // Recurring badge - always hidden in unallocated mode
        recurringBadge.isHidden = viewModel.isUnallocatedMode || !viewModel.isRecurring

        // Warning banner. Its text comes from `applySummaryValues`, which masks it.
        if viewModel.overBudgetWarningMessage != nil {
            warningBanner.isHidden = false
            // Use amber for unallocated (informational), red for over budget
            if viewModel.isUnallocatedMode {
                warningBanner.backgroundColor = Colors.lowAmber
                warningIcon.tintColor = Colors.warningAmber
                warningLabel.textColor = Colors.warningAmber
            } else {
                warningBanner.backgroundColor = Colors.lowAmber
                warningIcon.tintColor = Colors.warningAmber
                warningLabel.textColor = Colors.warningAmber
            }
        } else {
            warningBanner.isHidden = true
        }

        // Update summary content bottom constraint based on warning banner visibility
        updateSummaryContentHeight()

        groupHistoryView.configure(history: viewModel.groupHistory(), currency: viewModel.walletCurrency)

        // Transactions
        showTransactions(viewModel.getFilteredTransactions())
    }

    private func configureButtons(isUnallocatedMode: Bool) {
        if isUnallocatedMode {
            // Show create allocation button, hide edit/delete
            editButton.isHidden = true
            deleteButton.isHidden = true

            // Add create button if not already in stack
            if !actionButtonsStackView.arrangedSubviews.contains(createAllocationButton) {
                actionButtonsStackView.addArrangedSubview(createAllocationButton)
            }
            createAllocationButton.isHidden = false
        } else {
            // Show edit/delete buttons, hide create
            editButton.isHidden = false
            deleteButton.isHidden = false
            createAllocationButton.isHidden = true
        }
    }

    /// A family member who may not change the allocation: the page takes the buttons' place.
    private func hideActionButtons() {
        editButton.isHidden = true
        deleteButton.isHidden = true
        actionButtonsStackView.directionalLayoutMargins = .zero
        actionButtonsContainerView.isHidden = true
        noActionsHeight.isActive = true
    }
    private lazy var noActionsHeight = actionButtonsStackView.heightAnchor.constraint(equalToConstant: 0)

    private func updateSummaryContentHeight() {
        // Toggle constraints based on warning banner visibility
        if warningBanner.isHidden {
            // Warning banner hidden: summary stack connects directly to bottom
            warningBannerBottomConstraint?.isActive = false
            summaryStackBottomConstraint?.isActive = true
        } else {
            // Warning banner visible: warning banner connects to bottom
            summaryStackBottomConstraint?.isActive = false
            warningBannerBottomConstraint?.isActive = true
        }

        // Force layout update after configuring
        summaryContentView.setNeedsLayout()
        summaryContentView.layoutIfNeeded()
    }

    // MARK: - Public Methods

    /// Shows the history section for `series`, or removes it when there is none - a category never
    /// planned in the window has no history worth a card.
    func configureHistory(series: BudgetHistorySeries?, selectedAnchor: Int) {
        let shows = series.map { !$0.months.isEmpty && !$0.isEmpty } ?? false
        historyPreviewView.isHidden = !shows
        if shows, let series {
            historyPreviewView.configure(
                series: series, selectedAnchor: selectedAnchor, isValuesHidden: ValueMask.isActive)
        }
        placeTransactionsSection()
    }

    /// Phone: the transactions sit under the history card, or under the summary when there is no
    /// history. Two columns: they start at the top of the right column, and the page ends below the
    /// taller column.
    private func placeTransactionsSection() {
        let shows = !historyPreviewView.isHidden
        // Deactivate first so two rules for one edge are never active together.
        transactionsBelowSummaryConstraint?.isActive = false
        transactionsBelowHistoryConstraint?.isActive = false
        pageEndsBelowHistory.isActive = false
        if usesTwoColumns {
            pageEndsBelowHistory.isActive = shows
        } else if shows {
            transactionsBelowHistoryConstraint?.isActive = true
        } else {
            transactionsBelowSummaryConstraint?.isActive = true
        }
    }

    // MARK: - Columns

    /// Phone layout: one column, summary, history, then the transactions; full width.
    private lazy var phoneColumnConstraints: [NSLayoutConstraint] = [
        summaryHeaderView.trailingAnchor.constraint(
            equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
        transactionsHeaderView.leadingAnchor.constraint(
            equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),
    ]
    /// Phone only, one at a time: see `placePageEnd`.
    private lazy var pageEndsBelowTable = transactionsTableView.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -Metrics.spacing4)
    private lazy var pageEndsBelowEmptyState = emptyStateView.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -Metrics.spacing4)

    /// Open iPhone Duo (Arthur's balanced layout): the summary and the history on the left, the
    /// transactions on the right from the top.
    private lazy var twoColumnConstraints: [NSLayoutConstraint] = [
        summaryHeaderView.widthAnchor.constraint(
            equalTo: contentView.widthAnchor, multiplier: LayoutMetrics.leadingColumnFraction,
            constant: -Metrics.spacing4),
        transactionsHeaderView.topAnchor.constraint(
            equalTo: contentView.topAnchor, constant: Metrics.spacing4),
        transactionsHeaderView.leadingAnchor.constraint(
            equalTo: summaryHeaderView.trailingAnchor, constant: LayoutMetrics.columnGap),
        contentView.bottomAnchor.constraint(
            greaterThanOrEqualTo: transactionsTableView.bottomAnchor, constant: Metrics.spacing4),
        contentView.bottomAnchor.constraint(
            greaterThanOrEqualTo: emptyStateView.bottomAnchor, constant: Metrics.spacing4),
        contentView.bottomAnchor.constraint(
            greaterThanOrEqualTo: peopleView.bottomAnchor, constant: Metrics.spacing4),
        // Otherwise the page could be any height above the taller column.
        contentView.heightAnchor.constraint(equalToConstant: 0).withPriority(.fittingSizeLevel),
    ]
    private lazy var pageEndsBelowHistory = contentView.bottomAnchor.constraint(
        greaterThanOrEqualTo: historyPreviewView.bottomAnchor, constant: Metrics.spacing4)
    /// The group history sits under the transactions, and the page then ends under it.
    private lazy var groupHistoryBelowTable = groupHistoryView.topAnchor.constraint(
        equalTo: transactionsTableView.bottomAnchor, constant: Metrics.spacing6)
    private lazy var groupHistoryBelowEmptyState = groupHistoryView.topAnchor.constraint(
        equalTo: emptyStateView.bottomAnchor, constant: Metrics.spacing6)
    private lazy var pageEndsBelowGroupHistory = groupHistoryView.bottomAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: -Metrics.spacing4)
    private lazy var pageReachesGroupHistory = contentView.bottomAnchor.constraint(
        greaterThanOrEqualTo: groupHistoryView.bottomAnchor, constant: Metrics.spacing4)
    private var usesTwoColumns = false

    override func layoutSubviews() {
        let two = LayoutMetrics.showsOneCard(width: bounds.width, idiom: traitCollection.userInterfaceIdiom)
        if two != usesTwoColumns {
            usesTwoColumns = two
            NSLayoutConstraint.deactivate(two ? phoneColumnConstraints : twoColumnConstraints)
            placeTransactionsSection()
            placePageEnd()
            NSLayoutConstraint.activate(two ? twoColumnConstraints : phoneColumnConstraints)
        }
        super.layoutSubviews()
    }

    /// Shows `list` in the table, or the empty row when there is none, and moves the end of the page
    /// under whichever of the two shows.
    func showTransactions(_ list: [Transaction]) {
        transactions = list
        transactionsHeaderView.configure(
            headerTitle: "allocation.details.transactions.header".localized,
            itemsQuantity: "\(list.count)"
        )

        if list.isEmpty {
            transactionsTableView.isHidden = true
            emptyStateView.isHidden = false
            transactionsTableHeightConstraint?.constant = 0
        } else {
            transactionsTableView.isHidden = false
            emptyStateView.isHidden = true
            sizeTransactionsTableToFit()
            transactionsTableView.reloadData()
        }
        placePageEnd()
    }

    /// Phone: the page ends under the table, or under the empty row when there are no transactions, or
    /// under the group history when it shows.
    /// It used to end under the table only, which is 0 pt tall when empty, so the empty row hung
    /// past the end of the page and the page could not scroll to it.
    private func placePageEnd() {
        let empty = transactions.isEmpty
        let end = groupHistoryView.isHidden
            ? (empty ? pageEndsBelowEmptyState : pageEndsBelowTable) : pageEndsBelowGroupHistory
        NSLayoutConstraint.deactivate([
            pageEndsBelowTable, pageEndsBelowEmptyState, pageEndsBelowGroupHistory, pageReachesGroupHistory,
            groupHistoryBelowTable, groupHistoryBelowEmptyState,
        ])
        (empty ? groupHistoryBelowEmptyState : groupHistoryBelowTable).isActive = true
        if !usesTwoColumns {
            end.isActive = true
        } else if !groupHistoryView.isHidden {
            pageReachesGroupHistory.isActive = true
        }
    }

    /// The table is as tall as all its rows; the page scrolls them.
    private func sizeTransactionsTableToFit() {
        // A row is 67 pt with its separator inside it: adding 1 pt per separator left a gap at the
        // end that grew with the list.
        let cellHeight: CGFloat = 67
        transactionsTableHeightConstraint?.constant = CGFloat(transactions.count) * cellHeight
        transactionsTableView.isScrollEnabled = false
    }

    func refreshTransactions(with viewModel: BudgetAllocationDetailsViewModel) {
        self.currentViewModel = viewModel

        // Refresh circular progress and summary values
        applySummaryValues(from: viewModel)

        // Warning banner. Its text comes from `applySummaryValues`, which masks it.
        warningBanner.isHidden = viewModel.overBudgetWarningMessage == nil

        updateSummaryContentHeight()

        // Refresh transactions list
        showTransactions(viewModel.getFilteredTransactions())
    }

    // MARK: - Actions

    @objc private func didTapEdit() {
        delegate?.didTapEdit()
    }

    @objc private func didTapDelete() {
        delegate?.didTapDelete()
    }

    @objc private func didTapCreateAllocation() {
        delegate?.didTapCreateAllocation()
    }

    @objc private func didTapBack() {
        delegate?.didTapBack()
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension BudgetAllocationDetailsView: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return transactions.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: TransactionCell.reuseID, for: indexPath) as! TransactionCell

        let transaction = transactions[indexPath.row]

        if let face = currentViewModel?.face {
            let configuration = face.row(transaction)
            cell.configure(with: configuration)
            cell.onDelete = !configuration.canDelete ? nil : { [weak self] completion in
                self?.delegate?.didRequestDeleteTransaction(transaction, completion: completion)
            }
            return cell
        }

        let configuration = TransactionCellConfiguration(
            category: transaction.category,
            title: transaction.title,
            date: transaction.date,
            value: transaction.amount,
            transactionType: transaction.type,
            transactionMode: transaction.mode,
            installmentNumber: transaction.installmentNumber,
            totalInstallments: transaction.totalInstallments,
            isCreditCardStatement: false,
            statementTransactionCount: nil,
            creditCardId: transaction.creditCardId,
            isSettledEarly: transaction.id.map {
                DBHelper.shared.settledByTransactionId(transactionId: $0) != nil
            } ?? false,
            foreign: transaction.foreign,
            currencyCode: currentViewModel?.walletCurrency,
            addedByUid: transaction.createdByUid
                ?? transaction.id.flatMap(WalletLedger.entryUuid(forId:)).flatMap { GroupFaces.shared.maker(ofEntry: $0) }
        )

        cell.configure(with: configuration)

        // Set up swipe-to-delete using the cell's custom pan gesture
        cell.onDelete = { [weak self] completion in
            self?.delegate?.didRequestDeleteTransaction(transaction, completion: completion)
        }

        return cell
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return 67
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let transaction = transactions[indexPath.row]
        delegate?.didTapTransaction(transaction)
    }

}
