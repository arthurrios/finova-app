//
//  RepeatOptionsViewController.swift
//  Finova
//
//  How often a transaction or an allocation repeats, on which days, and until when.
//

import UIKit

final class RepeatOptionsViewController: UITableViewController {
  private var pattern: RepeatPattern
  private var date: Date
  /// An allocation has no date field: it asks for the first day of a weekly repeat here, inside the
  /// month of `date`. Called with the start before `onDone`. Nil hides the question.
  private let onStart: ((Date) -> Void)?
  private var isAllocation: Bool { onStart != nil }
  /// Other series that look like the same money (edit only).
  private let joinable: [JoinableSeries]
  private var joining: Set<Int> = []
  private let daysAtStart: Int
  /// Where a day on a weekend goes. Nil for a card purchase: the bill sets its date.
  private var workdayRule: BusinessDayRule?
  private let onDone: (RepeatPattern, Set<Int>, BusinessDayRule?) -> Void

  private enum Section { case every, start, days, workday, end, join, preview }
  private var sections: [Section] {
    var result: [Section] = [.every]
    // By months an allocation is for the whole month: no days to choose.
    if isAllocation, pattern.unit == .week { result.append(.start) }
    if !isAllocation, pattern.unit == .month { result.append(.days) }
    if asksWorkday { result.append(.workday) }
    result.append(.end)
    if pattern.unit == .month, !joinable.isEmpty { result.append(.join) }
    return result + [.preview]
  }

  /// The last workday is never on a weekend, so alone it has nothing to ask.
  private var asksWorkday: Bool {
    workdayRule != nil && !(pattern.unit == .month && pattern.days == [.lastWorkday])
  }

  init(
    pattern: RepeatPattern, date: Date, joinable: [JoinableSeries] = [], workdayRule: BusinessDayRule?,
    onStart: ((Date) -> Void)? = nil,
    onDone: @escaping (RepeatPattern, Set<Int>, BusinessDayRule?) -> Void
  ) {
    self.pattern = pattern
    self.date = date
    self.joinable = joinable
    self.workdayRule = workdayRule
    self.onStart = onStart
    self.onDone = onDone
    daysAtStart = pattern.days.count
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "repeat.title".localized
    GroupsUI.styleTable(tableView)
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.done() })
    navigationItem.rightBarButtonItem?.accessibilityIdentifier = "repeat.done"
    updateDone()
  }

  private var firstDay: DayNumber { RepeatCalendar.number(date) }

  /// The next dates, as they will be saved.
  private var nextDates: [Date] {
    let rule = RepeatRule(group: "preview", pattern: pattern, from: firstDay)
    return rule.occurrences(from: firstDay, through: firstDay + 40_000).prefix(3).compactMap {
      if $0.isLastWorkday { return RepeatCalendar.date(RepeatCalendar.lastWorkday($0.day)) }
      return RepeatCalendar.date($0.day).map {
        BusinessDayAdjuster.adjust($0, rule: workdayRule ?? .exact, calendar: RepeatCalendar.calendar)
      }
    }
  }

  private static let monthFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
    return formatter
  }()

  private func updateDone() { navigationItem.rightBarButtonItem?.isEnabled = !nextDates.isEmpty }

  private func changed(reload: Bool = true) {
    updateDone()
    if reload { tableView.reloadData() } else {
      guard let index = sections.firstIndex(of: .preview) else { return }
      tableView.reloadSections([index], with: .none)
    }
  }

  // MARK: - Done

  private func done() {
    // A day was added by hand, and there is another series for the same money: without this question
    // the user would get that day twice.
    let left = joinable.filter { !joining.contains($0.headId) }
    guard pattern.unit == .month, pattern.days.count > daysAtStart + joining.count, let other = left.first else {
      return finish()
    }
    let alert = UIAlertController(
      title: "repeat.join.ask.title".localized, message: "repeat.join.ask.message".localized(other.day),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "repeat.join.ask.yes".localized, style: .default) { [weak self] _ in
      self?.joining.insert(other.headId)
      self?.finish()
    })
    alert.addAction(UIAlertAction(title: "repeat.join.ask.no".localized, style: .default) { [weak self] _ in
      self?.finish()
    })
    alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
    present(alert, animated: true)
  }

  private func finish() {
    // Fewer days than series to join would delete one of them.
    let kept = pattern.unit == .month && pattern.days.count > joining.count ? joining : []
    onStart?(date)
    onDone(pattern, kept, workdayRule)
    dismiss(animated: true)
  }

  // MARK: - Table

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    switch sections[section] {
    case .every: return 2
    case .start: return 1
    case .days: return 2
    case .workday: return BusinessDayRule.allCases.count
    case .end: return pattern.until == nil ? 1 : 2
    case .join: return joinable.count
    case .preview: return 1
    }
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    switch sections[section] {
    case .every: return "repeat.section.every".localized
    case .start: return "repeat.section.start".localized
    case .days: return "repeat.section.days".localized
    case .workday: return "repeat.section.workday".localized
    case .end: return "repeat.section.end".localized
    case .join: return "repeat.section.join".localized
    case .preview:
      return (isAllocation && pattern.unit == .month ? "allocation.repeat.preview" : "repeat.section.preview").localized
    }
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    switch sections[section] {
    case .every: return pattern.unit == .week ? "repeat.footer.week".localized(RepeatPattern.weekday(of: date)) : nil
    case .days: return "repeat.footer.days".localized
    case .workday: return "repeat.footer.workday".localized
    case .join: return "repeat.footer.join".localized
    case .start, .end, .preview: return nil
    }
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
    cell.selectionStyle = .none
    cell.backgroundColor = GroupsUI.cardRow
    cell.tintColor = Colors.mainMagenta

    switch (sections[indexPath.section], indexPath.row) {
    case (.every, 0):
      let control = segment(["repeat.unit.weeks".localized, "repeat.unit.months".localized],
                            selected: pattern.unit == .week ? 0 : 1) { [weak self] index in self?.pick(unit: index == 0 ? .week : .month) }
      fill(cell, with: control)
    case (.every, _):
      let one = RepeatPattern(unit: pattern.unit, every: pattern.every)
      setText(cell, one.everyText)
      let stepper = UIStepper()
      stepper.minimumValue = Double(RepeatPattern.everyRange.lowerBound)
      stepper.maximumValue = Double(RepeatPattern.everyRange.upperBound)
      stepper.value = Double(pattern.every)
      stepper.accessibilityIdentifier = "repeat.every"
      stepper.accessibilityLabel = "repeat.section.every".localized
      stepper.addAction(UIAction { [weak self, weak stepper, weak cell] _ in
        guard let self, let stepper else { return }
        self.pattern.every = Int(stepper.value)
        if let cell { self.setText(cell, RepeatPattern(unit: self.pattern.unit, every: self.pattern.every).everyText) }
        self.changed(reload: false)
      }, for: .valueChanged)
      cell.accessoryView = stepper
    case (.start, _):
      setText(cell, "repeat.start.first".localized)
      let picker = UIDatePicker()
      picker.datePickerMode = .date
      picker.preferredDatePickerStyle = .compact
      let calendar = RepeatCalendar.calendar
      if let month = calendar.dateInterval(of: .month, for: date) {
        picker.minimumDate = month.start
        picker.maximumDate = month.end.addingTimeInterval(-1)
      }
      picker.date = date
      picker.accessibilityIdentifier = "repeat.start.picker"
      picker.addAction(UIAction { [weak self, weak picker] _ in
        guard let self, let picker else { return }
        self.date = RepeatCalendar.date(RepeatCalendar.number(picker.date)) ?? picker.date
        // The weekday under "every" follows the start.
        self.changed()
      }, for: .valueChanged)
      picker.sizeToFit()
      cell.accessoryView = picker
    case (.days, 0):
      let grid = DayGrid(selected: pattern.days.filter { $0 != .lastWorkday }) { [weak self] days in
        guard let self else { return }
        self.pick(days: days + self.pattern.days.filter { $0 == .lastWorkday })
      }
      fill(cell, with: grid)
    case (.days, _):
      setText(cell, "repeat.lastWorkday.row".localized)
      cell.accessoryView = toggle(pattern.days.contains(.lastWorkday), id: "repeat.lastWorkday") { [weak self] on in
        guard let self else { return }
        self.pick(days: self.pattern.days.filter { $0 != .lastWorkday } + (on ? [.lastWorkday] : []))
      }
    case (.workday, let row):
      let rule = BusinessDayRule.allCases[row]
      setText(cell, rule.title)
      cell.accessoryType = rule == workdayRule ? .checkmark : .none
      cell.accessibilityIdentifier = "repeat.workday.\(rule.rawValue)"
      cell.accessibilityTraits = rule == workdayRule ? [.button, .selected] : .button
    case (.end, 0):
      let control = segment(["repeat.end.never".localized, "repeat.end.date".localized],
                            selected: pattern.until == nil ? 0 : 1) { [weak self] index in
        guard let self else { return }
        self.pattern.until = index == 0 ? nil
          : RepeatCalendar.calendar.date(byAdding: .year, value: 1, to: max(self.date, Date())).map(RepeatCalendar.number)
        self.changed()
      }
      fill(cell, with: control)
    case (.end, _):
      setText(cell, "repeat.end.last".localized)
      let picker = UIDatePicker()
      picker.datePickerMode = .date
      picker.preferredDatePickerStyle = .compact
      picker.minimumDate = date
      picker.date = pattern.until.flatMap(RepeatCalendar.date) ?? date
      picker.accessibilityIdentifier = "repeat.end.picker"
      picker.addAction(UIAction { [weak self, weak picker] _ in
        guard let self, let picker else { return }
        self.pattern.until = RepeatCalendar.number(picker.date)
        self.changed(reload: false)
      }, for: .valueChanged)
      picker.sizeToFit()
      cell.accessoryView = picker
    case (.join, let row):
      let other = joinable[row]
      setText(cell, "repeat.join.row".localized(other.day, other.count))
      cell.accessoryView = toggle(joining.contains(other.headId), id: "repeat.join") { [weak self] on in self?.join(other, on) }
    case (.preview, _):
      let formatter = isAllocation && pattern.unit == .month ? Self.monthFormatter : DateFormatter.fullDateFormatter
      let text = nextDates.map { formatter.string(from: $0) }.joined(separator: "\n")
      setText(cell, text.isEmpty ? "repeat.preview.none".localized : text)
    }
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard sections[indexPath.section] == .workday else { return }
    workdayRule = BusinessDayRule.allCases[indexPath.row]
    tableView.reloadSections([indexPath.section], with: .none)
    changed(reload: false)
  }

  // MARK: - Changes

  private func pick(unit: RepeatPattern.Unit) {
    guard unit != pattern.unit else { return }
    pattern.unit = unit
    // An allocation by months counts whole months.
    if isAllocation, unit == .month { date = RepeatCalendar.date(firstDay / 100 * 100 + 1) ?? date }
    pattern.days = unit == .month ? [.day(firstDay % 100)] : []
    joining = []
    changed()
  }

  private func pick(days: [RepeatDay]) {
    let before = sections
    pattern.days = days.sorted()
    if pattern.days.count <= joining.count { joining = [] }
    guard sections == before else { return changed() }
    changed(reload: false)
    if let index = sections.firstIndex(of: .join) { tableView.reloadSections([index], with: .none) }
  }

  private func join(_ other: JoinableSeries, _ on: Bool) {
    let day = RepeatDay.day(other.day)
    if on {
      joining.insert(other.headId)
      if !pattern.days.contains(day) { pattern.days = (pattern.days + [day]).sorted() }
    } else {
      joining.remove(other.headId)
      if pattern.days.count > 1 { pattern.days.removeAll { $0 == day } }
    }
    changed()
  }

  // MARK: - Cells

  private func setText(_ cell: UITableViewCell, _ text: String) {
    var content = cell.defaultContentConfiguration()
    content.text = text
    content.textProperties.font = Fonts.textSM.font
    content.textProperties.color = Colors.gray700
    content.textProperties.numberOfLines = 0
    cell.contentConfiguration = content
  }

  private func fill(_ cell: UITableViewCell, with view: UIView) {
    view.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(view)
    NSLayoutConstraint.activate([
      view.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: Metrics.spacing3),
      view.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -Metrics.spacing3),
      view.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: Metrics.spacing4),
      view.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -Metrics.spacing4),
    ])
  }

  private func segment(_ titles: [String], selected: Int, _ change: @escaping (Int) -> Void) -> UISegmentedControl {
    let control = UISegmentedControl(items: titles)
    control.selectedSegmentIndex = selected
    control.addAction(UIAction { [weak control] _ in
      if let control { change(control.selectedSegmentIndex) }
    }, for: .valueChanged)
    return control
  }

  private func toggle(_ on: Bool, id: String, _ change: @escaping (Bool) -> Void) -> UISwitch {
    let control = UISwitch()
    control.isOn = on
    control.onTintColor = Colors.mainMagenta
    control.accessibilityIdentifier = id
    control.addAction(UIAction { [weak control] _ in if let control { change(control.isOn) } }, for: .valueChanged)
    return control
  }
}

private extension RepeatPattern {
  var everyText: String {
    switch unit {
    case .week: return every == 1 ? "repeat.everyWeek".localized : "repeat.everyWeeks".localized(every)
    case .month: return every == 1 ? "repeat.everyMonth".localized : "repeat.everyMonths".localized(every)
    }
  }
}

/// The days 1 to 31, seven in a row like a calendar. Several can be on.
private final class DayGrid: UIStackView {
  private var selected: [RepeatDay]
  private let onChange: ([RepeatDay]) -> Void

  init(selected: [RepeatDay], onChange: @escaping ([RepeatDay]) -> Void) {
    self.selected = selected
    self.onChange = onChange
    super.init(frame: .zero)
    axis = .vertical
    spacing = Metrics.spacing1
    for first in stride(from: 1, through: 31, by: 7) {
      let row = UIStackView()
      row.distribution = .fillEqually
      row.spacing = Metrics.spacing1
      for day in first..<(first + 7) { row.addArrangedSubview(day <= 31 ? button(day) : UIView()) }
      addArrangedSubview(row)
    }
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func button(_ number: Int) -> UIButton {
    let button = UIButton(type: .custom)
    button.setTitle(String(number), for: .normal)
    button.titleLabel?.font = Fonts.textSM.font
    button.layer.cornerRadius = CornerRadius.large
    button.heightAnchor.constraint(equalToConstant: 40).isActive = true
    button.accessibilityIdentifier = "repeat.day.\(number)"
    style(button, on: selected.contains(.day(number)))
    button.addAction(UIAction { [weak self, weak button] _ in
      guard let self, let button else { return }
      let day = RepeatDay.day(number)
      let on = !self.selected.contains(day)
      if on { self.selected.append(day) } else { self.selected.removeAll { $0 == day } }
      self.style(button, on: on)
      self.onChange(self.selected)
    }, for: .touchUpInside)
    return button
  }

  private func style(_ button: UIButton, on: Bool) {
    button.backgroundColor = on ? Colors.accentFill : .clear
    button.setTitleColor(on ? .white : Colors.gray700, for: .normal)
    button.accessibilityTraits = on ? [.button, .selected] : .button
  }
}
