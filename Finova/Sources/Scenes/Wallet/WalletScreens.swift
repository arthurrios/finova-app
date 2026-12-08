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

  /// How far ahead the total is read, in months. 0 (the default, each time the screen opens) is
  /// today; N is the end of the month N months ahead. Set by the slider under the total.
  private var aheadMonths = 0
  static let maxAheadMonths = 12
  /// The big total and its month label, updated in place while the slider moves.
  private weak var totalLabel: UILabel?
  private weak var aheadLabel: UILabel?
  private weak var todayButton: UIButton?

  private var projectionMonths: Int? { aheadMonths == 0 ? nil : aheadMonths }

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

  /// "Hoje", or "Até mar/2027" for the end of a month ahead.
  static func aheadTitle(months: Int, now: Date = Date()) -> String {
    guard months > 0 else { return "wallet.balances.asOfToday".localized }
    let f = DateFormatter()
    f.locale = Locale.current
    f.dateFormat = "MMM/yyyy"
    let text = f.string(from: readDate(projectionMonths: months, now: now)).replacingOccurrences(of: ".", with: "")
    return "wallet.balances.until".localized(text.lowercased())
  }

  /// The total of every balance in the main currency at `asOf`. Nil while a rate is missing.
  private func totalInMain(asOf: Date) -> Int? {
    var total = TransactionLedgerService().balanceAsOf(asOf)
    for group in service.balancesByCurrency(asOf: asOf) {
      guard let quote = ForeignCurrencyService.shared.cachedLatest(for: group.currency) else { return nil }
      total += FxConversion.convert(
        fxAmount: group.totalMinor, currency: group.currency, rateMicros: quote.rateMicros,
        appCurrency: service.mainCurrency)
    }
    return total
  }

  /// The month slider under the total, with the day slider's look: "Hoje" at the left end, then
  /// one step per month up to 12 months ahead. The total follows the thumb while it moves.
  private func aheadSlider() -> UIView {
    let slider = DaySlider()
    slider.snapsToMarkers = false
    slider.showsTooltip = false
    slider.applyLightStyle()
    slider.delegate = self
    slider.accessibilityIdentifier = "balancesMonthSlider"
    slider.translatesAutoresizingMaskIntoConstraints = false
    slider.heightAnchor.constraint(equalToConstant: 44).isActive = true
    slider.configure(currentDay: aheadMonths + 1, totalDaysInMonth: Self.maxAheadMonths + 1, currentMonthDay: 1)

    let today = UIButton(type: .system)
    today.setTitle("wallet.balances.asOfToday".localized, for: .normal)
    today.titleLabel?.font = Fonts.textSMBold.font
    today.addTarget(self, action: #selector(backToToday), for: .touchUpInside)
    today.accessibilityIdentifier = "balancesTodayButton"
    todayButton = today
    let ahead = UILabel()
    ahead.font = Fonts.textSMBold.font
    ahead.textColor = Colors.mainMagenta
    ahead.textAlignment = .right
    aheadLabel = ahead
    let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [today, UIView(), ahead])
    let column = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [slider, row])
    updateAheadLabels(months: aheadMonths)
    return column
  }

  private func updateAheadLabels(months: Int) {
    aheadLabel?.text = months == 0 ? nil : Self.aheadTitle(months: months)
    // "Hoje" is a plain label at today and a magenta button back to today otherwise.
    todayButton?.tintColor = months == 0 ? Colors.gray500 : Colors.mainMagenta
    todayButton?.isEnabled = months != 0
  }

  @objc private func backToToday() {
    UISelectionFeedbackGenerator().selectionChanged()
    aheadMonths = 0
    reload()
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
      var views: [UIView] = [WalletViews.caption("wallet.balances.totalTitle".localized)]
      if missingRate {
        views.append(WalletViews.label("wallet.balances.noRate".localized, Fonts.textSM, Colors.gray500, lines: 0))
        views.append(aheadSlider())
      } else {
        let big = WalletViews.big("≈ " + WalletText.main(totalMinor))
        totalLabel = big
        views.append(big)
        views.append(aheadSlider())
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

/// A wallet currency's card and transaction list, shown in place of the dashboard's month card and
/// list (same size and place) while that account is selected. The header, month selector and tab
/// bar are the dashboard's own and never move.
final class WalletAccountView: UIView, UITableViewDataSource, UITableViewDelegate, MonthBudgetCardDelegate,
  UIGestureRecognizerDelegate
{
  private let service = WalletService.shared
  private(set) var walletUuid: String
  private var currency: String
  var currencyCode: String { currency }
  var isShowingBudget: Bool { showingBudget }
  var month: Int {
    willSet {
      // The old page stays on screen as a picture while the new one slides in beside it.
      if newValue != month, !isSliding { outgoingPage = snapshotPage() }
    }
    didSet {
      reload()
      // A new month slides in from its side, like the main account's pages.
      if month != oldValue, !isSliding { slide(direction: month > oldValue ? 1 : -1, from: 0) }
    }
  }
  /// Pictures of the page that is leaving, moved out beside the new page.
  fileprivate var outgoingPage: [UIView] = []
  /// Moves the dashboard to the next (+1) or previous (-1) month. False at the ends.
  var canChangeMonth: ((Int) -> Bool)?
  var changeMonth: ((Int) -> Void)?
  private var isSliding = false
  private var tableHeight: NSLayoutConstraint!
  /// The screen that presents details, forms and alerts.
  weak var host: UIViewController?

  /// The dashboard's own month card, in this wallet's currency.
  private let card = MonthBudgetCard()
  /// The back of the card: the budget donut and its categories, in this wallet's currency.
  private let budgetCard = BudgetCard()
  private let allocTable = UITableView()
  private let allocList = WalletAllocationsList()
  private var allocHeight: NSLayoutConstraint!
  /// The main account's empty allocations list, same look and text.
  private let allocEmpty = UIView()
  /// The main account's "ALLOCATIONS  n" row and its tag chips, above the allocations list.
  private let allocHeader = AllocationsListHeaderView()
  private let tagStrip = AllocationTagStripView()
  private var tagStripHeight: NSLayoutConstraint!
  private var tagBreakdown: AllocationTagBreakdown = .empty
  private var selectedTagId: String?
  private var showingBudget = false
  private let searchInput = Input(
    type: .normal, placeholder: "transactions.search.placeholder".localized,
    icon: UIImage(named: "search")?.withRenderingMode(.alwaysTemplate), iconPosition: .left)
  private let filterButton = UIButton(type: .system)
  /// P9: the search hides behind a magnifier in the list header. Its row opens above the header.
  private let searchButton = UIButton(type: .system)
  private let cancelSearchButton = UIButton(type: .system)
  private let searchRow = UIView()
  private var searchRowHeight: NSLayoutConstraint!
  private var searchTopToCard: NSLayoutConstraint!
  private var searchTopToBar: NSLayoutConstraint!
  private(set) var isSearchOpen = false
  /// P8: on an iPhone the card folds into this slim bar while the list scrolls (the Duo pattern).
  private let foldBar = CollapsedCardBar()
  private(set) var isFolded = false
  private var reopenedAtTopThisScroll = false
  private var foldPan: UIPanGestureRecognizer!
  private let foldPanDelegate = SimultaneousGestureDelegate()
  private var tableOffsetObservation: NSKeyValueObservation?
  private var cardTrailing: NSLayoutConstraint!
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
    // See-through: the dashboard's page colour is behind it (the main pages hide while it shows).
    // So the card flip turns only the card and its list, like the main card's flip.
    backgroundColor = .clear
    build()
    clipsToBounds = true
    let pan = UIPanGestureRecognizer(target: self, action: #selector(handleMonthPan(_:)))
    pan.delegate = self
    addGestureRecognizer(pan)
    setupFolding()
    observers.append(NotificationCenter.default.addObserver(
      forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
    ) { [weak self] note in self?.keyboardChanged(note) })
    observers.append(NotificationCenter.default.addObserver(
      forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
    ) { [weak self] note in self?.keyboardChanged(note, hiding: true) })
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
    if isSearchOpen { closeSearch(animated: false) }
    setFolded(false, animated: false)
    reload()
  }

  /// The card sizes itself like the main card, from its own content.
  func matchCardHeight(_ height: CGFloat) {}

  override func layoutSubviews() {
    // Closed iPhone Duo: the status capsule sits over the card's top right corner, so the card (and
    // its slim bar) end before it, like the main account's card. The list keeps the full width.
    let rightInset = window?.safeAreaInsets.right ?? 0
    let inset = traitCollection.userInterfaceIdiom == .phone ? max(0, rightInset - Metrics.spacing4) : 0
    if cardTrailing.constant != -(Metrics.spacing4 + inset) { cardTrailing.constant = -(Metrics.spacing4 + inset) }
    // The bottom menu's room under the lists; none with the side rail (it switches live on the Duo).
    if !searchInput.textField.isFirstResponder, table.contentInset.bottom != menuRoom {
      table.contentInset.bottom = menuRoom
    }
    if allocTable.contentInset.bottom != menuRoom { allocTable.contentInset.bottom = menuRoom }
    super.layoutSubviews()
  }

  /// Room the lists leave at their end for the bottom menu.
  private var menuRoom: CGFloat {
    FinovaTabBar.usesRail(windowWidth: window?.bounds.width ?? 0)
      ? Metrics.spacing4 : FinovaTabBar.height + Metrics.spacing4
  }

  private func build() {
    addSubview(card)
    card.setContentHuggingPriority(.required, for: .vertical)
    card.setContentCompressionResistancePriority(.required, for: .vertical)
    card.translatesAutoresizingMaskIntoConstraints = false
    card.delegate = self
    card.showsAdjustBalance = false
    card.flipDelegate = self
    card.setFlipControlHidden(false)
    card.setShowingBudgetView(false)
    card.setHistoryButtonHidden(true)

    searchInput.layer.backgroundColor = Colors.gray100.cgColor
    searchInput.translatesAutoresizingMaskIntoConstraints = false
    searchInput.textField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
    searchInput.textField.returnKeyType = .search
    // The dashboard's filter button, same look.
    searchInput.textField.delegate = self
    filterButton.setImage(UIImage(named: "filter")?.withRenderingMode(.alwaysTemplate), for: .normal)
    filterButton.tintColor = Colors.gray600
    filterButton.showsMenuAsPrimaryAction = true
    filterButton.accessibilityLabel = "filter.title".localized
    filterButton.translatesAutoresizingMaskIntoConstraints = false
    updateFilterMenu()
    searchButton.setImage(UIImage(named: "search")?.withRenderingMode(.alwaysTemplate), for: .normal)
    searchButton.tintColor = Colors.gray600
    searchButton.accessibilityLabel = "transactions.search.placeholder".localized
    searchButton.addTarget(self, action: #selector(searchTapped), for: .touchUpInside)
    searchButton.translatesAutoresizingMaskIntoConstraints = false
    cancelSearchButton.setTitle("wallet.cancel".localized, for: .normal)
    cancelSearchButton.titleLabel?.font = Fonts.buttonSM.font
    cancelSearchButton.tintColor = Colors.mainMagenta
    cancelSearchButton.setContentHuggingPriority(.required, for: .horizontal)
    cancelSearchButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    cancelSearchButton.addTarget(self, action: #selector(cancelSearchTapped), for: .touchUpInside)
    cancelSearchButton.translatesAutoresizingMaskIntoConstraints = false
    searchRow.clipsToBounds = true
    searchRow.isHidden = true
    searchRow.translatesAutoresizingMaskIntoConstraints = false
    searchRow.addSubview(searchInput)
    searchRow.addSubview(cancelSearchButton)
    addSubview(searchRow)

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
    let titleGroup = UIStackView(arrangedSubviews: [headerTitle, countPill])
    titleGroup.axis = .horizontal
    titleGroup.alignment = .center
    titleGroup.spacing = Metrics.spacing2
    let buttonGroup = UIStackView(arrangedSubviews: [searchButton, filterButton])
    buttonGroup.axis = .horizontal
    buttonGroup.spacing = Metrics.spacing1
    for b in [searchButton, filterButton] {
      b.widthAnchor.constraint(equalToConstant: Metrics.spacing9).isActive = true
      b.heightAnchor.constraint(equalToConstant: Metrics.spacing9).isActive = true
    }
    tableHeader.addArrangedSubview(titleGroup)
    tableHeader.addArrangedSubview(buttonGroup)
    tableHeader.layoutMargins.right = Metrics.spacing2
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
    table.contentInset.bottom = menuRoom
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

    foldBar.translatesAutoresizingMaskIntoConstraints = false
    foldBar.addTarget(self, action: #selector(foldBarTapped), for: .touchUpInside)
    addSubview(foldBar)
    searchTopToCard = searchRow.topAnchor.constraint(equalTo: card.bottomAnchor, constant: Metrics.spacing4)
    searchTopToBar = searchRow.topAnchor.constraint(equalTo: foldBar.bottomAnchor, constant: Metrics.spacing4)
    searchRowHeight = searchRow.heightAnchor.constraint(equalToConstant: 0)
    cardTrailing = card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4)
    NSLayoutConstraint.activate([
      foldBar.topAnchor.constraint(equalTo: card.topAnchor),
      foldBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      foldBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      foldBar.heightAnchor.constraint(equalToConstant: MonthCarouselCell.collapsedBarHeight),
      card.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing4),
      card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
      cardTrailing,

      searchTopToCard,
      searchRow.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      searchRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      searchRowHeight,
      searchInput.topAnchor.constraint(equalTo: searchRow.topAnchor),
      searchInput.leadingAnchor.constraint(equalTo: searchRow.leadingAnchor),
      searchInput.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),
      searchInput.trailingAnchor.constraint(equalTo: cancelSearchButton.leadingAnchor, constant: -Metrics.spacing3),
      cancelSearchButton.centerYAnchor.constraint(equalTo: searchInput.centerYAnchor),
      cancelSearchButton.trailingAnchor.constraint(equalTo: searchRow.trailingAnchor),

      tableHeader.topAnchor.constraint(equalTo: searchRow.bottomAnchor),
      tableHeader.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      tableHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      tableHeader.heightAnchor.constraint(equalToConstant: Metrics.spacing11),

      table.topAnchor.constraint(equalTo: tableHeader.bottomAnchor),
      table.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      // The list hugs its rows like the main list, and stops at the bottom when it is long.
      table.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

      emptyState.topAnchor.constraint(equalTo: tableHeader.bottomAnchor),
      emptyState.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      emptyState.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      emptyState.heightAnchor.constraint(equalToConstant: Metrics.tableEmptyViewHeight),
      icon.leadingAnchor.constraint(equalTo: emptyState.leadingAnchor, constant: Metrics.spacing5),
      icon.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
      icon.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
      text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.spacing5),
      text.trailingAnchor.constraint(equalTo: emptyState.trailingAnchor, constant: -Metrics.spacing4),
      text.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
    ])
    buildBudgetFace()
  }

  /// The back of the card, like the main account's: the donut card and the categories under it.
  private func buildBudgetFace() {
    budgetCard.translatesAutoresizingMaskIntoConstraints = false
    budgetCard.delegate = self
    budgetCard.currencyCode = currency
    budgetCard.showsProjection = false
    budgetCard.setHistoryButtonHidden(true)
    budgetCard.isHidden = true
    addSubview(budgetCard)

    allocHeader.isHidden = true
    allocHeader.layer.borderWidth = 1
    allocHeader.layer.borderColor = Colors.gray300.cgColor
    // A wallet card has no projected balance, so there is nothing for the (?) to explain.
    allocHeader.explainButton.isHidden = true
    allocHeader.tagsButton.addTarget(self, action: #selector(manageTagsTapped), for: .touchUpInside)
    addSubview(allocHeader)
    tagStrip.delegate = self
    tagStrip.isHidden = true
    tagStrip.translatesAutoresizingMaskIntoConstraints = false
    addSubview(tagStrip)
    tagStripHeight = tagStrip.heightAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      allocHeader.topAnchor.constraint(equalTo: budgetCard.bottomAnchor, constant: Metrics.spacing4),
      allocHeader.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      allocHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      tagStrip.topAnchor.constraint(equalTo: allocHeader.bottomAnchor),
      tagStrip.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      tagStrip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      tagStripHeight,
    ])
    observers.append(NotificationCenter.default.addObserver(forName: .allocationTagsChanged, object: nil, queue: .main) {
      [weak self] _ in self?.reload()
    })

    allocTable.register(AllocationCell.self, forCellReuseIdentifier: AllocationCell.reuseIdentifier)
    allocTable.dataSource = allocList
    allocTable.delegate = allocList
    allocTable.backgroundColor = Colors.gray100
    allocTable.layer.borderWidth = 1
    allocTable.layer.borderColor = Colors.gray300.cgColor
    allocTable.layer.cornerRadius = CornerRadius.extraLarge
    allocTable.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    allocTable.separatorInset = .zero
    allocTable.separatorColor = Colors.gray300
    allocTable.rowHeight = WalletAllocationsList.rowHeight
    allocTable.contentInset.bottom = menuRoom
    allocTable.alwaysBounceVertical = false
    allocTable.isHidden = true
    allocTable.translatesAutoresizingMaskIntoConstraints = false
    addSubview(allocTable)
    allocList.onTap = { [weak self] in self?.didTapConfigButton() }
    allocEmpty.backgroundColor = Colors.gray100
    allocEmpty.layer.borderWidth = 1
    allocEmpty.layer.borderColor = Colors.gray300.cgColor
    allocEmpty.layer.cornerRadius = CornerRadius.extraLarge
    allocEmpty.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    allocEmpty.isHidden = true
    allocEmpty.translatesAutoresizingMaskIntoConstraints = false
    let emptyIcon = UIImageView(image: UIImage(named: "iconBankSlip"))
    emptyIcon.tintColor = Colors.gray400
    emptyIcon.contentMode = .scaleAspectFit
    emptyIcon.translatesAutoresizingMaskIntoConstraints = false
    let emptyText = UILabel()
    emptyText.font = Fonts.textXS.font
    emptyText.textColor = Colors.gray500
    emptyText.numberOfLines = 0
    emptyText.text = "budget.allocations.emptyState.description".localized
    emptyText.translatesAutoresizingMaskIntoConstraints = false
    allocEmpty.addSubview(emptyIcon)
    allocEmpty.addSubview(emptyText)
    addSubview(allocEmpty)
    NSLayoutConstraint.activate([
      allocEmpty.topAnchor.constraint(equalTo: tagStrip.bottomAnchor),
      allocEmpty.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      allocEmpty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      allocEmpty.heightAnchor.constraint(equalToConstant: Metrics.tableEmptyViewHeight),
      emptyIcon.leadingAnchor.constraint(equalTo: allocEmpty.leadingAnchor, constant: Metrics.spacing5),
      emptyIcon.centerYAnchor.constraint(equalTo: allocEmpty.centerYAnchor),
      emptyIcon.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
      emptyIcon.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
      emptyText.leadingAnchor.constraint(equalTo: emptyIcon.trailingAnchor, constant: Metrics.spacing5),
      emptyText.trailingAnchor.constraint(equalTo: allocEmpty.trailingAnchor, constant: -Metrics.spacing4),
      emptyText.centerYAnchor.constraint(equalTo: allocEmpty.centerYAnchor),
    ])
    allocHeight = allocTable.heightAnchor.constraint(equalToConstant: 0)
    allocHeight.priority = .defaultHigh

    NSLayoutConstraint.activate([
      budgetCard.topAnchor.constraint(equalTo: card.topAnchor),
      budgetCard.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      budgetCard.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      allocTable.topAnchor.constraint(equalTo: tagStrip.bottomAnchor),
      allocTable.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      allocTable.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      allocTable.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
      allocHeight,
    ])
  }

  /// Fills the back of the card from this currency's budget and categories.
  private func updateBudgetFace(model: MonthBudgetCardType) {
    let lines = service.categoryLines(currency: currency, month: month)
    func category(_ key: String) -> TransactionCategory? { TransactionCategory.allCases.first { $0.key == key } }
    let allocations = lines.filter { $0.allocated > 0 }.compactMap { line in
      category(line.categoryKey).map {
        BudgetAllocation(monthDate: month, category: $0, allocatedAmount: line.allocated, usedAmount: line.used)
      }
    }
    let spending = lines.filter { $0.allocated == 0 && $0.used > 0 }.compactMap { line in
      category(line.categoryKey).map { UnallocatedCategorySpending(category: $0, spentAmount: line.used, monthDate: month) }
    }
    let summary = UnallocatedBudgetSummary(
      monthDate: month, totalBudget: service.budgetAmount(currency: currency, month: month) ?? 0,
      totalAllocated: allocations.reduce(0) { $0 + $1.allocatedAmount },
      totalUsedInUnallocatedCategories: spending.reduce(0) { $0 + $1.spentAmount })
    let start = Date.fromMonthAnchor(month)
    // Same tags and chips as the main account (tags belong to categories, not to a currency).
    let book = AllocationTagService.shared.book
    tagBreakdown = AllocationTagBreakdown(
      allocations: allocations, unallocatedSpending: spending,
      unallocatedHeadroom: summary.unallocatedAmount, totalBudget: summary.totalBudget,
      tags: book.orderedTags, categoryTagIds: book.categoryTagIds)
    if let id = selectedTagId, tagBreakdown.arc(id: id) == nil { selectedTagId = nil }
    budgetCard.currencyCode = currency
    budgetCard.configure(
      month: model.month, year: String(Calendar.current.component(.year, from: start)),
      allocations: allocations, unallocatedSummary: summary, unallocatedSpending: spending,
      monthAnchor: month, monthData: model, tagBreakdown: tagBreakdown)
    budgetCard.setSelectedTag(selectedTagId)
    tagStrip.currencyCode = currency
    let hasStrip = tagStrip.configure(
      breakdown: tagBreakdown, selectedTagId: selectedTagId,
      isValuesHidden: ValueVisibilityStore.shared.isHidden)
    tagStripHeight.constant = hasStrip ? AllocationTagStripView.preferredHeight : 0
    budgetAllocations = allocations
    budgetSpending = spending
    applyTagFilter()
  }

  private var budgetAllocations: [BudgetAllocation] = []
  private var budgetSpending: [UnallocatedCategorySpending] = []

  /// The rows the chosen tag chip keeps, like the main list. No refetch.
  private func applyTagFilter() {
    if let tag = selectedTagId {
      allocList.allocations = budgetAllocations.filter {
        tagBreakdown.segment("alloc-\($0.category.key)", belongsTo: tag)
      }
      allocList.spending = budgetSpending.filter {
        tagBreakdown.segment("offplan-\($0.category.key)", belongsTo: tag)
      }
    } else {
      allocList.allocations = budgetAllocations
      allocList.spending = budgetSpending
    }
    allocList.currency = currency
    allocTable.reloadData()
    let count = allocList.allocations.count + allocList.spending.count
    allocHeader.countLabel.text = "\(count)"
    tagStrip.setSelectedTag(selectedTagId)
    allocHeight.constant = CGFloat(count) * WalletAllocationsList.rowHeight
    allocHeader.isHidden = !showingBudget
    tagStrip.isHidden = !showingBudget || tagStripHeight.constant == 0
    allocTable.isHidden = !showingBudget || count == 0
    allocEmpty.isHidden = !showingBudget || count != 0
  }

  fileprivate func selectTag(_ tagId: String?) {
    guard selectedTagId != tagId else { return }
    selectedTagId = tagId
    budgetCard.setSelectedTag(tagId)
    applyTagFilter()
  }

  @objc private func manageTagsTapped() {
    (host as? DashboardViewController)?.flowDelegate?.navigateToAllocationTags()
  }

  /// Flips between the month card with its list and the budget face, like the main card.
  fileprivate func setBudgetFace(_ budget: Bool, animated: Bool) {
    guard budget != showingBudget else { return }
    if budget {
      if isSearchOpen { closeSearch(animated: false) }
      setFolded(false, animated: false)
    }
    showingBudget = budget
    card.setShowingBudgetView(budget)
    let apply = {
      [self.card, self.tableHeader].forEach { $0.isHidden = budget }
      self.searchRow.isHidden = budget || !self.isSearchOpen
      self.foldBar.isHidden = budget
      self.budgetCard.isHidden = !budget
      if !budget { [self.allocEmpty, self.allocHeader, self.tagStrip].forEach { $0.isHidden = true } }
      if budget {
        self.table.isHidden = true
        self.emptyState.isHidden = true
      }
      self.reload()
    }
    guard animated, window != nil else { return apply() }
    UIView.transition(
      with: self, duration: 0.5,
      options: [budget ? .transitionFlipFromRight : .transitionFlipFromLeft, .showHideTransitionViews],
      animations: apply)
  }

  private func updateFilterMenu() {
    func action(_ title: String, _ type: TransactionType?) -> UIAction {
      UIAction(title: title, state: kindFilter == type ? .on : .off) { [weak self] _ in
        self?.kindFilter = type
        self?.updateFilterMenu()
        self?.reloadList()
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
    reloadList()
  }

  /// The list, its count and the card's filtered sum. A search or filter change needs only this.
  private func reloadList() {
    let query = (searchInput.textField.text ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    rows = service.entries(walletUuid: walletUuid)
      .filter { $0.monthAnchor == month }
      .filter { kindFilter == nil || (kindFilter == .income) == ($0.signedAmount >= 0) }
      .filter { query.isEmpty || title(of: $0).lowercased().contains(query) }
      .sorted { ($0.date, $0.uuid) > ($1.date, $1.uuid) }
    // Like the main card: while a search or filter is on, the card shows the listed rows' sum.
    if query.isEmpty && kindFilter == nil {
      card.clearFilteredState()
    } else {
      card.updateFilteredState(isActive: true, sum: rows.reduce(0) { $0 + $1.signedAmount })
    }
    countLabel.text = String(rows.count)
    emptyState.isHidden = showingBudget || !rows.isEmpty
    table.isHidden = showingBudget || rows.isEmpty
    tableHeight.constant = CGFloat(rows.count) * Self.rowHeight
    table.reloadData()
  }

  /// The card reads like the main one: "Saldo no dia X" is this wallet's balance at the end of
  /// that day, and "Usado" / "Limite" are the currency's budget.
  private func updateCard() {
    let source = WalletBalanceSource(walletUuid: walletUuid, service: service)
    let calendar = Calendar.current
    let start = Date.fromMonthAnchor(month)
    let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 31
    let isCurrent = month == Date().monthAnchor
    let monthKey = "month.\(DateFormatter.monthFormatter.string(from: start).lowercased())"
    card.currencyCode = currency
    card.balanceSource = source
    let model = MonthBudgetCardType(
      date: start, month: monthKey.localized,
      usedValue: service.usedTotal(currency: currency, month: month),
      budgetLimit: service.budgetAmount(currency: currency, month: month),
      finalBalance: source.balance(day: days, monthAnchor: month),
      currentBalance: isCurrent ? source.balance(day: calendar.component(.day, from: Date()), monthAnchor: month) : nil,
      previousBalance: source.balance(day: 0, monthAnchor: month))
    if configuredMonth == month {
      card.refresh(with: model)
    } else {
      configuredMonth = month
      card.configure(data: model)
    }
    if showingBudget { updateBudgetFace(model: model) }
    refreshFoldBar()
  }
  private var configuredMonth: Int?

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

  @objc private func searchChanged() { reloadList() }

  /// The card amounts and the list cross-fade when the account changes.
  func crossFade() {
    configuredMonth = nil
    for v in [card, table, emptyState] as [UIView] {
      UIView.transition(with: v, duration: 0.2, options: .transitionCrossDissolve, animations: nil)
    }
  }
}

extension WalletAccountView {
  // The gear and "Definir orçamento" open this currency's budget and limit.
  func didTapConfigButton() {
    guard let host else { return }
    WalletNavigator.showBudget(currency: currency, from: host)
  }

  func didTapDefineBudgetButton(budgetDate: Date) { didTapConfigButton() }

  func didRequestBalanceAdjustment() {}
}

extension WalletAccountView: MonthCardFlipDelegate {
  func didRequestFlip(isShowingBudgetView: Bool) { setBudgetFace(isShowingBudgetView, animated: true) }
  func didSelectAllocationCategory(_ category: TransactionCategory) {}
  func didSelectAllocationTag(_ tagId: String?) { selectTag(tagId) }
  func didTapAllocation(_ allocation: BudgetAllocation) { didTapConfigButton() }
  func didTapUnallocatedSpending(_ spending: UnallocatedCategorySpending) {}
  func didTapBudgetsConfig(forMonth monthAnchor: Int) { didTapConfigButton() }
  func didTapBudgetHistory(forMonth monthAnchor: Int) {}
  func didTapDefineBudget(forMonth monthAnchor: Int) { didTapConfigButton() }
}

/// The categories under a wallet's budget donut: each category's plan and use, then the
/// categories with spending but no plan. Same cells as the main account.
final class WalletAllocationsList: NSObject, UITableViewDataSource, UITableViewDelegate {
  /// The main account's allocation row height.
  static let rowHeight: CGFloat = 68
  var currency: String?
  var allocations: [BudgetAllocation] = []
  var spending: [UnallocatedCategorySpending] = []
  var onTap: (() -> Void)?

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    allocations.count + spending.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: AllocationCell.reuseIdentifier, for: indexPath)
    guard let cell = cell as? AllocationCell else { return cell }
    cell.currencyCode = currency
    if indexPath.row < allocations.count {
      cell.configure(with: allocations[indexPath.row])
    } else {
      cell.configure(with: spending[indexPath.row - allocations.count])
    }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    onTap?()
  }
}

/// A wallet's balances for the month card: the balance at the end of each day.
struct WalletBalanceSource: MonthBalanceSource {
  let walletUuid: String
  let service: WalletService

  /// Day 0 is the end of the previous month.
  func balance(day: Int, monthAnchor: Int) -> Int {
    let start = Date.fromMonthAnchor(monthAnchor)
    let end = Calendar.current.date(byAdding: .day, value: day, to: start) ?? start
    return service.balance(walletUuid: walletUuid, asOf: end.addingTimeInterval(-1))
  }

  func dailyBalances(monthAnchor: Int, days: Int) -> [Int] {
    (1...max(1, days)).map { balance(day: $0, monthAnchor: monthAnchor) }
  }
}

// MARK: - Month swipe

extension WalletAccountView {
  /// Everything that moves with the month: the card, search row and list.
  private var pageViews: [UIView] {
    [card, foldBar, searchRow, tableHeader, table, emptyState, budgetCard, allocHeader, tagStrip, allocTable, allocEmpty]
  }

  private func setPageOffset(_ x: CGFloat) {
    pageViews.forEach { $0.transform = x == 0 ? .identity : CGAffineTransform(translationX: x, y: 0) }
  }

  /// Pictures of the visible page, placed where the page is now (with its drag offset).
  fileprivate func snapshotPage(offset x: CGFloat = 0) -> [UIView] {
    guard window != nil else { return [] }
    // A real bitmap of each view. `snapshotView` gives a live copy that already shows the new
    // month's content once the page reloads, so the old and new pages drew on top of each other.
    return pageViews.filter { !$0.isHidden && $0.alpha > 0 }.map { v in
      let image = UIGraphicsImageRenderer(bounds: v.bounds).image { ctx in v.layer.render(in: ctx.cgContext) }
      let shot = UIImageView(image: image)
      shot.bounds = v.bounds
      shot.center = v.center
      shot.isUserInteractionEnabled = false
      shot.transform = CGAffineTransform(translationX: x, y: 0)
      addSubview(shot)
      return shot
    }
  }

  /// Carousel move: the new page starts right next to the old one (no empty gap) and both move
  /// together. `x` is where the old page is now (the finger's offset at release).
  fileprivate func slide(direction: CGFloat, from x: CGFloat) {
    let shots = outgoingPage
    outgoingPage = []
    guard window != nil else { shots.forEach { $0.removeFromSuperview() }; return }
    let start = x + direction * bounds.width
    setPageOffset(start)
    UIView.animate(
      withDuration: 0.24, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
    ) {
      self.setPageOffset(0)
      shots.forEach { $0.transform = CGAffineTransform(translationX: x - start, y: 0) }
    } completion: { _ in
      shots.forEach { $0.removeFromSuperview() }
    }
  }

  @objc fileprivate func handleMonthPan(_ pan: UIPanGestureRecognizer) {
    let x = pan.translation(in: self).x
    switch pan.state {
    case .changed:
      // Resists at the first and last month, like a scroll view at its end.
      let direction = x < 0 ? 1 : -1
      let allowed = canChangeMonth?(direction) ?? false
      setPageOffset(allowed ? x : x / 3)
    case .ended, .cancelled:
      let velocity = pan.velocity(in: self).x
      let direction = x < 0 ? 1 : -1
      let far = abs(x) > bounds.width * 0.25 || abs(velocity) > 600
      guard pan.state == .ended, far, canChangeMonth?(direction) == true else {
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
          self.setPageOffset(0)
        }
        return
      }
      UISelectionFeedbackGenerator().selectionChanged()
      // Show the new month at once, beside the old page, then tell the dashboard. Its own update
      // of `month` comes later with the same value and does nothing.
      let shots = snapshotPage(offset: x)
      isSliding = true
      if let next = Calendar.current.date(byAdding: .month, value: direction, to: Date.fromMonthAnchor(month)) {
        month = next.monthAnchor
      }
      isSliding = false
      outgoingPage = shots
      slide(direction: CGFloat(direction), from: x)
      changeMonth?(direction)
    default:
      break
    }
  }

  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === self, pan !== foldPan else {
      return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
    let v = pan.velocity(in: self)
    return abs(v.x) > abs(v.y)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    // The day slider and the chart take horizontal drags for themselves.
    var view = touch.view
    while let v = view, v !== self {
      if v is DaySlider || v is DailyBalanceChartView || v is UIControl { return false }
      view = v.superview
    }
    return true
  }
}

extension BalancesViewController: DaySliderDelegate {
  /// Live while the thumb moves: only the total and the month label change.
  func daySlider(_ slider: DaySlider, didChangeDay day: Int) {
    let months = day - 1
    updateAheadLabels(months: months)
    if let total = totalInMain(asOf: Self.readDate(projectionMonths: months == 0 ? nil : months)) {
      totalLabel?.text = "≈ " + WalletText.main(total)
    }
  }

  /// On release the rows above follow too.
  func daySlider(_ slider: DaySlider, didSelectDay day: Int) {
    guard day - 1 != aheadMonths else { return updateAheadLabels(months: aheadMonths) }
    aheadMonths = day - 1
    reload()
  }

  func daySlider(_ slider: DaySlider, didReachCurrentDay day: Int) {}
}

// MARK: - P8 folding card, P9 magnifier search

extension WalletAccountView: UITextFieldDelegate {
  /// Every iPhone folds the card, like the main account (the Duo pattern). The budget face does not.
  private var canFold: Bool { traitCollection.userInterfaceIdiom == .phone && !showingBudget }

  fileprivate func setupFolding() {
    foldPan = UIPanGestureRecognizer(target: self, action: #selector(pageDragged(_:)))
    foldPan.delegate = foldPanDelegate
    foldPan.cancelsTouchesInView = false
    addGestureRecognizer(foldPan)
    tableOffsetObservation = table.observe(\.contentOffset, options: [.new]) { [weak self] table, _ in
      DispatchQueue.main.async { self?.listDidScroll(table) }
    }
  }

  fileprivate func refreshFoldBar() {
    let summary = card.collapsedSummary
    foldBar.configure(caption: summary.caption, value: summary.value, currencyCode: currency)
  }

  func setFolded(_ folded: Bool, animated: Bool) {
    let folded = folded && canFold
    guard folded != isFolded else { return }
    isFolded = folded
    refreshFoldBar()
    if folded {
      NSLayoutConstraint.deactivate([searchTopToCard])
      NSLayoutConstraint.activate([searchTopToBar])
    } else {
      NSLayoutConstraint.deactivate([searchTopToBar])
      NSLayoutConstraint.activate([searchTopToCard])
    }
    card.isUserInteractionEnabled = !folded
    card.accessibilityElementsHidden = folded
    foldBar.accessibilityElementsHidden = !folded
    let changes = {
      self.foldBar.alpha = folded ? 1 : 0
      self.card.alpha = folded ? 0 : 1
      self.layoutIfNeeded()
    }
    guard animated, window != nil else { return UIView.performWithoutAnimation(changes) }
    UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                   animations: changes)
  }

  private func listDidScroll(_ table: UITableView) {
    guard canFold, !table.isHidden else { return }
    let y = table.contentOffset.y + table.adjustedContentInset.top
    // Only a finger (or its fling) moves the card, not the fold's own layout change.
    guard table.isTracking || table.isDecelerating else {
      reopenedAtTopThisScroll = false
      return
    }
    // P9: an empty search closes when the list scrolls.
    if isSearchOpen, table.isTracking, (searchInput.textField.text ?? "").isEmpty {
      closeSearch(animated: true)
    }
    if !isFolded, y > 24, !reopenedAtTopThisScroll {
      setFolded(true, animated: true)
    } else if isFolded, y <= 0, !isSearchOpen {
      // Back at the top the card opens. The fling stops there, so it cannot fold the card again.
      reopenedAtTopThisScroll = true
      table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
      setFolded(false, animated: true)
    }
  }

  /// A drag up anywhere on the page folds the card; a drag down opens it when the list is at its top.
  @objc private func pageDragged(_ pan: UIPanGestureRecognizer) {
    guard canFold, pan.state == .changed || pan.state == .ended else { return }
    let move = pan.translation(in: self)
    guard abs(move.y) > 40, abs(move.y) > abs(move.x) * 1.5 else { return }
    if move.y < 0, !isFolded {
      setFolded(true, animated: true)
    } else if move.y > 0, isFolded, !isSearchOpen {
      let atTop = table.contentOffset.y + table.adjustedContentInset.top <= 0
      if atTop || foldBar.frame.contains(pan.location(in: self)) { setFolded(false, animated: true) }
    }
  }

  @objc private func foldBarTapped() {
    if isSearchOpen { closeSearch(animated: true) }
    table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
    setFolded(false, animated: true)
  }

  @objc private func searchTapped() {
    isSearchOpen ? closeSearch(animated: true) : openSearch()
  }

  @objc private func cancelSearchTapped() { closeSearch(animated: true) }

  /// The field opens above the list header with the keyboard. The card folds, so the field and the
  /// list sit near the top and the results stay above the keyboard.
  private func openSearch() {
    guard !isSearchOpen else { return }
    isSearchOpen = true
    searchButton.tintColor = Colors.mainMagenta
    searchRow.isHidden = false
    setFolded(true, animated: true)
    searchRowHeight.constant = Metrics.inputHeight + Metrics.spacing3
    UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
      self.layoutIfNeeded()
    }
    searchInput.textField.becomeFirstResponder()
  }

  func closeSearch(animated: Bool) {
    guard isSearchOpen else { return }
    isSearchOpen = false
    searchButton.tintColor = Colors.gray600
    let hadText = !(searchInput.textField.text ?? "").isEmpty
    searchInput.textField.text = nil
    searchInput.textField.resignFirstResponder()
    searchRowHeight.constant = 0
    if hadText { reloadList() }
    let atTop = table.contentOffset.y + table.adjustedContentInset.top <= 0
    let changes = { self.layoutIfNeeded() }
    let done: (Bool) -> Void = { _ in if !self.isSearchOpen { self.searchRow.isHidden = true } }
    if animated, window != nil {
      UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                     animations: changes, completion: done)
    } else {
      changes(); done(true)
    }
    if atTop { setFolded(false, animated: animated) }
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    textField.resignFirstResponder()
    return true
  }

  /// The list ends above the keyboard, so the filtered rows stay in view.
  fileprivate func keyboardChanged(_ note: Notification, hiding: Bool = false) {
    let base = menuRoom
    var inset = base
    if !hiding, searchInput.textField.isFirstResponder,
       let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
       let window {
      let keyboardTop = window.convert(frame, from: nil).minY
      let tableBottom = table.convert(table.bounds, to: window).maxY
      inset = max(base, tableBottom - keyboardTop + Metrics.spacing2)
    }
    table.contentInset.bottom = inset
    table.verticalScrollIndicatorInsets.bottom = inset
  }
}

extension WalletAccountView: AllocationTagStripViewDelegate {
  func didSelectTag(_ tagId: String?) { selectTag(tagId) }
  func didTapCreateTag() { (host as? DashboardViewController)?.flowDelegate?.presentCreateAllocationTag() }
}
