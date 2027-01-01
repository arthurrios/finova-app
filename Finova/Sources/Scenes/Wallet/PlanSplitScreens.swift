//
//  PlanSplitScreens.swift
//  Finova
//
//  "All wallets" (2.0, Arthur 2027-01-01): an amount for everything, and one line with a slider for
//  each wallet to split it. The form (month limit, new or changed category), a category's sheet, and
//  which wallets the view counts. Sums and saving: `PlanSplit.swift`. Rules: all-wallets/rules.md.
//

import UIKit

/// The same colour for an account in every place that shows its part.
enum PlanColors {
  static func color(at index: Int) -> UIColor {
    let palette = AllCurrenciesBudgetViewModel.palette
    return index == 0 ? Colors.mainMagenta : palette[(index - 1) % palette.count]
  }

  /// Main first, then the plans in the wallets' order, as the form lists them.
  static func keys(month: Int) -> [String] {
    let service = WalletService.shared
    var keys = [service.mainCurrency]
    for wallet in service.wallets() {
      let plan = service.planKey(for: wallet, month: month)
      let key = plan == service.mainCurrency ? BudgetKey.mainWallets(plan) : plan
      if !keys.contains(key) { keys.append(key) }
    }
    return keys
  }

  static func colors(month: Int) -> [String: UIColor] {
    Dictionary(keys(month: month).enumerated().map { ($1, color(at: $0)) }, uniquingKeysWith: { a, _ in a })
  }
}

// MARK: - The line and its slider

/// One line for the whole total: a coloured piece for each part, grey for what no wallet has yet.
final class PlanBar: UIView {
  private var pieces: [(share: CGFloat, color: UIColor)] = []

  init() {
    super.init(frame: .zero)
    heightAnchor.constraint(equalToConstant: 10).isActive = true
    backgroundColor = .clear
    contentMode = .redraw
    isAccessibilityElement = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ pieces: [(share: CGFloat, color: UIColor)]) {
    self.pieces = pieces
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).addClip()
    Colors.gray300.setFill()
    UIRectFill(bounds)
    var x: CGFloat = 0
    for piece in pieces where piece.share > 0 {
      let width = piece.share * bounds.width
      piece.color.setFill()
      UIRectFill(CGRect(x: x, y: 0, width: max(1, width - (x + width < bounds.width - 1 ? 2 : 0)), height: bounds.height))
      x += width
    }
  }
}

/// As long as the whole total. It stops where the other parts begin: that end is striped.
final class PlanSlider: UISlider {
  private let color: UIColor
  /// How far it may go, 0 to 1.
  var limit: Float = 1 { didSet { if limit != oldValue { setNeedsDisplay() } } }
  /// Called with the position of the finger, 0 to 1.
  var onSlide: ((Float) -> Void)?
  /// VoiceOver's up and down.
  var onStep: ((Int) -> Void)?
  var spokenValue: (() -> String)?
  private static let trackHeight: CGFloat = 6

  init(color: UIColor) {
    self.color = color
    super.init(frame: .zero)
    backgroundColor = .clear
    contentMode = .redraw
    minimumTrackTintColor = color
    maximumTrackTintColor = .clear
    setThumbImage(thumb(), for: .normal)
    setThumbImage(thumb(), for: .highlighted)
    addTarget(self, action: #selector(moved), for: .valueChanged)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (slider: PlanSlider, _: UITraitCollection) in
      slider.setThumbImage(slider.thumb(), for: .normal)
      slider.setThumbImage(slider.thumb(), for: .highlighted)
      slider.setNeedsDisplay()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func thumb() -> UIImage {
    let size = CGSize(width: 26, height: 26)
    return UIGraphicsImageRenderer(size: size).image { _ in
      let circle = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2))
      UIColor.white.setFill()
      circle.fill()
      color.resolvedColor(with: traitCollection).setStroke()
      circle.lineWidth = 3
      circle.stroke()
    }.withRenderingMode(.alwaysOriginal)
  }

  override func trackRect(forBounds bounds: CGRect) -> CGRect {
    CGRect(x: 0, y: (bounds.height - Self.trackHeight) / 2, width: bounds.width, height: Self.trackHeight)
  }

  override func draw(_ rect: CGRect) {
    let track = trackRect(forBounds: bounds)
    UIBezierPath(roundedRect: track, cornerRadius: track.height / 2).addClip()
    Colors.gray300.setFill()
    UIRectFill(track)
    guard limit < 1 else { return }
    // The thumb's middle never reaches the ends of the track.
    let half: CGFloat = 13
    let x = limit <= 0 ? 0 : half + CGFloat(limit) * (track.width - 2 * half)
    let taken = CGRect(x: x, y: track.minY, width: track.width - x, height: track.height)
    Colors.sheetSurface.setFill()
    UIRectFill(taken)
    let stripes = UIBezierPath()
    var left = taken.minX - taken.height
    while left < taken.maxX {
      stripes.move(to: CGPoint(x: left, y: taken.maxY))
      stripes.addLine(to: CGPoint(x: left + taken.height, y: taken.minY))
      left += 6
    }
    UIBezierPath(rect: taken).addClip()
    Colors.controlMuted.setStroke()
    stripes.lineWidth = 1.5
    stripes.stroke()
  }

  @objc private func moved() { onSlide?(value) }

  override func accessibilityIncrement() { onStep?(1) }
  override func accessibilityDecrement() { onStep?(-1) }
  override var accessibilityValue: String? {
    get { spokenValue?() ?? super.accessibilityValue }
    set { super.accessibilityValue = newValue }
  }
}

/// A choice with round ends: a ready-made split, or a wallet.
final class PlanChip: UIButton {
  init(_ title: String, fills: Bool, action: @escaping () -> Void) {
    super.init(frame: .zero)
    setTitle(title, for: .normal)
    titleLabel?.adjustsFontSizeToFitWidth = true
    titleLabel?.minimumScaleFactor = 0.7
    contentEdgeInsets = UIEdgeInsets(top: 0, left: Metrics.spacing4, bottom: 0, right: Metrics.spacing4)
    layer.cornerRadius = (fills ? Metrics.spacing11 : Metrics.spacing9) / 2
    layer.borderWidth = 1
    heightAnchor.constraint(equalToConstant: fills ? Metrics.spacing11 : Metrics.spacing9).isActive = true
    addAction(UIAction { _ in
      Haptics.play(.selection)
      action()
    }, for: .touchUpInside)
    isSelected = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isSelected: Bool {
    didSet {
      titleLabel?.font = (isSelected ? Fonts.textSMBold : Fonts.textSM).font
      setTitleColor(isSelected ? Colors.accentText : Colors.gray700, for: .normal)
      setTitleColor(isSelected ? Colors.accentText : Colors.gray700, for: .selected)
      backgroundColor = isSelected ? Colors.lowMagenta : .clear
      dynamicBorderColor = isSelected ? Colors.mainMagenta : Colors.gray300
    }
  }
}

// MARK: - One account in the form

private final class PlanPartRow: UIStackView {
  let index: Int
  let amountInput = Input(type: .currency, placeholder: "allWallets.split.noPart".localized)
  let percentInput = WalletCostsEditor.percentInput()
  let slider: PlanSlider
  private let spent = WalletViews.label(nil, Fonts.textXS, Colors.gray500)
  private let most = WalletViews.label(nil, Fonts.textXS, Colors.gray500)
  private let fits = WalletViews.label(nil, Fonts.textXS, Colors.gray700, lines: 0)
  private let growButton = UIButton(type: .system)
  private let fitsRow: UIStackView
  /// "Make the total X".
  var onGrow: (() -> Void)?

  init(index: Int, part: PlanSplit.Part, color: UIColor) {
    self.index = index
    slider = PlanSlider(color: color)
    fitsRow = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: [fits, growButton])
    super.init(frame: .zero)
    axis = .vertical
    spacing = Metrics.spacing2
    isLayoutMarginsRelativeArrangement = true
    layoutMargins = UIEdgeInsets(top: Metrics.spacing3, left: 0, bottom: Metrics.spacing3, right: 0)

    let dot = UIView()
    dot.backgroundColor = color
    dot.layer.cornerRadius = 5
    dot.widthAnchor.constraint(equalToConstant: 10).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
    let name = WalletViews.label(part.name, Fonts.textSMBold)
    name.setContentHuggingPriority(.defaultLow, for: .horizontal)
    for input in [amountInput, percentInput] {
      input.widthAnchor.constraint(equalToConstant: 152).isActive = true
      input.textField.textAlignment = .right
      input.addDoneButtonToolbar()
      input.textField.accessibilityLabel = part.name
    }
    percentInput.textField.keyboardType = .numberPad
    amountInput.setCurrency(part.currency)
    let top = UIStackView(
      axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [dot, name, amountInput, percentInput])
    top.alignment = .center

    slider.accessibilityLabel = part.name
    spent.text = "allWallets.split.spent".localized(WalletText.shown(WalletText.money(part.spent, part.currency)))
    most.textAlignment = .right
    let bottom = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [spent, most])

    growButton.titleLabel?.font = Fonts.textSMBold.font
    growButton.setTitleColor(Colors.accentText, for: .normal)
    growButton.contentHorizontalAlignment = .leading
    growButton.addAction(UIAction { [weak self] _ in self?.onGrow?() }, for: .touchUpInside)
    fitsRow.isHidden = true

    for view in [top, slider, bottom, fitsRow] as [UIView] { addArrangedSubview(view) }
    addArrangedSubview(WalletViews.divider())
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ split: PlanSplit, percents: [String: Int]?) {
    let part = split.parts[index]
    let total = split.total
    let hasSlider = split.hasSliders && (part.currency == split.mainCurrency || part.rate != nil)
    slider.isHidden = !hasSlider
    most.isHidden = !hasSlider
    amountInput.isHidden = percents != nil
    percentInput.isHidden = percents == nil

    if let percents {
      let share = part.accounts.reduce(0) { $0 + (percents[$1] ?? 0) }
      let left = 100 - percents.values.reduce(0, +)
      if !percentInput.textField.isFirstResponder { percentInput.text = share > 0 ? String(share) : nil }
      slider.limit = Float(share + left) / 100
      slider.value = Float(share) / 100
      slider.spokenValue = { "\(share)%" }
      most.text = left > 0 ? "allWallets.split.upTo".localized("\(share + left)%")
        : (share > 0 ? "allWallets.split.allLeft" : "allWallets.split.nothingLeft").localized
    } else {
      if !amountInput.textField.isFirstResponder {
        if part.amount > 0 { amountInput.setCentsValue(part.amount) } else { amountInput.clearAmount() }
      }
      let most = split.maximum(index), value = split.value(index)
      if total > 0 {
        slider.limit = Float(Double(most) / Double(total))
        slider.value = Float(Double(value) / Double(total))
      }
      slider.spokenValue = { WalletText.money(part.amount, part.currency) }
      self.most.text = most > value
        ? "allWallets.split.upTo".localized(WalletText.money(most, split.mainCurrency))
        : (value > 0 ? "allWallets.split.allLeft" : "allWallets.split.nothingLeft").localized
    }
  }

  /// "Only X fits." with a way out, while the typed amount is more than that.
  func showFits(_ amount: String?, total: String?) {
    fitsRow.isHidden = amount == nil
    fits.text = amount.map { "allWallets.split.fits".localized($0) }
    growButton.setTitle(total.map { "allWallets.split.grow".localized($0) }, for: .normal)
  }
}

extension Input {
  /// An empty amount field, with its hint showing.
  func clearAmount() {
    setCentsValue(0)
    text = nil
  }
}

// MARK: - Saving from the screens

/// Writes plans from the form. The main account's categories can be 36 rows, so they are written off
/// the main thread, as its own form does. Wallet writes post their change notice, so they stay on it.
enum PlanSaver {
  typealias Write = (subject: PlanSplit.Subject, key: String, amount: Int, reach: PlanReach)

  static func save(_ writes: [Write], month: Int, completion: @escaping (Error?) -> Void) {
    let service = WalletService.shared
    let main = service.mainCurrency
    DispatchQueue.global(qos: .userInitiated).async {
      var failure: Error?
      do {
        for write in writes {
          let run = { try service.planRows(write.key).save(write.amount, for: write.subject, month: month, reach: write.reach) }
          if write.key == main, write.subject != .limit { try run() } else { try DispatchQueue.main.sync(execute: run) }
        }
      } catch { failure = error }
      let result = failure
      DispatchQueue.main.async {
        // The dashboard reads the main account's figures again; the wallet views follow it.
        if writes.contains(where: { $0.key == main }) {
          NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
        }
        NotificationCenter.default.post(name: .walletDataChanged, object: nil)
        completion(result)
      }
    }
  }
}

// MARK: - The form

/// The total for every wallet and, when wanted, the part of each. `subject` nil: a new category.
final class PlanSplitFormViewController: WalletFormViewController {
  private let service = WalletService.shared
  private let month: Int
  private let own: AllWallets.MainMonth
  /// The person's own view it is for: its accounts and its total. Nil: "All wallets".
  private let ownView: WalletView?
  private let isNewCategory: Bool
  private var subject: PlanSplit.Subject?
  private var split: PlanSplit?

  /// The ready-made split on screen. Nil once somebody moved a part by hand.
  private var active: SplitPreset?
  private let savedPreset: SplitPreset
  /// What "Split every amount like this" will save.
  private var choice: SplitPreset
  private var choiceFollowsScreen = false
  private var reach = PlanReach.repeating(.everyMonth)
  private var openedReach = PlanReach.repeating(.everyMonth)
  private var isOpen: Bool
  private var wasTotalTyped = false
  private var isSaving = false

  private let categoryInput = Input(type: .picker(values: []), placeholder: "allocation.add.category.placeholder".localized)
  private let totalInput = Input(type: .currency, placeholder: .zeroAmountPlaceholder())
  private let repeatButton = WalletCostsEditor.menuButton()
  private let openRow = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [])
  private let splitStack = UIStackView(axis: .vertical, spacing: Metrics.spacing3, arrangedSubviews: [])
  private let partsStack = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [])
  private let bar = PlanBar()
  private let leftLabel = WalletViews.label(nil, Fonts.textSMBold)
  private var chips: [PlanChip] = []
  private var walletChips: [(id: String, chip: PlanChip)] = []
  private let walletChipsScroll = UIScrollView()
  private let walletChipsStack = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [])
  private let everySwitch = UISwitch()
  private let everyTitle = WalletViews.label(nil, Fonts.textSM)
  private let everyHint = WalletViews.label(nil, Fonts.textXS, Colors.gray500, lines: 0)
  private var rows: [PlanPartRow] = []
  /// An account keeps its colour in every view.
  private var partColors: [UIColor] = []

  init(subject: PlanSplit.Subject?, month: Int, main: AllWallets.MainMonth, view: WalletView? = nil, opensSplit: Bool = false) {
    ownView = view
    self.subject = subject
    self.month = month
    own = main
    isNewCategory = subject == nil
    // "Split every amount like this" is for "All wallets". In a view the buttons split one amount.
    savedPreset = view == nil ? WalletService.shared.splitPreset : SplitPreset.none
    choice = savedPreset
    // A view of a group's wallets has no total, so its parts are all there is to set.
    isOpen = opensSplit || (view != nil && WalletService.shared.groupId != nil)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The plan the total is saved in. A view of a group's wallets has none: only the parts are set there.
  private var totalKey: String? { AllWallets(service: service, view: ownView).totalKey }

  // MARK: Building

  override func viewDidLoad() {
    super.viewDidLoad()
    saveButton.setTitle("wallet.save".localized, for: .normal)
    if isNewCategory {
      let month = month, totalKey = totalKey
      categoryInput.useCategorySheet {
        let planned = Set((totalKey.map { WalletService.shared.categoryLines(currency: $0, month: month) } ?? [])
          .filter { $0.allocated > 0 }.map(\.categoryKey))
        return CategoryCatalog.shared.pickable().filter { !planned.contains($0.key) }
      }
      categoryInput.onPickerSelectionChanged = { [weak self] _ in self?.categoryChosen() }
      stack.addArrangedSubview(field("allWallets.split.category".localized, categoryInput))
    }
    totalInput.setCurrency(service.mainCurrency)
    totalInput.addDoneButtonToolbar()
    totalInput.textField.addTarget(self, action: #selector(totalTyped), for: .editingChanged)
    totalInput.textField.addTarget(self, action: #selector(totalDone), for: .editingDidEnd)
    if totalKey != nil {
      stack.addArrangedSubview(field(
        ownView.map { "allWallets.split.totalFieldView".localized($0.name) } ?? "allWallets.split.totalField".localized,
        totalInput))
    }
    stack.addArrangedSubview(field("repeat.title".localized, repeatButton))
    buildOpenRow()
    stack.addArrangedSubview(openRow)
    buildSplit()
    stack.addArrangedSubview(splitStack)
    if let subject { load(subject) }
    render()
  }

  private func buildOpenRow() {
    openRow.layer.cornerRadius = CornerRadius.large
    openRow.layer.borderWidth = 1
    openRow.dynamicBorderColor = Colors.gray300
    openRow.clipsToBounds = true
  }

  private func buildSplit() {
    // With no total there is nothing to split: only the field of each account.
    let hasTotal = totalKey != nil
    if hasTotal {
      splitStack.addArrangedSubview(WalletViews.label("allWallets.split.how".localized, Fonts.textSMBold, Colors.gray600))
    }
    let titles = ["allWallets.preset.none", "allWallets.preset.one", "allWallets.preset.equal", "allWallets.preset.percent"]
    chips = titles.enumerated().map { index, key in
      PlanChip(key.localized, fills: true) { [weak self] in self?.chosePreset(at: index) }
    }
    for pair in [Array(chips[0...1]), Array(chips[2...3])] where hasTotal {
      splitStack.addArrangedSubview(
        UIStackView(axis: .horizontal, spacing: Metrics.spacing2, distribution: .fillEqually, arrangedSubviews: pair))
    }
    walletChipsScroll.showsHorizontalScrollIndicator = false
    walletChipsScroll.addSubview(walletChipsStack)
    NSLayoutConstraint.activate([
      walletChipsStack.topAnchor.constraint(equalTo: walletChipsScroll.contentLayoutGuide.topAnchor),
      walletChipsStack.bottomAnchor.constraint(equalTo: walletChipsScroll.contentLayoutGuide.bottomAnchor),
      walletChipsStack.leadingAnchor.constraint(equalTo: walletChipsScroll.contentLayoutGuide.leadingAnchor),
      walletChipsStack.trailingAnchor.constraint(equalTo: walletChipsScroll.contentLayoutGuide.trailingAnchor),
      walletChipsScroll.heightAnchor.constraint(equalTo: walletChipsStack.heightAnchor),
    ])
    splitStack.addArrangedSubview(walletChipsScroll)

    everySwitch.onTintColor = Colors.mainMagenta
    everySwitch.accessibilityLabel = "allWallets.split.every".localized
    everySwitch.addTarget(self, action: #selector(everyChanged), for: .valueChanged)
    everySwitch.setContentHuggingPriority(.required, for: .horizontal)
    let texts = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: [everyTitle, everyHint])
    let every = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [texts, everySwitch])
    every.alignment = .center
    // A switch draws a little past its own frame.
    every.isLayoutMarginsRelativeArrangement = true
    every.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: Metrics.spacing1)
    if ownView == nil { splitStack.addArrangedSubview(every) }
    splitStack.addArrangedSubview(bar)
    let left = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      WalletViews.label("allWallets.split.notInAWallet".localized, Fonts.textSMBold), leftLabel,
    ])
    leftLabel.textAlignment = .right
    if hasTotal { splitStack.addArrangedSubview(left) }
    splitStack.addArrangedSubview(partsStack)
  }

  private func load(_ subject: PlanSplit.Subject) {
    self.subject = subject
    var split = service.planSplit(subject, month: month, main: own, view: ownView)
    let hasParts = split.parts.contains { $0.amount > 0 }
    if split.storedTotal == 0, !hasParts { active = choice }
    else if split.follows(choice) { active = choice }
    else { active = hasParts ? nil : SplitPreset.none }
    reach = service.planReach(subject, month: month, split: split)
    openedReach = reach
    if wasTotalTyped {
      if let active { split.setTotal(totalInput.centsValue, following: active) } else { split.setTotal(totalInput.centsValue) }
    }
    self.split = split
    if hasParts { isOpen = true }
    if let total = split.typedTotal { totalInput.setCentsValue(total) } else { totalInput.clearAmount() }

    let colors = PlanColors.colors(month: month)
    partColors = split.parts.enumerated().map { colors[$1.key] ?? PlanColors.color(at: $0) }
    rows = split.parts.enumerated().map { index, part in
      let row = PlanPartRow(index: index, part: part, color: partColors[index])
      row.amountInput.textField.addTarget(self, action: #selector(partTyped(_:)), for: .editingChanged)
      row.amountInput.textField.addTarget(self, action: #selector(partDone), for: .editingDidEnd)
      row.percentInput.textField.addTarget(self, action: #selector(partTyped(_:)), for: .editingChanged)
      row.percentInput.textField.addTarget(self, action: #selector(partDone), for: .editingDidEnd)
      row.slider.onSlide = { [weak self] position in self?.slid(index, to: position) }
      row.slider.onStep = { [weak self] direction in self?.stepped(index, direction) }
      return row
    }
    partsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    rows.forEach(partsStack.addArrangedSubview)

    walletChipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    walletChips = accounts(of: split).map { account in
      (account.id, PlanChip(account.name, fills: false) { [weak self] in self?.apply(.one(account.id)) })
    }
    walletChips.forEach { walletChipsStack.addArrangedSubview($0.chip) }
  }

  /// Every account of the form. A shared budget gives its first wallet's id.
  private func accounts(of split: PlanSplit) -> [(id: String, name: String)] {
    split.parts.compactMap { part in part.accounts.first.map { ($0, part.name) } }
  }

  // MARK: Showing

  private func render() {
    let monthName = Self.monthName(month)
    switch subject {
    case nil: titleLabel.text = "allWallets.split.newTitle".localized
    case .limit: titleLabel.text = "allWallets.split.limitTitle".localized(monthName)
    case .category(let category):
      titleLabel.text = isNewCategory ? "allWallets.split.newTitle".localized
        : ownView.map { "allWallets.split.categoryTitleView".localized(category.displayName, $0.name) }
          ?? "allWallets.split.categoryTitle".localized(category.displayName)
    }
    titleLabel.applyStyle()
    updateRepeatMenu()
    updateOpenRow()
    splitStack.isHidden = !isOpen || split == nil
    guard let split else { return }

    if let active {
      let index: Int
      switch active {
      case .none: index = 0
      case .one: index = 1
      case .equal: index = 2
      case .percent: index = 3
      }
      chips.enumerated().forEach { $1.isSelected = $0 == index }
    } else {
      chips.forEach { $0.isSelected = false }
    }
    if case .one(let id) = active {
      walletChipsScroll.isHidden = false
      let part = split.parts.first { $0.accounts.contains(id) }
      walletChips.forEach { item in item.chip.isSelected = part?.accounts.contains(item.id) ?? false }
    } else {
      walletChipsScroll.isHidden = true
    }

    everySwitch.isHidden = active == nil
    if let active {
      everyTitle.text = "allWallets.split.every".localized
      let isOn = active == choice
      if everySwitch.isOn != isOn { everySwitch.setOn(isOn, animated: everySwitch.window != nil) }
      everyHint.text = isOn ? "allWallets.split.everyOn".localized : "allWallets.split.everyNow".localized(name(of: choice))
    } else {
      everyTitle.text = "allWallets.split.byHand".localized
      everyHint.text = "allWallets.split.onlyThis".localized
    }

    let total = split.total
    bar.show(total == 0 ? [] : split.parts.indices.map {
      (CGFloat(split.value($0)) / CGFloat(total), partColors[$0])
    })
    leftLabel.text = WalletText.money(split.notInAWallet, split.mainCurrency)
    rows.forEach { $0.show(split, percents: percents) }
  }

  /// The shares on screen in "By percentage".
  private var percents: [String: Int]? {
    if case .percent(let shares) = active { return shares }
    return nil
  }

  private func updateOpenRow() {
    openRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
    openRow.isHidden = isOpen
    guard !isOpen else { return }
    let hint = active.flatMap { $0 == SplitPreset.none ? nil : name(of: $0) } ?? "allWallets.split.optional".localized
    openRow.addArrangedSubview(WalletViews.row(
      icon: nil, title: "allWallets.split.open".localized, subtitle: hint, amount: nil, chevron: true
    ) { [weak self] in self?.openSplit() })
  }

  private func openSplit() {
    guard split != nil else {
      categoryInput.setError(true, nudge: true)
      return
    }
    view.endEditing(true)
    isOpen = true
    UIView.animate(withDuration: 0.25) {
      self.render()
      self.view.layoutIfNeeded()
    }
  }

  /// "equal parts", "all in Nubank".
  private func name(of preset: SplitPreset) -> String {
    switch preset {
    case .none: return "allWallets.preset.none".localized
    case .one(let id): return "allWallets.preset.allIn".localized(
      id == WalletService.mainAccountId ? service.mainAccountName : service.wallet(uuid: id)?.name ?? "")
    case .equal: return "allWallets.preset.equal".localized
    case .percent: return "allWallets.preset.percent".localized
    }
  }

  static func monthName(_ anchor: Int) -> String {
    let start = Date.fromMonthAnchor(anchor)
    return "month.\(DateFormatter.monthFormatter.string(from: start).lowercased()).ext".localized
  }

  // MARK: Repeat

  private func updateRepeatMenu() {
    let start = Date.fromMonthAnchor(month)
    func title(_ reach: PlanReach) -> String {
      switch reach {
      case .onlyThisMonth: return "allWallets.split.onlyMonth".localized(Self.monthName(month))
      case .repeating(let pattern): return pattern.summary(from: start, showsDays: false)
      }
    }
    func isSame(_ a: PlanReach, _ b: PlanReach) -> Bool {
      switch (a, b) {
      case (.onlyThisMonth, .onlyThisMonth): return true
      case (.repeating(let a), .repeating(let b)): return a.isSameRepeat(as: b)
      default: return false
      }
    }
    var options: [PlanReach] = [.repeating(.everyMonth), .onlyThisMonth]
    if subject != .limit {
      options += [2, 3, 6, 12].map { .repeating(RepeatPattern(every: $0, days: [.day(1)])) }
      if !options.contains(where: { isSame($0, openedReach) }) { options.insert(openedReach, at: 0) }
    }
    repeatButton.setTitle(title(reach) + "  ▾", for: .normal)
    repeatButton.menu = UIMenu(children: options.map { option in
      UIAction(title: title(option), state: isSame(option, reach) ? .on : .off) { [weak self] _ in
        guard let self else { return }
        self.reach = isSame(option, self.openedReach) ? self.openedReach : option
        self.updateRepeatMenu()
      }
    })
  }

  // MARK: Changes

  private func categoryChosen() {
    guard let category = categoryInput.selectedCategory else { return }
    load(.category(category))
    render()
  }

  @objc private func totalTyped() {
    wasTotalTyped = true
    totalInput.setError(false)
    let amount = totalInput.centsValue
    if let active { split?.setTotal(amount, following: active) } else { split?.setTotal(amount) }
    rows.forEach { $0.showFits(nil, total: nil) }
    render()
  }

  /// A total can't be under the parts: the field says what it became.
  @objc private func totalDone() {
    guard let split else { return }
    if let total = split.typedTotal { totalInput.setCentsValue(total) } else { totalInput.clearAmount() }
  }

  private func chosePreset(at index: Int) {
    guard let split else { return }
    switch index {
    case 0: apply(.none)
    case 1:
      if case .one = active { return }
      if case .one = choice { return apply(choice) }
      let most = split.parts.indices.max { split.value($0) < split.value($1) }.flatMap { split.value($0) > 0 ? $0 : nil } ?? 0
      apply(.one(split.parts[most].accounts.first ?? WalletService.mainAccountId))
    case 2: apply(.equal)
    default:
      if percents != nil { return }
      if case .percent = choice, !split.parts.contains(where: { $0.amount > 0 }) { return apply(choice) }
      apply(.percent(split.percents))
    }
  }

  private func apply(_ preset: SplitPreset) {
    view.endEditing(true)
    active = preset
    choiceFollowsScreen = false
    choice = savedPreset
    split?.apply(preset)
    rows.forEach { $0.showFits(nil, total: nil) }
    render()
  }

  @objc private func everyChanged() {
    guard let active else { return }
    if everySwitch.isOn {
      choice = active
      choiceFollowsScreen = true
    } else {
      choice = savedPreset == active ? SplitPreset.none : savedPreset
      choiceFollowsScreen = false
      // "Don't split" is where everyone starts: there is nothing to go back to.
      if active == SplitPreset.none { choice = SplitPreset.none }
    }
    render()
  }

  private func slid(_ index: Int, to position: Float) {
    guard let split else { return }
    if percents != nil { return setShare(index, Int((position * 100).rounded())) }
    let before = split.parts[index].amount
    self.split?.slide(index, to: Int(Double(position) * Double(split.total)))
    movedByHand(index, before: before)
  }

  private func stepped(_ index: Int, _ direction: Int) {
    guard let split else { return }
    if let percents {
      let share = split.parts[index].accounts.reduce(0) { $0 + (percents[$1] ?? 0) }
      return setShare(index, share + direction)
    }
    let before = split.parts[index].amount
    self.split?.slide(index, to: split.value(index) + direction * split.step)
    movedByHand(index, before: before)
  }

  private func movedByHand(_ index: Int, before: Int) {
    rows[index].showFits(nil, total: nil)
    if let now = split?.parts[index].amount, now != before {
      active = nil
      // A tick where the slider can go no further.
      if let split, split.value(index) == split.maximum(index) { Haptics.play(.selection) }
    }
    render()
  }

  /// "By percentage": whole percents, never more than the others leave.
  private func setShare(_ index: Int, _ wanted: Int) {
    guard var shares = percents, let part = split?.parts[index], let account = part.accounts.first else { return }
    part.accounts.forEach { shares[$0] = nil }
    let share = min(max(0, wanted), 100 - shares.values.reduce(0, +))
    if share > 0 { shares[account] = share }
    active = .percent(shares)
    if choiceFollowsScreen { choice = .percent(shares) }
    split?.apply(.percent(shares))
    render()
  }

  @objc private func partTyped(_ field: UITextField) {
    guard let row = rows.first(where: { $0.amountInput.textField === field || $0.percentInput.textField === field }) else { return }
    if row.percentInput.textField === field {
      return setShare(row.index, Int((field.text ?? "").filter(\.isNumber).prefix(3)) ?? 0)
    }
    let amount = row.amountInput.centsValue
    active = nil
    let needed = split?.type(row.index, amount: amount)
    if let needed, let split {
      let part = split.parts[row.index]
      row.showFits(WalletText.money(part.amount, part.currency), total: WalletText.money(needed, split.mainCurrency))
      row.onGrow = { [weak self] in
        guard let self else { return }
        self.split?.setTotal(needed)
        self.split?.type(row.index, amount: amount)
        if let total = self.split?.typedTotal { self.totalInput.setCentsValue(total) }
        row.showFits(nil, total: nil)
        self.view.endEditing(true)
        self.render()
      }
    } else {
      row.showFits(nil, total: nil)
    }
    render()
  }

  @objc private func partDone() { render() }

  // MARK: Saving

  override func didTapSave() {
    guard !isSaving else { return }
    guard let split, let subject else {
      categoryInput.setError(true, nudge: true)
      return
    }
    view.endEditing(true)
    guard split.total > 0 || !split.changes.isEmpty else {
      totalInput.setError(true, nudge: true)
      return
    }
    let reach = reach
    let writes = (self.split ?? split).writes(reach, repeatChanged: reach != openedReach)
      .map { (subject: subject, key: $0.key, amount: $0.amount, reach: reach) }
    setSaving(true)
    PlanSaver.save(writes, month: month) { [weak self] error in
      guard let self else { return }
      if let error {
        self.setSaving(false)
        logError("[PlanSplit] save failed: \(error)")
        return self.showFailure(error)
      }
      self.saveChoice(after: subject)
    }
  }

  private func setSaving(_ saving: Bool) {
    isSaving = saving
    if saving { saveButton.startLoading() } else { saveButton.stopLoading() }
    isModalInPresentation = saving
  }

  /// A new "every amount like this" may also be for the amounts set before, never for past months.
  private func saveChoice(after subject: PlanSplit.Subject) {
    guard choice != savedPreset else { return finish() }
    service.setSplitPreset(choice)
    let others = month < Date().monthAnchor ? []
      : service.totalsFollowing(savedPreset, month: month, main: own).filter { $0 != subject }
    guard !others.isEmpty else { return finish() }
    let alert = UIAlertController(
      title: others.count == 1 ? "allWallets.split.othersTitle.one".localized : "allWallets.split.othersTitle".localized(others.count),
      message: nil, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "allWallets.split.othersYes".localized(Self.monthName(month)), style: .default) { [weak self] _ in
      self?.splitAgain(others)
    })
    alert.addAction(UIAlertAction(title: "allWallets.split.othersNo".localized, style: .cancel) { [weak self] _ in self?.finish() })
    present(alert, animated: true)
  }

  private func splitAgain(_ subjects: [PlanSplit.Subject]) {
    let writes = subjects.flatMap { subject -> [PlanSaver.Write] in
      var split = service.planSplit(subject, month: month, main: own)
      let reach = service.planReach(subject, month: month, split: split)
      split.setTotal(split.total, following: choice)
      return split.changes.map { (subject: subject, key: $0.key, amount: $0.amount, reach: reach) }
    }
    PlanSaver.save(writes, month: month) { [weak self] error in
      guard let self else { return }
      if let error {
        self.setSaving(false)
        return self.showFailure(error)
      }
      self.finish()
    }
  }

  private func finish() {
    Haptics.play(.saved)
    dismiss(animated: true)
  }
}

// MARK: - A category in "All wallets"

/// What is left of the total, and each wallet's part of it.
final class PlanCategoryViewController: WalletFormViewController {
  private let line: AllWallets.Line
  private let month: Int
  private let note: String?
  var onPart: ((AllWallets.Part) -> Void)?
  var onChange: (() -> Void)?

  init(line: AllWallets.Line, month: Int, note: String?) {
    self.line = line
    self.month = month
    self.note = note
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    let service = WalletService.shared
    titleLabel.text = line.category.displayName + " · " + PlanSplitFormViewController.monthName(month)
    titleLabel.applyStyle()
    saveButton.variant = .outlined
    saveButton.setTitle((line.allocated > 0 ? "allWallets.split.change" : "allWallets.split.set").localized, for: .normal)

    func shown(_ amount: Int, _ currency: String) -> String { WalletText.shown(WalletText.money(amount, currency)) }
    let main = service.mainCurrency
    let left = line.allocated - line.used
    let big: String, small: String
    if line.allocated == 0 {
      big = shown(line.used, main)
      small = "allWallets.split.noTotal".localized
    } else {
      big = shown(abs(left), main)
      small = (left < 0 ? "allWallets.split.overOf" : "allWallets.split.leftOf").localized(shown(line.allocated, main))
    }
    let amount = WalletViews.big(big, color: left < 0 && line.allocated > 0 ? Colors.mainRed : Colors.gray700)
    amount.setContentHuggingPriority(.required, for: .horizontal)
    let head = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      amount, WalletViews.label(small, Fonts.textSM, Colors.gray500),
    ])
    head.alignment = .lastBaseline
    stack.addArrangedSubview(head)
    stack.addArrangedSubview(WalletViews.progress(used: line.used, total: line.allocated))
    if let note { stack.addArrangedSubview(WalletViews.label(note, Fonts.textXS, Colors.gray500, lines: 0)) }

    let colors = PlanColors.colors(month: month)
    let list = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [])
    for part in line.parts {
      let code = service.planCurrency(part.key)
      let name = part.key == main ? service.mainAccountName : service.planName(part.key, month: month)
      let color = colors[part.key] ?? Colors.gray400
      let amounts = part.allocated > 0
        ? shown(part.used, code) + " / " + shown(part.allocated, code)
        : shown(part.used, code) + " · " + "allWallets.split.noPart.inline".localized
      list.addArrangedSubview(row(
        color: color, name: name, amounts: amounts,
        bar: WalletViews.progress(
          used: part.allocated > 0 ? part.used : min(1, part.used), total: part.allocated > 0 ? part.allocated : 1, color: color),
        action: { [weak self] in
          self?.dismiss(animated: true) { self?.onPart?(part) }
        }))
      list.addArrangedSubview(WalletViews.divider())
    }
    if line.notInAWallet > 0 {
      list.addArrangedSubview(row(
        color: Colors.gray300, name: "allWallets.split.notInAWallet".localized, amounts: shown(line.notInAWallet, main),
        bar: nil, action: nil))
    }
    stack.addArrangedSubview(list)
  }

  private func row(color: UIColor, name: String, amounts: String, bar: UIView?, action: (() -> Void)?) -> UIView {
    let dot = UIView()
    dot.backgroundColor = color
    dot.layer.cornerRadius = 5
    dot.widthAnchor.constraint(equalToConstant: 10).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
    let text = WalletViews.keyValue(name, amounts, bold: false)
    let middle = UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [text] + (bar.map { [$0] } ?? []))
    let row = TapRow(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [dot, middle])
    if action != nil { row.addArrangedSubview(WalletViews.chevron()) }
    row.alignment = .center
    row.isLayoutMarginsRelativeArrangement = true
    row.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: 0, bottom: Metrics.spacing4, right: 0)
    row.isAccessibilityElement = true
    row.accessibilityLabel = WalletText.spoken(name + ", " + amounts)
    if action != nil {
      row.action = action
      row.accessibilityTraits = .button
    }
    return row
  }

  override func didTapSave() {
    dismiss(animated: true) { [onChange] in onChange?() }
  }
}

// MARK: - Which wallets count

/// Every account with a box to tick. At least one stays ticked when `needsOne`.
final class AccountChecklist: UIStackView {
  private(set) var picked: Set<String>
  var onChange: (() -> Void)?
  private let needsOne: Bool
  private var boxes: [String: UIImageView] = [:]
  private var choices: [String: TapRow] = [:]

  init(picked: Set<String>, needsOne: Bool) {
    self.picked = picked
    self.needsOne = needsOne
    super.init(frame: .zero)
    axis = .vertical
    for account in AccountSwitcher.accounts() {
      let id = account.id ?? WalletService.mainAccountId
      let box = UIImageView()
      box.contentMode = .scaleAspectFit
      box.widthAnchor.constraint(equalToConstant: Metrics.spacing6).isActive = true
      box.heightAnchor.constraint(equalToConstant: Metrics.spacing6).isActive = true
      boxes[id] = box
      let balance = WalletText.shown(WalletText.money(account.balance, account.currency))
      let texts = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: [
        WalletViews.label(account.name, Fonts.textSMBold), WalletViews.label(balance, Fonts.textXS, Colors.gray500),
      ])
      let row = TapRow(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [box, texts])
      row.alignment = .center
      row.isLayoutMarginsRelativeArrangement = true
      row.layoutMargins = UIEdgeInsets(top: Metrics.spacing3, left: 0, bottom: Metrics.spacing3, right: 0)
      row.isAccessibilityElement = true
      row.accessibilityLabel = WalletText.spoken(account.name + ", " + balance)
      row.action = { [weak self] in self?.flip(id) }
      choices[id] = row
      addArrangedSubview(row)
      addArrangedSubview(WalletViews.divider())
    }
    update()
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The ticked accounts that are on screen: a choice may still name a wallet that is gone.
  var shownPicked: Set<String> { picked.intersection(boxes.keys) }

  private func flip(_ id: String) {
    if picked.contains(id) {
      guard !needsOne || shownPicked.count > 1 else { return Haptics.play(.invalidInput) }
      picked.remove(id)
    } else {
      picked.insert(id)
    }
    Haptics.play(.selection)
    update()
    onChange?()
  }

  private func update() {
    for (id, box) in boxes {
      let isIn = picked.contains(id)
      box.image = UIImage(systemName: isIn ? "checkmark.square.fill" : "square")
      box.tintColor = isIn ? Colors.mainMagenta : Colors.controlMuted
      choices[id]?.accessibilityTraits = isIn ? [.button, .selected] : .button
    }
  }
}

/// "Wallets in this view": this person's choice, only for "All wallets".
final class WalletsInViewViewController: WalletFormViewController {
  private let service = WalletService.shared
  private lazy var list = AccountChecklist(picked: accounts.subtracting(service.accountsLeftOut), needsOne: true)
  private lazy var accounts = Set(service.wallets().map(\.uuid) + [WalletService.mainAccountId])
  /// A view made from these ticks: open it.
  var onNewView: ((WalletView) -> Void)?

  override func viewDidLoad() {
    super.viewDidLoad()
    titleLabel.text = "allWallets.view.title".localized
    titleLabel.applyStyle()
    saveButton.setTitle("allWallets.view.done".localized, for: .normal)
    stack.addArrangedSubview(WalletViews.label("allWallets.view.body".localized, Fonts.textSM, Colors.gray500, lines: 0))
    stack.addArrangedSubview(list)
    stack.addArrangedSubview(WalletViews.ghostButton(
      "walletView.saveAs".localized, target: self, action: #selector(saveAsView)))
  }

  /// "All wallets" keeps the choice it had: the ticks go to the new view.
  @objc private func saveAsView() {
    guard let presenter = presentingViewController else { return }
    let form = WalletViewFormViewController(view: nil, accounts: list.shownPicked)
    form.onSaved = onNewView
    dismiss(animated: true) { WalletNavigator.present(form, from: presenter) }
  }

  override func didTapSave() {
    let out = accounts.subtracting(list.picked)
    if out != service.accountsLeftOut { service.setAccountsLeftOut(out) }
    dismiss(animated: true)
  }
}

// MARK: - A person's own view

/// A name and the accounts of a view. `view` nil: a new one, with `accounts` ticked.
final class WalletViewFormViewController: WalletFormViewController {
  private let service = WalletService.shared
  private let edited: WalletView?
  private let list: AccountChecklist
  private let nameInput = Input(type: .normal, placeholder: "walletView.name.placeholder".localized)
  private let countLabel = WalletViews.label(nil, Fonts.textSM, Colors.gray500)
  private let sumLabel = WalletViews.label(nil, Fonts.textSMBold)
  var onSaved: ((WalletView) -> Void)?

  init(view: WalletView?, accounts: Set<String> = []) {
    edited = view
    list = AccountChecklist(picked: view?.accounts ?? accounts, needsOne: false)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    titleLabel.text = (edited == nil ? "walletView.new" : "walletView.edit.title").localized
    titleLabel.applyStyle()
    saveButton.setTitle((edited == nil ? "walletView.create" : "wallet.save").localized, for: .normal)
    nameInput.textField.text = edited?.name
    nameInput.textField.autocapitalizationType = .sentences
    nameInput.textField.addTarget(self, action: #selector(nameTyped), for: .editingChanged)
    stack.addArrangedSubview(field("walletView.name".localized, nameInput))
    stack.addArrangedSubview(field("allWallets.view.title".localized, list))
    sumLabel.textAlignment = .right
    sumLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    stack.addArrangedSubview(
      UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [countLabel, sumLabel]))
    if edited != nil {
      stack.addArrangedSubview(WalletViews.ghostButton(
        "walletView.delete".localized, target: self, action: #selector(askDelete)))
    }
    list.onChange = { [weak self] in self?.showSum() }
    showSum()
  }

  private func showSum() {
    let picked = list.shownPicked
    countLabel.text = picked.count == 1
      ? "walletView.count.one".localized : "walletView.count".localized(picked.count)
    let view = WalletView(uuid: "", name: "", accounts: picked)
    let total = AllWallets(view: view).balances().total(
      main: TransactionLedgerService().balanceAsOf(), asOf: BalancesViewController.readDate(projectionMonths: nil))
    let amount = WalletText.shown((total.isConverted ? "≈ " : "") + WalletText.money(total.minor, service.mainCurrency))
    sumLabel.text = [amount, AllWallets.note(missing: total.missing)].compactMap { $0 }.joined(separator: " · ")
    sumLabel.accessibilityLabel = WalletText.spoken(sumLabel.text ?? "")
  }

  @objc private func nameTyped() { nameInput.setError(false) }

  override func didTapSave() {
    let name = (nameInput.textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return nameInput.setError(true, nudge: true) }
    guard !list.shownPicked.isEmpty else { return Haptics.play(.invalidInput) }
    let saved: WalletView?
    if var view = edited {
      view.name = name
      view.accounts = list.picked
      saved = service.saveView(view)
    } else {
      saved = service.createView(name: name, accounts: list.shownPicked)
    }
    guard let saved else { return showFailure(WalletError.writeFailed) }
    Haptics.play(.saved)
    dismiss(animated: true) { [onSaved] in onSaved?(saved) }
  }

  @objc private func askDelete() {
    guard let edited else { return }
    let alert = UIAlertController(
      title: "walletView.delete.title".localized(edited.name), message: "walletView.delete.body".localized,
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    alert.addAction(UIAlertAction(title: "walletView.delete".localized, style: .destructive) { [weak self] _ in
      guard let self else { return }
      do {
        try self.service.deleteView(edited)
        self.dismiss(animated: true)
      } catch {
        logError("[WalletView] delete failed: \(error)")
        self.showFailure(error)
      }
    })
    present(alert, animated: true)
  }
}
