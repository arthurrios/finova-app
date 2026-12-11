//
//  BalancesTotalCard.swift
//  Finova
//
//  The Balances screen's total (Arthur chose this design, 2026-12-10): the dark card, the month in
//  magenta over the big number that rolls when it changes, and ONE control to move through the
//  months: 13 bars (today and the end of each month ahead), like the Budgets tab chart. Today's bar
//  is solid; the months ahead are a forecast and draw dashed. A short estimate line with an (i)
//  opens the full notes (the exchange rates and "only an estimate").
//

import SwiftUI
import UIKit

final class BalancesTotalCard: UIView {
  /// On release of a tap or a drag: months ahead (0 is today).
  var onSelect: ((Int) -> Void)?
  var onToday: (() -> Void)?

  /// The total in the main currency for today (index 0) and the end of each month ahead.
  /// Nil when a rate is missing: then the card shows `noRateText` and no bars.
  private var totals: [Int]?
  private(set) var months = 0
  private var isValuesHidden = false
  private let monthTitle: (Int) -> String
  private let barTitle: (Int) -> String

  private let gradient = Colors.gradientBlack
  private let stack = UIStackView()
  private let captionLabel = UILabel()
  private let monthLabel = UILabel()
  private let todayButton = UIButton(type: .system)
  private let noRateLabel = UILabel()
  private let numberHost: UIHostingController<AnimatedNumberLabel>
  private let maskedLabel = UILabel()
  let bars = MonthBarsView()
  private let noteLabel = UILabel()
  private let infoButton = UIButton(type: .system)
  private let notesStack = UIStackView()

  init(
    caption: String, noRateText: String, shortNote: String, maxMonths: Int,
    monthTitle: @escaping (Int) -> String, barTitle: @escaping (Int) -> String
  ) {
    self.monthTitle = monthTitle
    self.barTitle = barTitle
    numberHost = UIHostingController(rootView: Self.number(0))
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.insertSublayer(gradient, at: 0)
    onAppearanceChange { [gradient] traits in Colors.applyGradientBlack(to: gradient, traits: traits) }
    applyDarkCardEdge()
    layer.cornerRadius = CornerRadius.extraLarge
    clipsToBounds = true

    captionLabel.fontStyle = Fonts.titleXS
    captionLabel.textColor = Colors.OnDark.secondary
    captionLabel.text = caption
    captionLabel.applyStyle()

    // The month being read sits right over the number it names.
    monthLabel.font = Fonts.textSMBold.font
    monthLabel.textColor = Colors.OnDark.magenta
    monthLabel.accessibilityIdentifier = "balancesMonthLabel"

    // A pill back to today. Only there when the card is not on today.
    var pill = UIButton.Configuration.plain()
    pill.attributedTitle = AttributedString(
      "wallet.balances.asOfToday".localized, attributes: AttributeContainer([.font: Fonts.textSMBold.font]))
    pill.baseForegroundColor = Colors.OnDark.magenta
    pill.background.strokeColor = Colors.OnDark.magenta
    pill.background.strokeWidth = 1
    pill.cornerStyle = .capsule
    pill.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14)
    todayButton.configuration = pill
    todayButton.addTarget(self, action: #selector(todayTapped), for: .touchUpInside)
    todayButton.accessibilityIdentifier = "balancesTodayButton"
    todayButton.setContentHuggingPriority(.required, for: .horizontal)
    todayButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    let monthRow = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [monthLabel, todayButton])
    monthRow.alignment = .center
    monthRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true

    noRateLabel.font = Fonts.textSM.font
    noRateLabel.textColor = Colors.OnDark.secondary
    noRateLabel.numberOfLines = 0
    noRateLabel.text = noRateText

    numberHost.view.backgroundColor = .clear
    numberHost.view.translatesAutoresizingMaskIntoConstraints = false
    numberHost.view.heightAnchor.constraint(equalToConstant: 44).isActive = true
    maskedLabel.font = Fonts.titleLG.font
    maskedLabel.textColor = Colors.textOnColor
    maskedLabel.text = ValueMask.placeholder
    maskedLabel.accessibilityLabel = ValueMask.accessibilityLabel
    maskedLabel.heightAnchor.constraint(equalToConstant: 44).isActive = true

    bars.translatesAutoresizingMaskIntoConstraints = false
    bars.heightAnchor.constraint(equalToConstant: 128).isActive = true
    bars.accessibilityIdentifier = "balancesMonthBars"
    bars.accessibilityLabel = "wallet.balances.monthPicker".localized
    bars.onChange = { [weak self] index in self?.show(months: index) }
    bars.onCommit = { [weak self] index in
      guard let self else { return }
      self.show(months: index)
      self.onSelect?(index)
    }

    noteLabel.font = Fonts.textXS.font
    noteLabel.textColor = Colors.OnDark.secondary
    noteLabel.numberOfLines = 0
    noteLabel.text = shortNote
    infoButton.setImage(UIImage(systemName: "info.circle"), for: .normal)
    infoButton.tintColor = Colors.OnDark.secondary
    infoButton.accessibilityLabel = "wallet.balances.moreInfo".localized
    infoButton.accessibilityIdentifier = "balancesInfoButton"
    infoButton.addTarget(self, action: #selector(infoTapped), for: .touchUpInside)
    infoButton.setContentHuggingPriority(.required, for: .horizontal)
    infoButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
    let noteRow = UIStackView(axis: .horizontal, spacing: Metrics.spacing1, arrangedSubviews: [noteLabel, infoButton, UIView()])
    noteRow.alignment = .center

    // The full notes: hidden until the (i) is tapped.
    notesStack.axis = .vertical
    notesStack.spacing = Metrics.spacing1
    notesStack.isHidden = true

    stack.axis = .vertical
    stack.spacing = Metrics.spacing2
    stack.isLayoutMarginsRelativeArrangement = true
    // The card's padding is fixed; it never grows by the screen's safe area.
    stack.insetsLayoutMarginsFromSafeArea = false
    stack.layoutMargins = UIEdgeInsets(
      top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing4, right: Metrics.spacing5)
    stack.translatesAutoresizingMaskIntoConstraints = false
    [captionLabel, monthRow, noRateLabel, numberHost.view, maskedLabel, bars, noteRow, notesStack]
      .forEach(stack.addArrangedSubview)
    stack.setCustomSpacing(Metrics.spacing1, after: monthRow)
    stack.setCustomSpacing(Metrics.spacing4, after: maskedLabel)
    stack.setCustomSpacing(Metrics.spacing4, after: numberHost.view)
    stack.setCustomSpacing(Metrics.spacing3, after: bars)
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradient.frame = bounds
    CATransaction.commit()
  }

  private static func number(_ value: Int) -> AnimatedNumberLabel {
    AnimatedNumberLabel(value: value, font: Fonts.titleLG.font, color: Colors.OnDark.text, prefix: "≈ ")
  }

  /// Fills the card. Kept between reloads, so the number rolls from the old total to the new one.
  /// Hidden values show the mask; the bars keep their shape, like the Budgets tab chart.
  func update(totals: [Int]?, months: Int, notes: [String], isValuesHidden: Bool) {
    self.totals = totals
    self.months = months
    self.isValuesHidden = isValuesHidden
    noRateLabel.isHidden = totals != nil
    bars.isHidden = totals == nil
    if let totals {
      bars.configure(values: totals, labels: totals.indices.map(barTitle), selected: months)
    }
    notesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for note in notes {
      let l = UILabel()
      l.font = Fonts.textXS.font
      l.textColor = Colors.OnDark.secondary
      l.numberOfLines = 0
      l.text = note
      notesStack.addArrangedSubview(l)
    }
    show(months: months)
  }

  /// The month label, the number, the pill and the bars for `months`, without a reload.
  private func show(months: Int) {
    let hasTotals = totals != nil
    numberHost.view.isHidden = !hasTotals || isValuesHidden
    maskedLabel.isHidden = !hasTotals || !isValuesHidden
    if let totals, months < totals.count { numberHost.rootView = Self.number(totals[months]) }
    monthLabel.text = monthTitle(months)
    monthLabel.superview?.isHidden = !hasTotals
    todayButton.isHidden = months == 0
    bars.setSelected(months)
    bars.accessibilityValue = accessibilityValue(months: months)
  }

  private func accessibilityValue(months: Int) -> String {
    guard let totals, months < totals.count else { return monthTitle(months) }
    let amount = isValuesHidden ? ValueMask.accessibilityLabel : "≈ " + totals[months].currencyString
    return monthTitle(months) + ", " + amount
  }

  /// What the screen shows: the month line text, for tests.
  var monthText: String? { monthLabel.text }
  var isTodayButtonVisible: Bool { !todayButton.isHidden }
  var areNotesOpen: Bool { !notesStack.isHidden }
  var isNumberMasked: Bool { !maskedLabel.isHidden }

  @objc private func todayTapped() {
    UISelectionFeedbackGenerator().selectionChanged()
    show(months: 0)
    onToday?()
  }

  @objc func infoTapped() {
    notesStack.isHidden.toggle()
    infoButton.setImage(UIImage(systemName: notesStack.isHidden ? "info.circle" : "info.circle.fill"), for: .normal)
    UIAccessibility.post(notification: .layoutChanged, argument: notesStack.isHidden ? infoButton : notesStack)
  }
}

// MARK: - The bars

/// One bar per month: index 0 is today (solid), the rest are a forecast (dashed). Tap a bar or drag
/// across them to pick a month; `onChange` fires while the finger moves, `onCommit` on release.
/// VoiceOver: one adjustable element (swipe up/down for the next/previous month).
final class MonthBarsView: UIView {
  var onChange: ((Int) -> Void)?
  var onCommit: ((Int) -> Void)?

  private(set) var values: [Int] = []
  private(set) var selected = 0
  private var barLayers: [CAShapeLayer] = []
  private var labels: [UILabel] = []
  private let feedback = UISelectionFeedbackGenerator()
  private static let labelHeight: CGFloat = 16
  private static let labelGap: CGFloat = 6
  private static let selectedFont = Fonts(size: 12, weight: .bold)

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = true
    accessibilityTraits = .adjustable
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
    pan.delegate = self
    addGestureRecognizer(pan)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(values: [Int], labels titles: [String], selected: Int) {
    if values.count != barLayers.count {
      barLayers.forEach { $0.removeFromSuperlayer() }
      labels.forEach { $0.removeFromSuperview() }
      barLayers = values.map { _ in
        let l = CAShapeLayer()
        l.lineWidth = 1
        layer.addSublayer(l)
        return l
      }
      labels = values.map { _ in
        let l = UILabel()
        l.font = Fonts.textXS.font
        l.textAlignment = .center
        l.isAccessibilityElement = false
        addSubview(l)
        return l
      }
    }
    self.values = values
    for (label, title) in zip(labels, titles) { label.text = title }
    self.selected = max(0, min(selected, values.count - 1))
    setNeedsLayout()
  }

  func setSelected(_ index: Int) {
    guard !values.isEmpty else { return }
    selected = max(0, min(index, values.count - 1))
    paint()
  }

  /// Bar height as a share of the room (0.15...1). The lowest total still shows a short bar, so the
  /// trend reads at a glance even when the totals are close; equal totals are all the same height.
  static func heightFractions(_ values: [Int]) -> [CGFloat] {
    guard let lo = values.min(), let hi = values.max() else { return [] }
    guard hi > lo else { return values.map { _ in 0.6 } }
    return values.map { 0.15 + 0.85 * CGFloat($0 - lo) / CGFloat(hi - lo) }
  }

  private func slotWidth() -> CGFloat { values.isEmpty ? 0 : bounds.width / CGFloat(values.count) }

  func index(atX x: CGFloat) -> Int {
    guard !values.isEmpty, bounds.width > 0 else { return 0 }
    return max(0, min(values.count - 1, Int(x / slotWidth())))
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let slot = slotWidth()
    let room = bounds.height - Self.labelHeight - Self.labelGap
    let barWidth = min(28, slot * 0.62)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (i, fraction) in Self.heightFractions(values).enumerated() {
      let h = max(4, room * fraction)
      let rect = CGRect(x: slot * CGFloat(i) + (slot - barWidth) / 2, y: room - h, width: barWidth, height: h)
      barLayers[i].path = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 4).cgPath
      labels[i].frame = CGRect(x: slot * CGFloat(i), y: room + Self.labelGap, width: slot, height: Self.labelHeight)
    }
    CATransaction.commit()
    paint()
  }

  private func paint() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (i, bar) in barLayers.enumerated() {
      let isSelected = i == selected
      if i == 0 {
        // Today is known: a solid bar.
        bar.fillColor = (isSelected ? Colors.OnDark.magenta : Colors.OnDark.track).cgColor
        bar.strokeColor = UIColor.clear.cgColor
        bar.lineDashPattern = nil
      } else {
        // Ahead is a forecast: dashed, like the Budgets tab's forecast bars.
        bar.fillColor = isSelected ? Colors.OnDark.magenta.withAlphaComponent(0.35).cgColor : UIColor.clear.cgColor
        bar.strokeColor = (isSelected ? Colors.OnDark.magenta : Colors.OnDark.tertiary).cgColor
        bar.lineDashPattern = [3, 2]
      }
      labels[i].textColor = isSelected ? Colors.OnDark.magenta : Colors.OnDark.secondary
      labels[i].font = isSelected ? Self.selectedFont.font : Fonts.textXS.font
    }
    CATransaction.commit()
  }

  private func move(to index: Int) {
    guard index != selected else { return }
    setSelected(index)
    feedback.selectionChanged()
    onChange?(index)
  }

  @objc private func tapped(_ g: UITapGestureRecognizer) {
    let i = index(atX: g.location(in: self).x)
    move(to: i)
    onCommit?(i)
  }

  @objc private func panned(_ g: UIPanGestureRecognizer) {
    switch g.state {
    case .began:
      feedback.prepare()
      move(to: index(atX: g.location(in: self).x))
    case .changed:
      move(to: index(atX: g.location(in: self).x))
    case .ended, .cancelled:
      onCommit?(selected)
    default: break
    }
  }

  override func accessibilityIncrement() {
    guard selected < values.count - 1 else { return }
    setSelected(selected + 1)
    onCommit?(selected)
  }

  override func accessibilityDecrement() {
    guard selected > 0 else { return }
    setSelected(selected - 1)
    onCommit?(selected)
  }
}

extension MonthBarsView: UIGestureRecognizerDelegate {
  /// Only a sideways drag picks months; an up/down drag still scrolls the screen.
  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
      return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
    let v = pan.velocity(in: self)
    return abs(v.x) > abs(v.y)
  }
}
