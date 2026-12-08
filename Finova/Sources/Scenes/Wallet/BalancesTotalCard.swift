//
//  BalancesTotalCard.swift
//  Finova
//
//  The Balances screen's total, dressed like the month card (Arthur, 2026-12-07): the dark card,
//  the number that rolls when it changes, a line of the total for today and each month ahead with
//  a dot on the chosen month, and the slider with a bubble that names that month.
//

import SwiftUI
import UIKit

final class BalancesTotalCard: UIView {
  /// Live while the slider or the line is dragged: months ahead (0 is today).
  var onPreview: ((Int) -> Void)?
  /// On release.
  var onSelect: ((Int) -> Void)?
  var onToday: (() -> Void)?

  /// The total in the main currency for today (index 0) and the end of each month ahead.
  /// Nil when a rate is missing: then the card shows `noRateText` and no line.
  private var totals: [Int]?
  private(set) var months = 0
  private let monthTitle: (Int) -> String
  private let bubbleTitle: (Int) -> String

  private let gradient = Colors.gradientBlack
  private let stack = UIStackView()
  private let captionLabel = UILabel()
  private let noRateLabel = UILabel()
  private let numberHost: UIHostingController<AnimatedNumberLabel>
  private let chart = DailyBalanceChartView()
  private let slider = DaySlider()
  private let todayButton = UIButton(type: .system)
  private let aheadLabel = UILabel()
  private let notesStack = UIStackView()

  init(
    caption: String, noRateText: String, maxMonths: Int,
    monthTitle: @escaping (Int) -> String, bubbleTitle: @escaping (Int) -> String
  ) {
    self.monthTitle = monthTitle
    self.bubbleTitle = bubbleTitle
    numberHost = UIHostingController(rootView: Self.number(0))
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.insertSublayer(gradient, at: 0)
    layer.cornerRadius = CornerRadius.extraLarge
    clipsToBounds = true

    captionLabel.fontStyle = Fonts.titleXS
    captionLabel.textColor = Colors.gray400
    captionLabel.text = caption
    captionLabel.applyStyle()

    noRateLabel.font = Fonts.textSM.font
    noRateLabel.textColor = Colors.gray400
    noRateLabel.numberOfLines = 0
    noRateLabel.text = noRateText

    numberHost.view.backgroundColor = .clear
    numberHost.view.translatesAutoresizingMaskIntoConstraints = false
    numberHost.view.heightAnchor.constraint(equalToConstant: 44).isActive = true

    chart.delegate = self
    chart.pointDescription = { [weak self] point in self?.monthTitle(point - 1) ?? "" }
    chart.heightAnchor.constraint(equalToConstant: 64).isActive = true

    slider.snapsToMarkers = false
    slider.tooltipText = { [weak self] step in self?.bubbleTitle(step - 1) ?? "" }
    slider.delegate = self
    slider.accessibilityIdentifier = "balancesMonthSlider"
    slider.translatesAutoresizingMaskIntoConstraints = false
    slider.heightAnchor.constraint(equalToConstant: 44).isActive = true
    slider.configure(currentDay: 1, totalDaysInMonth: maxMonths + 1, currentMonthDay: 1)

    todayButton.setTitle("wallet.balances.asOfToday".localized, for: .normal)
    todayButton.titleLabel?.font = Fonts.textSMBold.font
    todayButton.addTarget(self, action: #selector(todayTapped), for: .touchUpInside)
    todayButton.accessibilityIdentifier = "balancesTodayButton"
    aheadLabel.font = Fonts.textSMBold.font
    aheadLabel.textColor = Colors.mainMagenta
    aheadLabel.textAlignment = .right
    let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [todayButton, UIView(), aheadLabel])

    notesStack.axis = .vertical
    notesStack.spacing = Metrics.spacing1

    stack.axis = .vertical
    stack.spacing = Metrics.spacing2
    stack.isLayoutMarginsRelativeArrangement = true
    stack.layoutMargins = UIEdgeInsets(
      top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing5, right: Metrics.spacing5)
    stack.translatesAutoresizingMaskIntoConstraints = false
    [captionLabel, noRateLabel, numberHost.view, chart, slider, row, notesStack].forEach(stack.addArrangedSubview)
    // The bubble over the thumb needs room under the line.
    stack.setCustomSpacing(Metrics.spacing4, after: chart)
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
    AnimatedNumberLabel(value: value, font: Fonts.titleLG.font, color: Colors.gray100, prefix: "≈ ")
  }

  /// Fills the card. Kept between reloads, so the number rolls from the old total to the new one.
  func update(totals: [Int]?, months: Int, notes: [String]) {
    self.totals = totals
    self.months = months
    noRateLabel.isHidden = totals != nil
    numberHost.view.isHidden = totals == nil
    chart.isHidden = totals == nil
    if let totals {
      // Point 1 is today (known); the months after it are a forecast and draw dashed.
      chart.configure(balances: totals, today: 1, selectedDay: months + 1)
      chart.setSelectedDay(months + 1)
    }
    slider.setDay(months + 1, animated: false)
    notesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for note in notes {
      let l = UILabel()
      l.font = Fonts.textXS.font
      l.textColor = Colors.gray400
      l.numberOfLines = 0
      l.text = note
      notesStack.addArrangedSubview(l)
    }
    show(months: months)
  }

  /// The number, the line's dot, the slider and the labels for `months`, without a reload.
  private func show(months: Int) {
    if let totals, months < totals.count { numberHost.rootView = Self.number(totals[months]) }
    aheadLabel.text = months == 0 ? nil : monthTitle(months)
    // "Hoje" is a plain label at today and a magenta button back to today otherwise.
    todayButton.tintColor = months == 0 ? Colors.gray400 : Colors.mainMagenta
    todayButton.isEnabled = months != 0
  }

  @objc private func todayTapped() {
    UISelectionFeedbackGenerator().selectionChanged()
    onToday?()
  }
}

extension BalancesTotalCard: DaySliderDelegate {
  func daySlider(_ slider: DaySlider, didChangeDay day: Int) {
    chart.setSelectedDay(day)
    show(months: day - 1)
    onPreview?(day - 1)
  }

  func daySlider(_ slider: DaySlider, didSelectDay day: Int) {
    chart.setSelectedDay(day)
    show(months: day - 1)
    onSelect?(day - 1)
  }

  func daySlider(_ slider: DaySlider, didReachCurrentDay day: Int) {}
}

extension BalancesTotalCard: DailyBalanceChartViewDelegate {
  func dailyBalanceChart(_ chart: DailyBalanceChartView, didChangeDay day: Int) {
    slider.setDay(day, animated: false)
    show(months: day - 1)
    onPreview?(day - 1)
  }

  func dailyBalanceChart(_ chart: DailyBalanceChartView, didSelectDay day: Int) {
    slider.setDay(day, animated: true)
    show(months: day - 1)
    onSelect?(day - 1)
  }
}
