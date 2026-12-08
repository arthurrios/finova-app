//
//  DailyBalanceChartView.swift
//  Finova
//
//  The month's balance at the end of each day, as one line, on the dark month card.
//
//  It is the day slider in picture form: it shows the same days, marks the same selected day, and a
//  drag or a tap on it picks a day the same way. The open iPhone Duo shows it above the slider, in
//  the space the stretched card would otherwise leave empty. iPhone and iPad swap it in for the
//  slider from a header button, in the slider's own 40 pt, so their layout does not move.
//

import UIKit

protocol DailyBalanceChartViewDelegate: AnyObject {
  /// While the finger moves. Called only when the day changes.
  func dailyBalanceChart(_ chart: DailyBalanceChartView, didChangeDay day: Int)
  /// When the finger lifts, or on a tap.
  func dailyBalanceChart(_ chart: DailyBalanceChartView, didSelectDay day: Int)
}

final class DailyBalanceChartView: UIView {
  weak var delegate: DailyBalanceChartViewDelegate?

  /// One balance per day of the month, in cents: index 0 is day 1.
  private(set) var balances: [Int] = []
  /// Today's day in the current month; 0 for any other month. Days after it are a forecast and
  /// draw dashed.
  private var today = 0
  private(set) var selectedDay = 1

  private let zeroLine = CAShapeLayer()
  private let pastLine = CAShapeLayer()
  private let futureLine = CAShapeLayer()
  private let cursorLine = CAShapeLayer()
  private let dot: UIView = {
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
    view.backgroundColor = Colors.gray100
    view.layer.cornerRadius = 5
    return view
  }()
  private var lastReportedDay = 0
  /// What VoiceOver reads for a point. Nil reads "balance on day N" (the month card).
  var pointDescription: ((Int) -> String)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = true
    accessibilityTraits = .adjustable

    zeroLine.strokeColor = Colors.gray600.cgColor
    zeroLine.lineWidth = 1
    zeroLine.lineDashPattern = [3, 4]
    for line in [pastLine, futureLine] {
      line.fillColor = UIColor.clear.cgColor
      line.strokeColor = Colors.mainMagenta.cgColor
      line.lineWidth = 2.5
      line.lineCap = .round
      line.lineJoin = .round
    }
    futureLine.lineDashPattern = [4, 5]
    futureLine.opacity = 0.6
    cursorLine.strokeColor = Colors.gray100.withAlphaComponent(0.35).cgColor
    cursorLine.lineWidth = 1
    [zeroLine, pastLine, futureLine, cursorLine].forEach(layer.addSublayer)
    addSubview(dot)

    addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(balances: [Int], today: Int, selectedDay: Int) {
    self.balances = balances
    self.today = today
    self.selectedDay = min(max(1, selectedDay), max(1, balances.count))
    setNeedsLayout()
  }

  func setSelectedDay(_ day: Int) {
    guard !balances.isEmpty else { return }
    let clamped = min(max(1, day), balances.count)
    guard clamped != selectedDay else { return }
    selectedDay = clamped
    placeCursor()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    drawLines()
    placeCursor()
  }

  // MARK: - Drawing

  /// Leaves room for the dot at the edges, so the first and last day are not cut in half.
  private var plotRect: CGRect { bounds.insetBy(dx: 5, dy: 6) }

  private var valueRange: (low: CGFloat, high: CGFloat) {
    let low = CGFloat(balances.min() ?? 0)
    let high = CGFloat(balances.max() ?? 0)
    // A flat month still gets a visible, centred line.
    return high - low < 1 ? (low - 1, high + 1) : (low, high)
  }

  private func point(forDay day: Int) -> CGPoint {
    let rect = plotRect
    let count = balances.count
    let x = count > 1
      ? rect.minX + rect.width * CGFloat(day - 1) / CGFloat(count - 1)
      : rect.midX
    let (low, high) = valueRange
    let value = CGFloat(balances[day - 1])
    let y = rect.maxY - rect.height * (value - low) / (high - low)
    return CGPoint(x: x, y: y)
  }

  private func drawLines() {
    guard !balances.isEmpty, bounds.width > 0 else {
      [zeroLine, pastLine, futureLine].forEach { $0.path = nil }
      return
    }
    let count = balances.count
    // A past month is all known; the current month splits at today; a future month is all forecast.
    let lastKnown = today > 0 ? min(today, count) : (isFutureMonth ? 1 : count)

    let past = UIBezierPath()
    past.move(to: point(forDay: 1))
    if lastKnown > 1 { (2...lastKnown).forEach { past.addLine(to: point(forDay: $0)) } }
    pastLine.path = isFutureMonth ? nil : past.cgPath

    let future = UIBezierPath()
    future.move(to: point(forDay: isFutureMonth ? 1 : lastKnown))
    if lastKnown < count { ((lastKnown + 1)...count).forEach { future.addLine(to: point(forDay: $0)) } }
    futureLine.path = lastKnown < count || isFutureMonth ? future.cgPath : nil

    let (low, high) = valueRange
    if low < 0, high > 0 {
      let rect = plotRect
      let y = rect.maxY - rect.height * (0 - low) / (high - low)
      let zero = UIBezierPath()
      zero.move(to: CGPoint(x: rect.minX, y: y))
      zero.addLine(to: CGPoint(x: rect.maxX, y: y))
      zeroLine.path = zero.cgPath
    } else {
      zeroLine.path = nil
    }
  }

  /// Set by the card: true when the whole month is still ahead.
  var isFutureMonth = false {
    didSet { setNeedsLayout() }
  }

  private func placeCursor() {
    guard !balances.isEmpty, bounds.width > 0 else {
      dot.isHidden = true
      cursorLine.path = nil
      return
    }
    dot.isHidden = false
    let center = point(forDay: selectedDay)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let cursor = UIBezierPath()
    cursor.move(to: CGPoint(x: center.x, y: bounds.minY))
    cursor.addLine(to: CGPoint(x: center.x, y: bounds.maxY))
    cursorLine.path = cursor.cgPath
    CATransaction.commit()
    dot.center = center
    accessibilityValue = pointDescription?(selectedDay)
      ?? String(format: "monthCard.balanceOnDay".localized, selectedDay.localizedDayOfMonth)
  }

  // MARK: - Picking a day

  private func day(atX x: CGFloat) -> Int {
    let rect = plotRect
    guard balances.count > 1, rect.width > 0 else { return 1 }
    let fraction = min(max(0, (x - rect.minX) / rect.width), 1)
    return Int((fraction * CGFloat(balances.count - 1)).rounded()) + 1
  }

  @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
    guard !balances.isEmpty else { return }
    let day = day(atX: gesture.location(in: self).x)
    switch gesture.state {
    case .began, .changed:
      setSelectedDay(day)
      if day != lastReportedDay {
        lastReportedDay = day
        UISelectionFeedbackGenerator().selectionChanged()
        delegate?.dailyBalanceChart(self, didChangeDay: day)
      }
    case .ended, .cancelled:
      lastReportedDay = 0
      delegate?.dailyBalanceChart(self, didSelectDay: selectedDay)
    default:
      break
    }
  }

  @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
    guard !balances.isEmpty else { return }
    setSelectedDay(day(atX: gesture.location(in: self).x))
    delegate?.dailyBalanceChart(self, didSelectDay: selectedDay)
  }

  override func accessibilityIncrement() {
    setSelectedDay(selectedDay + 1)
    delegate?.dailyBalanceChart(self, didSelectDay: selectedDay)
  }

  override func accessibilityDecrement() {
    setSelectedDay(selectedDay - 1)
    delegate?.dailyBalanceChart(self, didSelectDay: selectedDay)
  }
}
