//
//  WalletScreens.swift
//  Finova
//
//  The Balances screen (mockup b), a wallet (mockup c) and a currency's budget (mockup f).
//

import UIKit

enum WalletNavigator {
  static func showBalances(from vc: UIViewController) {
    push(BalancesViewController(), from: vc)
  }

  static func showWallet(_ uuid: String, from vc: UIViewController) {
    push(WalletViewController(walletUuid: uuid), from: vc)
  }

  /// Início on an account: the dashboard, switched in place to the main balance (nil) or a wallet.
  /// Used by the Carteiras tab rows.
  static func showAccount(_ walletUuid: String?, from vc: UIViewController) {
    guard let nav = vc.navigationController,
          let dashboard = nav.viewControllers.last(where: { $0 is DashboardViewController }) as? DashboardViewController
    else { return }
    nav.popToViewController(dashboard, animated: false)
    dashboard.selectAccount(walletUuid, animated: false)
  }

  static func showWallets(from vc: UIViewController) {
    push(WalletsListViewController(), from: vc)
  }

  static func showEntry(_ uuid: String, from vc: UIViewController) {
    // A part of a split income is that income: open it, never a transfer screen.
    if let income = WalletService.shared.entry(uuid: uuid)?.splitOfTransactionId {
      NotificationCenter.default.post(name: .openTransactionDetails, object: nil, userInfo: ["transactionId": income])
      return
    }
    push(WalletEntryDetailsViewController(entryUuid: uuid), from: vc)
  }

  static func showBudget(currency: String, from vc: UIViewController) {
    push(CurrencyBudgetViewController(currency: currency), from: vc)
  }

  static func present(_ form: UIViewController, from vc: UIViewController) {
    let nav = UINavigationController(rootViewController: form)
    nav.setNavigationBarHidden(true, animated: false)
    nav.modalPresentationStyle = .pageSheet
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.preferredCornerRadius = CornerRadius.bottomSheet
    }
    vc.present(nav, animated: true)
  }

  private static func push(_ target: UIViewController, from vc: UIViewController) {
    if let nav = vc.navigationController ?? (vc as? UINavigationController) {
      nav.pushViewController(target, animated: true)
    } else {
      let nav = UINavigationController(rootViewController: target)
      nav.modalPresentationStyle = .fullScreen
      vc.present(nav, animated: true)
    }
  }
}

// MARK: - Balances (mockup b)

final class BalancesViewController: WalletScreenViewController {
  private let service = WalletService.shared
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The date the balances are read at. Nil (the default) is today. A number N is the end of the
  /// month N months ahead (0 = the end of this month), so a projection stays N months ahead.
  /// Remembered like the savings start of the budget history.
  static let projectionKey = "wallet.balances.projectionMonths"
  static let projectionChoices = [0, 1, 2, 3, 6, 12]

  private var projectionMonths: Int? {
    get { defaults.object(forKey: Self.projectionKey) as? Int }
    set {
      if let newValue { defaults.set(newValue, forKey: Self.projectionKey) } else { defaults.removeObject(forKey: Self.projectionKey) }
    }
  }

  /// The end of the day the balances are read at.
  static func readDate(projectionMonths: Int?, now: Date = Date(), calendar: Calendar = .current) -> Date {
    let day: Date
    if let months = projectionMonths,
       let month = calendar.date(byAdding: .month, value: months, to: now),
       let interval = calendar.dateInterval(of: .month, for: month) {
      day = interval.end.addingTimeInterval(-1)
    } else {
      day = now
    }
    let start = calendar.startOfDay(for: day)
    return calendar.date(byAdding: DateComponents(day: 1, second: -1), to: start) ?? day
  }

  private static func dateTitle(projectionMonths: Int?) -> String {
    guard let months = projectionMonths else { return "wallet.balances.asOfToday".localized }
    let f = DateFormatter()
    f.locale = Locale.current
    f.setLocalizedDateFormatFromTemplate("dMMMyyyy")
    return "wallet.balances.asOfDate".localized(f.string(from: readDate(projectionMonths: months)))
  }

  private func dateMenuButton() -> UIView {
    var config = UIButton.Configuration.plain()
    config.title = Self.dateTitle(projectionMonths: projectionMonths)
    config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
    config.imagePlacement = .trailing
    config.imagePadding = Metrics.spacing1
    config.contentInsets = .zero
    config.baseForegroundColor = Colors.mainMagenta
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      var a = $0; a.font = Fonts.textSMBold.font; return a
    }
    let button = UIButton(configuration: config)
    button.accessibilityIdentifier = "balancesDateMenu"
    let current = projectionMonths
    let today = UIAction(title: "wallet.balances.asOfToday".localized, state: current == nil ? .on : .off) { [weak self] _ in
      self?.projectionMonths = nil
      self?.reload()
    }
    let ahead = Self.projectionChoices.map { months in
      UIAction(title: Self.dateTitle(projectionMonths: months), state: current == months ? .on : .off) { [weak self] _ in
        self?.projectionMonths = months
        self?.reload()
      }
    }
    button.menu = UIMenu(children: [today, UIMenu(title: "wallet.balances.projectTo".localized, options: .displayInline, children: ahead)])
    button.showsMenuAsPrimaryAction = true
    return WalletViews.leading(button)
  }

  override func reload() {
    titleLabel.text = "wallet.list.title".localized
    titleLabel.applyStyle()
    subtitleLabel.text = "wallet.balances.subtitle".localized
    clear()

    // Every row opens Início on that account.
    func open(_ code: String?) -> () -> Void {
      { [weak self] in
        guard let self else { return }
        WalletNavigator.showAccount(code, from: self)
      }
    }
    // Today by default: a split part or a transfer dated next month is not money held yet.
    let asOf = Self.readDate(projectionMonths: projectionMonths)
    let main = TransactionLedgerService().balanceAsOf(asOf)
    var rows: [UIView] = [WalletViews.row(
      icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: service.mainCurrency)),
      title: "wallet.balances.main".localized,
      subtitle: service.mainCurrency,
      amount: WalletText.main(main), chevron: true, action: open(nil))]
    var totalMinor = main
    var rateNote: String?
    var missingRate = false
    for group in service.balancesByCurrency(asOf: asOf) {
      let several = group.wallets.count > 1
      rows.append(WalletViews.row(
        icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: group.currency)),
        title: several ? "wallet.balances.currencyGroup".localized(group.currency) : group.wallets[0].name,
        subtitle: several
          ? "wallet.balances.walletCount".localized(group.currency, group.wallets.count)
          : group.currency,
        amount: WalletText.money(group.totalMinor, group.currency), chevron: true, action: open(group.wallets[0].uuid)))
      if several {
        for w in group.wallets {
          rows.append(WalletViews.row(
            icon: nil, title: "    " + w.name, subtitle: nil,
            amount: WalletText.money(service.balance(walletUuid: w.uuid, asOf: asOf), w.currency),
            chevron: true, background: Colors.gray200, action: open(w.uuid)))
        }
      }
      if let quote = ForeignCurrencyService.shared.cachedLatest(for: group.currency) {
        totalMinor += FxConversion.convert(
          fxAmount: group.totalMinor, currency: group.currency, rateMicros: quote.rateMicros,
          appCurrency: service.mainCurrency)
        let line = ForeignCurrencyService.rateText(
          rateMicros: quote.rateMicros, currency: group.currency, appCurrency: service.mainCurrency)
          + " · " + ForeignCurrencyService.sourceText(quote)
        rateNote = rateNote.map { $0 + "\n" + line } ?? line
      } else {
        missingRate = true
        Task { await ForeignCurrencyService.shared.latest(for: group.currency) }
      }
    }
    stack.addArrangedSubview(WalletViews.listCard(
      title: "wallet.balances.byCurrency".localized, count: nil, rows: rows))

    if service.hasWallets {
      var views: [UIView] = [WalletViews.caption("wallet.balances.totalTitle".localized), dateMenuButton()]
      if missingRate {
        views.append(WalletViews.label("wallet.balances.noRate".localized, Fonts.textSM, Colors.gray500, lines: 0))
      } else {
        views.append(WalletViews.big("≈ " + WalletText.main(totalMinor)))
        if let rateNote { views.append(WalletViews.label(rateNote, Fonts.textXS, Colors.gray500, lines: 0)) }
      }
      views.append(WalletViews.label("wallet.balances.estimateNote".localized, Fonts.textXS, Colors.gray500, lines: 0))
      stack.addArrangedSubview(WalletViews.card(views))
      let buttons = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
        WalletViews.ghostButton("wallet.screen.transfer".localized, target: self, action: #selector(transfer)),
        WalletViews.ghostButton("wallet.balances.newWallet".localized, target: self, action: #selector(newWallet)),
      ])
      buttons.distribution = .fillEqually
      stack.addArrangedSubview(buttons)
    } else {
      stack.addArrangedSubview(WalletViews.card([
        WalletViews.label("wallet.balances.emptyTitle".localized, Fonts.textSMBold),
        WalletViews.label("wallet.balances.emptyBody".localized, Fonts.textSM, Colors.gray500, lines: 0),
      ]))
      stack.addArrangedSubview(WalletViews.ghostButton(
        "wallet.balances.newWallet".localized, target: self, action: #selector(newWallet)))
    }
  }

  @objc private func newWallet() {
    WalletNavigator.present(WalletEditFormViewController(wallet: nil), from: self)
  }

  @objc private func transfer() {
    guard let first = service.wallets().first else { return }
    WalletNavigator.present(TransferFormViewController(from: .main, to: .wallet(first.uuid)), from: self)
  }
}

// MARK: - Wallet (mockup c)

final class WalletViewController: WalletScreenViewController {
  private let service = WalletService.shared
  private let walletUuid: String

  init(walletUuid: String) {
    self.walletUuid = walletUuid
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func reload() {
    guard let wallet = service.wallet(uuid: walletUuid) else {
      if navigationController?.topViewController === self { navigationController?.popViewController(animated: true) }
      return
    }
    titleLabel.text = wallet.name.uppercased()
    titleLabel.applyStyle()
    subtitleLabel.text = "wallet.screen.subtitle".localized(wallet.currency)
    clear()

    // Balance card (dark, like the dashboard month card).
    // Today, like the main balance: an entry dated ahead is not money held yet.
    let balance = service.balance(walletUuid: walletUuid, asOf: BalancesViewController.readDate(projectionMonths: nil))
    let dark = UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [])
    dark.backgroundColor = Colors.gray700
    dark.layer.cornerRadius = CornerRadius.extraLarge
    dark.isLayoutMarginsRelativeArrangement = true
    dark.layoutMargins = UIEdgeInsets(top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing5, right: Metrics.spacing5)
    dark.addArrangedSubview(WalletViews.caption("wallet.screen.balance".localized, color: Colors.gray400))
    dark.addArrangedSubview(WalletViews.big(WalletText.money(balance, wallet.currency), color: Colors.gray100))
    var note = "wallet.screen.notInMain".localized
    if let quote = ForeignCurrencyService.shared.cachedLatest(for: wallet.currency) {
      let approx = FxConversion.convert(
        fxAmount: balance, currency: wallet.currency, rateMicros: quote.rateMicros, appCurrency: service.mainCurrency)
      note = "wallet.screen.approxToday".localized(WalletText.main(approx)) + " · " + note
    }
    dark.addArrangedSubview(WalletViews.label(note, Fonts.textSM, Colors.gray400, lines: 0))
    let transfer = actionButton("wallet.screen.transfer".localized, primary: true, action: #selector(didTapTransfer))
    let expense = actionButton("wallet.screen.addExpense".localized, primary: false, action: #selector(didTapExpense))
    let income = actionButton("wallet.screen.addIncome".localized, primary: false, action: #selector(didTapIncome))
    let buttons = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [transfer, expense, income])
    buttons.distribution = .fillProportionally
    dark.setCustomSpacing(Metrics.spacing4, after: dark.arrangedSubviews.last!)
    dark.addArrangedSubview(buttons)
    stack.addArrangedSubview(dark)

    // Budget summary for the wallet's currency (shared by its wallets).
    let month = Date().monthAnchor
    let used = service.usedTotal(currency: wallet.currency, month: month)
    let budget = service.budgetAmount(currency: wallet.currency, month: month)
    let follow = service.followSettings(currency: wallet.currency)
    var budgetViews: [UIView] = [
      UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
        WalletViews.caption("wallet.budget.cardTitle".localized(wallet.currency, Self.monthShort(month))),
        WalletViews.chevron(),
      ]),
    ]
    let amounts = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      WalletViews.big(WalletText.money(used, wallet.currency)),
      WalletViews.label(budget.map { "wallet.budget.of".localized(WalletText.money($0, wallet.currency)) }
        ?? "wallet.budget.noBudget".localized, Fonts.textSM, Colors.gray500),
    ])
    amounts.alignment = .lastBaseline
    budgetViews.append(amounts)
    budgetViews.append(WalletViews.progress(used: used, total: budget ?? 0))
    if follow.isEnabled {
      budgetViews.append(WalletViews.label(
        "wallet.budget.followsShort".localized(wallet.currency, follow.percent), Fonts.textSM, Colors.gray500))
    }
    let budgetCard = WalletViews.card(budgetViews, spacing: Metrics.spacing2)
    budgetCard.isUserInteractionEnabled = true
    budgetCard.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapBudget)))
    budgetCard.isAccessibilityElement = true
    budgetCard.accessibilityTraits = .button
    budgetCard.accessibilityLabel = "wallet.budget.title".localized(wallet.currency)
    stack.addArrangedSubview(budgetCard)

    // Entries.
    let entries = service.entries(walletUuid: walletUuid)
    let rows: [UIView] = entries.isEmpty
      ? [WalletViews.row(
          icon: WalletViews.icon(UIImage(named: "lucide_iconDollar")?.withRenderingMode(.alwaysTemplate)),
          title: "wallet.screen.noEntries".localized,
          subtitle: "wallet.screen.noEntriesBody".localized, amount: nil)]
      : entries.map { entryRow($0, wallet: wallet) }
    stack.addArrangedSubview(WalletViews.listCard(
      title: "wallet.screen.entries".localized, count: entries.count, rows: rows))
    stack.addArrangedSubview(WalletViews.ghostButton(
      "wallet.screen.edit".localized, target: self, action: #selector(didTapEdit)))
  }

  private func entryRow(_ e: WalletEntry, wallet: Wallet) -> UIView {
    let title: String
    var subtitle = WalletText.shortDate(e.date)
    let icon: UIImage?
    switch e.kind {
    case .transferIn, .transferOut:
      title = e.kind == .transferIn ? "wallet.entry.fromMain".localized : "wallet.entry.toMain".localized
      if let counter = e.counterAmountMinor, let rate = e.rateMicros {
        let key = e.kind == .transferIn ? "wallet.entry.sentDetail" : "wallet.entry.receivedDetail"
        subtitle += " · " + key.localized(WalletText.main(counter), WalletText.rate(rate))
      }
      icon = UIImage(named: e.kind == .transferIn ? "lucide_iconTransferDown" : "lucide_iconTransferUp")?
        .withRenderingMode(.alwaysTemplate)
    case .income, .expense:
      title = e.title?.isEmpty == false ? e.title! : (WalletText.categoryName(e.category) ?? "")
      if let name = WalletText.categoryName(e.category) { subtitle += " · " + name }
      if e.kind == .income { subtitle += " · " + "wallet.entry.receivedInWallet".localized }
      icon = WalletText.categoryIcon(e.category, type: e.kind == .income ? .income : .expense)
    case .adjustment:
      title = "wallet.entry.adjustment".localized
      icon = UIImage(named: "lucide_iconDollar")?.withRenderingMode(.alwaysTemplate)
    }
    let signed = e.signedAmount
    let color: UIColor = e.kind == .income ? Colors.mainGreen : (e.kind == .expense ? Colors.mainRed : Colors.gray700)
    let text = e.kind == .transferIn || e.kind == .transferOut
      ? (signed < 0 ? "\u{2212}" : "+") + WalletText.money(abs(signed), wallet.currency)
      : WalletText.signed(signed, wallet.currency)
    return WalletViews.row(
      icon: WalletViews.icon(icon), title: title, subtitle: subtitle, amount: text, amountColor: color,
      chevron: true,
      action: { [weak self] in
        guard let self else { return }
        WalletNavigator.showEntry(e.uuid, from: self)
      })
  }

  private func actionButton(_ title: String, primary: Bool, action: Selector) -> UIButton {
    let b = UIButton(type: .system)
    b.setTitle(title, for: .normal)
    b.titleLabel?.font = Fonts.buttonSM.font
    b.titleLabel?.adjustsFontSizeToFitWidth = true
    b.setTitleColor(Colors.gray100, for: .normal)
    b.backgroundColor = primary ? Colors.mainMagenta : Colors.gray600
    b.layer.cornerRadius = CornerRadius.large
    b.heightAnchor.constraint(equalToConstant: Metrics.spacing10).isActive = true
    b.addTarget(self, action: action, for: .touchUpInside)
    return b
  }

  static func monthShort(_ anchor: Int) -> String {
    let f = DateFormatter()
    f.locale = .autoupdatingCurrent
    f.setLocalizedDateFormatFromTemplate("MMM")
    return f.string(from: Date.fromMonthAnchor(anchor)).replacingOccurrences(of: ".", with: "")
  }

  @objc private func didTapTransfer() {
    WalletNavigator.present(TransferFormViewController(from: .wallet(walletUuid), to: .main), from: self)
  }

  @objc private func didTapExpense() {
    WalletNavigator.present(WalletEntryFormViewController(walletUuid: walletUuid, kind: .expense), from: self)
  }

  @objc private func didTapIncome() {
    WalletNavigator.present(WalletEntryFormViewController(walletUuid: walletUuid, kind: .income), from: self)
  }

  @objc private func didTapBudget() {
    guard let wallet = service.wallet(uuid: walletUuid) else { return }
    WalletNavigator.showBudget(currency: wallet.currency, from: self)
  }

  @objc private func didTapEdit() {
    guard let wallet = service.wallet(uuid: walletUuid) else { return }
    WalletNavigator.present(WalletEditFormViewController(wallet: wallet), from: self)
  }
}

// MARK: - Currency budget (mockup f)

final class CurrencyBudgetViewController: WalletScreenViewController {
  private let service = WalletService.shared
  private let currency: String
  private var month = Date().monthAnchor

  init(currency: String) {
    self.currency = currency
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func reload() {
    titleLabel.text = "wallet.budget.title".localized(currency).uppercased()
    titleLabel.applyStyle()
    let names = service.wallets().filter { $0.currency == currency }.map(\.name)
    let f = DateFormatter()
    f.locale = .autoupdatingCurrent
    f.setLocalizedDateFormatFromTemplate("MMMMyyyy")
    subtitleLabel.text = f.string(from: Date.fromMonthAnchor(month)).capitalized
      + (names.isEmpty ? "" : " · " + names.joined(separator: ", "))
    clear()

    let used = service.usedTotal(currency: currency, month: month)
    let budget = service.budgetAmount(currency: currency, month: month)
    let follow = service.followSettings(currency: currency)

    // Used this month.
    var usedViews: [UIView] = [WalletViews.caption("wallet.budget.usedTitle".localized)]
    let amounts = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      WalletViews.big(WalletText.money(used, currency)),
      WalletViews.label(budget.map { "wallet.budget.of".localized(WalletText.money($0, currency)) }
        ?? "wallet.budget.noBudget".localized, Fonts.textSM, Colors.gray500),
    ])
    amounts.alignment = .lastBaseline
    usedViews.append(amounts)
    usedViews.append(WalletViews.progress(used: used, total: budget ?? 0))
    if let budget {
      let left = budget - used
      usedViews.append(WalletViews.label(
        (left >= 0 ? "wallet.budget.left" : "wallet.budget.over").localized(WalletText.money(abs(left), currency))
          + " · " + "wallet.budget.mainUnchanged".localized, Fonts.textSM, Colors.gray500, lines: 0))
    }
    if !follow.isEnabled {
      let set = UIButton(type: .system)
      set.setTitle("wallet.budget.setAmount".localized, for: .normal)
      set.setTitleColor(Colors.mainMagenta, for: .normal)
      set.titleLabel?.font = Fonts.textSMBold.font
      set.contentHorizontalAlignment = .leading
      set.addTarget(self, action: #selector(didTapSetAmount), for: .touchUpInside)
      usedViews.append(set)
    }
    stack.addArrangedSubview(WalletViews.card(usedViews, spacing: Metrics.spacing2))

    // Follows income (Q4 = (b)).
    let toggle = UISwitch()
    toggle.isOn = follow.isEnabled
    toggle.onTintColor = Colors.mainGreen
    toggle.addTarget(self, action: #selector(didToggleFollow(_:)), for: .valueChanged)
    toggle.accessibilityLabel = "wallet.budget.followsTitle".localized(currency)
    let head = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      WalletViews.caption("wallet.budget.followsTitle".localized(currency)), toggle,
    ])
    head.alignment = .center
    var followViews: [UIView] = [head]
    if follow.isEnabled {
      var inflow = 0
      var out = 0
      for e in service.entries(currency: currency) where e.monthAnchor == month {
        switch e.kind {
        case .income, .transferIn: inflow += e.amountMinor
        case .transferOut: out += e.amountMinor
        default: break
        }
      }
      let available = service.availableByMonth(currency: currency)[month] ?? 0
      followViews.append(WalletViews.keyValue("wallet.budget.incomeIn".localized, WalletText.money(inflow, currency)))
      if out > 0 {
        followViews.append(WalletViews.keyValue(
          "wallet.budget.movedOut".localized, "\u{2212}" + WalletText.money(out, currency), valueColor: Colors.mainRed))
      }
      followViews.append(WalletViews.divider())
      followViews.append(WalletViews.keyValue("wallet.budget.available".localized(currency), WalletText.money(available, currency)))
      followViews.append(WalletViews.keyValue(
        "wallet.budget.budgetPercent".localized(follow.percent),
        WalletText.money(BudgetFollowsIncomeService.budget(income: available, percent: follow.percent), currency)))
      let pct = UIButton(type: .system)
      pct.setTitle("wallet.budget.changePercent".localized, for: .normal)
      pct.setTitleColor(Colors.mainMagenta, for: .normal)
      pct.titleLabel?.font = Fonts.textSMBold.font
      pct.contentHorizontalAlignment = .leading
      pct.addTarget(self, action: #selector(didTapPercent), for: .touchUpInside)
      followViews.append(pct)
    } else {
      followViews.append(WalletViews.label("wallet.budget.followsHint".localized(currency), Fonts.textSM, Colors.gray500, lines: 0))
    }
    stack.addArrangedSubview(WalletViews.card(followViews, spacing: Metrics.spacing2))

    // Categories.
    let lines = service.categoryLines(currency: currency, month: month)
    var rows: [UIView] = lines.map { line in
      let pct = line.allocated > 0 ? Int((Double(line.used) / Double(line.allocated) * 100).rounded()) : 0
      let over = line.allocated > 0 && line.used > line.allocated
      let row = WalletViews.row(
        icon: WalletViews.icon(WalletText.categoryIcon(line.categoryKey, type: .expense)),
        title: WalletText.categoryName(line.categoryKey) ?? line.categoryKey,
        subtitle: "wallet.budget.lineOf".localized(
          WalletText.money(line.used, currency), WalletText.money(line.allocated, currency)),
        amount: line.allocated > 0 ? "\(pct)%" : nil, amountColor: over ? Colors.mainRed : Colors.gray700,
        action: { [weak self] in self?.askAllocation(categoryKey: line.categoryKey, current: line.allocated) })
      let bar = WalletViews.progress(used: line.used, total: line.allocated)
      let wrap = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [row, bar])
      wrap.isLayoutMarginsRelativeArrangement = true
      wrap.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: Metrics.spacing4, right: 0)
      bar.translatesAutoresizingMaskIntoConstraints = false
      let inset = UIView()
      inset.addSubview(bar)
      NSLayoutConstraint.activate([
        bar.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: Metrics.spacing5),
        bar.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: -Metrics.spacing5),
        bar.topAnchor.constraint(equalTo: inset.topAnchor), bar.bottomAnchor.constraint(equalTo: inset.bottomAnchor),
      ])
      return UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [row, inset, spacer(Metrics.spacing4)])
    }
    if rows.isEmpty {
      rows = [WalletViews.row(icon: nil, title: "wallet.budget.noCategories".localized, subtitle: nil, amount: nil)]
    }
    stack.addArrangedSubview(WalletViews.listCard(title: "wallet.budget.byCategory".localized, count: lines.count, rows: rows))
    stack.addArrangedSubview(WalletViews.ghostButton("wallet.budget.addCategory".localized, target: self, action: #selector(didTapAddCategory)))
  }

  private func spacer(_ h: CGFloat) -> UIView {
    let v = UIView()
    v.heightAnchor.constraint(equalToConstant: h).isActive = true
    return v
  }

  @objc private func didToggleFollow(_ sender: UISwitch) {
    var s = service.followSettings(currency: currency)
    s.isEnabled = sender.isOn
    if s.isEnabled, s.startMonth == 0 { s.startMonth = month }
    service.setFollowSettings(s, currency: currency)
  }

  @objc private func didTapPercent() {
    askNumber(title: "wallet.budget.changePercent".localized, placeholder: "80", currencyInput: false) { [weak self] value in
      guard let self, BudgetFollowsIncomeService.percentRange.contains(value) else { return }
      var s = self.service.followSettings(currency: self.currency)
      s.percent = value
      self.service.setFollowSettings(s, currency: self.currency)
    }
  }

  @objc private func didTapSetAmount() {
    askNumber(title: "wallet.budget.setAmount".localized, placeholder: "0,00", currencyInput: true) { [weak self] minor in
      guard let self else { return }
      try? self.service.setBudget(currency: self.currency, month: self.month, amount: minor)
    }
  }

  @objc private func didTapAddCategory() {
    let sheet = UIAlertController(title: "wallet.budget.addCategory".localized, message: nil, preferredStyle: .actionSheet)
    for c in TransactionCategory.allCases where ![.creditCard, .transfer, .salary].contains(c) {
      sheet.addAction(UIAlertAction(title: c.description, style: .default) { [weak self] _ in
        self?.askAllocation(categoryKey: c.key, current: 0)
      })
    }
    sheet.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    sheet.popoverPresentationController?.sourceView = view
    present(sheet, animated: true)
  }

  private func askAllocation(categoryKey: String, current: Int) {
    askNumber(title: WalletText.categoryName(categoryKey) ?? categoryKey, placeholder: "0,00", currencyInput: true) { [weak self] minor in
      guard let self else { return }
      try? self.service.setAllocation(currency: self.currency, month: self.month, categoryKey: categoryKey, amount: minor)
    }
  }

  /// A small alert with one number field. Currency input is read as the currency's minor units.
  private func askNumber(title: String, placeholder: String, currencyInput: Bool, done: @escaping (Int) -> Void) {
    let alert = UIAlertController(title: title, message: currencyInput ? currency : nil, preferredStyle: .alert)
    alert.addTextField { $0.placeholder = placeholder; $0.keyboardType = .decimalPad }
    alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    alert.addAction(UIAlertAction(title: "wallet.save".localized, style: .default) { [weak self] _ in
      guard let self, let text = alert.textFields?.first?.text else { return }
      if currencyInput {
        done(Self.minorUnits(text, currency: self.currency))
      } else if let v = Int(text.filter(\.isNumber)) {
        done(v)
      }
    })
    present(alert, animated: true)
  }

  /// "1.234,5" / "1,234.50" / "800" → minor units of `currency`.
  static func minorUnits(_ text: String, currency: String) -> Int {
    let digits = CurrencyUtils.fractionDigits(for: currency)
    let cleaned = text.trimmingCharacters(in: .whitespaces)
    let sep = Locale.autoupdatingCurrent.decimalSeparator ?? ","
    let parts = cleaned.components(separatedBy: sep)
    let whole = Int(parts[0].filter(\.isNumber)) ?? 0
    var frac = parts.count > 1 ? String(parts[1].filter(\.isNumber).prefix(digits)) : ""
    while frac.count < digits { frac += "0" }
    return whole * Int(pow(10, Double(digits))) + (Int(frac) ?? 0)
  }
}

// MARK: - Settings → Carteiras: every wallet, archived ones apart

final class WalletsListViewController: WalletScreenViewController {
  private let service = WalletService.shared

  override func reload() {
    titleLabel.text = "wallet.list.title".localized
    titleLabel.applyStyle()
    subtitleLabel.text = "wallet.list.subtitle".localized
    clear()

    let all = service.wallets(includeArchived: true)
    let active = all.filter { !$0.isArchived }
    let archived = all.filter(\.isArchived)

    if all.isEmpty {
      // First time: what a wallet is, before anything else.
      stack.addArrangedSubview(WalletViews.card([
        WalletViews.leading(WalletViews.icon(UIImage(named: "lucide_arrowRightLeft")?.withRenderingMode(.alwaysTemplate))),
        WalletViews.label("wallet.intro.title".localized, Fonts.titleMD, Colors.gray700, lines: 0),
        WalletViews.label("wallet.intro.body1".localized, Fonts.textSM, Colors.gray600, lines: 0),
        WalletViews.label("wallet.intro.body2".localized, Fonts.textSM, Colors.gray600, lines: 0),
        WalletViews.label("wallet.intro.body3".localized, Fonts.textSM, Colors.gray600, lines: 0),
      ], spacing: Metrics.spacing3))
    } else {
      stack.addArrangedSubview(WalletViews.listCard(
        title: "wallet.list.active".localized, count: active.count,
        rows: active.isEmpty
          ? [WalletViews.row(icon: nil, title: "wallet.list.noActive".localized, subtitle: nil, amount: nil)]
          : active.map(row)))
      if !archived.isEmpty {
        stack.addArrangedSubview(WalletViews.listCard(
          title: "wallet.list.archived".localized, count: archived.count, rows: archived.map(row)))
      }
      stack.addArrangedSubview(WalletViews.ghostButton(
        "wallet.list.balances".localized, target: self, action: #selector(showBalances)))
    }
    stack.addArrangedSubview(WalletViews.ghostButton(
      "wallet.balances.newWallet".localized, target: self, action: #selector(newWallet)))
  }

  private func row(_ w: Wallet) -> UIView {
    var subtitle = w.currency
    if w.isArchived { subtitle += " · " + "wallet.list.archivedTag".localized }
    return WalletViews.row(
      icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: w.currency)),
      title: w.name, subtitle: subtitle,
      amount: WalletText.money(service.balance(walletUuid: w.uuid, asOf: BalancesViewController.readDate(projectionMonths: nil)), w.currency),
      amountColor: w.isArchived ? Colors.gray500 : Colors.gray700, chevron: true,
      action: { [weak self] in
        guard let self else { return }
        WalletNavigator.showWallet(w.uuid, from: self)
      })
  }

  @objc private func newWallet() {
    WalletNavigator.present(WalletEditFormViewController(wallet: nil), from: self)
  }

  @objc private func showBalances() {
    WalletNavigator.showBalances(from: self)
  }
}

// MARK: - One wallet entry (details, edit, delete). A transfer shows both legs.

final class WalletEntryDetailsViewController: WalletScreenViewController {
  private let service = WalletService.shared
  private let entryUuid: String

  init(entryUuid: String) {
    self.entryUuid = entryUuid
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func reload() {
    guard let e = service.entry(uuid: entryUuid), let wallet = service.wallet(uuid: e.walletUuid) else {
      if navigationController?.topViewController === self { navigationController?.popViewController(animated: true) }
      return
    }
    let main = service.mainCurrency
    let isTransfer = e.transferUuid != nil
    titleLabel.text = (isTransfer ? "wallet.details.transferTitle" : "wallet.details.title").localized
    titleLabel.applyStyle()
    subtitleLabel.text = wallet.name
    clear()

    // Amount card, like Transaction Details.
    let amountText: String
    let color: UIColor
    switch e.kind {
    case .income: amountText = WalletText.signed(e.amountMinor, wallet.currency); color = Colors.mainGreen
    case .expense: amountText = WalletText.signed(-e.amountMinor, wallet.currency); color = Colors.mainRed
    default:
      amountText = (e.signedAmount < 0 ? "\u{2212}" : "+") + WalletText.money(e.amountMinor, wallet.currency)
      color = Colors.gray700
    }
    var head: [UIView] = [
      WalletViews.caption(kindName(e)),
      WalletViews.big(amountText, color: color),
    ]
    if let title = e.title, !title.isEmpty { head.append(WalletViews.label(title, Fonts.textSMBold)) }
    stack.addArrangedSubview(WalletViews.card(head, spacing: Metrics.spacing2))

    var info: [UIView] = [WalletViews.keyValue(
      "wallet.details.date".localized,
      WalletText.fullDate(Date(timeIntervalSince1970: TimeInterval(e.date))), bold: false)]
    if !isTransfer, let name = WalletText.categoryName(e.category) {
      info.append(WalletViews.keyValue("wallet.details.category".localized, name, bold: false))
    }
    info.append(WalletViews.keyValue("wallet.details.wallet".localized, "\(wallet.name) · \(wallet.currency)", bold: false))
    if e.kind == .income, let counter = e.counterAmountMinor {
      info.append(WalletViews.keyValue("wallet.details.valueThen".localized, "≈ " + WalletText.main(counter), bold: false))
    }
    stack.addArrangedSubview(WalletViews.card(info, spacing: Metrics.spacing3))

    // A part of a split income: "Parte de <título> (<total>)", linked to the income.
    if let incomeId = e.splitOfTransactionId, let parent = service.splitIncome(transactionId: incomeId) {
      let total = WalletText.money(parent.income.sourceMinor, parent.income.currency)
      stack.addArrangedSubview(WalletViews.card([WalletViews.row(
        icon: WalletViews.icon(UIImage(systemName: "arrow.triangle.branch")),
        title: "wallet.split.partOf".localized(parent.title, total), subtitle: nil, amount: nil, chevron: true,
        action: {
          NotificationCenter.default.post(name: .openTransactionDetails, object: nil, userInfo: ["transactionId": incomeId])
        })], padded: false))
    }

    if isTransfer, let transfer = e.transferUuid {
      // Both legs.
      let leg = service.mainLeg(transferUuid: transfer)
      let toWallet = e.kind == .transferIn
      let mainText = WalletText.money(leg?.amount ?? e.counterAmountMinor ?? 0, main)
      let walletText = WalletText.money(e.amountMinor, wallet.currency)
      stack.addArrangedSubview(WalletViews.listCard(
        title: "wallet.details.legs".localized, count: 2,
        rows: [
          WalletViews.row(
            icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: main)),
            title: "wallet.balances.main".localized,
            subtitle: (toWallet ? "wallet.details.legOut" : "wallet.details.legIn").localized,
            amount: (toWallet ? "\u{2212}" : "+") + mainText),
          WalletViews.row(
            icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: wallet.currency)),
            title: wallet.name,
            subtitle: (toWallet ? "wallet.details.legIn" : "wallet.details.legOut").localized,
            amount: (toWallet ? "+" : "\u{2212}") + walletText),
        ]))

      var costs: [UIView] = [WalletViews.caption("wallet.details.costs".localized)]
      if let rate = e.rateMicros {
        costs.append(WalletViews.keyValue(
          "wallet.transfer.rateUsed".localized,
          ForeignCurrencyService.rateText(rateMicros: rate, currency: wallet.currency, appCurrency: main)))
      }
      if let market = e.marketRateMicros {
        costs.append(WalletViews.keyValue(
          "wallet.costs.marketRate".localized,
          ForeignCurrencyService.rateText(rateMicros: market, currency: wallet.currency, appCurrency: main), bold: false))
      }
      if let c = e.costs {
        if c.spreadMicros > 0 {
          costs.append(WalletViews.keyValue(
            "wallet.costs.spread".localized,
            WalletText.perUnit(c.spreadMicros, main), bold: false))
        }
        if c.feeBps > 0 {
          costs.append(WalletViews.keyValue(
            "wallet.costs.feeLine".localized(AddTransactionModalView.feeDisplay(c.feeBps)),
            e.feeMainMinor.map { WalletText.main($0) } ?? "—", bold: false))
        }
        if let iof = c.iofBps, iof > 0 {
          costs.append(WalletViews.keyValue(
            "wallet.costs.iofLine".localized(AddTransactionModalView.feeDisplay(iof)),
            e.iofMainMinor.map { WalletText.main($0) } ?? "—", bold: false))
        }
        if c.fixedFeeMinor > 0 {
          costs.append(WalletViews.keyValue(
            "wallet.costs.fixedLine".localized, WalletText.money(c.fixedFeeMinor, c.fixedFeeCurrency ?? wallet.currency),
            bold: false))
        }
      }
      costs.append(WalletViews.label("wallet.details.costsNote".localized, Fonts.textXS, Colors.gray500, lines: 0))
      stack.addArrangedSubview(WalletViews.card(costs, spacing: Metrics.spacing3))
      stack.addArrangedSubview(WalletViews.label(
        "wallet.details.bothLegs".localized, Fonts.textXS, Colors.gray500, lines: 0))
    }

    if e.kind != .adjustment {
      stack.addArrangedSubview(WalletViews.ghostButton(
        (isTransfer ? "wallet.details.editTransfer" : "wallet.details.edit").localized,
        target: self, action: #selector(didTapEdit)))
    }
    let delete = WalletViews.ghostButton(
      (isTransfer ? "wallet.details.deleteTransfer" : "wallet.details.delete").localized,
      target: self, action: #selector(didTapDelete))
    delete.setTitleColor(Colors.mainRed, for: .normal)
    delete.layer.borderColor = Colors.mainRed.cgColor
    delete.backgroundColor = .clear
    stack.addArrangedSubview(delete)
  }

  private func kindName(_ e: WalletEntry) -> String {
    switch e.kind {
    case .income: return "wallet.details.kindIncome".localized
    case .expense: return "wallet.details.kindExpense".localized
    case .transferIn: return "wallet.entry.fromMain".localized
    case .transferOut: return "wallet.entry.toMain".localized
    case .adjustment: return "wallet.entry.adjustment".localized
    }
  }

  @objc private func didTapEdit() {
    guard let e = service.entry(uuid: entryUuid) else { return }
    let form: UIViewController = e.transferUuid != nil
      ? TransferFormViewController(editing: e)
      : WalletEntryFormViewController(editing: e)
    WalletNavigator.present(form, from: self)
  }

  @objc private func didTapDelete() {
    guard let e = service.entry(uuid: entryUuid) else { return }
    let isTransfer = e.transferUuid != nil
    let alert = UIAlertController(
      title: (isTransfer ? "wallet.entry.deleteTransferTitle" : "wallet.entry.deleteTitle").localized,
      message: isTransfer ? "wallet.entry.deleteTransferBody".localized : nil, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    alert.addAction(UIAlertAction(title: "wallet.delete".localized, style: .destructive) { [weak self] _ in
      guard let self else { return }
      do {
        try self.service.deleteEntry(uuid: e.uuid)
        if self.navigationController?.topViewController === self { self.navigationController?.popViewController(animated: true) }
      } catch {
        logError("[Wallet] delete failed: \(error)")
      }
    })
    present(alert, animated: true)
  }
}

// MARK: - Wallet account on the dashboard (the main dashboard's card and list, in a wallet currency)

/// The dark month card, laid out like the dashboard's `MonthBudgetCard`: month / year with the gear,
/// the balance with the eye, the day slider, then "Usado" and "Limite" over the progress bar. It
/// takes the main card's height (set by `WalletAccountView`), so switching accounts never moves the
/// screen.
final class WalletMonthCard: UIView, DaySliderDelegate {
  /// The day the slider picked; the account view recomputes "Saldo no dia X" for it.
  var onSelectDay: ((Int) -> Void)?
  /// The gear: opens this currency's budget and limit.
  var onTapSettings: (() -> Void)?
  private let daySlider = DaySlider()
  private var sliderMonth: Int?
  private let gradient = Colors.gradientBlack
  private let monthLabel = UILabel()
  private let yearLabel = UILabel()
  private let balanceCaption = UILabel()
  private let balanceLabel = UILabel()
  private let eyeButton = HideValuesButton(style: .onCard)
  private let usedValue = UILabel()
  private let limitValue = UILabel()
  private let progress = RoundedProgressBar()

  override init(frame: CGRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = CornerRadius.extraLarge
    layer.masksToBounds = true
    layer.insertSublayer(gradient, at: 0)

    monthLabel.fontStyle = Fonts.titleSM
    monthLabel.textColor = Colors.gray100
    yearLabel.font = Fonts.titleXS.font
    yearLabel.textColor = Colors.gray400
    // The main card's icon row, with only the gear: same size, so the rows below sit at the same Y.
    let gear = UIButton(type: .system)
    gear.setImage(UIImage(named: "settingsIcon"), for: .normal)
    gear.tintColor = Colors.gray100
    gear.accessibilityLabel = "wallet.card.settings".localized
    gear.addTarget(self, action: #selector(didTapSettings), for: .touchUpInside)
    gear.translatesAutoresizingMaskIntoConstraints = false
    gear.widthAnchor.constraint(equalToConstant: Metrics.spacing6).isActive = true
    gear.heightAnchor.constraint(equalToConstant: Metrics.spacing6).isActive = true
    let dateStack = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [monthLabel, yearLabel])
    dateStack.alignment = .center
    let header = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [dateStack, UIView(), gear])
    header.alignment = .center
    let separator = UIView()
    separator.backgroundColor = Colors.gray600
    separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
    balanceCaption.font = Fonts.textSM.font
    balanceCaption.textColor = Colors.gray400
    // The main card's caption row is as tall as its filter badge.
    balanceCaption.heightAnchor.constraint(equalToConstant: Metrics.spacing5).isActive = true
    balanceLabel.font = Fonts.titleLG.font
    balanceLabel.textColor = Colors.gray100
    balanceLabel.adjustsFontSizeToFitWidth = true
    balanceLabel.minimumScaleFactor = 0.6
    eyeButton.translatesAutoresizingMaskIntoConstraints = false
    eyeButton.widthAnchor.constraint(equalToConstant: Metrics.spacing9).isActive = true
    eyeButton.heightAnchor.constraint(equalToConstant: Metrics.spacing9).isActive = true
    let balanceRow = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [balanceLabel, eyeButton])
    balanceRow.alignment = .center

    func pair(_ caption: String, _ value: UILabel, alignment: UIStackView.Alignment) -> UIStackView {
      let c = UILabel()
      c.text = caption
      c.font = Fonts.textXS.font
      c.textColor = Colors.gray400
      value.font = Fonts.textSM.font
      value.textColor = Colors.gray100
      let stack = UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: [c, value])
      stack.alignment = alignment
      return stack
    }
    let usedLimit = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      pair("wallet.card.used".localized, usedValue, alignment: .leading), UIView(),
      pair("wallet.card.limit".localized, limitValue, alignment: .trailing),
    ])
    progress.trackTintColor = Colors.gray600
    progress.progressTintColor = Colors.mainMagenta
    progress.translatesAutoresizingMaskIntoConstraints = false

    // The main card's day slider, same height.
    daySlider.delegate = self
    daySlider.translatesAutoresizingMaskIntoConstraints = false
    daySlider.heightAnchor.constraint(equalToConstant: 40).isActive = true
    // Takes any extra height, so the card keeps the main card's height.
    let filler = UIView()
    filler.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
    filler.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
    let main = UIStackView(axis: .vertical, spacing: Metrics.spacing3, arrangedSubviews: [
      header, separator, balanceCaption, balanceRow, daySlider, filler, usedLimit,
    ])
    main.setCustomSpacing(Metrics.spacing4, after: header)
    // The main card has only spacing2 between the slider and "Usado".
    main.setCustomSpacing(Metrics.spacing2, after: daySlider)
    main.setCustomSpacing(0, after: filler)
    main.translatesAutoresizingMaskIntoConstraints = false
    addSubview(main)
    addSubview(progress)
    NSLayoutConstraint.activate([
      main.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing6),
      main.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing6),
      main.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing6),
      main.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.spacing7),
      progress.leadingAnchor.constraint(equalTo: leadingAnchor),
      progress.trailingAnchor.constraint(equalTo: trailingAnchor),
      progress.bottomAnchor.constraint(equalTo: bottomAnchor),
      progress.heightAnchor.constraint(equalToConstant: Metrics.spacing2),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    gradient.frame = bounds
  }

  func configure(month: Int, balanceCaption caption: String, balance: Int, used: Int, limit: Int?, currency: String) {
    let date = Date.fromMonthAnchor(month)
    monthLabel.text = WalletViewController.monthShort(month).uppercased()
    monthLabel.applyStyle()
    yearLabel.text = "/ " + DateFormatter.yearFormatter.string(from: date)
    balanceCaption.text = caption
    let hidden = ValueMask.isActive
    balanceLabel.text = hidden ? ValueMask.placeholder : WalletText.money(balance, currency)
    usedValue.text = hidden ? ValueMask.placeholder : WalletText.money(used, currency)
    if let limit, limit > 0 {
      limitValue.text = hidden ? ValueMask.placeholder : WalletText.money(limit, currency)
      progress.progressTintColor = used > limit ? Colors.mainRed : Colors.mainMagenta
      progress.progress = min(1, Float(used) / Float(limit))
    } else {
      // No USD budget yet: no empty track.
      // No USD budget yet: the empty grey track, like the main card at 0%.
      limitValue.text = "wallet.card.noLimit".localized
      progress.progress = 0
    }
  }

  /// Sets the slider for this month: today in the current month, the last day otherwise. It keeps
  /// the user's day while the month stays the same.
  func configureSlider(month: Int, day: Int) {
    guard sliderMonth != month else { return }
    sliderMonth = month
    let date = Date.fromMonthAnchor(month)
    let total = Calendar.current.range(of: .day, in: .month, for: date)?.count ?? 31
    let today = month == Date().monthAnchor ? Calendar.current.component(.day, from: Date()) : 0
    daySlider.configure(currentDay: day, totalDaysInMonth: total, currentMonthDay: today)
  }

  func daySlider(_ slider: DaySlider, didSelectDay day: Int) { onSelectDay?(day) }
  func daySlider(_ slider: DaySlider, didReachCurrentDay day: Int) {}
  func daySlider(_ slider: DaySlider, didChangeDay day: Int) { onSelectDay?(day) }

  @objc private func didTapSettings() { onTapSettings?() }
}

/// A wallet currency's card and transaction list, shown in place of the dashboard's month card and
/// list (same size and place) while that account is selected. The header, month selector and tab
/// bar are the dashboard's own and never move.
final class WalletAccountView: UIView, UITableViewDataSource, UITableViewDelegate {
  private let service = WalletService.shared
  private(set) var walletUuid: String
  private var currency: String
  var month: Int { didSet { selectedDay = nil; reload() } }
  /// The slider's day; nil means today in the current month, the last day otherwise.
  private var selectedDay: Int?
  private var tableHeight: NSLayoutConstraint!
  /// The screen that presents details, forms and alerts.
  weak var host: UIViewController?

  private let card = WalletMonthCard()
  private var cardHeight: NSLayoutConstraint!
  private let searchInput = Input(
    type: .normal, placeholder: "transactions.search.placeholder".localized,
    icon: UIImage(named: "search")?.withRenderingMode(.alwaysTemplate), iconPosition: .left)
  private let filterButton = UIButton(type: .system)
  private let tableHeader = UIStackView()
  private let headerTitle = UILabel()
  private let countLabel = UILabel()
  private let countPill = UIStackView()
  private let table = UITableView()
  private let emptyState = UIView()
  private var rows: [WalletEntry] = []
  private var kindFilter: TransactionType?
  private var observers: [NSObjectProtocol] = []
  private var visibility: ValueVisibilityObservation?
  private static let rowHeight: CGFloat = 67

  init(walletUuid: String, month: Int) {
    self.walletUuid = walletUuid
    self.currency = WalletService.shared.wallet(uuid: walletUuid)?.currency ?? WalletService.shared.mainCurrency
    self.month = month
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = Colors.gray200
    build()
    observers.append(NotificationCenter.default.addObserver(forName: .walletDataChanged, object: nil, queue: .main) {
      [weak self] _ in self?.reload()
    })
    visibility = ValueVisibilityStore.shared.observe { [weak self] _ in self?.reload() }
    reload()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  func setWallet(_ uuid: String) {
    walletUuid = uuid
    currency = service.wallet(uuid: uuid)?.currency ?? service.mainCurrency
    kindFilter = nil
    searchInput.textField.text = nil
    reload()
  }

  /// The main card's height, so the two cards line up exactly.
  func matchCardHeight(_ height: CGFloat) {
    guard height > 0 else { return }
    cardHeight.constant = height
  }

  private func build() {
    addSubview(card)
    cardHeight = card.heightAnchor.constraint(equalToConstant: Metrics.monthCardShimmerHeight)
    cardHeight.isActive = true
    card.onSelectDay = { [weak self] day in
      self?.selectedDay = day
      self?.updateCard()
    }
    card.onTapSettings = { [weak self] in
      guard let self, let host = self.host else { return }
      WalletNavigator.showBudget(currency: self.currency, from: host)
    }

    searchInput.layer.backgroundColor = Colors.gray100.cgColor
    searchInput.translatesAutoresizingMaskIntoConstraints = false
    searchInput.textField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
    searchInput.textField.returnKeyType = .search
    // The dashboard's filter button, same look.
    filterButton.setImage(UIImage(named: "filter")?.withRenderingMode(.alwaysTemplate), for: .normal)
    filterButton.tintColor = Colors.gray600
    filterButton.backgroundColor = Colors.gray100
    filterButton.layer.cornerRadius = Metrics.inputHeight / 2
    filterButton.layer.borderWidth = 1
    filterButton.layer.borderColor = Colors.gray300.cgColor
    filterButton.showsMenuAsPrimaryAction = true
    filterButton.translatesAutoresizingMaskIntoConstraints = false
    updateFilterMenu()
    addSubview(searchInput)
    addSubview(filterButton)

    // The dashboard's "LANÇAMENTOS  n" header.
    tableHeader.axis = .horizontal
    tableHeader.alignment = .center
    tableHeader.distribution = .equalSpacing
    tableHeader.backgroundColor = Colors.gray100
    tableHeader.layer.cornerRadius = CornerRadius.extraLarge
    tableHeader.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    tableHeader.layer.borderWidth = 1
    tableHeader.layer.borderColor = Colors.gray300.cgColor
    tableHeader.layoutMargins = UIEdgeInsets(top: 0, left: Metrics.spacing5, bottom: 0, right: Metrics.spacing4)
    tableHeader.isLayoutMarginsRelativeArrangement = true
    tableHeader.translatesAutoresizingMaskIntoConstraints = false
    headerTitle.fontStyle = Fonts.title2XS
    headerTitle.textColor = Colors.gray500
    headerTitle.text = "transactions.header.title".localized
    headerTitle.applyStyle()
    countLabel.font = Fonts.titleXS.font
    countLabel.textColor = Colors.gray600
    countLabel.textAlignment = .center
    countPill.axis = .horizontal
    countPill.backgroundColor = Colors.gray300
    countPill.layoutMargins = UIEdgeInsets(top: 0, left: Metrics.spacing2, bottom: 0, right: Metrics.spacing2)
    countPill.isLayoutMarginsRelativeArrangement = true
    countPill.layer.cornerRadius = 9
    countPill.clipsToBounds = true
    countPill.addArrangedSubview(countLabel)
    countPill.heightAnchor.constraint(equalToConstant: 18).isActive = true
    tableHeader.addArrangedSubview(headerTitle)
    tableHeader.addArrangedSubview(countPill)
    addSubview(tableHeader)

    table.register(TransactionCell.self, forCellReuseIdentifier: TransactionCell.reuseID)
    table.dataSource = self
    table.delegate = self
    table.rowHeight = Self.rowHeight
    table.backgroundColor = Colors.gray100
    table.layer.borderWidth = 1
    table.layer.borderColor = Colors.gray300.cgColor
    table.layer.cornerRadius = CornerRadius.extraLarge
    table.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    table.separatorInset = .zero
    table.separatorColor = Colors.gray300
    table.contentInset.bottom = FinovaTabBar.height + Metrics.spacing4
    table.alwaysBounceVertical = false
    tableHeight = table.heightAnchor.constraint(equalToConstant: 0)
    tableHeight.priority = .defaultHigh
    tableHeight.isActive = true
    table.translatesAutoresizingMaskIntoConstraints = false
    addSubview(table)

    // The dashboard's empty list, same look and text.
    emptyState.backgroundColor = Colors.gray100
    emptyState.layer.borderWidth = 1
    emptyState.layer.borderColor = Colors.gray300.cgColor
    emptyState.layer.cornerRadius = CornerRadius.extraLarge
    emptyState.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    emptyState.translatesAutoresizingMaskIntoConstraints = false
    let icon = UIImageView(image: UIImage(named: "iconBankSlip"))
    icon.tintColor = Colors.gray400
    icon.contentMode = .scaleAspectFit
    icon.translatesAutoresizingMaskIntoConstraints = false
    let text = UILabel()
    text.font = Fonts.textXS.font
    text.textColor = Colors.gray500
    text.numberOfLines = 0
    text.text = "transactions.emptyState.description".localized
    text.translatesAutoresizingMaskIntoConstraints = false
    emptyState.addSubview(icon)
    emptyState.addSubview(text)
    addSubview(emptyState)

    NSLayoutConstraint.activate([
      card.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing4),
      card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
      card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),

      searchInput.topAnchor.constraint(equalTo: card.bottomAnchor, constant: Metrics.spacing4),
      searchInput.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      searchInput.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),
      searchInput.trailingAnchor.constraint(equalTo: filterButton.leadingAnchor, constant: -Metrics.spacing2),
      filterButton.centerYAnchor.constraint(equalTo: searchInput.centerYAnchor),
      filterButton.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      filterButton.widthAnchor.constraint(equalToConstant: Metrics.inputHeight),
      filterButton.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),

      tableHeader.topAnchor.constraint(equalTo: searchInput.bottomAnchor, constant: Metrics.spacing3),
      tableHeader.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      tableHeader.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      tableHeader.heightAnchor.constraint(equalToConstant: Metrics.spacing11),

      table.topAnchor.constraint(equalTo: tableHeader.bottomAnchor),
      table.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      // The list hugs its rows like the main list, and stops at the bottom when it is long.
      table.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

      emptyState.topAnchor.constraint(equalTo: tableHeader.bottomAnchor),
      emptyState.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      emptyState.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      emptyState.heightAnchor.constraint(equalToConstant: Metrics.tableEmptyViewHeight),
      icon.leadingAnchor.constraint(equalTo: emptyState.leadingAnchor, constant: Metrics.spacing5),
      icon.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
      icon.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
      text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.spacing5),
      text.trailingAnchor.constraint(equalTo: emptyState.trailingAnchor, constant: -Metrics.spacing4),
      text.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
    ])
  }

  private func updateFilterMenu() {
    func action(_ title: String, _ type: TransactionType?) -> UIAction {
      UIAction(title: title, state: kindFilter == type ? .on : .off) { [weak self] _ in
        self?.kindFilter = type
        self?.updateFilterMenu()
        self?.reload()
      }
    }
    filterButton.menu = UIMenu(children: [
      action("wallet.filter.all".localized, nil),
      action("wallet.filter.income".localized, .income),
      action("wallet.filter.expense".localized, .expense),
    ])
    filterButton.tintColor = kindFilter == nil ? Colors.gray600 : Colors.mainMagenta
  }

  private var wallets: [Wallet] { service.wallets().filter { $0.uuid == walletUuid } }

  func reload() {
    updateCard()

    let query = (searchInput.textField.text ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    rows = service.entries(walletUuid: walletUuid)
      .filter { $0.monthAnchor == month }
      .filter { kindFilter == nil || (kindFilter == .income) == ($0.signedAmount >= 0) }
      .filter { query.isEmpty || title(of: $0).lowercased().contains(query) }
      .sorted { ($0.date, $0.uuid) > ($1.date, $1.uuid) }
    countLabel.text = String(rows.count)
    emptyState.isHidden = !rows.isEmpty
    table.isHidden = rows.isEmpty
    tableHeight.constant = CGFloat(rows.count) * Self.rowHeight
    table.reloadData()
  }

  /// The card for the slider's day: "Saldo no dia X" is the balance at the end of that day.
  private func updateCard() {
    let calendar = Calendar.current
    let start = Date.fromMonthAnchor(month)
    let total = calendar.range(of: .day, in: .month, for: start)?.count ?? 31
    let isCurrent = month == Date().monthAnchor
    let day = min(total, max(1, selectedDay ?? (isCurrent ? calendar.component(.day, from: Date()) : total)))
    let dayStart = calendar.date(byAdding: .day, value: day - 1, to: start) ?? start
    let asOf = (calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart).addingTimeInterval(-1)
    let caption = String(format: "monthCard.balanceOnDay".localized, day.localizedDayOfMonth)
    let balance = wallets.reduce(0) { $0 + service.balance(walletUuid: $1.uuid, asOf: asOf) }
    card.configure(
      month: month, balanceCaption: caption, balance: balance,
      used: service.usedTotal(currency: currency, month: month),
      limit: service.budgetAmount(currency: currency, month: month), currency: currency)
    card.configureSlider(month: month, day: day)
  }

  private func title(of e: WalletEntry) -> String {
    // A part of a split income shows as that income.
    if let income = e.splitOfTransactionId, let row = service.splitIncomeRow(transactionId: income) { return row.title }
    switch e.kind {
    case .transferIn: return "wallet.entry.fromMain".localized
    case .transferOut: return "wallet.entry.toMain".localized
    case .adjustment: return "wallet.entry.adjustment".localized
    case .income, .expense:
      return e.title?.isEmpty == false ? e.title! : (WalletText.categoryName(e.category) ?? "")
    }
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: TransactionCell.reuseID, for: indexPath) as! TransactionCell
    let e = rows[indexPath.row]
    let incoming = e.signedAmount >= 0
    let splitRow = e.splitOfTransactionId.flatMap { service.splitIncomeRow(transactionId: $0) }
    let categoryKey = splitRow?.category ?? e.category
    let category: TransactionCategory = e.transferUuid != nil && splitRow == nil
      ? .transfer
      : (TransactionCategory.allCases.first { $0.key == categoryKey } ?? (incoming ? .salary : .miscellaneous))
    cell.configure(with: TransactionCellConfiguration(
      category: category, title: title(of: e), date: Date(timeIntervalSince1970: TimeInterval(e.date)),
      value: abs(e.signedAmount), transactionType: incoming ? .income : .expense, transactionMode: .normal,
      installmentNumber: nil, totalInstallments: nil, isCreditCardStatement: false,
      statementTransactionCount: nil, creditCardId: nil, showsFullDate: false, currencyCode: currency,
      isSplit: splitRow != nil))
    cell.onDelete = { [weak self] completion in self?.confirmDelete(e, completion: completion) }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if let host { WalletNavigator.showEntry(rows[indexPath.row].uuid, from: host) }
  }

  private func confirmDelete(_ e: WalletEntry, completion: @escaping (Bool) -> Void) {
    // A part of a split income: removing it takes this wallet out of the split.
    if e.splitOfTransactionId != nil {
      let alert = UIAlertController(
        title: "wallet.split.removeFromWalletTitle".localized, message: "wallet.split.removeFromWalletBody".localized,
        preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel) { _ in completion(false) })
      alert.addAction(UIAlertAction(title: "wallet.delete".localized, style: .destructive) { [weak self] _ in
        do { try self?.service.deleteEntry(uuid: e.uuid); completion(true) } catch { completion(false) }
      })
      host?.present(alert, animated: true)
      return
    }
    let isTransfer = e.transferUuid != nil
    let alert = UIAlertController(
      title: (isTransfer ? "wallet.entry.deleteTransferTitle" : "wallet.entry.deleteTitle").localized,
      message: isTransfer ? "wallet.entry.deleteTransferBody".localized : nil, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel) { _ in completion(false) })
    alert.addAction(UIAlertAction(title: "wallet.delete".localized, style: .destructive) { [weak self] _ in
      do {
        try self?.service.deleteEntry(uuid: e.uuid)
        completion(true)
      } catch {
        completion(false)
      }
    })
    host?.present(alert, animated: true)
  }

  @objc private func searchChanged() { reload() }

  /// The card amounts and the list cross-fade when the account changes.
  func crossFade() {
    for v in [card, table, emptyState] as [UIView] {
      UIView.transition(with: v, duration: 0.2, options: .transitionCrossDissolve, animations: nil)
    }
  }
}
