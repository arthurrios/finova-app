//
//  Input.swift
//  FinanceApp
//
//  Created by Arthur Rios on 08/05/25.
//

import Foundation
import UIKit

class Input: UIView {
  // MARK: - Configuration
  enum IconPosition {
    case left, right
  }

  enum DatePickerStyle {
    case monthYear, fullDate
  }

  enum InputTextFieldType: Equatable {
    case normal
    case number
    case password
    case email
    case date(style: DatePickerStyle)
    case currency
    case picker(values: [String])

    static func == (lhs: InputTextFieldType, rhs: InputTextFieldType) -> Bool {
      switch (lhs, rhs) {
      case (.normal, .normal):
        return true
      case (.number, .number):
        return true
      case (.password, .password):
        return true
      case (.email, .email):
        return true
      case (.currency, .currency):
        return true
      case (.date(let style1), .date(let style2)):
        return style1 == style2
      default:
        return false
      }
    }
  }

  // MARK: - Public Properties
  var placeholder: String
  var icon: UIImage?
  var iconPosition: IconPosition?
  var pickerDescriptions: [String]?
  var categoryOptions: [TransactionCategory]?

  // MARK: - Private Defaults
  private struct Defaults {
    static let backgroundColor = Colors.gray200
    static let borderColor = Colors.gray300
    static let iconColor = Colors.gray600
    static let filledColor = Colors.mainMagenta
    static let errorColor = Colors.mainRed
    static let borderWidth: CGFloat = 1
    static let cornerRadius: CGFloat = CornerRadius.large
    static let iconSize: CGFloat = Metrics.inputIconSize
    static let verticalPadding: CGFloat = Metrics.spacing3
    static let horizontalPadding: CGFloat = Metrics.spacing4
  }

  private let type: InputTextFieldType?
  private var datePicker: UIDatePicker?
  private var datePickerStyle: DatePickerStyle = .monthYear
  public private(set) var dateValue: Date?
  private var textFieldLeadingConstraint: NSLayoutConstraint?
  public private(set) var centsValue: Int = 0
  /// The currency this field types in. The app currency unless `setCurrency` picked another one
  /// (foreign-currency income).
  public private(set) var currencyCode: String = AppConfig.currencyCode
  /// A pull-down on the currency symbol (foreign-currency income). Nil hides it.
  private var currencyMenuButton: UIButton?

  init(
    type: InputTextFieldType? = .normal, placeholder: String, icon: UIImage? = nil,
    iconPosition: IconPosition? = nil
  ) {
    self.placeholder = placeholder
    self.icon = icon
    self.iconPosition = iconPosition
    self.type = type
    super.init(frame: .zero)
    setupDefaults()
    setupView()
    addObservers()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  var text: String? {
    get { textField.text }
    set {
      textField.text = newValue
      updateAppearance()
    }
  }

  private var isError = false {
    didSet { updateAppearance() }
  }

  /// - Parameter nudge: true only when the user just tried to go on (tapped Save) with this field
  ///   wrong. The field shakes and the phone gives the error buzz. Leave it false for checks that run
  ///   while the user types, or the field would shake under their fingers.
  func setError(_ hasError: Bool, nudge: Bool = false) {
    self.isError = hasError
    if hasError && nudge {
      microShake()
      Haptics.play(.invalidInput)
    }
  }

  /// True while the field shows a value the app works out (it cannot be focused or typed in).
  public private(set) var isReadOnly = false

  /// Locks the field to show a value the app works out. It takes the card's colour, so it reads as
  /// a value and not as a box to fill.
  func setReadOnly(_ readOnly: Bool) {
    isReadOnly = readOnly
    if readOnly { textField.resignFirstResponder() }
    textField.isEnabled = !readOnly
    dynamicLayerBackgroundColor = readOnly ? Colors.gray100 : Defaults.backgroundColor
    accessibilityTraits = readOnly ? [.staticText, .notEnabled] : []
  }

  func setCentsValue(_ cents: Int) {
    guard type == .currency else { return }

    centsValue = cents

    let code = currencyCode
    let frac = CurrencyUtils.fractionDigits(for: code)
    let divisor = pow(Decimal(10), frac)
    let amountDecimal = Decimal(cents) / divisor
    let amountNumber = NSDecimalNumber(decimal: amountDecimal)

    let decFmt = NumberFormatter()
    decFmt.numberStyle = .decimal
    decFmt.minimumFractionDigits = frac
    decFmt.maximumFractionDigits = frac
    decFmt.locale = Locale.current

    textField.text = decFmt.string(from: amountNumber) ?? ""
  }

  // MARK: - Setup Defaults
  private func setupDefaults() {
    textField.isSecureTextEntry = false
  }

  // MARK: - Subviews & State
  let textField: UITextField = {
    let textField = UITextField()

    textField.borderStyle = .none
    textField.font = Fonts.input.font
    textField.tintColor = Colors.gray700
    textField.translatesAutoresizingMaskIntoConstraints = false

    return textField
  }()

  private let iconImageView: UIImageView = {
    let iconImageView = UIImageView()

    iconImageView.tintColor = Defaults.iconColor
    iconImageView.contentMode = .scaleAspectFit
    iconImageView.translatesAutoresizingMaskIntoConstraints = false

    return iconImageView
  }()

  private func configurePlaceholder(placeholder: String) {
    // An amount field's zero hint uses this currency's decimal places ("0" for JPY), like the text
    // typed into it. Any other hint is shown as given.
    var placeholder = placeholder
    if case .currency = type, placeholder == String.zeroAmountPlaceholder() {
      placeholder = String.zeroAmountPlaceholder(fractionDigits: CurrencyUtils.fractionDigits(for: currencyCode))
    }
    textField.placeholder = placeholder
    textField.attributedPlaceholder = NSAttributedString(
      string: placeholder, attributes: [NSAttributedString.Key.foregroundColor: Colors.gray400])
  }

  private func configurePasswordInput() {
    textField.isSecureTextEntry = true
    iconPosition = .right
    icon = UIImage(named: "eye")?.withRenderingMode(.alwaysTemplate)
    iconImageView.isUserInteractionEnabled = true
    let tap = UITapGestureRecognizer(target: self, action: #selector(toggleSecureEntry))
    iconImageView.addGestureRecognizer(tap)
  }

  private func configureNumberInput() {
    textField.keyboardType = .numberPad
    textField.delegate = self
  }

  private let prefixLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.titleMD.font
    label.setContentHuggingPriority(.required, for: .horizontal)
    label.setContentCompressionResistancePriority(.required, for: .horizontal)
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  @objc
  private func toggleSecureEntry() {
    textField.isSecureTextEntry.toggle()
    let imageName = textField.isSecureTextEntry ? "eye" : "eye-closed"
    icon = UIImage(named: imageName)?.withRenderingMode(.alwaysTemplate)
    iconImageView.image = icon
    updateAppearance()
  }

  private func configureTextField() {
    switch type {
    case .password:
      configurePasswordInput()
    case .number:
      configureNumberInput()
    case .email:
      textField.autocapitalizationType = .none
      textField.autocorrectionType = .no
    case .date(let style):
      datePickerStyle = style
      configureDateInput(style: style)
    case .currency:
      configureCurrencyInput()
    case .picker(let values):
      configurePickerInput(values: values)
      pickerDescriptions = values.map { $0.description }
    case .some(.normal):
      break
    case .none:
      break
    }

    configurePlaceholder(placeholder: placeholder)

    iconImageView.image = icon?.withRenderingMode(.alwaysTemplate)
  }

  private func setupView() {
    configureTextField()

    dynamicLayerBackgroundColor = Defaults.backgroundColor
    layer.borderWidth = Defaults.borderWidth
    dynamicBorderColor = Defaults.borderColor
    layer.cornerRadius = Defaults.cornerRadius
    layer.masksToBounds = true
    translatesAutoresizingMaskIntoConstraints = false

    addSubview(textField)
    addSubview(iconImageView)

    if case .currency = type {
      addSubview(prefixLabel)
    }

    setupConstraints()
  }

  private var effectiveIconPosition: IconPosition? {
    switch type {
    case .date, .currency:
      return .left
    default:
      return iconPosition
    }
  }

  private func setupConstraints() {
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: Metrics.inputHeight)
    ])

    iconImageView.setContentHuggingPriority(.required, for: .horizontal)
    iconImageView.setContentCompressionResistancePriority(.required, for: .horizontal)
    NSLayoutConstraint.activate([
      iconImageView.widthAnchor.constraint(equalToConstant: Defaults.iconSize),
      iconImageView.heightAnchor.constraint(equalToConstant: Defaults.iconSize),
      iconImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])

    if case .currency = type {
      prefixLabel.setContentHuggingPriority(.required, for: .horizontal)
      prefixLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
      NSLayoutConstraint.activate([
        prefixLabel.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: Defaults.horizontalPadding),
        prefixLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

        textField.leadingAnchor.constraint(
          equalTo: prefixLabel.trailingAnchor, constant: Metrics.spacing2),
        textField.centerYAnchor.constraint(equalTo: centerYAnchor),
        textField.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -Defaults.horizontalPadding),
      ])
      return
    }

    NSLayoutConstraint.activate([
      textField.topAnchor.constraint(equalTo: topAnchor, constant: Defaults.verticalPadding),
      textField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Defaults.verticalPadding),
    ])

    switch effectiveIconPosition {
    case .left:
      NSLayoutConstraint.activate([
        iconImageView.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: Defaults.horizontalPadding),

        textField.leadingAnchor.constraint(
          equalTo: iconImageView.trailingAnchor, constant: Metrics.spacing2),
        textField.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -Defaults.horizontalPadding),
      ])

    case .right:
      NSLayoutConstraint.activate([
        iconImageView.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -Metrics.spacing4),

        textField.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: Defaults.horizontalPadding),
        textField.trailingAnchor.constraint(
          equalTo: iconImageView.leadingAnchor, constant: -Metrics.spacing2),
      ])

    case .none:
      NSLayoutConstraint.activate([
        textField.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: Defaults.horizontalPadding),
        textField.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -Defaults.horizontalPadding),
      ])
    }
  }

  private func addObservers() {
    let events: [UIControl.Event] = [
      .editingDidBegin,
      .editingDidEnd,
    ]
    events.forEach {
      textField.addTarget(
        self,
        action: #selector(updateAppearance),
        for: $0)
    }

    textField.addTarget(
      self,
      action: #selector(textDidChange),
      for: .editingChanged)

    textField.addTarget(
      self,
      action: #selector(clearErrorOnTyping),
      for: .editingChanged)
  }

  // MARK: - Date

  private func configureDateInput(style: DatePickerStyle) {
    switch style {
    case .monthYear:
      let picker = UIPickerView()
      picker.dataSource = self
      picker.delegate = self
      datePicker = nil
      textField.inputView = picker
      textField.addTarget(self, action: #selector(showTypedMonthOnWheel), for: .editingDidBegin)
      textField.addTarget(self, action: #selector(commitMonthYear), for: .editingDidEnd)
    case .fullDate:
      let picker = UIDatePicker()
      picker.datePickerMode = .date
      picker.preferredDatePickerStyle = .inline
      picker.locale = Locale.current
      picker.addTarget(self, action: #selector(dateChanged(_:)), for: .valueChanged)
      datePicker = picker
      sizeInlineDatePicker(picker, width: UIScreen.main.bounds.width)
      textField.inputView = picker
      textField.addTarget(self, action: #selector(dateFieldDidBeginEditing), for: .editingDidBegin)
    }

    let toolbar = UIToolbar()
    toolbar.sizeToFit()

    let done = UIBarButtonItem(
      barButtonSystemItem: .done, target: self, action: #selector(dateDoneTapped)
    )
    toolbar.setItems([.flexibleSpace(), done], animated: false)

    textField.inputAccessoryView = toolbar
    textField.tintColor = .clear
  }

  // MARK: - Recurring Transaction Date Configuration

  /// Configures the date picker for recurring transactions to only allow day selection
  /// - Parameter referenceDate: The original date of the recurring transaction
  func configureForRecurringTransaction(referenceDate: Date) {
    guard let picker = datePicker, datePickerStyle == .fullDate else { return }

    // Store the reference date for day-only selection
    self.referenceDate = referenceDate
    self.isRecurringMode = true

    // Set date restrictions to only allow day changes within the same month
    let calendar = Calendar.current
    let year = calendar.component(.year, from: referenceDate)
    let month = calendar.component(.month, from: referenceDate)

    // Create minimum date (first day of the month)
    var minComponents = DateComponents()
    minComponents.year = year
    minComponents.month = month
    minComponents.day = 1
    let minDate = calendar.date(from: minComponents) ?? referenceDate

    // Create maximum date (last day of the month)
    let lastDayOfMonth = calendar.range(of: .day, in: .month, for: referenceDate)?.upperBound ?? 31
    var maxComponents = DateComponents()
    maxComponents.year = year
    maxComponents.month = month
    maxComponents.day = lastDayOfMonth - 1  // Subtract 1 because range.upperBound is exclusive
    let maxDate = calendar.date(from: maxComponents) ?? referenceDate

    // Set the date restrictions
    picker.minimumDate = minDate
    picker.maximumDate = maxDate
    picker.date = referenceDate

    // Update the text field to show the full date format
    textField.text = DateFormatter.fullDateFormatter.string(from: referenceDate)
  }

  // MARK: - Private Properties for Recurring Mode
  private var referenceDate: Date?
  private var isRecurringMode: Bool = false

  private let calendar = Calendar.current
  private let currentYear = Calendar.current.component(.year, from: Date())

  private lazy var allMonths: [String] = {
    DateFormatter().monthSymbols ?? []
  }()

  /// Past years are here too, so a closed month's budget can be corrected (Arthur, 2026-12-26). As
  /// far back as the budget history reads.
  private lazy var years: [Int] = {
    let range = (currentYear - BudgetHistory.maximumWindowMonths / 12)...(currentYear + 5)
    return Array(range)
  }()

  private var selectedMonth = Calendar.current.component(.month, from: Date())
  var pickerValues: [String]?
  var selectedPickerIndex: Int = 0
  var onPickerSelectionChanged: ((Int) -> Void)?

  // MARK: - Category sheet

  /// Set by `useCategorySheet`: the field opens `CategoryPickerViewController` instead of a wheel.
  private var categoryCandidates: (() -> [TransactionCategory])?
  /// The transaction type the icons follow (transfer up/down).
  var categoryTransactionType: () -> TransactionType = { .expense }
  /// Called after the user made a new category from the sheet (already selected in this field).
  var onCategoryCreated: ((TransactionCategory) -> Void)?
  private var categorySheetButton: UIButton?

  /// Turns a picker field into a category field. `candidates` is asked each time the sheet opens
  /// and when categories change, so a new or renamed category shows at once. `pickerValues` keeps
  /// holding the candidate keys and `selectedPickerIndex` the choice, so callers read it as before.
  func useCategorySheet(candidates: @escaping () -> [TransactionCategory]) {
    categoryCandidates = candidates
    textField.inputView = nil
    textField.inputAccessoryView = nil
    pickerValues = candidates().map(\.key)
    if categorySheetButton == nil {
      let button = UIButton(type: .custom)
      button.translatesAutoresizingMaskIntoConstraints = false
      button.addTarget(self, action: #selector(categorySheetTapped), for: .touchUpInside)
      addSubview(button)
      NSLayoutConstraint.activate([
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
      ])
      categorySheetButton = button
      NotificationCenter.default.addObserver(
        self, selector: #selector(categoriesChanged), name: .categoriesDidChange, object: nil)
    }
    updateCategoryAccessibility()
  }

  /// The category currently chosen in a category field, if any.
  var selectedCategory: TransactionCategory? {
    guard let values = pickerValues, values.indices.contains(selectedPickerIndex),
          textField.text?.isEmpty == false else { return nil }
    return TransactionCategory(key: values[selectedPickerIndex])
  }

  /// Chooses `category` in a category field, adding it to the candidates if it is not there (a
  /// hidden category kept on an edited row, or one just made).
  func selectCategory(_ category: TransactionCategory, notify: Bool = false) {
    var values = pickerValues ?? []
    if !values.contains(category.key) { values.append(category.key) }
    pickerValues = values
    selectedPickerIndex = values.firstIndex(of: category.key) ?? 0
    textField.text = category.displayName
    setError(false)
    updateCategoryAccessibility()
    updateAppearance()
    if notify {
      onPickerSelectionChanged?(selectedPickerIndex)
      textField.sendActions(for: .editingChanged)
    }
  }

  @objc private func categorySheetTapped() {
    guard let candidates = categoryCandidates, let presenter = topPresenter else { return }
    window?.endEditing(true)
    var list = candidates()
    if let current = selectedCategory, !list.contains(current) { list.append(current) }
    CategoryPickerViewController.present(
      from: presenter, candidates: list, selected: selectedCategory,
      transactionType: categoryTransactionType()
    ) { [weak self] category, created in
      self?.selectCategory(category, notify: true)
      if created { self?.onCategoryCreated?(category) }
    }
  }

  @objc private func categoriesChanged() {
    guard let candidates = categoryCandidates else { return }
    let current = selectedCategory
    pickerValues = candidates().map(\.key)
    if let current {
      selectCategory(current)
    }
  }

  private func updateCategoryAccessibility() {
    categorySheetButton?.accessibilityLabel = placeholder
    categorySheetButton?.accessibilityValue = textField.text
    textField.isAccessibilityElement = categorySheetButton == nil
  }
  private var selectedYear = Calendar.current.component(.year, from: Date())

  /// Opens the wheel on the month in the field, or on this month when the field is empty. Closing
  /// the wheel writes the row it stands on, so without this a look at a filled-in past month would
  /// change it to another one.
  @objc private func showTypedMonthOnWheel() {
    guard let picker = textField.inputView as? UIPickerView else { return }
    let shown = textField.text.flatMap { DateFormatter.monthYearFormatter.date(from: $0) } ?? Date()
    selectedMonth = calendar.component(.month, from: shown)
    selectedYear = calendar.component(.year, from: shown)
    picker.reloadAllComponents()
    picker.selectRow(selectedMonth - 1, inComponent: 0, animated: false)
    if let yearRow = years.firstIndex(of: selectedYear) {
      picker.selectRow(yearRow, inComponent: 1, animated: false)
    }
  }

  @objc private func commitMonthYear() {
    guard datePickerStyle == .monthYear,
      let picker = textField.inputView as? UIPickerView
    else { return }
    let monthRow = picker.selectedRow(inComponent: 0)
    let yearRow = picker.selectedRow(inComponent: 1)
    let year = years[yearRow]
    dateValue = calendar.date(from: DateComponents(year: year, month: monthRow + 1))
    if let date = dateValue {
      textField.text = DateFormatter.monthYearFormatter.string(from: date)
      textField.sendActions(for: .editingChanged)
    }
  }

  @objc
  private func dateChanged(_ picker: UIDatePicker) {
    // For recurring transactions, validate that only the day has changed
    if isRecurringMode, let refDate = referenceDate {
      let calendar = Calendar.current
      let newDate = picker.date

      // Check if month or year has changed
      let refMonth = calendar.component(.month, from: refDate)
      let refYear = calendar.component(.year, from: refDate)
      let newMonth = calendar.component(.month, from: newDate)
      let newYear = calendar.component(.year, from: newDate)

      if newMonth != refMonth || newYear != refYear {
        // Month or year changed - revert to original date with new day
        let newDay = calendar.component(.day, from: newDate)

        var dateComponents = DateComponents()
        dateComponents.year = refYear
        dateComponents.month = refMonth
        dateComponents.day = newDay

        // Handle cases where the day doesn't exist in the month
        let correctedDate: Date
        if let validDate = calendar.date(from: dateComponents) {
          correctedDate = validDate
        } else {
          // If the day doesn't exist, use the last day of the month
          let lastDayOfMonth = calendar.range(of: .day, in: .month, for: refDate)?.upperBound ?? 1
          dateComponents.day = lastDayOfMonth - 1
          correctedDate = calendar.date(from: dateComponents) ?? refDate
        }

        // Update the picker to show the corrected date
        picker.setDate(correctedDate, animated: true)
        dateValue = correctedDate
        textField.text = DateFormatter.fullDateFormatter.string(from: correctedDate)
      } else {
        // Only day changed - allow it
        dateValue = newDate
        textField.text = DateFormatter.fullDateFormatter.string(from: newDate)
      }
    } else {
      // Normal date picker behavior
      dateValue = picker.date
      textField.text = DateFormatter.fullDateFormatter.string(from: picker.date)
    }

    textField.sendActions(for: .editingChanged)
  }

  @objc
  private func dateDoneTapped() {
    switch datePickerStyle {
    case .monthYear:
      commitMonthYear()
    case .fullDate:
      guard let date = dateValue ?? datePicker?.date else { return }
      textField.text = DateFormatter.fullDateFormatter.string(from: date)
    }

    textField.sendActions(for: .editingChanged)
    textField.resignFirstResponder()
    updateAppearance()
  }

  private func configurePickerInput(values: [String]) {
    let picker = UIPickerView()
    picker.dataSource = self
    picker.delegate = self
    self.pickerValues = values
    textField.inputView = picker

    let toolbar = UIToolbar()
    toolbar.translatesAutoresizingMaskIntoConstraints = false
    toolbar.sizeToFit()

    let done = UIBarButtonItem(
      barButtonSystemItem: .done, target: self, action: #selector(pickerDoneTapped)
    )
    toolbar.setItems([.flexibleSpace(), done], animated: false)

    textField.inputAccessoryView = toolbar
    textField.tintColor = .clear
  }

  /// The category a picker value names, or nil when the value is plain text (a card name, a day,
  /// a brand). Only a default or a live category of this user counts: `stored()` accepts any
  /// text, which turned a card name into "Unknown category".
  static func pickerCategory(_ value: String) -> TransactionCategory? {
    TransactionCategory.lookup(value)
  }

  /// Updates the picker values for picker-type inputs
  func updatePickerValues(_ values: [String]) {
    self.pickerValues = values
    self.selectedPickerIndex = 0
    self.textField.text = nil
    if let picker = textField.inputView as? UIPickerView {
      picker.reloadAllComponents()
    }
  }

  /// Programmatically selects a picker value at the given index
  func selectPickerValue(at index: Int) {
    guard let rawValues = pickerValues, index >= 0, index < rawValues.count else { return }

    selectedPickerIndex = index

    // Update the text field with the selected value
    let key = rawValues[index]
    if let categoryEnum = Self.pickerCategory(key) {
      textField.text = categoryEnum.description
    } else {
      let human = key
        .replacingOccurrences(
          of: "(?<=[a-z])([A-Z])",
          with: " $1",
          options: .regularExpression
        )
        .capitalized
      textField.text = human
    }

    // Update the picker view to show the selected row
    if let picker = textField.inputView as? UIPickerView {
      picker.selectRow(index, inComponent: 0, animated: false)
    }
  }

  @objc private func pickerDoneTapped() {
    if let rawValues = pickerValues {
      let raw = rawValues[selectedPickerIndex]

      if let cat = Self.pickerCategory(raw) {
        textField.text = cat.description
      } else {
        let human =
          raw
          .replacingOccurrences(
            of: "(?<=[a-z])([A-Z])",
            with: " $1",
            options: .regularExpression
          )
          .capitalized
        textField.text = human
      }
    }
    setError(false)
    textField.sendActions(for: .editingChanged)
    textField.resignFirstResponder()
    updateAppearance()
  }

  @objc
  private func clearErrorOnTyping() {
    guard isError else { return }
    setError(false)
  }

  @objc
  private func textDidChange() {
    guard type == .email else { return }

    textField.enableEmailValidation { [weak self] isValid in
      self?.setError(!isValid)
    }
  }

  @objc
  private func currencyTextChanged() {
    guard let raw = textField.text else { return }
    let digits =
      raw
      .compactMap { $0.wholeNumberValue }
      .map(String.init)
      .joined()
    let intValue = Int(digits) ?? 0
    centsValue = intValue

    let code = currencyCode
    let frac = CurrencyUtils.fractionDigits(for: code)

    let divisor = pow(Decimal(10), frac)

    let amountDecimal = Decimal(intValue) / divisor

    let amountNumber = NSDecimalNumber(decimal: amountDecimal)

    let decFmt = NumberFormatter()
    decFmt.numberStyle = .decimal
    decFmt.minimumFractionDigits = frac
    decFmt.maximumFractionDigits = frac
    decFmt.locale = Locale.current

    textField.text = decFmt.string(from: amountNumber) ?? ""
  }

  @objc
  private func updateAppearance() {
    let isFocused = textField.isFirstResponder

    let borderColor: UIColor
    let iconColor: UIColor
    let cursorColor: UIColor

    if isError {
      borderColor = Defaults.errorColor
      iconColor = Defaults.errorColor
      cursorColor = Colors.gray700
    } else if isFocused {
      borderColor = Defaults.filledColor
      iconColor = Defaults.filledColor
      cursorColor = Defaults.filledColor
    } else {
      borderColor = Defaults.borderColor
      iconColor = Defaults.iconColor
      cursorColor = Colors.gray700
    }

    dynamicBorderColor = borderColor
    iconImageView.tintColor = iconColor
    textField.tintColor = cursorColor
  }
}

extension Input: UIPickerViewDataSource, UIPickerViewDelegate {
  func numberOfComponents(in pickerView: UIPickerView) -> Int {
    if case .picker = type {
      return 1
    } else if case .date(let style) = type {
      return style == .monthYear ? 2 : 3
    }
    return 1
  }

  func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int {
    if pickerValues != nil {
      return pickerValues?.count ?? 0
    }

    switch component {
    case 0:
      return allMonths.count
    case 1:
      return years.count
    default:
      return 0
    }
  }

  func pickerView(_ pickerView: UIPickerView, titleForRow row: Int, forComponent component: Int)
    -> String?
  {
    if let rawValues = pickerValues {
      let key = rawValues[row]
      if let cat = Self.pickerCategory(key) {
        return cat.description
      }
      return key.capitalized
    }

    switch component {
    case 0:
      return allMonths[row]
    case 1:
      return String(years[row])
    default:
      return nil
    }
  }

  func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
    if let rawValues = pickerValues {
      selectedPickerIndex = row
      let key = rawValues[row]

      if let categoryEnum = Self.pickerCategory(key) {
        textField.text = categoryEnum.description
      } else {
        let human =
          key
          .replacingOccurrences(
            of: "(?<=[a-z])([A-Z])",
            with: " $1",
            options: .regularExpression
          )
          .capitalized
        textField.text = human
      }
      onPickerSelectionChanged?(row)
      return
    }

    switch component {
    case 1:
      selectedYear = years[row]
    case 0:
      selectedMonth = row + 1
    default:
      break
    }

    var comps = DateComponents()
    comps.month = selectedMonth
    comps.year = selectedYear
    dateValue = Calendar.current.date(from: comps)

    if let date = dateValue {
      textField.text = DateFormatter.monthYearFormatter.string(from: date)
    }
  }
}

extension Input: UITextFieldDelegate {
  // MARK: - Currency

  private func configureCurrencyInput() {
    let code = currencyCode
    let fmt = NumberFormatter()
    fmt.numberStyle = .currency
    fmt.currencyCode = code
    let symbol = fmt.currencySymbol ?? code

    prefixLabel.text = symbol
    prefixLabel.font = Fonts.input.font
    prefixLabel.textColor = Defaults.iconColor

    textField.keyboardType = .numberPad
    textField.delegate = self
    textField.addTarget(self, action: #selector(currencyTextChanged), for: .editingChanged)
  }

  // MARK: - Number input validation

  func textField(
    _ textField: UITextField, shouldChangeCharactersIn range: NSRange,
    replacementString string: String
  ) -> Bool {
    guard case .number = type else { return true }

    if string.isEmpty { return true }

    let allowedCharacters = CharacterSet.decimalDigits
    let characterSet = CharacterSet(charactersIn: string)
    return allowedCharacters.isSuperset(of: characterSet)
  }

  // MARK: - Date Restrictions
  func setDateRestrictions(minimumDate: Date? = nil, maximumDate: Date? = nil) {
    guard let datePicker = datePicker else { return }
    datePicker.minimumDate = minimumDate
    datePicker.maximumDate = maximumDate
  }

  // MARK: - Set Initial Date
  func setInitialDateFromTextField() {
    guard let datePicker = datePicker, let text = textField.text, !text.isEmpty else { return }

    // Try to parse the current text as a date
    if let date = DateFormatter.fullDateFormatter.date(from: text) {
      datePicker.date = date
      dateValue = date
    }
  }

  @objc private func dateFieldDidBeginEditing() {
    setInitialDateFromTextField()
    if let picker = datePicker, let width = window?.bounds.width, abs(picker.frame.width - width) > 0.5 {
      sizeInlineDatePicker(picker, width: width)
      textField.reloadInputViews()
    }
  }

  /// The inline calendar is the keyboard here. Without an explicit height the keyboard area is
  /// shorter than the calendar at full screen width, so the last week of the month is cut off.
  private func sizeInlineDatePicker(_ picker: UIDatePicker, width: CGFloat) {
    let fitting = picker.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    picker.frame = CGRect(x: 0, y: 0, width: width, height: ceil(fitting.height))
    picker.autoresizingMask = [.flexibleWidth]
  }

  // MARK: - Done Button Toolbar

  /// Adds a toolbar with a Done button to dismiss the keyboard.
  /// Useful for number pad and default keyboards that don't have a return key.
  func addDoneButtonToolbar() {
    let toolbar = UIToolbar()
    toolbar.sizeToFit()

    let doneButton = UIBarButtonItem(
      barButtonSystemItem: .done,
      target: self,
      action: #selector(doneButtonTapped)
    )
    toolbar.setItems([.flexibleSpace(), doneButton], animated: false)

    textField.inputAccessoryView = toolbar
  }

  @objc private func doneButtonTapped() {
    textField.resignFirstResponder()
  }
}


// MARK: - Foreign-currency income

extension Input {
  /// Types in `code` from now on. The digits typed so far are kept and re-read in the new currency,
  /// so switching BRL ↔ USD does not wipe the field.
  func setCurrency(_ code: String) {
    guard type == .currency, code != currencyCode else { return }
    currencyCode = code
    configurePrefix()
    configurePlaceholder(placeholder: placeholder)
    let cents = centsValue
    if !(textField.text ?? "").isEmpty { setCentsValue(cents) }
  }

  /// A pull-down menu on the currency symbol (`US$ ▾`). Pass nil to remove it.
  func setCurrencyMenu(_ menu: UIMenu?) {
    guard type == .currency else { return }
    if let menu = menu {
      let button = currencyMenuButton ?? makeCurrencyMenuButton()
      button.menu = menu
      button.isHidden = false
    } else {
      currencyMenuButton?.isHidden = true
    }
    configurePrefix()
  }

  private func configurePrefix() {
    let fmt = NumberFormatter()
    fmt.numberStyle = .currency
    fmt.currencyCode = currencyCode
    let symbol = fmt.currencySymbol ?? currencyCode
    let hasMenu = currencyMenuButton.map { !$0.isHidden } ?? false
    prefixLabel.text = hasMenu ? symbol + " \u{25BE}" : symbol
    prefixLabel.accessibilityLabel = currencyCode
  }

  private func makeCurrencyMenuButton() -> UIButton {
    let button = UIButton(type: .custom)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.showsMenuAsPrimaryAction = true
    button.accessibilityLabel = "fx.picker.accessibility".localized
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      button.trailingAnchor.constraint(equalTo: prefixLabel.trailingAnchor, constant: Metrics.spacing1),
    ])
    currencyMenuButton = button
    return button
  }
}
