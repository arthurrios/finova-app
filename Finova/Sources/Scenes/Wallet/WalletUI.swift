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

  /// An amount as a row shows it: the mask while values are hidden.
  static func shown(_ amount: String, hidden: Bool = ValueMask.isActive) -> String {
    hidden ? ValueMask.placeholder : amount
  }

  /// What VoiceOver reads for a text that may hold the mask: "value hidden", never the bullets.
  static func spoken(_ text: String) -> String {
    text.replacingOccurrences(of: ValueMask.placeholder, with: ValueMask.accessibilityLabel)
  }

  static func shortDate(_ epoch: Int) -> String { ForeignCurrencyService.shortDate(epoch: epoch) }

  static func fullDate(_ date: Date) -> String { DateFormatter.fullDateFormatter.string(from: date) }

  static func categoryName(_ key: String?) -> String? {
    guard let key else { return nil }
    return TransactionCategory.stored(key)?.description
  }

  static func categoryIcon(_ key: String?, type: TransactionType) -> UIImage? {
    let category = TransactionCategory.stored(key) ?? .miscellaneous
    return CategoryIconImage.image(category.iconName(for: type))?.withRenderingMode(.alwaysTemplate)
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
  private var visibility: ValueVisibilityObservation?
  private weak var backGlass: UIView?
  private weak var headerTexts: UIView?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Colors.gray200
    navigationController?.setNavigationBarHidden(true, animated: false)

    let header = UIView()
    header.backgroundColor = Colors.gray100
    header.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header)

    let glass = UIView()
    backGlass = glass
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
    headerTexts = texts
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
      // The side safe area: on the closed iPhone Duo the status column on the right covered the
      // end of each card (the same rule as `setupContentViewToBounds`). The header's colour still
      // runs to the edge.
      scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.spacing5),
      stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
      stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),
      stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing8),
    ])
    // An iPad window's corner buttons sit where the back button (or, on the tab root, the title) starts.
    glass.keepClearOfWindowControls()

    observer = NotificationCenter.default.addObserver(
      forName: .walletDataChanged, object: nil, queue: .main) { [weak self] _ in self?.reload() }
    // Every wallet screen masks its amounts while values are hidden, so it redraws on a toggle.
    visibility = ValueVisibilityStore.shared.observe { [weak self] _ in self?.reload() }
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
    s.dynamicBorderColor = Colors.gray300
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
    if text.contains(ValueMask.placeholder) { l.accessibilityLabel = WalletText.spoken(text) }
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
    box.dynamicBorderColor = Colors.gray300
    box.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([box.widthAnchor.constraint(equalToConstant: Metrics.spacing10), box.heightAnchor.constraint(equalToConstant: Metrics.spacing10)])
    if let text {
      let l = label(text, Fonts.titleXS, Colors.accentText)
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
      // A masked amount is read as "value hidden", never as bullets.
      row.accessibilityLabel = WalletText.spoken([title, subtitle, amount].compactMap { $0 }.joined(separator: ", "))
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

  /// The From / To box of a transfer sheet, a button that opens a menu.
  static func styleSide(_ box: UIButton) {
    box.contentHorizontalAlignment = .leading
    box.titleLabel?.numberOfLines = 2
    box.backgroundColor = Colors.gray200
    box.layer.cornerRadius = CornerRadius.large
    box.layer.borderWidth = 1
    box.dynamicBorderColor = Colors.gray300
    box.contentEdgeInsets = UIEdgeInsets(top: Metrics.spacing2, left: Metrics.spacing4, bottom: Metrics.spacing2, right: Metrics.spacing2)
    box.heightAnchor.constraint(equalToConstant: Metrics.spacing15).isActive = true
    box.showsMenuAsPrimaryAction = true
  }

  static func setSide(_ box: UIButton, caption: String, name: String) {
    let text = NSMutableAttributedString(
      string: caption + "\n", attributes: [.font: Fonts.textXS.font, .foregroundColor: Colors.gray500])
    text.append(NSAttributedString(
      string: name, attributes: [.font: Fonts.textSMBold.font, .foregroundColor: Colors.gray700]))
    box.setAttributedTitle(text, for: .normal)
  }

  static func swapButton(target: Any, action: Selector) -> UIButton {
    let swap = UIButton(type: .system)
    swap.setImage(UIImage(named: "lucide_arrowRightLeft")?.withRenderingMode(.alwaysTemplate), for: .normal)
    swap.tintColor = Colors.gray700
    swap.backgroundColor = Colors.sheetSurface
    swap.layer.cornerRadius = CornerRadius.extraLarge
    swap.layer.borderWidth = 1
    swap.dynamicBorderColor = Colors.gray300
    swap.accessibilityLabel = "wallet.transfer.swap".localized
    swap.widthAnchor.constraint(equalToConstant: Metrics.spacing9).isActive = true
    swap.heightAnchor.constraint(equalToConstant: Metrics.spacing9).isActive = true
    swap.addTarget(target, action: action, for: .touchUpInside)
    return swap
  }

  static func progress(used: Int, total: Int, color: UIColor = Colors.mainMagenta) -> UIView {
    let track = UIView()
    track.backgroundColor = Colors.gray300
    track.layer.cornerRadius = CornerRadius.small
    track.clipsToBounds = true
    track.heightAnchor.constraint(equalToConstant: Metrics.spacing2).isActive = true
    let fill = UIView()
    fill.backgroundColor = used > total && total > 0 ? Colors.mainRed : color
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
    if value.contains(ValueMask.placeholder) { v.accessibilityLabel = WalletText.spoken(value) }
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
  /// nil = the main balance; otherwise a wallet's uuid.
  var onSelect: ((String?) -> Void)?
  /// "Gerenciar carteiras": opens the Carteiras tab.
  var onManage: (() -> Void)?
  /// One chip in the header: the active account's symbol and a chevron. Tapping opens the account
  /// menu; press-drag-release selects, with the system's per-row haptic.
  private let chip = UIButton(type: .system)
  private var ids: [String?] = []
  /// Builds the dashboard menu again. The menu's amounts are written when it is built, so hiding or
  /// showing values must rebuild it (2026-12-13: the rows kept their amounts until a switch).
  private var rebuildDashboardMenu: (() -> Void)?
  private var visibilityObservation: ValueVisibilityObservation?

  init(compact: Bool = true) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    var config = UIButton.Configuration.filled()
    config.baseBackgroundColor = Colors.gray100
    config.baseForegroundColor = Colors.gray700
    config.cornerStyle = .capsule
    config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
    config.imagePlacement = .trailing
    config.imagePadding = Metrics.spacing1
    config.contentInsets = NSDirectionalEdgeInsets(
      top: 0, leading: Metrics.spacing3, bottom: 0, trailing: Metrics.spacing3)
    // The chevron is gray500; the title stays gray700.
    config.imageColorTransformer = UIConfigurationColorTransformer { _ in Colors.gray500 }
    chip.configuration = config
    chip.layer.borderWidth = 1
    chip.dynamicBorderColor = Colors.gray300
    chip.layer.cornerRadius = Metrics.spacing9 / 2
    chip.showsMenuAsPrimaryAction = true
    chip.accessibilityLabel = "wallet.switcher.accessibility".localized
    chip.translatesAutoresizingMaskIntoConstraints = false
    addSubview(chip)
    NSLayoutConstraint.activate([
      chip.topAnchor.constraint(equalTo: topAnchor),
      chip.leadingAnchor.constraint(equalTo: leadingAnchor),
      chip.trailingAnchor.constraint(equalTo: trailingAnchor),
      chip.bottomAnchor.constraint(equalTo: bottomAnchor),
      chip.heightAnchor.constraint(equalToConstant: Metrics.spacing9),
    ])
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    visibilityObservation = ValueVisibilityStore.shared.observe { [weak self] _ in
      self?.rebuildDashboardMenu?()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The number of accounts (1 = no wallet: nothing to switch, the chip is hidden).
  var accountCount: Int { ids.count }

  typealias Account = (id: String?, currency: String, name: String, balance: Int)

  /// The accounts in the Carteiras order: the main balance, then each wallet grouped by currency.
  static func accounts() -> [Account] {
    let service = WalletService.shared
    var items: [(String?, String, String, Int)] = [
      (nil, service.mainCurrency, service.mainAccountName, TransactionLedgerService().balanceAsOf()),
    ]
    for group in service.balancesByCurrency() {
      for w in group.wallets {
        items.append((w.uuid, w.currency, w.name, service.balance(walletUuid: w.uuid, asOf: BalancesViewController.readDate(projectionMonths: nil))))
      }
    }
    return items.map { (id: $0.0, currency: $0.1, name: $0.2, balance: $0.3) }
  }

  /// The chip label: the currency symbol, plus the wallet's short name when another wallet has the
  /// same currency ("US$ Wise"). A person's view: its name, cut so the greeting beside it keeps its room.
  static func chipTitle(id: String?, in items: [(id: String?, currency: String, name: String, balance: Int)]) -> String {
    if id == AllWallets.accountId {
      let out = WalletService.shared.accountsLeftOut.count
      return out == 0 ? "budgetsTab.all.short".localized : "allWallets.view.count".localized(items.count - out, items.count)
    }
    if let id, let view = WalletService.shared.view(id: id) {
      return view.name.count > 14 ? view.name.prefix(13).trimmingCharacters(in: .whitespaces) + "…" : view.name
    }
    guard let item = items.first(where: { $0.id == id }) ?? items.first else { return "" }
    let symbol = ForeignCurrencyService.symbol(for: item.currency)
    let shared = items.filter { $0.currency == item.currency }.count > 1
    guard shared else { return symbol }
    let short = item.name.split(separator: " ").first.map(String.init) ?? item.name
    return symbol + " " + short
  }

  func refresh(selected: String?) {
    rebuildDashboardMenu = { [weak self] in self?.refresh(selected: selected) }
    let items = Self.accounts()
    ids = items.map(\.id)
    var title = AttributedString(Self.chipTitle(id: selected, in: items))
    title.font = Fonts.textSMBold.font
    title.foregroundColor = Colors.gray700
    chip.configuration?.attributedTitle = title
    // "All wallets" is the parent. Under it, one step in, each of the person's own views with its
    // wallets inside, then the wallets in no view. The ones left out of "All wallets" come after, in
    // their own section. Every row is one tap away.
    let service = WalletService.shared
    let hasAll = items.count > 1
    let out = hasAll ? service.accountsLeftOut : []
    let views = hasAll ? service.views : []
    func id(_ item: Account) -> String { item.id ?? WalletService.mainAccountId }
    func rows(_ shown: [Account], step: Int) -> [UIMenuElement] {
      shown.map { item in
        let amount = ValueMask.isActive ? ValueMask.placeholder : WalletText.money(item.balance, item.currency)
        return UIAction(
          title: Self.inside(item.name, step), subtitle: Self.inside(second: amount, step),
          image: Self.glyph(item.currency), state: item.id == selected ? .on : .off
        ) { [weak self] _ in self?.onSelect?(item.id) }
      }
    }
    var actions: [UIMenuElement] = []
    if hasAll { actions.append(sumAction(nil, main: items[0].balance, selected: selected)) }
    for view in views {
      actions.append(sumAction(view, main: items[0].balance, selected: selected))
      actions += rows(items.filter { view.accounts.contains(id($0)) }, step: 2)
    }
    let rest = items.filter { item in !views.contains { $0.accounts.contains(id(item)) } }
    actions += rows(rest.filter { !out.contains(id($0)) }, step: hasAll ? 1 : 0)
    let outside = rows(rest.filter { out.contains(id($0)) }, step: 0)
    if !outside.isEmpty {
      actions.append(UIMenu(
        title: (views.isEmpty ? "allWallets.view.outside" : "walletView.outsideAll").localized, options: .displayInline,
        children: outside))
    }
    var more: [UIAction] = []
    if hasAll {
      more.append(UIAction(title: "walletView.new".localized, image: UIImage(systemName: "plus")) { [weak self] _ in
        self?.openViewForm(nil)
      })
    }
    if selected == AllWallets.accountId {
      more.append(UIAction(title: "allWallets.view.title".localized, image: UIImage(systemName: "checklist")) { [weak self] _ in
        guard let top = self?.topPresenter else { return }
        let choice = WalletsInViewViewController()
        choice.onNewView = { [weak self] view in self?.onSelect?(view.id) }
        WalletNavigator.present(choice, from: top)
      })
    } else if let view = views.first(where: { $0.id == selected }) {
      more.append(UIAction(
        title: "walletView.edit".localized(view.name), image: UIImage(systemName: "pencil")
      ) { [weak self] _ in self?.openViewForm(view) })
    }
    more.append(UIAction(
      title: "wallet.switcher.manage".localized, image: UIImage(systemName: "wallet.bifold")
    ) { [weak self] _ in self?.onManage?() })
    chip.menu = UIMenu(children: actions + [UIMenu(options: .displayInline, children: more)])
  }

  /// A new view opens once it is saved.
  private func openViewForm(_ view: WalletView?) {
    guard let top = topPresenter else { return }
    let form = WalletViewFormViewController(view: view)
    form.onSaved = { [weak self] view in self?.onSelect?(view.id) }
    WalletNavigator.present(form, from: top)
  }

  /// A row under "All wallets" starts a step to the right, one under a view two. A system menu has no
  /// other way to say it. The second line is set smaller, so it needs more space to start under the first.
  private static func inside(_ title: String, _ step: Int = 1) -> String {
    stepped(title, String(repeating: "\u{2003}\u{2002}", count: step), .preferredFont(forTextStyle: .body))
  }
  private static func inside(second line: String, _ step: Int = 1) -> String {
    stepped(line, String(repeating: "\u{2003}\u{2003}", count: step), .preferredFont(forTextStyle: .footnote))
  }

  /// The width a menu row leaves for its text, beside the check mark and the symbol.
  private static let menuTextWidth: CGFloat = 140

  /// Every line of a long text starts at the step: the menu would put its own second line at the left edge.
  static func stepped(_ text: String, _ step: String, _ font: UIFont) -> String {
    guard !step.isEmpty else { return text }
    var lines: [String] = []
    for word in text.split(separator: " ").map(String.init) {
      if let last = lines.last,
         (step + last + " " + word as NSString).size(withAttributes: [.font: font]).width <= menuTextWidth {
        lines[lines.count - 1] = last + " " + word
      } else {
        lines.append(word)
      }
    }
    return lines.map { step + $0 }.joined(separator: "\n")
  }

  /// "All wallets" (`view` nil) or a person's view, with what its accounts add up to.
  private func sumAction(_ view: WalletView?, main: Int, selected: String?) -> UIAction {
    let total = AllWallets(view: view).balances()
      .total(main: main, asOf: BalancesViewController.readDate(projectionMonths: nil))
    let amount = ValueMask.isActive ? ValueMask.placeholder
      : (total.isConverted ? "≈ " : "") + WalletText.money(total.minor, WalletService.shared.mainCurrency)
    let id = view?.id ?? AllWallets.accountId, step = view == nil ? 0 : 1
    return UIAction(
      title: Self.inside(view?.name ?? "budgetsTab.all".localized, step),
      subtitle: Self.inside(
        second: [amount, AllWallets.note(missing: total.missing)].compactMap { $0 }.joined(separator: " · "), step),
      image: UIImage(systemName: view == nil ? "square.stack" : "rectangle.stack"), state: selected == id ? .on : .off
    ) { [weak self] _ in self?.onSelect?(id) }
  }

  // MARK: - Budgets tab mode (docs/plans/all-wallets-budget-tab-2.0.md §2a, Q6 = A, Q7 = A)

  /// What a row of the switcher in the Budgets tab opens: every wallet together, or one currency's
  /// budget. Budgets are per currency, so two USD wallets give one row. `view`: a person's own view.
  enum BudgetItem: Equatable, Hashable {
    case all
    case view(String)
    case currency(String)

    /// Saved as the last item used (Q2 = B).
    var storageValue: String {
      switch self {
      case .all: return "all"
      case .view(let id): return id
      case .currency(let code): return code
      }
    }

    init(storageValue: String) {
      if storageValue == "all" { self = .all }
      else if BudgetKey.viewUuid(storageValue) != nil { self = .view(storageValue) }
      else { self = .currency(storageValue) }
    }
  }

  struct BudgetRow: Equatable {
    let item: BudgetItem
    let title: String
    /// The month's spending of its plan, already masked when values are hidden.
    let subtitle: String?
    /// 0: "All wallets", or the only row. 1: under it. 2: under a view.
    var step = 0
  }

  /// The rows of the Budgets tab switcher: "All wallets" first, then the main currency, then each
  /// wallet currency A→Z. With no wallet currency there is nothing to switch: the main one alone.
  static func budgetItems(mainCurrency: String, walletCurrencies: [String]) -> [BudgetItem] {
    let others = Array(Set(walletCurrencies)).filter { $0 != mainCurrency }.sorted()
    guard !others.isEmpty else { return [.currency(mainCurrency)] }
    return [.all, .currency(mainCurrency)] + others.map(BudgetItem.currency)
  }

  /// The chip: "Todas", or the currency's symbol.
  static func budgetChipTitle(_ item: BudgetItem) -> String {
    switch item {
    case .all: return "budgetsTab.all.short".localized
    case .view(let id): return chipTitle(id: id, in: [])
    case .currency(let code):
      return BudgetKey.walletUuid(code) != nil
        ? WalletService.shared.planName(code)
        : ForeignCurrencyService.symbol(for: BudgetKey.currency(code))
    }
  }

  /// The Budgets tab's menu: one row per item, then "Gerenciar carteiras". The dashboard's menu
  /// (`refresh(selected:)`) is untouched.
  func refreshBudgets(selected: BudgetItem, rows: [BudgetRow], onSelect: @escaping (BudgetItem) -> Void) {
    // The Budgets tab builds its rows itself and rebuilds them when values are hidden or shown.
    rebuildDashboardMenu = nil
    ids = rows.map { $0.item.storageValue }
    var title = AttributedString(Self.budgetChipTitle(selected))
    title.font = Fonts.textSMBold.font
    title.foregroundColor = Colors.gray700
    chip.configuration?.attributedTitle = title
    let actions: [UIMenuElement] = rows.map { row in
      let image: UIImage?
      switch row.item {
      case .all: image = UIImage(systemName: "square.stack")
      case .view: image = UIImage(systemName: "rectangle.stack")
      case .currency(let code): image = Self.glyph(WalletService.shared.planCurrency(code))
      }
      // Same order as the dashboard's menu: each budget is a part of "All wallets".
      return UIAction(
        title: Self.inside(row.title, row.step),
        subtitle: row.subtitle.map { Self.inside(second: $0, row.step) }, image: image, state: row.item == selected ? .on : .off
      ) { _ in onSelect(row.item) }
    }
    let manage = UIAction(
      title: "wallet.switcher.manage".localized, image: UIImage(systemName: "wallet.bifold")
    ) { [weak self] _ in self?.onManage?() }
    chip.menu = UIMenu(children: actions + [UIMenu(options: .displayInline, children: [manage])])
  }

  /// The currency's glyph (R$, $, €, £, ¥), or a banknote.
  static func glyph(_ currency: String) -> UIImage? {
    let names = ["BRL": "brazilianrealsign", "USD": "dollarsign", "EUR": "eurosign", "GBP": "sterlingsign",
                 "JPY": "yensign", "CNY": "yensign", "CHF": "francsign.circle", "INR": "indianrupeesign"]
    return UIImage(systemName: names[currency] ?? "banknote")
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


extension WalletScreenViewController: TabRootScreen {
  func hideBackButtonForTabRoot() {
    if let backGlass, let headerTexts { backGlass.collapseHeaderButton(followedBy: headerTexts) }
  }
}
