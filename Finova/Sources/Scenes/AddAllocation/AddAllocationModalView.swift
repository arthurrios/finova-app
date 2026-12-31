//
//  AddAllocationModalView.swift
//  Finova
//
//  Created by Arthur Rios on 02/02/26.
//

import UIKit

protocol AddAllocationModalViewDelegate: AnyObject {
    func didTapClose()
    /// - Parameters:
    ///   - pattern: how it repeats, `amount` then being per time. Nil: this month only.
    ///   - start: the first day the repeat counts from.
    func didTapSave(category: TransactionCategory, amount: Int, pattern: RepeatPattern?, start: DayNumber)
    func didRequestRepeatOptions(
        pattern: RepeatPattern, start: DayNumber, completion: @escaping (RepeatPattern, DayNumber) -> Void)
    func handleError(title: String, message: String)
}

final class AddAllocationModalView: UIView {

    weak var delegate: AddAllocationModalViewDelegate?

    private var availableCategories: [TransactionCategory] = []
    private var isEditMode = false
    private var editingAllocation: BudgetAllocation?

    // MARK: - UI Components

    private lazy var contentStackView: UIStackView = {
        let sv = UIStackView(
            axis: .vertical, spacing: Metrics.spacing7, distribution: .fill,
            arrangedSubviews: [
                headerStackView, inputStackView, recurringSectionStackView, separator, saveButton
            ])
        sv.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing10, leading: Metrics.spacing8, bottom: Metrics.spacing4,
            trailing: Metrics.spacing8)
        sv.isLayoutMarginsRelativeArrangement = true
        sv.setContentHuggingPriority(UILayoutPriority(251), for: .vertical)
        sv.setContentCompressionResistancePriority(UILayoutPriority(751), for: .vertical)
        return sv
    }()

    private lazy var headerStackView = UIStackView(
        axis: .horizontal, alignment: .center, arrangedSubviews: [headerTitleLabel, closeIconButton])

    private lazy var inputStackView = UIStackView(
        axis: .vertical, spacing: Metrics.spacing3,
        arrangedSubviews: [categoryPickerView, amountTextField])

    // Section container for recurring option with label
    private let recurringSectionStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = Metrics.spacing3
        stack.setContentHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        return stack
    }()

    private let recurringSectionLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.text = "allocation.add.recurring.section".localized
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()

    private let recurringOptionStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .equalSpacing
        return stack
    }()

    private let headerTitleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleXS
        label.textColor = Colors.gray700
        label.text = "allocation.add.title".localized
        label.applyStyle()
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let closeIconButton: UIButton = {
        let button = UIButton(type: .custom)
        button.setImage(UIImage(named: "x"), for: .normal)
        button.tintColor = Colors.gray500
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 20),
            button.heightAnchor.constraint(equalToConstant: 20)
        ])
        button.accessibilityLabel = "allocation.add.close".localized
        return button
    }()

    private(set) lazy var categoryPickerView: Input = {
        let input = Input(
            type: .picker(values: []),
            placeholder: "allocation.add.category.placeholder".localized,
            icon: UIImage(named: "tag"),
            iconPosition: .left
        )
        return input
    }()

    private lazy var categoryDisplayView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray200
        view.layer.cornerRadius = CornerRadius.medium
        view.layer.borderWidth = 1
        view.dynamicBorderColor = Colors.gray300
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var categoryDisplayStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = Metrics.spacing3
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var categoryDisplayIcon: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.gray500
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private lazy var categoryDisplayLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        return label
    }()

    private let amountTextField = Input(type: .currency, placeholder: .zeroAmountPlaceholder())

    private let recurringLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        label.text = "allocation.repeat.toggle".localized
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()

    private let recurringSwitch: UISwitch = {
        let toggle = UISwitch()
        toggle.onTintColor = Colors.mainMagenta
        toggle.isOn = false
        return toggle
    }()

    // MARK: - Repeat
    //
    // Hidden until Repeat is switched on, so an allocation for one month stays as short as it was.
    // The same options as a repeating transaction (`RepeatOptionsViewController`).

    /// Every month: what the switch turns on.
    private(set) var pattern = RepeatPattern(days: [.day(1)])
    /// The first day the repeat counts from: day 1 of the month, or the first day of a weekly repeat.
    private(set) var start: DayNumber = AllocationRepeat.firstDay(ofMonth: Date().monthAnchor)

    /// The month this allocation is made in.
    private var baseMonthAnchor: Int = Date().monthAnchor
    private var currencyCode: String?

    private lazy var repeatButton: RepeatButton = {
        let button = RepeatButton(identifier: "addAllocation.repeat")
        button.isHidden = true
        button.heightAnchor.constraint(equalToConstant: Metrics.inputHeight).isActive = true
        button.addTarget(self, action: #selector(repeatTapped), for: .touchUpInside)
        return button
    }()

    /// "5 × $20 = $100 in January 2027", or the first month when it is not this one.
    private let repeatInfoLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.isHidden = true
        return label
    }()

    /// A wallet's allocation: the amount types in the wallet's currency.
    func setWalletCurrency(_ code: String) {
        amountTextField.setCurrency(code)
        currencyCode = code
    }

    /// Sets the month the allocation is made in.
    func setBaseMonth(_ anchor: Int) {
        baseMonthAnchor = anchor
        start = AllocationRepeat.firstDay(ofMonth: anchor)
        updateRepeat()
    }

    let separator: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray300
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let saveButton = Button(label: "allocation.add.save".localized)

    // MARK: - Initialization

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        backgroundColor = Colors.sheetSurface; applyDarkCardEdge()
        layer.cornerRadius = CornerRadius.bottomSheet

        // Build category display view for edit mode
        categoryDisplayView.addSubview(categoryDisplayStackView)
        categoryDisplayStackView.addArrangedSubview(categoryDisplayIcon)
        categoryDisplayStackView.addArrangedSubview(categoryDisplayLabel)

        NSLayoutConstraint.activate([
            // Match the height of Input component
            categoryDisplayView.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),

            // Center the content vertically
            categoryDisplayStackView.centerYAnchor.constraint(equalTo: categoryDisplayView.centerYAnchor),
            categoryDisplayStackView.leadingAnchor.constraint(
                equalTo: categoryDisplayView.leadingAnchor, constant: Metrics.spacing4),
            categoryDisplayStackView.trailingAnchor.constraint(
                lessThanOrEqualTo: categoryDisplayView.trailingAnchor, constant: -Metrics.spacing4),
            categoryDisplayIcon.widthAnchor.constraint(equalToConstant: 20),
            categoryDisplayIcon.heightAnchor.constraint(equalToConstant: 20)
        ])

        // Build recurring option stack (label + switch)
        recurringOptionStackView.addArrangedSubview(recurringLabel)
        recurringOptionStackView.addArrangedSubview(recurringSwitch)

        // Build recurring section stack (section label + switch row + repeat options)
        recurringSectionStackView.addArrangedSubview(recurringSectionLabel)
        recurringSectionStackView.addArrangedSubview(recurringOptionStackView)
        recurringSectionStackView.addArrangedSubview(repeatButton)
        recurringSectionStackView.addArrangedSubview(repeatInfoLabel)

        categoryPickerView.reportCoachMarkFill(as: .allocationCategory)
        amountTextField.reportCoachMarkFill(as: .allocationAmount)
        recurringSectionStackView.accessibilityIdentifier = CoachMarkTarget.allocationRecurring.rawValue
        saveButton.accessibilityIdentifier = CoachMarkTarget.allocationSave.rawValue
        recurringSwitch.addTarget(self, action: #selector(recurringSwitchChanged), for: .valueChanged)
        amountTextField.textField.addTarget(self, action: #selector(amountChanged), for: .editingChanged)
        updateRepeat()

        addSubview(contentStackView)
        addSubview(categoryDisplayView)
        closeIconButton.addTarget(self, action: #selector(didTapClose), for: .touchUpInside)
        saveButton.addTarget(self, action: #selector(didTapSaveAllocation), for: .touchUpInside)

        // Add Done button toolbar to amount input
        amountTextField.addDoneButtonToolbar()

        // Add extra spacing after recurring section before separator
        contentStackView.setCustomSpacing(Metrics.spacing10, after: recurringSectionStackView)

        setupConstraints()
    }

    private func setupConstraints() {
        contentStackView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            contentStackView.topAnchor.constraint(equalTo: topAnchor),
            contentStackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentStackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentStackView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    // MARK: - Configuration

    func configure(availableCategories: [TransactionCategory], preselectedCategory: TransactionCategory? = nil) {
        self.availableCategories = availableCategories
        // The category sheet: own categories first, "New category…" at the top. A category made
        // there has no allocation yet, so it joins the available list.
        categoryPickerView.useCategorySheet { [weak self] in self?.availableCategories ?? [] }
        categoryPickerView.onCategoryCreated = { [weak self] category in
            guard let self, !self.availableCategories.contains(category) else { return }
            self.availableCategories.append(category)
        }

        if let preselected = preselectedCategory, availableCategories.contains(preselected) {
            categoryPickerView.selectCategory(preselected)
        }
    }

    /// A new allocation filled in from a transaction.
    func fill(from draft: AllocationDraft) {
        amountTextField.setCentsValue(draft.amount)
        recurringSwitch.isOn = true
        pattern = draft.pattern
        start = draft.start
        updateRepeat()
    }

    /// - Parameter isRecurring: it repeats, with a rule or as a plain monthly series.
    func configureForEdit(allocation: BudgetAllocation, isRecurring: Bool) {
        isEditMode = true
        editingAllocation = allocation

        // Update title
        headerTitleLabel.text = "allocation.edit.title".localized
        headerTitleLabel.applyStyle()

        // Update save button
        saveButton.setTitle("allocation.edit.save".localized, for: .normal)

        // Replace category picker with category display in the stack
        // First remove picker from stack and insert display view in its place
        if let pickerIndex = inputStackView.arrangedSubviews.firstIndex(of: categoryPickerView) {
            inputStackView.removeArrangedSubview(categoryPickerView)
            categoryPickerView.removeFromSuperview()
            inputStackView.insertArrangedSubview(categoryDisplayView, at: pickerIndex)
        }

        categoryDisplayView.isHidden = false
        categoryDisplayIcon.image = CategoryIconImage.image(allocation.category.iconName)
        categoryDisplayLabel.text = allocation.category.displayName

        // Pre-fill amount
        amountTextField.setCentsValue(allocation.amountPerTime)

        // Set recurring switch (disabled in edit mode)
        recurringSwitch.isOn = isRecurring
        recurringSwitch.isEnabled = false
        recurringLabel.textColor = Colors.gray500
        if let rule = allocation.repeatRule {
            pattern = rule.pattern
            start = AllocationRepeat.start(editing: rule, inMonth: allocation.monthDate) ?? start
        }
        updateRepeat()
    }

    // MARK: - Actions

    @objc private func didTapClose() {
        delegate?.didTapClose()
    }

    // MARK: - Repeat

    @objc private func recurringSwitchChanged() {
        UIView.animate(withDuration: 0.2) {
            self.updateRepeat()
            self.layoutIfNeeded()
        }
    }

    @objc private func amountChanged() { updateRepeat() }

    @objc private func repeatTapped() {
        delegate?.didRequestRepeatOptions(pattern: pattern, start: start) { [weak self] pattern, start in
            guard let self else { return }
            // Other days of the month may come before the day a transaction started on.
            let moved = pattern != self.pattern && pattern.unit == .month
            self.pattern = pattern
            self.start = moved ? start / 100 * 100 + 1 : start
            self.updateRepeat()
        }
    }

    private func updateRepeat() {
        let on = recurringSwitch.isOn
        let info = on ? repeatInfo() : nil
        // A stack view counts a second "hidden" on an arranged view, so only real changes are set.
        if repeatButton.isHidden != !on { repeatButton.isHidden = !on }
        repeatButton.show(pattern, from: RepeatCalendar.date(start) ?? Date())
        repeatInfoLabel.text = info
        if repeatInfoLabel.isHidden != (info == nil) { repeatInfoLabel.isHidden = info == nil }
    }

    /// Nil when the first month is this one and the repeat falls in it once.
    private func repeatInfo() -> String? {
        let rule = RepeatRule(group: "info", pattern: pattern, from: start)
        let base = DeterministicIdentity.monthKey(baseMonthAnchor)
        guard let first = rule.occurrences(from: max(start, base * 100 + 1), through: start + 40_000).first else { return nil }
        let key = first.day / 100
        let times = AllocationRepeat.times(rule, in: key)
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        let month = formatter.string(from: Date.fromMonthAnchor(AllocationRepeat.anchor(key)))
        var lines: [String] = []
        if times > 1 || pattern.unit == .week || pattern.days.count > 1 {
            lines.append(amountTextField.centsValue > 0
                ? "allocation.repeat.times".localized(
                    times, amountTextField.centsValue.currencyString(in: currencyCode),
                    (amountTextField.centsValue * times).currencyString(in: currencyCode), month)
                : "allocation.repeat.perTime".localized)
        }
        if key != base { lines.append("allocation.repeat.starts".localized(month)) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    @objc private func didTapSaveAllocation() {
        let selectedCategory: TransactionCategory

        if isEditMode {
            // In edit mode, use the existing category
            guard let allocation = editingAllocation else { return }
            selectedCategory = allocation.category
        } else {
            // Validate category in create mode
            guard let picked = categoryPickerView.selectedCategory,
                  availableCategories.contains(picked) else {
                categoryPickerView.setError(true)
                delegate?.handleError(
                    title: "allocation.add.error.category.title".localized,
                    message: "allocation.add.error.category.message".localized
                )
                return
            }
            selectedCategory = picked
        }

        // Validate amount
        guard amountTextField.centsValue > 0 else {
            amountTextField.setError(true)
            delegate?.handleError(
                title: "allocation.add.error.amount.title".localized,
                message: "allocation.add.error.amount.message".localized
            )
            return
        }

        delegate?.didTapSave(
            category: selectedCategory, amount: amountTextField.centsValue,
            pattern: recurringSwitch.isOn ? pattern : nil, start: start)
    }
}
