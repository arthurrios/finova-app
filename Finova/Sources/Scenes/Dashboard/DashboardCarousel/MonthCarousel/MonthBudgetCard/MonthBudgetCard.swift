//
//  MonthBudgetCard.swift
//  FinanceApp
//
//  Created by Arthur Rios on 10/05/25.
//

import Foundation
import SwiftUI
import UIKit

/// Where a card that is not the main account reads its balances (a wallet).
protocol MonthBalanceSource {
    /// The balance at the end of each day of the month, day 1 first.
    func dailyBalances(monthAnchor: Int, days: Int) -> [Int]
    /// The balance at the end of one day of the month.
    func balance(day: Int, monthAnchor: Int) -> Int
}

enum BalanceDisplayMode: Equatable {
    case final  // Final balance (available value)
    case current  // Current balance (budget limit - used)
    case daySpecific(day: Int)  // Balance for a specific day
}

class MonthBudgetCard: UIView {
    /// Test hooks, matching the convention `BudgetCard` already uses.
    static let usedValueIdentifier = "monthBudgetCard.usedValue"
    static let limitValueIdentifier = "monthBudgetCard.limitValue"
    static let adjustBalanceIdentifier = "monthBudgetCard.adjustBalance"

    weak var delegate: MonthBudgetCardDelegate?
    weak var flipDelegate: MonthCardFlipDelegate?
    var ledgerService: TransactionLedgerService?
    /// A wallet's card reads its day balances here instead of the main ledger.
    var balanceSource: MonthBalanceSource?
    /// A wallet's currency. Nil means the main currency.
    var currencyCode: String?
    /// "All wallets": money of another currency is in the sums, so every amount gets "≈".
    var isApproximate = false
    /// Said after "Balance on the 15th": a currency the sums leave out.
    var captionNote: String?
    /// "All wallets" shows the balance even when no account has a budget.
    var showsBalanceWithoutBudget = false
    private var amountPrefix: String { isApproximate ? "≈ " : "" }
    /// The pencil and its long press (main account and wallets; a wallet adjusts in its currency).
    var showsAdjustBalance = true {
        didSet { applyAdjustAffordanceVisibility() }
    }
    /// A family member's card when it is not the whole group's (`FamilyCard`). Nil: the usual card.
    /// Every kind but `.balance` drops the balances it is given and never reads a ledger.
    var memberKind: FamilyCard.Kind? {
        didSet {
            guard memberKind != oldValue else { return }
            configIcon.isHidden = memberKind != nil
            limitBudgetTextLabel.text =
                (memberKind == nil || memberKind == .groupLimit ? "monthCard.limitBudget" : "family.card.limit").localized
            if hidesBalance { hideDaySlider() }
            applyAdjustAffordanceVisibility()
        }
    }
    private var hidesBalance: Bool { memberKind != nil && memberKind != .balance }

    /// The data this card may keep: no balances when the member may not see them.
    private func allowed(_ data: MonthBudgetCardType) -> MonthBudgetCardType {
        guard hidesBalance else { return data }
        var data = data
        data.finalBalance = nil
        data.currentBalance = nil
        data.previousBalance = nil
        return data
    }

    /// The big number shows with a budget. A family member's card always has one.
    private func showsHeadline(_ data: MonthBudgetCardType?) -> Bool {
        memberKind != nil || showsBalanceWithoutBudget || (data?.budgetLimit ?? 0) > 0
    }
    private var budgetDate: Date?
    
    private var displayMode: BalanceDisplayMode = .final
    private var currentMonthData: MonthBudgetCardType?
    private var visibilityObservation: ValueVisibilityObservation?
    private var isShowingBudgetView = false
    
    private var animatedNumberHost: UIHostingController<AnimatedNumberLabel>?
    private var animatedNumberContainer: UIView?
    private var currentDisplayValue: Int = 0
    
    // Day slider properties
    private var daySlider: DaySlider?
    private var isDaySliderVisible: Bool = false
    private var currentSelectedDay: Int = 1
    private var lastUpdateTime: TimeInterval = 0

    // Filter state properties
    private var isFilterActive: Bool = false
    private var filteredSum: Int = 0
    
    private let gradientLayer = Colors.gradientBlack
    
    // MARK: - Computed Properties
    
    var currentMonth: String {
        currentMonthData?.month ?? ""
    }
    
    var currentYear: String {
        guard let date = currentMonthData?.date else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy"
        return formatter.string(from: date)
    }
    
    private lazy var mainStackView = UIStackView(
        axis: .vertical,
        arrangedSubviews: [
            headerHorizontalStackView, separator, availableBudgetStackView, footerStackView,
        ])
    
    private lazy var headerHorizontalStackView = UIStackView(
        axis: .horizontal,
        alignment: .center,
        arrangedSubviews: [
            headerDateStackView, headerHideValuesSlot, chartToggleButton, budgetViewToggleButton,
            configIcon,
        ])
    
    private lazy var headerDateStackView = UIStackView(
        axis: .horizontal, spacing: Metrics.spacing2, alignment: .center,
        arrangedSubviews: [monthLabel, yearLabel])
    
    private lazy var availableBudgetStackView = UIStackView(
        axis: .vertical, spacing: Metrics.spacing3,
        arrangedSubviews: [
            availableBudgetTextLabelContainer, availableBudgetValueWithToggleContainer, defineBudgetButton,
        ])
    
    private lazy var availableBudgetTextLabelContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        
        container.addSubview(availableBudgetTextLabel)
        availableBudgetTextLabel.translatesAutoresizingMaskIntoConstraints = false
        
        filteredIndicatorContainer.addArrangedSubview(filteredIndicatorBadge)
        filteredIndicatorContainer.addArrangedSubview(filteredTextLabel)
        container.addSubview(filteredIndicatorContainer)
        
        NSLayoutConstraint.activate([
            availableBudgetTextLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            availableBudgetTextLabel.topAnchor.constraint(equalTo: container.topAnchor),
            availableBudgetTextLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            availableBudgetTextLabel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            
            filteredIndicatorContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            filteredIndicatorContainer.topAnchor.constraint(equalTo: container.topAnchor),
            filteredIndicatorContainer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            filteredIndicatorContainer.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
        ])
        
        return container
    }()
    
    private lazy var availableBudgetValueWithToggleContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        
        container.addSubview(availableBudgetValueLabel)
        availableBudgetValueLabel.translatesAutoresizingMaskIntoConstraints = false
        
        container.addSubview(balanceHideValuesButton)
        container.addSubview(adjustBalanceButton)

        // Collapsed rather than merely hidden when the adjustment is unavailable, so the balance
        // gets the width back instead of running up against an invisible 36pt block.
        let adjustWidth = adjustBalanceButton.widthAnchor.constraint(
            equalToConstant: Metrics.hideValuesButtonSize)
        adjustBalanceButtonWidth = adjustWidth

        NSLayoutConstraint.activate([
            availableBudgetValueLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            availableBudgetValueLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            balanceHideValuesButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            balanceHideValuesButton.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            adjustBalanceButton.trailingAnchor.constraint(
                equalTo: balanceHideValuesButton.leadingAnchor),
            adjustBalanceButton.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            adjustWidth,
            adjustBalanceButton.heightAnchor.constraint(
                equalToConstant: Metrics.hideValuesButtonSize),

            adjustBalanceButton.leadingAnchor.constraint(
                greaterThanOrEqualTo: availableBudgetValueLabel.trailingAnchor, constant: 8),

            // The row takes its height from the button. Keep this: without it the balance row
            // collapses.
            container.heightAnchor.constraint(equalTo: balanceHideValuesButton.heightAnchor),
        ])

        return container
    }()
    
    private lazy var footerStackView = UIStackView(
        axis: .horizontal, arrangedSubviews: [usedBudgetStackView, limitBudgetStackView])
    
    private lazy var usedBudgetStackView = UIStackView(
        axis: .vertical, spacing: Metrics.spacing2,
        arrangedSubviews: [usedBudgetTextLabel, usedBudgetValueLabel])
    
    private lazy var limitBudgetStackView = UIStackView(
        axis: .vertical, spacing: Metrics.spacing2, alignment: .trailing,
        arrangedSubviews: [limitBudgetTextLabel, limitBudgetValueLabel, infinitySymbol])
    
    private let monthLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.textColor = Colors.textOnColor
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }()
    
    private let yearLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.titleXS.font
        label.textColor = Colors.OnDark.secondary
        // The year takes the header's spare width, so the icons stay together on the right. The
        // buttons and the date had equal hugging, and UIKit's pick between them moved when the
        // chart button joined the row.
        label.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)
        return label
    }()
    
    // Two instances rather than one view moved between the header and the balance row. Each keeps
    // itself in sync with the store, so having two costs nothing - and it removes the re-parenting
    // that `updateTogglePositioning` + `setupToggleConstraintsInBudgetContainer` +
    // `ensureToggleGestureRecognizer` existed to work around.
    private let balanceHideValuesButton = HideValuesButton(style: .onCard)

    private lazy var headerHideValuesButton: HideValuesButton = {
        let button = HideValuesButton(style: .onCard)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    /// Holds the header eye at the header icons' height (24 pt). The 36 pt button sat in the row
    /// directly and made it 12 pt taller whenever a search or filter moved the eye up there; the
    /// card keeps a fixed height, so "Usado" and "Limite" were squeezed and cut. The button draws
    /// past this slot's top and bottom instead.
    private lazy var headerHideValuesSlot: UIView = {
        let slot = UIView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        slot.isHidden = true
        slot.addSubview(headerHideValuesButton)
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: Metrics.hideValuesButtonSize),
            slot.heightAnchor.constraint(equalToConstant: Metrics.spacing6),
            headerHideValuesButton.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            headerHideValuesButton.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
        ])
        return slot
    }()

    /// Says out loud that the balance is editable.
    ///
    /// The adjustment was reachable only by a half-second press on the number, with nothing on the
    /// card to suggest it existed — so in practice it did not, for anyone who had not been told.
    /// The pencil is the whole point of this control; the menu behind it exists to name what the
    /// adjustment is *for* before the keypad opens, which a straight jump into the modal cannot do.
    private lazy var adjustBalanceButton: UIButton = {
        let button = UIButton(type: .system)
        // iOS's standard edit glyph, at the eye's weight rather than the caption's. A bare `pencil`
        // was unreadable at this size — a stray diagonal mark beside a large number — and
        // `pencil.circle` was worse, reading as a slash in a ring. `gray100` puts it in the same
        // class as the toggle beside it instead of looking like disabled text.
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        button.setImage(
            UIImage(systemName: "square.and.pencil", withConfiguration: config), for: .normal)
        button.tintColor = Colors.textOnColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = "monthCard.adjustBalance.a11y".localized
        button.accessibilityIdentifier = MonthBudgetCard.adjustBalanceIdentifier
        return button
    }()

    private var adjustBalanceButtonWidth: NSLayoutConstraint?

    private lazy var budgetViewToggleButton: UIButton = {
        let button = UIButton(type: .system)
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        button.setImage(UIImage(systemName: "chart.pie.fill", withConfiguration: config), for: .normal)
        button.tintColor = Colors.textOnColor
        button.addTarget(self, action: #selector(toggleBudgetView), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    private let configIcon: UIImageView = {
        let imageView = UIImageView(image: UIImage(named: "settingsIcon"))
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.textOnColor
        imageView.widthAnchor.constraint(equalToConstant: Metrics.spacing6).isActive = true
        imageView.heightAnchor.constraint(equalToConstant: Metrics.spacing6).isActive = true
        imageView.isUserInteractionEnabled = true
        return imageView
    }()
    
    private let separator: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.opaqueWhite
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private let availableBudgetTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.OnDark.secondary
        label.numberOfLines = 1
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()
    
    private lazy var filteredIndicatorContainer: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.spacing = Metrics.spacing2
        stackView.alignment = .center
        stackView.isHidden = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()
    
    private let filteredIndicatorBadge: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.mainMagenta
        view.layer.cornerRadius = 4
        view.translatesAutoresizingMaskIntoConstraints = false
        
        let iconImageView = UIImageView()
        iconImageView.image = UIImage(named: "filter")?.withRenderingMode(.alwaysTemplate)
        iconImageView.tintColor = Colors.textOnColor
        iconImageView.contentMode = .scaleAspectFit
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        
        view.addSubview(iconImageView)
        NSLayoutConstraint.activate([
            iconImageView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconImageView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 12),
            iconImageView.heightAnchor.constraint(equalToConstant: 12),
            view.widthAnchor.constraint(equalToConstant: 20),
            view.heightAnchor.constraint(equalToConstant: 20),
        ])
        
        return view
    }()
    
    private let filteredTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.OnDark.magenta
        label.text = "filter.result.label".localized
        label.numberOfLines = 1
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()
    
    private var availableBudgetValueLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.titleLG.font
        label.textColor = Colors.textOnColor
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }()
    
    // MARK: - Commented out balance toggle button
    /*
     private let balanceToggleIcon: UIImageView = {
     let imageView = UIImageView()
     imageView.image = UIImage(named: "lucide_arrowRightLeft")
     imageView.tintColor = Colors.textOnColor
     imageView.translatesAutoresizingMaskIntoConstraints = false
     return imageView
     }()
     
     private lazy var balanceToggleContainer: UIView = {
     let container = UIView()
     container.backgroundColor = Colors.OnDark.track
     container.translatesAutoresizingMaskIntoConstraints = false
     
     // Aplicar cornerRadius desde o início
     container.layer.cornerRadius = 18
     container.layer.masksToBounds = true
     
     container.addSubview(balanceToggleIcon)
     NSLayoutConstraint.activate([
     balanceToggleIcon.centerXAnchor.constraint(equalTo: container.centerXAnchor),
     balanceToggleIcon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
     balanceToggleIcon.widthAnchor.constraint(equalToConstant: 24),
     balanceToggleIcon.heightAnchor.constraint(equalToConstant: 24),
     
     container.widthAnchor.constraint(equalToConstant: 36),
     container.heightAnchor.constraint(equalToConstant: 36),
     ])
     
     return container
     }()
     */
    
    private let defineBudgetButton = Button(
        variant: .outlined, label: "monthCard.defineBudget".localized)
    
    private let usedBudgetTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.text = "monthCard.usedBudget".localized
        label.textColor = Colors.OnDark.secondary
        return label
    }()
    
    private var usedBudgetValueLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.textOnColor
        label.accessibilityIdentifier = MonthBudgetCard.usedValueIdentifier
        return label
    }()
    
    private let limitBudgetTextLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.text = "monthCard.limitBudget".localized
        label.textColor = Colors.OnDark.secondary
        return label
    }()
    
    private var limitBudgetValueLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.textOnColor
        label.accessibilityIdentifier = MonthBudgetCard.limitValueIdentifier
        return label
    }()
    
    private let infinitySymbol: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "infinity")
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.textOnColor
        return imageView
    }()
    
    private let progressBar: RoundedProgressBar = {
        let progressBar = RoundedProgressBar()
        progressBar.trackTintColor = Colors.OnDark.track
        progressBar.progressTintColor = Colors.OnDark.magenta
        progressBar.cornerRadius = 4.0
        return progressBar
    }()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.insertSublayer(gradientLayer, at: 0)
        onAppearanceChange { [gradientLayer] traits in Colors.applyGradientBlack(to: gradientLayer, traits: traits) }
        applyDarkCardEdge()
        layer.cornerRadius = CornerRadius.extraLarge
        layer.masksToBounds = true
        
        setupView()
        setupAnimatedNumberContainer()
        setupDaySlider()
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleChartModeDidChange(_:)), name: Self.chartModeDidChange,
            object: nil)
        setupGestureRecognizers()
        setupNotificationObserver()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func configure(data: MonthBudgetCardType) {
        let data = allowed(data)
        budgetDate = data.date
        currentMonthData = data
        monthLabel.text = data.month
        monthLabel.applyStyle()
        yearLabel.text = "/ " + DateFormatter.yearFormatter.string(from: data.date)
        
        // The buttons keep their own icons in sync with the store; only their placement depends on
        // this card's data.
        applyToggleVisibility()

        usedBudgetValueLabel.text = money(data.usedValue)

        // Setup day slider only if budget is set
        if showsHeadline(data) {
            setupDaySliderForMonth(data: data)
        } else {
            hideDaySlider()
        }
        
        // Calculate the correct day for this month (same logic as refresh)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let today = Date()
        let monthDate = data.date
        
        let totalDaysInMonth: Int
        if let range = calendar.range(of: .day, in: .month, for: monthDate) {
            totalDaysInMonth = range.count
        } else {
            totalDaysInMonth = 31
        }
        
        let isCurrent = isCurrentMonth()
        let correctDay: Int
        if isCurrent {
            correctDay = calendar.component(.day, from: today)
        } else {
            correctDay = totalDaysInMonth
        }
        
        currentSelectedDay = correctDay
        
        // Set display mode based on month type and day slider state
        // Use isDaySliderVisible directly - don't wait for hasDayIndicators() since
        // indicators are created during layout which happens after configure()
        if isCurrentMonth() {
            if isDaySliderVisible {
                displayMode = .daySpecific(day: correctDay)
            } else {
                displayMode = UserDefaultsManager.getBalanceDisplayMode()
            }
        } else {
            if isDaySliderVisible {
                displayMode = .daySpecific(day: correctDay)
            } else {
                displayMode = .final
            }
        }
        
        updateAvailableBudgetDisplay()
        updateLimitSection(with: data)
        applyChartMode()
    }
    
    private func updateLimitSection(with data: MonthBudgetCardType) {
        guard let budgetLimit = data.budgetLimit, budgetLimit > 0 else {
            limitBudgetValueLabel.isHidden = true
            progressBar.isHidden = true
            infinitySymbol.isHidden = false
            guard memberKind == nil, !showsBalanceWithoutBudget else { return }
            defineBudgetButton.isHidden = false
            availableBudgetValueLabel.isHidden = true
            
            let isPreviousMonth = DateUtils.isPastMonth(date: data.date)
            applyButtonStyle(isPreviousMonth: isPreviousMonth)
            return
        }
        
        limitBudgetValueLabel.text = money(budgetLimit)
        limitBudgetValueLabel.isHidden = false
        infinitySymbol.isHidden = true
        progressBar.isHidden = false
        defineBudgetButton.isHidden = true
        
        let rawFraction = Float(data.usedValue) / Float(budgetLimit)
        let clampedFraction = min(max(rawFraction, 0), 1)

        DispatchQueue.main.async {
            self.progressBar.setProgress(clampedFraction, animated: true)

            // Status-based colors: magenta (under), amber (near), red (over)
            if rawFraction > 1.0 {
                self.progressBar.progressTintColor = Colors.OnDark.red
            } else if rawFraction >= 0.75 {
                self.progressBar.progressTintColor = Colors.OnDark.amber
            } else {
                self.progressBar.progressTintColor = Colors.OnDark.magenta
            }
        }
    }
    
    private func updateAvailableBudgetDisplay() {
        logDebug("updateAvailableBudgetDisplay called with displayMode = \(displayMode)")
        guard let data = currentMonthData else { return }

        if showsHeadline(data) {
            // Budget is set - show budget information
            availableBudgetValueLabel.isHidden = false
            availableBudgetValueWithToggleContainer.isHidden = false
            availableBudgetTextLabelContainer.isHidden = false
            availableBudgetTextLabel.isHidden = isFilterActive
            defineBudgetButton.isHidden = true

            var displayValue: Int
            var textKey: String

            switch displayMode {
            case .final:
                displayValue = data.finalBalance ?? ((data.budgetLimit ?? 0) - data.usedValue)
                // Use day-specific format for final balance (last day of month)
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone.current
                let lastDay = calendar.range(of: .day, in: .month, for: data.date)?.count ?? 31
                textKey = formatBalanceOnDayString(for: lastDay)

            case .current:
                displayValue = data.currentBalance ?? (data.previousBalance ?? 0)
                // Use day-specific format instead of old text key
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone.current
                let today = calendar.component(.day, from: Date())
                textKey = formatBalanceOnDayString(for: today)

            case .daySpecific(let day):
                displayValue = calculateBalanceForDay(day)
                textKey = formatBalanceOnDayString(for: day)
            }

            if let headline = memberHeadline(data) { (displayValue, textKey) = headline }

            // Use animated SwiftUI view for all months
            // The SwiftUI AnimatedNumberLabel cannot render bullets, so the plain label stands in
            // while values are hidden.
            if ValueVisibilityStore.shared.isHidden {
                animatedNumberContainer?.isHidden = true
                availableBudgetValueLabel.isHidden = false
                availableBudgetValueLabel.text = ValueMask.placeholder
            } else {
                animatedNumberContainer?.isHidden = false
                availableBudgetValueLabel.isHidden = true
                setupOrUpdateAnimatedNumber(value: displayValue)
            }

            availableBudgetTextLabel.text = textKey.localized
        } else {
            // No budget defined - hide budget information and show define button
            availableBudgetValueLabel.isHidden = true
            availableBudgetValueWithToggleContainer.isHidden = true
            availableBudgetTextLabelContainer.isHidden = true
            animatedNumberContainer?.isHidden = true
            defineBudgetButton.isHidden = false
        }
    }
    
    private func applyButtonStyle(isPreviousMonth: Bool) {
        if isPreviousMonth {
            defineBudgetButton.variant = .outlinedDisabled
        } else {
            defineBudgetButton.variant = .outlined
        }
    }
    
    private func setupView() {
        translatesAutoresizingMaskIntoConstraints = false
        
        setupMainStackView()
    }
    
    /// Extra space on the right of the header buttons, so they stay clear of a corner camera.
    /// 0 (the default) leaves the header as it always was.
    func setHeaderTrailingInset(_ inset: CGFloat) {
        guard headerHorizontalStackView.directionalLayoutMargins.trailing != inset else { return }
        headerHorizontalStackView.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 0, leading: 0, bottom: 0, trailing: inset)
        headerHorizontalStackView.isLayoutMarginsRelativeArrangement = inset > 0
    }

    private func setupMainStackView() {
        addSubview(mainStackView)
        mainStackView.pinToSuperview(
            with: UIEdgeInsets(
                top: Metrics.spacing6, left: Metrics.spacing6, bottom: Metrics.spacing7,
                right: Metrics.spacing6))
        mainStackView.setCustomSpacing(Metrics.spacing4, after: headerHorizontalStackView)
        mainStackView.setCustomSpacing(Metrics.spacing3, after: separator)
        mainStackView.setCustomSpacing(Metrics.spacing2, after: availableBudgetStackView)

        // Add spacing between header icons
        headerHorizontalStackView.setCustomSpacing(Metrics.spacing2, after: headerHideValuesSlot)
        headerHorizontalStackView.setCustomSpacing(Metrics.spacing3, after: chartToggleButton)
        headerHorizontalStackView.setCustomSpacing(Metrics.spacing3, after: budgetViewToggleButton)
        
        // Set high priority to prevent compression of the main stack view
        mainStackView.setContentHuggingPriority(.required, for: .vertical)
        mainStackView.setContentCompressionResistancePriority(.required, for: .vertical)
        
        setupProgressBar()
    }
    
    private func setupProgressBar() {
        addSubview(progressBar)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            progressBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 8.0),  // Ensure visible height
        ])
    }
    
    private func setupGestureRecognizers() {
        let configTapGesture = UITapGestureRecognizer(
            target: self, action: #selector(handleConfigTapGesture))
        configIcon.addGestureRecognizer(configTapGesture)
        
        defineBudgetButton.addTarget(
            self, action: #selector(defineBudgetButtonTapped), for: .touchUpInside)
        accessibilityIdentifier = CoachMarkTarget.dashboardMonthCard.rawValue
        defineBudgetButton.accessibilityIdentifier = CoachMarkTarget.dashboardDefineBudget.rawValue
        budgetViewToggleButton.accessibilityIdentifier = CoachMarkTarget.dashboardBudgetToggle.rawValue
        for eye in [balanceHideValuesButton, headerHideValuesButton] { eye.accessibilityIdentifier = CoachMarkTarget.dashboardHideValues.rawValue }
        configIcon.accessibilityIdentifier = CoachMarkTarget.dashboardConfig.rawValue
        
        // MARK: - Commented out balance toggle gesture recognizer
        /*
         let toggleBalanceTapGesture = UITapGestureRecognizer(
         target: self, action: #selector(toggleBalanceDisplay))
         balanceToggleContainer.addGestureRecognizer(toggleBalanceTapGesture)
         balanceToggleContainer.isUserInteractionEnabled = true
         */
        
        // No gesture wiring for the eye toggles - `HideValuesButton` is a real UIButton and carries
        // its own target.

        // Kept as an alias for the users who already learned it. The pencil is the discoverable
        // route; this one exists so the gesture they know does not stop working.
        let longPressGesture = UILongPressGestureRecognizer(
            target: self, action: #selector(handleBalanceLongPress(_:)))
        longPressGesture.minimumPressDuration = 0.5
        availableBudgetValueWithToggleContainer.addGestureRecognizer(longPressGesture)

        // The title is the reason this is a menu and not a direct jump: it names what the
        // adjustment reconciles against, at the moment the user is deciding whether to tap it.
        adjustBalanceButton.menu = UIMenu(
            title: "monthCard.balanceMenu.title".localized,
            children: [
                UIAction(
                    title: "monthCard.balanceMenu.adjust".localized,
                    image: UIImage(systemName: "square.and.pencil")
                ) { [weak self] _ in
                    self?.requestBalanceAdjustment()
                }
            ])
    }
    
    private func setupNotificationObserver() {
        visibilityObservation = ValueVisibilityStore.shared.observe { [weak self] _ in
            self?.applyValueVisibility()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCurrencyDidChange),
            name: .currencyDidChange,
            object: nil
        )
    }

    @objc private func handleCurrencyDidChange() {
        // Force refresh the animated number label with the new currency format
        // by recreating the SwiftUI view
        let isHidden = ValueVisibilityStore.shared.isHidden
        logDebug("MonthBudgetCard received currencyDidChange, isValuesHidden: \(isHidden), host exists: \(animatedNumberHost != nil)")
        guard !isHidden, let host = animatedNumberHost else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let currentFont = self.availableBudgetValueLabel.font ?? Fonts.titleLG.font
            let currentColor = self.availableBudgetValueLabel.textColor ?? Colors.textOnColor
            logDebug("MonthBudgetCard updating with currencyCode: \(AppConfig.currencyCode)")
            host.rootView = AnimatedNumberLabel(
                value: self.currentDisplayValue,
                font: currentFont,
                color: currentColor,
                currencyCode: currencyCode ?? AppConfig.currencyCode, foreignCurrency: currencyCode, prefix: amountPrefix
            )
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    private func setupAnimatedNumberContainer() {
        animatedNumberContainer = UIView()
        animatedNumberContainer?.backgroundColor = .clear
        animatedNumberContainer?.translatesAutoresizingMaskIntoConstraints = false
        animatedNumberContainer?.setContentHuggingPriority(.required, for: .horizontal)
        animatedNumberContainer?.setContentCompressionResistancePriority(.required, for: .horizontal)
        
        animatedNumberContainer?.isHidden = true
        
        guard let container = animatedNumberContainer else { return }
        availableBudgetValueWithToggleContainer.addSubview(container)
        
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(
                equalTo: availableBudgetValueLabel.leadingAnchor),
            container.centerYAnchor.constraint(
                equalTo: availableBudgetValueWithToggleContainer.centerYAnchor),
            // Stops at the pencil, not at the eye, so a long balance cannot run underneath it.
            // The pencil collapses to zero width when hidden, which hands the space back.
            container.trailingAnchor.constraint(
                equalTo: adjustBalanceButton.leadingAnchor, constant: -8),
        ])

        // The button is added to this container once, in the container's own initializer, and never
        // moved. Nothing to re-parent, re-constrain, or re-attach a gesture to here.
    }
    
    private func setupDaySlider() {
        daySlider = DaySlider()
        daySlider?.delegate = self
        daySlider?.translatesAutoresizingMaskIntoConstraints = false
        daySlider?.isHidden = true
    }
    
    private func setupOrUpdateAnimatedNumber(value: Int) {
        guard let container = animatedNumberContainer else { return }
        
        currentDisplayValue = value
        let currentFont = availableBudgetValueLabel.font ?? Fonts.titleLG.font
        let currentColor = availableBudgetValueLabel.textColor ?? Colors.textOnColor
        
        if animatedNumberHost == nil {
            let swiftUIView = AnimatedNumberLabel(value: value, font: currentFont, color: currentColor, currencyCode: currencyCode ?? AppConfig.currencyCode, foreignCurrency: currencyCode, prefix: amountPrefix)
            let hostController = UIHostingController(rootView: swiftUIView)
            hostController.view.backgroundColor = .clear
            hostController.view.setContentHuggingPriority(.required, for: .horizontal)
            hostController.view.setContentCompressionResistancePriority(.required, for: .horizontal)
            animatedNumberHost = hostController
            
            container.addSubview(hostController.view)
            hostController.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                hostController.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                hostController.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                hostController.view.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                hostController.view.heightAnchor.constraint(equalTo: container.heightAnchor),
            ])
        } else {
            let swiftUIView = AnimatedNumberLabel(value: value, font: currentFont, color: currentColor, currencyCode: currencyCode ?? AppConfig.currencyCode, foreignCurrency: currencyCode, prefix: amountPrefix)
            animatedNumberHost?.rootView = swiftUIView
        }
    }
    
    private func isCurrentMonth() -> Bool {
        guard let monthDate = currentMonthData?.date else { return false }
        
        // Use user's current timezone for consistency with monthAnchor calculations
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        
        let today = Date()
        let month = calendar.component(.month, from: monthDate)
        let year = calendar.component(.year, from: monthDate)
        let todayMonth = calendar.component(.month, from: today)
        let todayYear = calendar.component(.year, from: today)
        let isCurrent = (month == todayMonth) && (year == todayYear)
        
        return isCurrent
    }
    
    // MARK: - Actions
    
    @objc
    private func handleConfigTapGesture() {
        delegate?.didTapConfigButton()
    }
    
    @objc
    private func defineBudgetButtonTapped() {
        guard let budgetDate else { return }
        delegate?.didTapDefineBudgetButton(budgetDate: budgetDate)
    }

    @objc
    private func handleBalanceLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, showsAdjustBalance, memberKind == nil, ActiveSpace.shared.canAdjustBalance else { return }

        // A press that starts on the pencil belongs to the button: it opens the menu on its own,
        // and without this the same press would also fire the modal behind it.
        let location = gesture.location(in: availableBudgetValueWithToggleContainer)
        guard !adjustBalanceButton.frame.contains(location) else { return }

        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        delegate?.didRequestBalanceAdjustment()
    }

    private func requestBalanceAdjustment() {
        delegate?.didRequestBalanceAdjustment()
    }
    
    @objc
    private func toggleBudgetView() {
        flipDelegate?.didRequestFlip(isShowingBudgetView: !isShowingBudgetView)
    }
    
    /// Wide screens show the budget card beside this one, so there is nothing to flip to.
    /// The open iPhone Duo stretches the card to the screen's bottom so it balances the list beside
    /// it. The header stays at the top and Used/Limit at the bottom, and the daily balance chart takes
    /// the space in between, above the slider (Arthur picked the chart over empty space). Off (the
    /// default) the card is exactly as before.
    func setFillsHeight(_ fills: Bool) {
        guard fills != fillsHeight else { return }
        fillsHeight = fills
        availableBudgetStackView.setContentHuggingPriority(
            fills ? UILayoutPriority(1) : .defaultLow, for: .vertical)
        applyChartMode()
    }

    /// What the collapsed bar shows on a short screen: this card's caption ("Balance on the 28th")
    /// and the number the card shows under it.
    /// While a search or filter is on, the full card shows the filtered rows' sum under the
    /// "filtered total" label, so the folded bar shows the same pair.
    var collapsedSummary: (caption: String, value: Int) {
        if isFilterActive { return (filteredTextLabel.text ?? "", filteredSum) }
        return (availableBudgetTextLabel.text ?? "", currentDisplayValue)
    }

    // MARK: - Daily balance chart

    private var fillsHeight = false
    private static let prefersChartKey = "monthCard.showsDailyChart"
    /// One choice for every month page, kept across launches.
    private var prefersChart: Bool {
        get { UserDefaults.standard.bool(forKey: Self.prefersChartKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.prefersChartKey) }
    }
    private var chartLoadToken = 0

    private lazy var dailyChart: DailyBalanceChartView = {
        let chart = DailyBalanceChartView()
        chart.delegate = self
        chart.isHidden = true
        chart.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
        chart.setContentCompressionResistancePriority(UILayoutPriority(1), for: .vertical)
        return chart
    }()
    /// The slider's own height, so swapping one for the other does not move anything on a phone.
    private lazy var chartCompactHeight = dailyChart.heightAnchor.constraint(equalToConstant: 40)
    private lazy var chartFillHeight = dailyChart.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)

    /// Swaps the day slider for the chart (iPhone, iPad, closed Duo). Hidden on the open Duo, which
    /// shows both, and on a month without a budget, which has no slider.
    private lazy var chartToggleButton: UIButton = {
        let button = UIButton(type: .system)
        button.tintColor = Colors.textOnColor
        button.addTarget(self, action: #selector(chartToggleTapped), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isHidden = true
        return button
    }()

    @objc private func chartToggleTapped() {
        prefersChart.toggle()
        applyChartMode()
        // Every other month page reads the same choice when it next lays out.
        NotificationCenter.default.post(name: Self.chartModeDidChange, object: self)
    }

    static let chartModeDidChange = Notification.Name("MonthBudgetCard.chartModeDidChange")

    @objc private func handleChartModeDidChange(_ note: Notification) {
        guard note.object as? MonthBudgetCard !== self else { return }
        applyChartMode()
    }

    private func applyChartMode() {
        let hasSlider = isDaySliderVisible && daySlider != nil
        let showChart = hasSlider && (fillsHeight || prefersChart)

        chartToggleButton.isHidden = !hasSlider || fillsHeight
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        chartToggleButton.setImage(
            UIImage(
                systemName: prefersChart ? "slider.horizontal.3" : "chart.xyaxis.line",
                withConfiguration: config),
            for: .normal)
        chartToggleButton.accessibilityLabel =
            (prefersChart ? "monthCard.chartToggle.showSlider" : "monthCard.chartToggle.showChart").localized

        if showChart, dailyChart.superview == nil, let slider = daySlider,
           let index = availableBudgetStackView.arrangedSubviews.firstIndex(of: slider) {
            availableBudgetStackView.insertArrangedSubview(dailyChart, at: index)
        }
        dailyChart.isHidden = !showChart
        chartFillHeight.isActive = showChart && fillsHeight
        chartCompactHeight.isActive = showChart && !fillsHeight
        if let slider = daySlider, hasSlider {
            slider.isHidden = showChart && !fillsHeight
        }
        if showChart { loadDailyBalances() }
    }

    /// Reads the month's end-of-day balances and hands them to the chart. Today and the month's last
    /// day take the card's own figures, so the dot sits exactly on the number shown above it.
    private func loadDailyBalances() {
        guard !hidesBalance, let data = currentMonthData else { return }
        chartLoadToken += 1
        let token = chartLoadToken
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let days = calendar.range(of: .day, in: .month, for: data.date)?.count ?? 31
        let isCurrent = isCurrentMonth()
        let today = isCurrent ? calendar.component(.day, from: Date()) : 0
        var balances: [Int]
        if let balanceSource {
            balances = balanceSource.dailyBalances(monthAnchor: data.date.monthAnchor, days: days)
        } else {
            let ledger = ledgerService ?? TransactionLedgerService()
            balances = ledger.dailyBalances(
                monthAnchor: data.date.monthAnchor, previousMonthBalance: data.previousBalance ?? 0,
                days: days)
        }
        guard token == chartLoadToken, !balances.isEmpty else { return }
        if isCurrent, today >= 1, today <= days, let current = data.currentBalance {
            balances[today - 1] = current
        } else if !isCurrent, let final = data.finalBalance {
            balances[days - 1] = final
        }
        dailyChart.isFutureMonth = !isCurrent && data.date > Date()
        dailyChart.configure(balances: balances, today: today, selectedDay: currentSelectedDay)
    }

    func setFlipControlHidden(_ hidden: Bool) {
        budgetViewToggleButton.isHidden = hidden
    }

    func setShowingBudgetView(_ showing: Bool) {
        isShowingBudgetView = showing
        let imageName = showing ? "creditcard.fill" : "chart.pie.fill"
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        budgetViewToggleButton.setImage(UIImage(systemName: imageName, withConfiguration: config), for: .normal)
    }
    
    // MARK: - Commented out balance toggle method
    /*
     @objc
     private func toggleBalanceDisplay() {
     switch displayMode {
     case .final:
     displayMode = .current
     case .current:
     displayMode = .final
     case .daySpecific(let day):
     // If in day-specific mode, toggle back to current
     displayMode = .current
     }
     
     // Only save to UserDefaults if it's a standard mode (not day-specific)
     switch displayMode {
     case .final, .current:
     UserDefaultsManager.setBalanceDisplayMode(displayMode)
     case .daySpecific:
     // Don't save day-specific mode to UserDefaults
     break
     }
     
     updateAvailableBudgetDisplay()
     }
     */
    
    /// The amount in this card's currency, or the mask while values are hidden.
    private func money(_ value: Int) -> String {
        guard let currencyCode else { return value.maskedCurrencyString() }
        return ValueMask.isActive ? ValueMask.placeholder : amountPrefix + WalletText.money(value, currencyCode)
    }

    // MARK: - Value Visibility

    /// Which of the two eye buttons is on screen.
    ///
    /// Derived rather than assigned. The old code set `isHidden` imperatively from four places, and
    /// the branch in `updateFilteredState` that hid the balance-row toggle while a filter was
    /// active had no counterpart to show it again — so once you filtered a month, the eye button
    /// stayed gone until the card was reconfigured by a month swipe. A single predicate cannot
    /// forget its else-branch.
    private func applyToggleVisibility() {
        let hasBudget = showsHeadline(currentMonthData)
        // Filtering replaces the balance with a filtered sum, and there is nowhere sensible to put
        // the toggle beside it — so it moves to the header rather than disappearing.
        let showsBalanceToggle = hasBudget && !isFilterActive
        balanceHideValuesButton.isHidden = !showsBalanceToggle
        headerHideValuesSlot.isHidden = showsBalanceToggle
        headerHideValuesButton.isHidden = showsBalanceToggle

        applyAdjustAffordanceVisibility()
    }

    /// Shows the pencil only where adjusting means something.
    ///
    /// Without a budget there is no balance row to hang it off; while a filter is active the row
    /// shows a filtered sum rather than a balance, and reconciling against that figure would write
    /// a nonsense offset.
    private func applyAdjustAffordanceVisibility() {
        let hasBudget = showsHeadline(currentMonthData)
        // In a group only the owner adjusts the balance.
        let shows = hasBudget && !isFilterActive && showsAdjustBalance && memberKind == nil && ActiveSpace.shared.canAdjustBalance

        adjustBalanceButton.isHidden = !shows
        adjustBalanceButtonWidth?.constant = shows ? Metrics.hideValuesButtonSize : 0
    }

    /// Re-renders every masked label on this card from the current data.
    ///
    /// Guarded on `currentMonthData` instead of force-unwrapping it: the two `currentMonthData!`
    /// sites this replaces crashed if the eye was tapped before `configure(data:)` ran.
    private func applyValueVisibility() {
        applyToggleVisibility()

        guard let data = currentMonthData else { return }

        usedBudgetValueLabel.text = money(data.usedValue)
        updateLimitSection(with: data)
        updateAvailableBudgetDisplayWithVisibility()
    }


    // MARK: - Filter State
    
    /// Updates the card to show filtered transaction sum
    /// - Parameters:
    ///   - isActive: Whether filters are currently active
    ///   - sum: The sum of filtered transactions (in cents)
    ///   - isSearch: The sum is of a search in every month, which adds up only the rows until today
    func updateFilteredState(isActive: Bool, sum: Int, isSearch: Bool = false) {
        filteredTextLabel.text = (isSearch ? "search.total" : "filter.result.label").localized
        isFilterActive = isActive
        filteredSum = sum

        // Both branches, unconditionally. The version this replaced hid the balance-row toggle in
        // the `isActive` branch only, leaving the eye button gone after a filter was cleared.
        applyToggleVisibility()

        if isActive {
            // Show container and filtered indicator, hide normal label
            availableBudgetTextLabelContainer.isHidden = false
            availableBudgetTextLabel.isHidden = true
            filteredIndicatorContainer.isHidden = false
            availableBudgetValueWithToggleContainer.isHidden = false
            
            // Update the value to show filtered sum
            if ValueVisibilityStore.shared.isHidden {
                availableBudgetValueLabel.text = ValueMask.placeholder
                availableBudgetValueLabel.isHidden = false
                animatedNumberContainer?.isHidden = true
            } else {
                setupOrUpdateAnimatedNumber(value: sum)
                animatedNumberContainer?.isHidden = false
                availableBudgetValueLabel.isHidden = true
            }
        } else {
            // Restore normal display
            filteredIndicatorContainer.isHidden = true

            // Restore normal budget display (this handles container visibility based on budget state)
            updateAvailableBudgetDisplay()
        }
    }
    
    /// Clears the filter state and restores normal display
    func clearFilteredState() {
        // Only update if filter was actually active to avoid redundant recalculations
        guard isFilterActive else { return }
        updateFilteredState(isActive: false, sum: 0)
    }
    
    private func updateAvailableBudgetDisplayWithVisibility() {
        guard let data = currentMonthData else { return }

        if showsHeadline(data) {
            // Budget is set - show budget information
            availableBudgetValueLabel.isHidden = false
            availableBudgetValueWithToggleContainer.isHidden = false
            availableBudgetTextLabelContainer.isHidden = false
            availableBudgetTextLabel.isHidden = isFilterActive
            defineBudgetButton.isHidden = true
            
            var displayValue: Int
            var textKey: String
            
            switch displayMode {
            case .final:
                displayValue = data.finalBalance ?? ((data.budgetLimit ?? 0) - data.usedValue)
                // Use day-specific format for final balance (last day of month)
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone.current
                let lastDay = calendar.range(of: .day, in: .month, for: data.date)?.count ?? 31
                textKey = formatBalanceOnDayString(for: lastDay)
                
            case .current:
                displayValue = data.currentBalance ?? (data.previousBalance ?? 0)
                // Use day-specific format instead of old text key
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone.current
                let today = calendar.component(.day, from: Date())
                textKey = formatBalanceOnDayString(for: today)
                
            case .daySpecific(let day):
                displayValue = calculateBalanceForDay(day)
                textKey = formatBalanceOnDayString(for: day)
            }
            
            if let headline = memberHeadline(data) { (displayValue, textKey) = headline }
            availableBudgetTextLabel.text = textKey.localized

            // Use animated SwiftUI view for all months
            // The SwiftUI AnimatedNumberLabel cannot render bullets, so the plain label stands in
            // while values are hidden.
            if ValueVisibilityStore.shared.isHidden {
                animatedNumberContainer?.isHidden = true
                availableBudgetValueLabel.isHidden = false
                availableBudgetValueLabel.text = ValueMask.placeholder
            } else {
                animatedNumberContainer?.isHidden = false
                availableBudgetValueLabel.isHidden = true
                setupOrUpdateAnimatedNumber(value: displayValue)
            }
        } else {
            // No budget defined - hide budget information and show define button
            availableBudgetValueLabel.isHidden = true
            availableBudgetValueWithToggleContainer.isHidden = true
            availableBudgetTextLabelContainer.isHidden = true
            animatedNumberContainer?.isHidden = true
            defineBudgetButton.isHidden = false
        }
    }
    
    /// The number and caption of a family member's card that shows no balance.
    private func memberHeadline(_ data: MonthBudgetCardType) -> (value: Int, textKey: String)? {
        let left = (data.budgetLimit ?? 0) - data.usedValue
        switch memberKind {
        case nil, .balance: return nil
        case .ownLimit: return (left, left < 0 ? "family.card.over" : "family.card.left")
        case .groupLimit: return (left, left < 0 ? "family.card.groupOver" : "family.card.groupLeft")
        case .spent: return (data.usedValue, "family.card.spent")
        }
    }

    private func formatBalanceOnDayString(for day: Int) -> String {
        // Day formatting lives in Int.localizedDayOfMonth so the allocations face's
        // "By Aug 31" caption resolves the same day this label does.
        return String(format: "monthCard.balanceOnDay".localized, day.localizedDayOfMonth)
            + (captionNote.map { " · " + $0 } ?? "")
    }

    private func setupDaySliderForMonth(data: MonthBudgetCardType) {
        guard let slider = daySlider else { return }
        guard !hidesBalance else {
            hideDaySlider()
            return
        }
        
        // Calculate current day and total days in month
        // Use the exact same calendar configuration as TransactionLedgerService
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let today = Date()
        let monthDate = data.date
        
        // Calculate total days in month using the correct method
        let totalDaysInMonth: Int
        if let range = calendar.range(of: .day, in: .month, for: monthDate) {
            totalDaysInMonth = range.count
        } else {
            totalDaysInMonth = 31  // fallback
        }
        
        // Calculate the actual current day of the month (for current month only)
        let currentMonthDay: Int = isCurrentMonth() ? calendar.component(.day, from: today) : 0
        
        // Determine the current day for this month (selected day)
        let currentDay: Int
        let isCurrent = isCurrentMonth()
        if isCurrent {
            // For current month, use today's day
            currentDay = calendar.component(.day, from: today)
        } else {
            // For all other months (past and future), default to the last day
            currentDay = totalDaysInMonth
        }
        
        // Add slider to the stack view if not already added
        if !isDaySliderVisible {
            availableBudgetStackView.addArrangedSubview(slider)
            isDaySliderVisible = true
            
            // Set up constraints
            NSLayoutConstraint.activate([
                slider.heightAnchor.constraint(equalToConstant: 40),
                slider.leadingAnchor.constraint(equalTo: availableBudgetStackView.leadingAnchor),
                slider.trailingAnchor.constraint(equalTo: availableBudgetStackView.trailingAnchor),
            ])
        }
        
        // Configure the slider
        slider.configure(
            currentDay: currentDay, totalDaysInMonth: totalDaysInMonth, currentMonthDay: currentMonthDay)
        slider.isHidden = false
        currentSelectedDay = currentDay
    }
    
    // MARK: - Public Methods
    
    /// Recalculates the current day for the day slider when dashboard appears in foreground
    /// Returns true if a refresh was needed, false if slider was already on current day
    @discardableResult
    func recalculateCurrentDay(animated: Bool = false) -> Bool {
        logDebug("recalculateCurrentDay called with animated: \(animated)")
        guard let data = currentMonthData, isCurrentMonth() else {
            logDebug("recalculateCurrentDay: No data or not current month")
            return false
        }
        
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let today = Date()
        let monthDate = data.date
        let totalDaysInMonth = calendar.range(of: .day, in: .month, for: monthDate)?.count ?? 31
        
        // Calculate the actual current day of the month
        let currentMonthDay = calendar.component(.day, from: today)
        
        // For current month, use today's day
        let currentDay = currentMonthDay
        
        // Check if slider is already on current day - if so, no refresh needed
        if currentSelectedDay == currentDay && isDaySliderVisible {
            return false
        }
        
        // Update the slider if it's visible
        if let slider = daySlider, isDaySliderVisible {
            // Check if we need to animate - always animate if explicitly requested
            let shouldAnimate = animated
            let dayChanged = currentSelectedDay != currentDay
            
            // Check if day indicators are already set up
            if slider.hasDayIndicators() {
                // Day indicators already exist, just update the current day without reconfiguring
                currentSelectedDay = currentDay
                
                // Update the display mode to show the correct balance for the new day
                displayMode = .daySpecific(day: currentDay)
                
                // If we need to animate, animate to the new day
                if shouldAnimate {
                    if dayChanged {
                        slider.setDay(currentDay, animated: true)
                    } else {
                        // Day hasn't changed, but we want to show refresh animation
                        slider.animateForegroundRefresh()
                    }
                }
            } else {
                // Day indicators not set up, use configure to set them up
                slider.configure(
                    currentDay: currentDay,
                    totalDaysInMonth: totalDaysInMonth,
                    currentMonthDay: currentMonthDay
                )
                currentSelectedDay = currentDay
                
                // Update the display mode to show the correct balance for the new day
                displayMode = .daySpecific(day: currentDay)
            }
        }
        
        return true  // Refresh was needed
    }
    
    private func hideDaySlider() {
        guard let slider = daySlider, isDaySliderVisible else {
            return
        }
        
        slider.isHidden = true
        availableBudgetStackView.removeArrangedSubview(slider)
        slider.removeFromSuperview()
        isDaySliderVisible = false
    }
    
    /// Resets the card state for cell reuse to ensure consistent layout
    func resetForReuse() {
        // Force remove day slider from stack view regardless of isDaySliderVisible flag
        // This handles edge cases where the flag might be out of sync with view hierarchy
        if let slider = daySlider {
            if availableBudgetStackView.arrangedSubviews.contains(slider) {
                availableBudgetStackView.removeArrangedSubview(slider)
            }
            slider.removeFromSuperview()
            slider.isHidden = true
        }
        isDaySliderVisible = false
        
        // Remove all views from stack and re-add in correct order
        // This ensures clean state with no residual spacing issues
        availableBudgetStackView.arrangedSubviews.forEach { view in
            availableBudgetStackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        
        // Re-add views in correct order
        availableBudgetStackView.addArrangedSubview(availableBudgetTextLabelContainer)
        availableBudgetStackView.addArrangedSubview(availableBudgetValueWithToggleContainer)
        availableBudgetStackView.addArrangedSubview(defineBudgetButton)
        
        // Reset visibility to default (no budget) state
        availableBudgetTextLabelContainer.isHidden = true
        availableBudgetValueWithToggleContainer.isHidden = true
        defineBudgetButton.isHidden = false
        filteredIndicatorContainer.isHidden = true
        animatedNumberContainer?.isHidden = true
        
        // Reset filter state
        isFilterActive = false
        filteredSum = 0
        
        // Force complete layout invalidation
        availableBudgetStackView.setNeedsLayout()
        availableBudgetStackView.layoutIfNeeded()
        setNeedsLayout()
        layoutIfNeeded()
    }
    
    private func calculateBalanceForDay(_ day: Int) -> Int {
        guard !hidesBalance, let data = currentMonthData else {
            return 0
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current

        if isCurrentMonth() {
            let today = calendar.component(.day, from: Date())
            if day == today, let currentBalance = data.currentBalance {
                return currentBalance
            }
        } else {
            if let range = calendar.range(of: .day, in: .month, for: data.date),
               day >= range.count,
               let finalBalance = data.finalBalance {
                return finalBalance
            }
        }

        if let balanceSource {
            return balanceSource.balance(day: day, monthAnchor: data.date.monthAnchor)
        }
        let ledgerService = self.ledgerService ?? TransactionLedgerService()
        let monthAnchor = data.date.monthAnchor
        let previousBalance = data.previousBalance ?? 0

        return ledgerService.calculateBalanceForDay(
            day: day, monthAnchor: monthAnchor, previousMonthBalance: previousBalance)
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
        
        // MARK: - Commented out balance toggle layout updates
        /*
         // Garantir que o botão de toggle seja sempre redondo
         // Usar valor fixo baseado na constraint de largura (36)
         balanceToggleContainer.layer.cornerRadius = 18
         balanceToggleContainer.layer.masksToBounds = true
         */
    }
    
    // MARK: - Enhanced Refresh with Animation
    
    /// Refreshes the card data with smooth animations
    func refresh(with data: MonthBudgetCardType) {
        let data = allowed(data)
        logDebug("refresh called with budgetLimit: \(data.budgetLimit ?? 0)")
        currentMonthData = data
        budgetDate = data.date
        
        // Animate text changes
        UIView.transition(with: monthLabel, duration: 0.3, options: .transitionCrossDissolve) {
            self.monthLabel.text = data.month
            self.monthLabel.applyStyle()
        }
        
        UIView.transition(with: yearLabel, duration: 0.3, options: .transitionCrossDissolve) {
            self.yearLabel.text = "/ " + DateFormatter.yearFormatter.string(from: data.date)
        }
        
        UIView.transition(with: usedBudgetValueLabel, duration: 0.3, options: .transitionCrossDissolve)
        {
            self.usedBudgetValueLabel.text = money(data.usedValue)
        }
        
        // Store the current display mode before any changes
        let previousDisplayMode = displayMode
        
        // Update toggle positioning based on budget status
        applyToggleVisibility()

        // Setup day slider only if budget is set
        if showsHeadline(data) {
            
            // Check if day slider exists and is configured (not just visible in view hierarchy)
            if let slider = daySlider, slider.superview != nil {
                
                // Always reconfigure the slider to ensure correct day indicator and day count
                // This is important for all months to ensure correct state
                setupDaySliderForMonth(data: data)
            } else {
                setupDaySliderForMonth(data: data)
            }
        } else {
            hideDaySlider()
        }
        
        // Calculate the correct day for this month
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let today = Date()
        let monthDate = data.date
        
        // Calculate total days in month
        let totalDaysInMonth: Int
        if let range = calendar.range(of: .day, in: .month, for: monthDate) {
            totalDaysInMonth = range.count
        } else {
            totalDaysInMonth = 31  // fallback
        }
        
        // Calculate the correct day for this month
        let isCurrent = isCurrentMonth()
        let correctDay: Int
        if isCurrent {
            correctDay = calendar.component(.day, from: today)
        } else {
            correctDay = totalDaysInMonth
        }
        
        // Update currentSelectedDay to match the correct day for this month
        currentSelectedDay = correctDay
        
        // Set display mode based on month type and day slider state
        // Use isDaySliderVisible directly - don't wait for hasDayIndicators() since
        // indicators are created during layout which happens after configure/refresh
        if isCurrentMonth() {
            // For current month, use day-specific mode if day slider is visible
            if isDaySliderVisible {
                // Set to day-specific mode with the correct day for this month
                displayMode = .daySpecific(day: correctDay)
            } else {
                let newMode = UserDefaultsManager.getBalanceDisplayMode()
                displayMode = newMode
            }
        } else {
            // For non-current months, use day-specific mode if day slider is visible
            if isDaySliderVisible {
                // Set to day-specific mode with the correct day for this month
                displayMode = .daySpecific(day: correctDay)
            } else {
                displayMode = .final
            }
        }
        
        // Update available budget display first
        updateAvailableBudgetDisplay()
        
        // Animate balance update with enhanced effect
        animateAvailableBudgetUpdate()
        updateLimitSection(with: data)
        applyChartMode()
    }
    
    private func animateAvailableBudgetUpdate() {
        guard let data = currentMonthData else { return }
        
        var targetValue: Int
        switch displayMode {
        case .final:
            targetValue = data.finalBalance ?? 0
        case .current:
            targetValue = data.currentBalance ?? 0
        case .daySpecific(let day):
            targetValue = calculateBalanceForDay(day)
        }
        if let headline = memberHeadline(data) { targetValue = headline.value }
        
        // Add a subtle scale animation to draw attention to the changing value
        UIView.animate(
            withDuration: 0.2,
            animations: {
                if let container = self.animatedNumberContainer {
                    container.transform = CGAffineTransform(scaleX: 1.05, y: 1.05)
                }
            }
        ) { _ in
            // Update only the animated value without overriding the text label. A filter that
            // came on meanwhile owns the number: the balance must not replace its sum.
            if !self.isFilterActive { self.updateAnimatedValue(targetValue) }
            
            // Scale back to normal
            UIView.animate(withDuration: 0.2) {
                if let container = self.animatedNumberContainer {
                    container.transform = .identity
                }
            }
        }
    }
    
    private func updateAnimatedValue(_ value: Int) {
        currentDisplayValue = value
        
        // Update the text label based on current display mode
        var textKey: String
        switch displayMode {
        case .final:
            // Use day-specific format for final balance (last day of month)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone.current
            let monthDate = currentMonthData?.date ?? Date()
            let lastDay = calendar.range(of: .day, in: .month, for: monthDate)?.count ?? 31
            textKey = formatBalanceOnDayString(for: lastDay)
        case .current:
            // Use day-specific format for current balance (today)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone.current
            let today = calendar.component(.day, from: Date())
            textKey = formatBalanceOnDayString(for: today)
        case .daySpecific(let day):
            textKey = formatBalanceOnDayString(for: day)
        }
        
        // Check if budget is set for this specific cell before showing labels
        guard let data = currentMonthData, showsHeadline(data) else {
            availableBudgetTextLabelContainer.isHidden = true
            availableBudgetValueLabel.isHidden = true
            availableBudgetValueWithToggleContainer.isHidden = true
            animatedNumberContainer?.isHidden = true
            return
        }
        if let headline = memberHeadline(data) { textKey = headline.textKey }
        availableBudgetTextLabel.text = textKey.localized
        
        // Update only the animated SwiftUI view without touching the text label
        if ValueVisibilityStore.shared.isHidden {
            // If values are hidden, show the regular label with hidden text
            animatedNumberContainer?.isHidden = true
            availableBudgetValueLabel.isHidden = false
            availableBudgetValueLabel.text = ValueMask.placeholder
        } else {
            // If values are visible, show the animated view for all months
            animatedNumberContainer?.isHidden = false
            availableBudgetValueLabel.isHidden = true
            
            if let host = animatedNumberHost {
                let currentFont = availableBudgetValueLabel.font ?? Fonts.titleLG.font
                let currentColor = availableBudgetValueLabel.textColor ?? Colors.textOnColor

                host.rootView = AnimatedNumberLabel(
                    value: value,
                    font: currentFont,
                    color: currentColor,
                    currencyCode: currencyCode ?? AppConfig.currencyCode, foreignCurrency: currencyCode, prefix: amountPrefix
                )
            }
        }
    }
}

// MARK: - DaySliderDelegate
extension MonthBudgetCard: DaySliderDelegate {
    func daySlider(_ slider: DaySlider, didSelectDay day: Int) {
        currentSelectedDay = day
        dailyChart.setSelectedDay(day)
        displayMode = .daySpecific(day: day)
        // Always update on final selection to ensure correct state
        updateAvailableBudgetDisplay()
        CoachMarkCenter.shared.post(.dashboardDayChanged)
    }
    
    func daySlider(_ slider: DaySlider, didReachCurrentDay day: Int) {
        // Optional: Add any special handling when reaching current day
        // For example, could show a brief animation or change color
    }
    
    func daySlider(_ slider: DaySlider, didChangeDay day: Int) {
        // Real-time updates during sliding with throttling
        currentSelectedDay = day
        dailyChart.setSelectedDay(day)
        displayMode = .daySpecific(day: day)
        
        // Throttle updates to improve performance
        let currentTime = CACurrentMediaTime()
        if currentTime - lastUpdateTime > 0.05 {  // Update at most 20 times per second
            lastUpdateTime = currentTime
            updateAvailableBudgetDisplay()
        }
    }
}

// MARK: - DailyBalanceChartViewDelegate
extension MonthBudgetCard: DailyBalanceChartViewDelegate {
    func dailyBalanceChart(_ chart: DailyBalanceChartView, didChangeDay day: Int) {
        currentSelectedDay = day
        displayMode = .daySpecific(day: day)
        daySlider?.setDay(day, animated: false)
        updateAvailableBudgetDisplay()
    }

    func dailyBalanceChart(_ chart: DailyBalanceChartView, didSelectDay day: Int) {
        currentSelectedDay = day
        displayMode = .daySpecific(day: day)
        daySlider?.setDay(day, animated: true)
        updateAvailableBudgetDisplay()
        CoachMarkCenter.shared.post(.dashboardDayChanged)
    }
}
