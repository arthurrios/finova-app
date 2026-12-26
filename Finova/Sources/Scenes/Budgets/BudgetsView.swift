//
//  BudgetsView.swift
//  FinanceApp
//
//  Created by Arthur Rios on 16/05/25.
//

import Foundation
import UIKit

final class BudgetsView: UIView {
    public weak var delegate: BudgetsViewDelegate?
    
    private var tableHeightConstraint: NSLayoutConstraint?
    /// Where the registered-budgets list sits: below the card on a phone, beside it on a wide screen.
    private let listColumnGuide = UILayoutGuide()
    private var compactConstraints: [NSLayoutConstraint] = []
    private var wideConstraints: [NSLayoutConstraint] = []
    /// True when the view is wide enough for two columns (never on an iPhone).
    private(set) var isWideLayout = false
    private var budgets: [DisplayBudgetModel] = []

    private lazy var hideValuesButton: HideValuesButton = {
        let button = HideValuesButton(style: .onHeader)
        // BudgetsCell masks at render time, so the rows only need a reload.
        button.onToggle = { [weak self] _ in
            self?.budgetsTableView.reloadData()
            self?.refreshSuggestion()
        }
        return button
    }()
    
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
    
    lazy var headerTextStackView = UIStackView(
        axis: .vertical, spacing: Metrics.spacing1,
        arrangedSubviews: [headerTitleLabel, headerSubtitleLabel])
    
    private let backButton: UIButton = {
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

    /// As a bottom-menu tab root there is no back button.
    /// A wallet currency's budgets: amounts in that currency, and the currency in the subtitle.
    private(set) var currencyCode: String?

    func setCurrency(_ code: String) {
        currencyCode = code
        budgetValueInput.setCurrency(code)
        // The currency goes in the title: the subtitle is already one full line.
        headerTitleLabel.text = "budgets.header.title".localized + " · " + ForeignCurrencyService.symbol(for: code)
        headerTitleLabel.applyStyle()
        headerTitleLabel.textColor = Colors.gray700
        refreshSuggestion()
    }

    func hideBackButtonForTabRoot() {
        backButtonGlassContainer.collapseHeaderButton(followedBy: headerTextStackView)
    }

    private lazy var backButtonGlassContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }()
    
    private let headerTitleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.text = "budgets.header.title".localized
        label.applyStyle()
        label.textColor = Colors.gray700
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    private let headerSubtitleLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.text = "budgets.header.subtitle".localized
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    private let newBudgetCardHeaderView = CardHeader(
        headerTitle: "budgets.new.header.title".localized)
    
    private lazy var cardContentView: UIStackView = {
        let stackView = UIStackView(
            axis: .vertical, spacing: Metrics.spacing4,
            arrangedSubviews: [
                followIncomeRowStackView, followIncomePercentRowStackView, followIncomeHintLabel,
                inputStackView, followIncomeNoIncomeLabel, suggestionButton, repeatRowStackView, repeatResolvedLabel, addButton,
            ])
        stackView.layoutMargins = UIEdgeInsets(
            top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing5,
            right: Metrics.spacing5)
        stackView.isLayoutMarginsRelativeArrangement = true
        stackView.distribution = .fill
        stackView.backgroundColor = Colors.gray100
        stackView.layer.borderWidth = 1
        stackView.dynamicBorderColor = Colors.gray300
        stackView.layer.cornerRadius = CornerRadius.extraLarge
        stackView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        stackView.clipsToBounds = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()
    
    private lazy var inputStackView: UIStackView = {
        let stackView = UIStackView(
            axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [dateInput, budgetValueInput])
        stackView.distribution = .fillEqually
        stackView.heightAnchor.constraint(equalToConstant: Metrics.inputHeight).isActive = true
        return stackView
    }()
    
    private let dateInput = Input(
        type: .date(style: .monthYear), placeholder: "00/0000", icon: UIImage(named: "calendar"))
    
    private let budgetValueInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
    
    private let addButton = Button(label: "budgets.button.add.title".localized)

    /// Offers the month's income as the amount. It only fills the field: saving stays the user's tap,
    /// and with no income in the month there is nothing to offer, so the row collapses.
    private let suggestionButton: UIButton = {
        let button = UIButton(type: .system)
        button.titleLabel?.font = Fonts.textSM.font
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.contentHorizontalAlignment = .leading
        button.setTitleColor(Colors.accentText, for: .normal)
        button.isHidden = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }()

    // MARK: - Budget follows income
    //
    // One switch for every month and one percent. Months typed below stay fixed.

    static let followIncomePercentPresets = [50, 60, 70, 80, 90, 100]

    private lazy var followIncomeRowStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [followIncomeLabel, followIncomeSwitch])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        return stack
    }()

    private let followIncomeLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        label.text = "budgets.followIncome.title".localized
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()

    let followIncomeSwitch: UISwitch = {
        let toggle = UISwitch()
        toggle.onTintColor = Colors.mainMagenta
        toggle.accessibilityIdentifier = "budgets.followIncome.switch"
        return toggle
    }()

    private lazy var followIncomePercentRowStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [followIncomePercentLabel, followIncomePercentButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.isHidden = true
        return stack
    }()

    private let followIncomePercentLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        label.text = "budgets.followIncome.percent".localized
        return label
    }()

    private lazy var followIncomePercentButton: UIButton = {
        let button = UIButton(type: .system)
        button.titleLabel?.font = Fonts.textSM.font
        button.setTitleColor(Colors.accentText, for: .normal)
        button.showsMenuAsPrimaryAction = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        button.accessibilityIdentifier = "budgets.followIncome.percent"
        return button
    }()

    private let followIncomeHintLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.isHidden = true
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()

    /// With the switch on, the amount field is locked: it shows income × percent for the picked
    /// month, and Add saves that (Arthur, 2026-12-11). Read-only rather than hidden, so the user
    /// still sees what Add will save, in the same place a typed amount sits.
    private(set) var isFollowingIncome = false

    /// A closed month is corrected by hand, so its amount is typed even with the switch on (Arthur,
    /// 2026-12-26). The view controller keeps a typed month fixed, so the switch never writes over it.
    private var locksAmount: Bool { isFollowingIncome && !isPastMonthPicked }

    private var isPastMonthPicked: Bool {
        dateInput.textField.text
            .flatMap { DateFormatter.monthYearFormatter.date(from: $0) }
            .map { DateUtils.isPastMonth(date: $0) } ?? false
    }

    /// Locks or unlocks the amount for the picked month.
    private func refreshAmountLock() {
        guard budgetValueInput.isReadOnly != locksAmount else { return }
        // The field held income × percent (locked) or a typed amount: neither carries over.
        budgetValueInput.textField.text = ""
        budgetValueInput.setError(false)
        budgetValueInput.setReadOnly(locksAmount)
    }

    /// Income × percent for the month typed in the form, from the view controller.
    var followIncomeAmount: ((String) -> Int)?
    private var followIncomeCents = 0

    /// Under the amount when the picked month has no income yet: the same words the list shows
    /// for such a month.
    private let followIncomeNoIncomeLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.text = "budgets.followIncome.noIncome".localized
        label.isHidden = true
        label.accessibilityIdentifier = "budgets.followIncome.noIncome"
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()

    /// Shows the switch state and percent. Called by the view controller.
    func setFollowIncome(enabled: Bool, percent: Int) {
        isFollowingIncome = enabled
        followIncomeSwitch.isOn = enabled
        followIncomePercentRowStackView.isHidden = !enabled
        followIncomeHintLabel.isHidden = !enabled
        followIncomeHintLabel.text = String(format: "budgets.followIncome.hint".localized, percent)
        followIncomePercentButton.setTitle("\(percent)%  ⌄", for: .normal)

        var actions: [UIMenuElement] = Self.followIncomePercentPresets.map { preset in
            UIAction(title: "\(preset)%", state: preset == percent ? .on : .off) { [weak self] _ in
                self?.delegate?.didPickFollowIncomePercent(preset)
            }
        }
        actions.append(UIAction(title: "budgets.followIncome.percent.other".localized) { [weak self] _ in
            self?.delegate?.didTapCustomFollowIncomePercent()
        })
        followIncomePercentButton.menu = UIMenu(title: "", children: actions)
        refreshSuggestion()
    }

    /// The picked month has no income: nothing to save. Shows why, and marks the amount.
    func showFollowIncomeNoIncome() {
        followIncomeNoIncomeLabel.isHidden = false
        budgetValueInput.setError(true, nudge: true)
    }

    @objc private func followIncomeSwitchChanged() {
        delegate?.didToggleFollowIncome(isOn: followIncomeSwitch.isOn)
    }

    // MARK: - Repeat for (many months at once)
    //
    // Same presets and look as the allocation form's "Repeat for" row. The default is this month
    // only, so a plain save behaves exactly as before.

    enum RepeatChoice: Equatable {
        case thisMonthOnly
        /// N months counting the start month.
        case months(Int)
        /// Through this month anchor.
        case until(Int)
    }

    static let repeatPresets = [3, 6, 12, 24]
    private(set) var repeatChoice: RepeatChoice = .thisMonthOnly

    private lazy var repeatRowStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [repeatLabel, repeatButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .equalSpacing
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.setContentHuggingPriority(.required, for: .vertical)
        return stack
    }()

    private let repeatLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        label.text = "allocation.recurrence.duration".localized
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()

    private lazy var repeatButton: UIButton = {
        let button = UIButton(type: .system)
        button.titleLabel?.font = Fonts.textSM.font
        button.setTitleColor(Colors.accentText, for: .normal)
        button.showsMenuAsPrimaryAction = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        button.accessibilityIdentifier = "budgets.repeat.button"
        return button
    }()

    /// Spells out the last month ("Until Dec 2026") for whatever is chosen.
    private let repeatResolvedLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.textAlignment = .right
        label.isHidden = true
        return label
    }()

    /// The month typed in the form, or this month when the field is empty.
    private var repeatBaseAnchor: Int {
        dateInput.textField.text
            .flatMap { DateFormatter.monthYearFormatter.date(from: $0) }?.monthAnchor
            ?? Date().monthAnchor
    }

    /// The last month to write, or `nil` for this month only.
    var repeatEndMonth: Int? {
        let base = repeatBaseAnchor
        switch repeatChoice {
        case .thisMonthOnly:
            return nil
        case .months(let count):
            return BudgetsViewModel.monthAnchor(base, plusMonths: count - 1)
        case .until(let anchor):
            return anchor > base ? anchor : nil
        }
    }

    private func setRepeatChoice(_ choice: RepeatChoice) {
        repeatChoice = choice
        refreshRepeatRow()
    }

    private func repeatMonthName(_ anchor: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = "MMM yyyy"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(anchor)))
    }

    private func refreshRepeatRow() {
        let base = repeatBaseAnchor
        // An end month chosen for an older start can fall before a new start: drop it.
        if case .until(let anchor) = repeatChoice, anchor <= base { repeatChoice = .thisMonthOnly }

        var actions: [UIMenuElement] = [
            UIAction(
                title: "budgets.repeat.thisMonthOnly".localized,
                state: repeatChoice == .thisMonthOnly ? .on : .off
            ) { [weak self] _ in self?.setRepeatChoice(.thisMonthOnly) }
        ]
        for preset in Self.repeatPresets {
            actions.append(UIAction(
                title: String(format: "allocation.recurrence.months".localized, preset),
                state: repeatChoice == .months(preset) ? .on : .off
            ) { [weak self] _ in self?.setRepeatChoice(.months(preset)) })
        }
        var monthActions: [UIAction] = []
        for offset in 1...RecurringTransactionManager.horizonMonths {
            let anchor = BudgetsViewModel.monthAnchor(base, plusMonths: offset)
            monthActions.append(UIAction(
                title: repeatMonthName(anchor),
                state: repeatChoice == .until(anchor) ? .on : .off
            ) { [weak self] _ in self?.setRepeatChoice(.until(anchor)) })
        }
        actions.append(UIMenu(title: "allocation.recurrence.chooseEnd".localized, children: monthActions))
        repeatButton.menu = UIMenu(title: "", children: actions)

        let title: String
        switch repeatChoice {
        case .thisMonthOnly: title = "budgets.repeat.thisMonthOnly".localized
        case .months(let count): title = String(format: "allocation.recurrence.months".localized, count)
        case .until(let anchor): title = repeatMonthName(anchor)
        }
        repeatButton.setTitle("\(title)  ⌄", for: .normal)

        if let end = repeatEndMonth {
            repeatResolvedLabel.text = String(
                format: "allocation.recurrence.until".localized, repeatMonthName(end))
            repeatResolvedLabel.isHidden = false
        } else {
            repeatResolvedLabel.isHidden = true
        }
    }

    /// The income of the month typed in the form, from the view controller.
    var suggestedAmount: ((String) -> Int)?
    private var suggestedCents = 0
    /// The month whose income "Use income" put in the amount field.
    private var suggestionTakenFor: String?

    /// The amount to save is the picked month's income, taken with "Use income" and not changed
    /// after. The view controller then links the month to its income.
    var amountIsSuggestedIncome: Bool {
        suggestionTakenFor != nil && suggestionTakenFor == dateInput.textField.text
            && suggestedCents > 0 && budgetValueInput.centsValue == suggestedCents
    }
    
    private let budgetsTableHeaderView = CardHeader(
        headerTitle: "budgets.table.header.title".localized)

    /// Entry point to allocation tags. Overlaid on the header rather than added to its stack:
    /// `CardHeader`'s stack is `.equalSpacing` and shared by several screens, so a third arranged
    /// subview would redistribute the spacing everywhere it is used. The header's trailing side is
    /// free here because no items-quantity pill is passed.
    private let manageTagsButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("budgets.tags.manage".localized, for: .normal)
        button.titleLabel?.font = Fonts.titleXS.font
        button.setTitleColor(Colors.accentText, for: .normal)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    let budgetsTableView: UITableView = {
        let tableView = UITableView()
        tableView.backgroundColor = Colors.gray100
        tableView.layer.borderWidth = 1
        tableView.dynamicBorderColor = Colors.gray300
        tableView.layer.cornerRadius = CornerRadius.extraLarge
        tableView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        tableView.separatorStyle = .singleLine
        tableView.separatorInset = UIEdgeInsets.zero
        tableView.clipsToBounds = true
        tableView.separatorColor = Colors.gray300
        tableView.isScrollEnabled = true
        tableView.showsVerticalScrollIndicator = false
        tableView.translatesAutoresizingMaskIntoConstraints = false
        return tableView
    }()
    
    private let emptyStateView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.layer.borderWidth = 1
        view.dynamicBorderColor = Colors.gray300
        view.layer.cornerRadius = CornerRadius.extraLarge
        view.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private let emptyStateIconImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "iconBankSlip")
        imageView.tintColor = Colors.gray400
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()
    
    private let emptyStateDescriptionLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.text = "budgets.emptyState.description".localized
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    override init(frame: CGRect) {
        super.init(frame: .zero)
        setupView()
        
        dateInput.textField.delegate = self
        
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissPicker))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
        
        if let picker = dateInput.textField.inputView as? UIDatePicker {
            picker.addTarget(
                self,
                action: #selector(pickerValueChanged(_:)),
                for: .valueChanged)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc
    private func dismissPicker() {
        endEditing(true)
    }
    
    private func setupView() {
        backgroundColor = Colors.gray200
        
        addSubview(headerContainerView)
        headerContainerView.addSubview(headerItemsView)
        headerItemsView.addSubview(backButtonGlassContainer)
        backButtonGlassContainer.addSubview(backButton)
        setupBackButtonGlassEffect()
        headerItemsView.addSubview(hideValuesButton)
        headerItemsView.addSubview(headerTextStackView)
        
        addSubview(newBudgetCardHeaderView)
        addSubview(cardContentView)
        cardContentView.addSubview(inputStackView)
        cardContentView.addSubview(suggestionButton)
        cardContentView.addSubview(addButton)
        
        addSubview(budgetsTableHeaderView)
        budgetsTableHeaderView.addSubview(manageTagsButton)
        addSubview(budgetsTableView)
        
        addSubview(emptyStateView)
        emptyStateView.addSubview(emptyStateIconImageView)
        emptyStateView.addSubview(emptyStateDescriptionLabel)
        
        cardContentView.accessibilityIdentifier = CoachMarkTarget.budgetsForm.rawValue
        budgetsTableHeaderView.accessibilityIdentifier = CoachMarkTarget.budgetsList.rawValue
        backButtonGlassContainer.accessibilityIdentifier = CoachMarkTarget.budgetsBack.rawValue

        backButton.addTarget(self, action: #selector(didTapBackButton), for: .touchUpInside)
        addButton.addTarget(self, action: #selector(didTapAddBudgetButton), for: .touchUpInside)
        suggestionButton.addTarget(self, action: #selector(didTapSuggestion), for: .touchUpInside)
        manageTagsButton.addTarget(self, action: #selector(didTapManageTags), for: .touchUpInside)
        refreshRepeatRow()
        // The month wheel reports its pick this way.
        dateInput.textField.addTarget(self, action: #selector(refreshSuggestion), for: .editingChanged)
        followIncomeSwitch.addTarget(self, action: #selector(followIncomeSwitchChanged), for: .valueChanged)
        
        setupConstraints()
    }
    
    private func setupConstraints() {
        addLayoutGuide(listColumnGuide)
        NSLayoutConstraint.activate([
            listColumnGuide.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
            listColumnGuide.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        // Phone layout: the list below the new-budget card. Same constraints as before, so an
        // iPhone renders the same.
        compactConstraints = [
            // The safe area, not the edge: the closed iPhone Duo's status capsule sits on the right
            // edge. With no side inset (every other iPhone, the iPad) the two are the same.
            newBudgetCardHeaderView.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),
            listColumnGuide.leadingAnchor.constraint(equalTo: cardContentView.leadingAnchor),
            listColumnGuide.trailingAnchor.constraint(equalTo: cardContentView.trailingAnchor),
            budgetsTableHeaderView.topAnchor.constraint(
                equalTo: cardContentView.bottomAnchor, constant: Metrics.spacing4),
        ]

        // Wide layout (iPad, open Duo): the card on the left, the list on the right, both from the top.
        wideConstraints = [
            newBudgetCardHeaderView.widthAnchor.constraint(
                equalTo: widthAnchor, multiplier: LayoutMetrics.leadingColumnFraction,
                constant: -Metrics.spacing4),
            listColumnGuide.leadingAnchor.constraint(
                equalTo: cardContentView.trailingAnchor, constant: LayoutMetrics.columnGap),
            listColumnGuide.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),
            budgetsTableHeaderView.topAnchor.constraint(
                equalTo: headerContainerView.bottomAnchor, constant: Metrics.spacing4),
        ]
        NSLayoutConstraint.activate(compactConstraints)

        NSLayoutConstraint.activate([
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
            headerTextStackView.trailingAnchor.constraint(
                lessThanOrEqualTo: hideValuesButton.leadingAnchor, constant: -Metrics.spacing3),
            
            newBudgetCardHeaderView.topAnchor.constraint(
                equalTo: headerContainerView.bottomAnchor, constant: Metrics.spacing4),
            newBudgetCardHeaderView.leadingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.spacing4),
            
            cardContentView.topAnchor.constraint(equalTo: newBudgetCardHeaderView.bottomAnchor),
            cardContentView.leadingAnchor.constraint(equalTo: newBudgetCardHeaderView.leadingAnchor),
            cardContentView.trailingAnchor.constraint(equalTo: newBudgetCardHeaderView.trailingAnchor),
            
            budgetsTableHeaderView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            budgetsTableHeaderView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),
            
            manageTagsButton.trailingAnchor.constraint(
                equalTo: budgetsTableHeaderView.trailingAnchor, constant: -Metrics.spacing4),
            manageTagsButton.centerYAnchor.constraint(equalTo: budgetsTableHeaderView.centerYAnchor),

            budgetsTableView.topAnchor.constraint(equalTo: budgetsTableHeaderView.bottomAnchor),
            budgetsTableView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            budgetsTableView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),
            budgetsTableView.bottomAnchor.constraint(
                lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor, constant: -Metrics.spacing8),
            
            emptyStateView.topAnchor.constraint(equalTo: budgetsTableHeaderView.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),
            emptyStateView.heightAnchor.constraint(equalToConstant: Metrics.tableEmptyViewHeight),
            
            emptyStateIconImageView.leadingAnchor.constraint(
                equalTo: emptyStateView.leadingAnchor, constant: Metrics.spacing5),
            emptyStateIconImageView.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
            emptyStateIconImageView.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
            emptyStateIconImageView.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
            
            emptyStateDescriptionLabel.leadingAnchor.constraint(
                equalTo: emptyStateIconImageView.trailingAnchor, constant: Metrics.spacing5),
            emptyStateDescriptionLabel.trailingAnchor.constraint(
                equalTo: emptyStateView.trailingAnchor, constant: -Metrics.spacing4),
            emptyStateDescriptionLabel.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor)
        ])
        backButtonGlassContainer.keepClearOfWindowControls()
    }

    override func layoutSubviews() {
        applyLayoutMode(forWidth: bounds.width)
        super.layoutSubviews()
    }

    /// Switches between the phone and the wide layout. A no-op unless the width crosses
    /// `LayoutMetrics.wideMinWidth`, which no iPhone does.
    private func applyLayoutMode(forWidth width: CGFloat) {
        guard width > 0 else { return }
        let wide = LayoutMetrics.isWide(width)
        guard wide != isWideLayout else { return }
        isWideLayout = wide
        if wide {
            NSLayoutConstraint.deactivate(compactConstraints)
            NSLayoutConstraint.activate(wideConstraints)
        } else {
            NSLayoutConstraint.deactivate(wideConstraints)
            NSLayoutConstraint.activate(compactConstraints)
        }
    }

    private func setupBackButtonGlassEffect() {
        backButtonGlassContainer.applyClearGlass(cornerRadius: 18)
    }

    func updateUI(with budgets: [DisplayBudgetModel], selectedDate: Date?) {
        self.budgets = budgets
        
        if let selectedDate = selectedDate {
            self.dateInput.text = DateFormatter.monthYearFormatter.string(from: selectedDate)
        }
        
        refreshSuggestion()

        if budgets.isEmpty {
            budgetsTableView.isHidden = true
            emptyStateView.isHidden = false
        } else {
            budgetsTableView.isHidden = false
            emptyStateView.isHidden = true
            budgetsTableView.reloadData()
        }
    }
    
    func clearTextFields() {
        dateInput.textField.text = ""
        budgetValueInput.textField.text = ""
        suggestionTakenFor = nil
        repeatChoice = .thisMonthOnly
        refreshSuggestion()
    }

    @objc private func refreshSuggestion() {
        refreshAmountLock()
        // A typed past month is saved alone: with the switch on, a range would also fix later months.
        let typesPastMonth = isFollowingIncome && !locksAmount
        if typesPastMonth { repeatChoice = .thisMonthOnly }
        repeatRowStackView.isHidden = typesPastMonth
        guard !locksAmount else {
            refreshFollowIncomeAmount()
            refreshRepeatRow()
            return
        }
        followIncomeNoIncomeLabel.isHidden = true
        suggestedCents = dateInput.textField.text.flatMap { suggestedAmount?($0) } ?? 0
        suggestionButton.isHidden = suggestedCents <= 0
        suggestionButton.setTitle(
            String(
                format: "budgets.suggestion.income".localized,
                suggestedCents.maskedCurrencyString(in: currencyCode)),
            for: .normal)
        refreshRepeatRow()
    }

    /// Fills the locked field with income × percent for the picked month.
    private func refreshFollowIncomeAmount() {
        suggestionButton.isHidden = true
        let date = dateInput.textField.text ?? ""
        followIncomeCents = date.isEmpty ? 0 : (followIncomeAmount?(date) ?? 0)
        if followIncomeCents > 0 {
            if ValueMask.isActive {
                budgetValueInput.textField.text = ValueMask.placeholder
            } else {
                budgetValueInput.setCentsValue(followIncomeCents)
            }
            budgetValueInput.setError(false)
        } else {
            budgetValueInput.textField.text = ""
        }
        followIncomeNoIncomeLabel.isHidden = date.isEmpty || followIncomeCents > 0
    }

    /// For tests: what the locked field shows, and whether the no-income note is up.
    var followIncomeFormState: (cents: Int, isReadOnly: Bool, showsNoIncome: Bool) {
        (followIncomeCents, budgetValueInput.isReadOnly, !followIncomeNoIncomeLabel.isHidden)
    }

    /// For tests: types a month and an amount as the user would.
    func fillForm(monthYearDate: String, cents: Int?) {
        dateInput.textField.text = monthYearDate
        refreshSuggestion()
        if let cents { budgetValueInput.setCentsValue(cents) }
    }

    /// For tests: the Add button.
    func tapAdd() { didTapAddBudgetButton() }

    @objc
    private func didTapSuggestion() {
        budgetValueInput.setCentsValue(suggestedCents)
        suggestionTakenFor = dateInput.textField.text
    }

    /// For tests: the "Use income" button.
    func tapSuggestion() { didTapSuggestion() }
    
    func toggleEmptyState(_ show: Bool) {
        budgetsTableView.isHidden = show
        emptyStateView.isHidden = !show
    }
    
    @objc
    private func didTapBackButton() {
        delegate?.didTapBackButton()
    }

    @objc
    private func didTapManageTags() {
        delegate?.didTapManageTags()
    }
    
    @objc
    private func didTapAddBudgetButton() {
        if locksAmount {
            guard dateInput.textField.hasText, let date = dateInput.textField.text else {
                dateInput.setError(true)
                return
            }
            refreshFollowIncomeAmount()
            guard followIncomeCents > 0 else {
                showFollowIncomeNoIncome()
                return
            }
            delegate?.didTapAddFollowingIncome(monthYearDate: date, endMonth: repeatEndMonth)
            return
        }
        let inputs = [dateInput, budgetValueInput]
        
        let invalids = inputs.filter { !$0.textField.hasText }
        
        invalids.forEach { $0.setError(true) }
        
        guard invalids.isEmpty else { return }
        
        let date = dateInput.textField.text ?? ""
        let budget = budgetValueInput.centsValue
        if let endMonth = repeatEndMonth {
            delegate?.didTapAddBudgets(monthYearDate: date, budgetAmount: budget, endMonth: endMonth)
        } else {
            delegate?.didTapAddBudgetButton(monthYearDate: date, budgetAmount: budget)
        }
    }
}

extension BudgetsView: UITextFieldDelegate {
    func textFieldDidEndEditing(_ textField: UITextField) {
        guard textField == dateInput.textField,
              let picker = textField.inputView as? UIDatePicker
        else { return }
        
        let formatted = DateFormatter.monthYearFormatter.string(from: picker.date)
        textField.text = formatted
        refreshSuggestion()
    }
    
    @objc private func pickerValueChanged(_ picker: UIDatePicker) {
        dateInput.textField.text = DateFormatter.monthYearFormatter.string(from: picker.date)
        refreshSuggestion()
    }
}
