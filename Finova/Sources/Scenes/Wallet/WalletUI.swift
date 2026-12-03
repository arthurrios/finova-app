//
//  WalletUI.swift
//  Finova
//
//  Shared pieces for the wallet screens (docs/usd-wallet-plan.md §6, mockups a–f): the standard
//  header with the glass back button, cards, rows, and money text. Full amounts always follow the
//  phone's locale for every currency ("US$ 1.000,00" on pt-BR).
//

import UIKit

enum WalletText {
  /// A rate as a plain number with 4 decimals in the phone's format: 5,9398.
  static func rate(_ micros: Int, locale: Locale = .autoupdatingCurrent) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.locale = locale
    f.minimumFractionDigits = 4
    f.maximumFractionDigits = 4
    f.roundingMode = .halfEven
    return f.string(from: NSDecimalNumber(decimal: Decimal(micros) / Decimal(FxMath.microsPerUnit))) ?? "\(micros)"
  }

  /// A per-unit amount in micros as money: 50_000 → "R$ 0,05". Never drops part of a cent: a value
  /// below the currency's digits keeps up to 6 decimals (55_000 → "R$ 0,055").
  static func perUnit(_ micros: Int, _ currency: String, locale: Locale = .autoupdatingCurrent) -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.locale = locale
    f.currencyCode = currency
    let digits = CurrencyUtils.fractionDigits(for: currency)
    f.minimumFractionDigits = digits
    f.maximumFractionDigits = 6
    let value = Decimal(micros) / Decimal(FxMath.microsPerUnit)
    return f.string(from: NSDecimalNumber(decimal: value)) ?? "\(value)"
  }

  /// A wallet-currency amount in the phone's format.
  static func money(_ minor: Int, _ currency: String) -> String {
    ForeignCurrencyService.format(amountMinor: minor, currency: currency)
  }

  /// "+US$ 1.000,00" / "−US$ 42,40" (a real minus).
  static func signed(_ minor: Int, _ currency: String) -> String {
    let body = money(abs(minor), currency)
    return minor < 0 ? "\u{2212}" + body : "+" + body
  }

  /// Main-currency amount, in the app's usual format.
  static func main(_ minor: Int) -> String { minor.currencyString }

  static func shortDate(_ epoch: Int) -> String { ForeignCurrencyService.shortDate(epoch: epoch) }

  static func fullDate(_ date: Date) -> String { DateFormatter.fullDateFormatter.string(from: date) }

  static func categoryName(_ key: String?) -> String? {
    guard let key else { return nil }
    return TransactionCategory.allCases.first { $0.key == key }?.description
  }

  static func categoryIcon(_ key: String?, type: TransactionType) -> UIImage? {
    let category = TransactionCategory.allCases.first { $0.key == key } ?? .miscellaneous
    return UIImage(named: category.iconName(for: type))?.withRenderingMode(.alwaysTemplate)
  }
}

/// A screen with the app's standard header (glass back button, uppercase title, subtitle) and a
/// scrolling column of cards.
class WalletScreenViewController: UIViewController {
  let titleLabel = UILabel()
  let subtitleLabel = UILabel()
  let stack = UIStackView()
  private let scrollView = UIScrollView()
  private var observer: NSObjectProtocol?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Colors.gray200
    navigationController?.setNavigationBarHidden(true, animated: false)

    let header = UIView()
    header.backgroundColor = Colors.gray100
    header.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header)

    let glass = UIView()
    glass.translatesAutoresizingMaskIntoConstraints = false
    let back = UIButton(type: .system)
    back.setImage(UIImage(named: "chevronLeft")?.withRenderingMode(.alwaysTemplate), for: .normal)
    back.tintColor = Colors.gray700
    back.accessibilityLabel = "wallet.back".localized
    back.translatesAutoresizingMaskIntoConstraints = false
    back.addTarget(self, action: #selector(didTapBack), for: .touchUpInside)
    glass.addSubview(back)
    header.addSubview(glass)
    glass.applyClearGlass(cornerRadius: 18)
    if #unavailable(iOS 26.0) { glass.backgroundColor = Colors.gray100 }

    titleLabel.fontStyle = Fonts.titleSM
    titleLabel.textColor = Colors.gray700
    subtitleLabel.font = Fonts.textSM.font
    subtitleLabel.textColor = Colors.gray500
    let texts = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: [titleLabel, subtitleLabel])
    texts.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(texts)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.showsVerticalScrollIndicator = false
    view.addSubview(scrollView)
    stack.axis = .vertical
    stack.spacing = Metrics.spacing4
    stack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(stack)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      glass.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing4),
      glass.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Metrics.spacing5),
      glass.widthAnchor.constraint(equalToConstant: Metrics.spacing9),
      glass.heightAnchor.constraint(equalToConstant: Metrics.spacing9),
      back.topAnchor.constraint(equalTo: glass.topAnchor),
      back.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
      back.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
      back.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
      texts.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: Metrics.spacing4),
      texts.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -Metrics.spacing5),
      texts.centerYAnchor.constraint(equalTo: glass.centerYAnchor),
      header.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: Metrics.spacing5),

      scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.spacing5),
      stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
      stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),
      stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing8),
    ])

    observer = NotificationCenter.default.addObserver(
      forName: .walletDataChanged, object: nil, queue: .main) { [weak self] _ in self?.reload() }
    reload()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setNavigationBarHidden(true, animated: animated)
  }

  deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

  /// Rebuild the cards. Subclasses override.
  func reload() {}

  func clear() { stack.arrangedSubviews.forEach { $0.removeFromSuperview() } }

  @objc private func didTapBack() { navigationController?.popViewController(animated: true) }
}

enum WalletViews {
  static func card(_ views: [UIView], padded: Bool = true, spacing: CGFloat = Metrics.spacing2) -> UIView {
    let s = UIStackView(axis: .vertical, spacing: spacing, arrangedSubviews: views)
    s.backgroundColor = Colors.gray100
    s.layer.cornerRadius = CornerRadius.extraLarge
    s.layer.borderWidth = 1
    s.layer.borderColor = Colors.gray300.cgColor
    s.clipsToBounds = true
    if padded {
      s.isLayoutMarginsRelativeArrangement = true
      s.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing5, bottom: Metrics.spacing4, right: Metrics.spacing5)
    }
    return s
  }

  /// A card with the app's header strip ("TRANSAÇÕES  48") and rows under it.
  static func listCard(title: String, count: Int?, rows: [UIView]) -> UIView {
    let header = CardHeader(headerTitle: title, itemsQuantity: count.map(String.init))
    header.layer.cornerRadius = 0
    header.layer.borderWidth = 0
    var views: [UIView] = [header]
    for row in rows {
      views.append(divider())
      views.append(row)
    }
    return card(views, padded: false, spacing: 0)
  }

  static func caption(_ text: String, color: UIColor = Colors.gray600) -> UILabel {
    let l = UILabel()
    l.fontStyle = Fonts.titleXS
    l.textColor = color
    l.text = text
    l.applyStyle()
    return l
  }

  static func label(_ text: String?, _ font: Fonts, _ color: UIColor = Colors.gray700, lines: Int = 1) -> UILabel {
    let l = UILabel()
    l.font = font.font
    l.textColor = color
    l.text = text
    l.numberOfLines = lines
    l.adjustsFontSizeToFitWidth = lines == 1
    l.minimumScaleFactor = 0.7
    return l
  }

  /// A large amount: `Fonts.titleLG`, scaled down to fit.
  static func big(_ text: String, color: UIColor = Colors.gray700) -> UILabel {
    let l = UILabel()
    l.font = Fonts.titleLG.font
    l.textColor = color
    l.text = text
    l.adjustsFontSizeToFitWidth = true
    l.minimumScaleFactor = 0.6
    return l
  }

  static func divider() -> UIView {
    let v = UIView()
    v.backgroundColor = Colors.gray300
    v.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return v
  }

  static func icon(_ image: UIImage?, text: String? = nil) -> UIView {
    let box = UIView()
    box.backgroundColor = Colors.gray200
    box.layer.cornerRadius = CornerRadius.large
    box.layer.borderWidth = 1
    box.layer.borderColor = Colors.gray300.cgColor
    box.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([box.widthAnchor.constraint(equalToConstant: Metrics.spacing10), box.heightAnchor.constraint(equalToConstant: Metrics.spacing10)])
    if let text {
      let l = label(text, Fonts.titleXS, Colors.mainMagenta)
      l.textAlignment = .center
      l.translatesAutoresizingMaskIntoConstraints = false
      box.addSubview(l)
      NSLayoutConstraint.activate([l.centerXAnchor.constraint(equalTo: box.centerXAnchor), l.centerYAnchor.constraint(equalTo: box.centerYAnchor), l.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor, constant: -4)])
    } else {
      let iv = UIImageView(image: image)
      iv.tintColor = Colors.mainMagenta
      iv.contentMode = .scaleAspectFit
      iv.translatesAutoresizingMaskIntoConstraints = false
      box.addSubview(iv)
      NSLayoutConstraint.activate([iv.centerXAnchor.constraint(equalTo: box.centerXAnchor), iv.centerYAnchor.constraint(equalTo: box.centerYAnchor), iv.widthAnchor.constraint(equalToConstant: Metrics.spacing5), iv.heightAnchor.constraint(equalToConstant: Metrics.spacing5)])
    }
    return box
  }

  /// icon · title / subtitle · amount (· chevron). Tappable when `action` is set.
  static func row(
    icon: UIView?, title: String, subtitle: String?, amount: String?, amountColor: UIColor = Colors.gray700,
    chevron: Bool = false, background: UIColor? = nil, action: (() -> Void)? = nil
  ) -> UIView {
    let titleL = label(title, Fonts.textSMBold)
    var texts: [UIView] = [titleL]
    if let subtitle { texts.append(label(subtitle, Fonts.textXS, Colors.gray500, lines: 2)) }
    let textStack = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: texts)
    var items: [UIView] = []
    if let icon { items.append(icon) }
    items.append(textStack)
    if let amount {
      let a = label(amount, Fonts.textSMBold, amountColor)
      a.textAlignment = .right
      a.setContentCompressionResistancePriority(.required, for: .horizontal)
      a.setContentHuggingPriority(.required, for: .horizontal)
      items.append(a)
    }
    if chevron {
      let c = WalletViews.chevron()
      c.setContentHuggingPriority(.required, for: .horizontal)
      items.append(c)
    }
    let row = TapRow(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: items)
    row.alignment = .center
    row.isLayoutMarginsRelativeArrangement = true
    row.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing5, bottom: Metrics.spacing4, right: Metrics.spacing5)
    row.backgroundColor = background
    row.action = action
    if action != nil {
      row.isAccessibilityElement = true
      row.accessibilityTraits = .button
      row.accessibilityLabel = [title, subtitle, amount].compactMap { $0 }.joined(separator: ", ")
    }
    return row
  }

  /// A full-width text button like "+ Nova carteira".
  /// The app's outlined `Button` ("+ Nova carteira").
  static func ghostButton(_ title: String, target: Any, action: Selector) -> UIButton {
    let b = Button(variant: .outlined, label: title)
    b.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight).isActive = true
    b.addTarget(target, action: action, for: .touchUpInside)
    return b
  }

  /// Keeps a fixed-size view at its own size, on the left, inside a vertical stack.
  static func leading(_ view: UIView) -> UIView {
    let row = UIStackView(axis: .horizontal, spacing: 0, arrangedSubviews: [view, UIView()])
    row.alignment = .center
    return row
  }

  /// The same "›" the Settings rows use.
  static func chevron() -> UIView {
    let iv = UIImageView(image: UIImage(systemName: "chevron.right"))
    iv.tintColor = Colors.gray400
    iv.contentMode = .scaleAspectFit
    iv.translatesAutoresizingMaskIntoConstraints = false
    iv.widthAnchor.constraint(equalToConstant: Metrics.spacing3).isActive = true
    iv.heightAnchor.constraint(equalToConstant: Metrics.spacing3).isActive = true
    iv.setContentHuggingPriority(.required, for: .horizontal)
    return iv
  }

  static func progress(used: Int, total: Int) -> UIView {
    let track = UIView()
    track.backgroundColor = Colors.gray300
    track.layer.cornerRadius = CornerRadius.small
    track.clipsToBounds = true
    track.heightAnchor.constraint(equalToConstant: Metrics.spacing2).isActive = true
    let fill = UIView()
    fill.backgroundColor = used > total && total > 0 ? Colors.mainRed : Colors.mainMagenta
    fill.layer.cornerRadius = CornerRadius.small
    fill.translatesAutoresizingMaskIntoConstraints = false
    track.addSubview(fill)
    // No budget set: show an empty bar, not a full one.
    let ratio = total > 0 ? min(1, CGFloat(used) / CGFloat(total)) : 0
    NSLayoutConstraint.activate([
      fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
      fill.topAnchor.constraint(equalTo: track.topAnchor),
      fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
      fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: max(ratio, 0.0001)),
    ])
    return track
  }

  static func keyValue(_ key: String, _ value: String, valueColor: UIColor = Colors.gray700, bold: Bool = true) -> UIView {
    let k = label(key, Fonts.textSM, Colors.gray700)
    let v = label(value, bold ? Fonts.textSMBold : Fonts.textSM, valueColor)
    v.textAlignment = .right
    v.setContentCompressionResistancePriority(.required, for: .horizontal)
    return UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [k, v])
  }
}

/// A horizontal stack that runs a closure on tap.
final class TapRow: UIStackView {
  var action: (() -> Void)? {
    didSet {
      gestureRecognizers?.forEach(removeGestureRecognizer)
      if action != nil { addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped))) }
    }
  }
  @objc private func tapped() { action?() }
  override func accessibilityActivate() -> Bool { action?(); return action != nil }
}

/// Switches between the main balance and each wallet currency: "R$ 37.909 | US$ 945". The app's
/// segmented-control look (`InputSegmentedControl`): gray200, magenta selection, input font.
final class AccountSwitcher: UIView {
  /// nil = the main balance; otherwise a wallet currency.
  var onSelect: ((String?) -> Void)?
  private let control = UISegmentedControl()
  private var codes: [String?] = []

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    control.translatesAutoresizingMaskIntoConstraints = false
    control.backgroundColor = Colors.gray200
    control.selectedSegmentTintColor = Colors.mainMagenta
    control.layer.borderWidth = 1
    control.layer.borderColor = Colors.gray300.cgColor
    control.layer.cornerRadius = CornerRadius.large
    control.setTitleTextAttributes([.foregroundColor: Colors.gray700, .font: Fonts.textSMBold.font], for: .normal)
    control.setTitleTextAttributes([.foregroundColor: Colors.gray100, .font: Fonts.textSMBold.font], for: .selected)
    control.addTarget(self, action: #selector(changed), for: .valueChanged)
    control.accessibilityLabel = "wallet.switcher.accessibility".localized
    addSubview(control)
    NSLayoutConstraint.activate([
      control.topAnchor.constraint(equalTo: topAnchor),
      control.leadingAnchor.constraint(equalTo: leadingAnchor),
      control.trailingAnchor.constraint(equalTo: trailingAnchor),
      control.bottomAnchor.constraint(equalTo: bottomAnchor),
      control.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// One segment for the main balance, then one per wallet currency, each with its balance in
  /// whole units in the phone's format.
  func refresh(selected: String?) {
    let service = WalletService.shared
    var items: [(String?, String)] = [(nil, Self.whole(TransactionLedgerService().balanceAsOf(), service.mainCurrency))]
    items += service.balancesByCurrency().map { ($0.currency, Self.whole($0.totalMinor, $0.currency)) }
    codes = items.map(\.0)
    control.removeAllSegments()
    for (i, item) in items.enumerated() {
      control.insertSegment(withTitle: ValueMask.isActive ? Self.symbolOnly(item.0) : item.1, at: i, animated: false)
    }
    control.selectedSegmentIndex = codes.firstIndex(where: { $0 == selected }) ?? 0
  }

  @objc private func changed() {
    let index = control.selectedSegmentIndex
    guard codes.indices.contains(index) else { return }
    onSelect?(codes[index])
  }

  private static func symbolOnly(_ code: String?) -> String {
    ForeignCurrencyService.symbol(for: code ?? WalletService.shared.mainCurrency)
  }

  /// R$ 37.358 / US$ 1.240: whole units in the phone's format (rounded toward zero).
  static func whole(_ minor: Int, _ currency: String) -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.locale = .autoupdatingCurrent
    f.currencyCode = currency
    f.maximumFractionDigits = 0
    f.minimumFractionDigits = 0
    f.roundingMode = .down
    let digits = CurrencyUtils.fractionDigits(for: currency)
    let value = NSDecimalNumber(value: minor).dividing(by: NSDecimalNumber(decimal: pow(10, digits)))
    return f.string(from: value) ?? "\(currency) \(value)"
  }
}

/// The dashboard's account switcher, shown only when a wallet exists (mockup a, now a switcher).
final class DashboardBalancesRow: UIView {
  var onSelectCurrency: ((String) -> Void)?
  private let switcher = AccountSwitcher()

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    addSubview(switcher)
    NSLayoutConstraint.activate([
      switcher.topAnchor.constraint(equalTo: topAnchor),
      switcher.leadingAnchor.constraint(equalTo: leadingAnchor),
      switcher.trailingAnchor.constraint(equalTo: trailingAnchor),
      switcher.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    switcher.onSelect = { [weak self] code in
      guard let self else { return }
      self.switcher.refresh(selected: nil)  // The dashboard is always "Principal".
      if let code { self.onSelectCurrency?(code) }
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func refresh() { switcher.refresh(selected: nil) }

  static func whole(_ minor: Int, _ currency: String) -> String { AccountSwitcher.whole(minor, currency) }
}
