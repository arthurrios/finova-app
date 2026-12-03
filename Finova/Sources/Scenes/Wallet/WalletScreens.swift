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

  /// The dashboard of one wallet currency (all its wallets together), switched to from the account
  /// switcher. It replaces the dashboard's place under the Início tab, with a fade, like a switch.
  static func showCurrencyDashboard(_ currency: String, from vc: UIViewController) {
    guard let nav = vc.navigationController else { return }
    let target = WalletDashboardViewController(currency: currency)
    (nav as? AppNavigationController)?.markTabRoot(target, index: 0)
    let fade = CATransition()
    fade.type = .fade
    fade.duration = 0.2
    nav.view.layer.add(fade, forKey: kCATransition)
    var stack = nav.viewControllers
    if stack.last is WalletDashboardViewController { stack.removeLast() }
    nav.setViewControllers(stack + [target], animated: false)
  }

  /// Back to the main dashboard from a wallet dashboard (the switcher's first segment).
  static func showMainDashboard(from vc: UIViewController) {
    guard let nav = vc.navigationController,
          let dashboard = nav.viewControllers.last(where: { $0 is DashboardViewController }) else { return }
    let fade = CATransition()
    fade.type = .fade
    fade.duration = 0.2
    nav.view.layer.add(fade, forKey: kCATransition)
    nav.popToViewController(dashboard, animated: false)
  }

  static func showWallets(from vc: UIViewController) {
    push(WalletsListViewController(), from: vc)
  }

  static func showEntry(_ uuid: String, from vc: UIViewController) {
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

  override func reload() {
    titleLabel.text = "wallet.balances.title".localized
    titleLabel.applyStyle()
    subtitleLabel.text = "wallet.balances.subtitle".localized
    clear()

    let main = TransactionLedgerService().balanceAsOf()
    var rows: [UIView] = [WalletViews.row(
      icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: service.mainCurrency)),
      title: "wallet.balances.main".localized,
      subtitle: "wallet.balances.mainSubtitle".localized(service.mainCurrency),
      amount: WalletText.main(main))]
    var totalMinor = main
    var rateNote: String?
    var missingRate = false
    for group in service.balancesByCurrency() {
      let several = group.wallets.count > 1
      rows.append(WalletViews.row(
        icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: group.currency)),
        title: several ? "wallet.balances.currencyGroup".localized(group.currency) : group.wallets[0].name,
        subtitle: several
          ? "wallet.balances.walletCount".localized(group.currency, group.wallets.count)
          : group.currency,
        amount: WalletText.money(group.totalMinor, group.currency),
        chevron: !several,
        action: several ? nil : { [weak self] in
          guard let self else { return }
          WalletNavigator.showWallet(group.wallets[0].uuid, from: self)
        }))
      if several {
        for w in group.wallets {
          rows.append(WalletViews.row(
            icon: nil, title: "    " + w.name, subtitle: nil,
            amount: WalletText.money(service.balance(walletUuid: w.uuid), w.currency),
            chevron: true, background: Colors.gray200,
            action: { [weak self] in
              guard let self else { return }
              WalletNavigator.showWallet(w.uuid, from: self)
            }))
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
      } else {
        views.append(WalletViews.big("≈ " + WalletText.main(totalMinor)))
        if let rateNote { views.append(WalletViews.label(rateNote, Fonts.textXS, Colors.gray500, lines: 0)) }
      }
      views.append(WalletViews.label("wallet.balances.estimateNote".localized, Fonts.textXS, Colors.gray500, lines: 0))
      stack.addArrangedSubview(WalletViews.card(views))
    } else {
      stack.addArrangedSubview(WalletViews.card([
        WalletViews.label("wallet.balances.emptyTitle".localized, Fonts.textSMBold),
        WalletViews.label("wallet.balances.emptyBody".localized, Fonts.textSM, Colors.gray500, lines: 0),
      ]))
    }
    stack.addArrangedSubview(WalletViews.ghostButton(
      "wallet.balances.newWallet".localized, target: self, action: #selector(newWallet)))
  }

  @objc private func newWallet() {
    WalletNavigator.present(WalletEditFormViewController(wallet: nil), from: self)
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
    let balance = service.balance(walletUuid: walletUuid)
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
      amount: WalletText.money(service.balance(walletUuid: w.uuid), w.currency),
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

// MARK: - Wallet dashboard (the main dashboard's layout, in a wallet currency)

/// The dark month card, laid out like the dashboard's `MonthBudgetCard`: month / year, the balance,
/// then "Usado" and "Limite" over the magenta progress bar. Same tokens; wallet currency.
final class WalletMonthCard: UIView {
  private let gradient = Colors.gradientBlack
  private let monthLabel = UILabel()
  private let yearLabel = UILabel()
  private let balanceCaption = UILabel()
  private let balanceLabel = UILabel()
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
    let header = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [monthLabel, yearLabel, UIView()])
    header.alignment = .firstBaseline
    let separator = UIView()
    separator.backgroundColor = Colors.gray600
    separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
    balanceCaption.font = Fonts.textSM.font
    balanceCaption.textColor = Colors.gray400
    balanceLabel.font = Fonts.titleLG.font
    balanceLabel.textColor = Colors.gray100
    balanceLabel.adjustsFontSizeToFitWidth = true
    balanceLabel.minimumScaleFactor = 0.6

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

    let main = UIStackView(axis: .vertical, spacing: Metrics.spacing3, arrangedSubviews: [
      header, separator, balanceCaption, balanceLabel, usedLimit,
    ])
    main.setCustomSpacing(Metrics.spacing4, after: header)
    main.setCustomSpacing(Metrics.spacing2, after: balanceCaption)
    main.setCustomSpacing(Metrics.spacing5, after: balanceLabel)
    main.translatesAutoresizingMaskIntoConstraints = false
    addSubview(main)
    addSubview(progress)
    NSLayoutConstraint.activate([
      main.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing6),
      main.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing6),
      main.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing6),
      main.bottomAnchor.constraint(equalTo: progress.topAnchor, constant: -Metrics.spacing6),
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
    limitValue.text = limit.map { hidden ? ValueMask.placeholder : WalletText.money($0, currency) } ?? "∞"
    let fraction = (limit ?? 0) > 0 ? min(1, Float(used) / Float(limit!)) : 0
    progress.progressTintColor = (limit ?? 0) > 0 && used > limit! ? Colors.mainRed : Colors.mainMagenta
    progress.progress = fraction
  }
}

/// A wallet currency's dashboard: the same layout as the main one (switcher, month selector, dark
/// month card, search, the same transaction rows), with the wallet's money.
final class WalletDashboardViewController: UIViewController, MonthSelectorDelegate, UITableViewDataSource,
  UITableViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout
{
  private let service = WalletService.shared
  private let currency: String
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private let switcher = AccountSwitcher(compact: true)
  private let headerTitle = UILabel()
  private let headerSubtitle = UILabel()
  private let monthSelector = MonthSelectorView()
  private let card = WalletMonthCard()
  private let searchInput = Input(
    type: .normal, placeholder: "transactions.search.placeholder".localized,
    icon: UIImage(named: "search")?.withRenderingMode(.alwaysTemplate), iconPosition: .left)
  private let listHeader = CardHeader(headerTitle: "wallet.screen.entries".localized, itemsQuantity: "0")
  private let table = UITableView(frame: .zero, style: .plain)
  private var tableHeight: NSLayoutConstraint!
  private let emptyLabel = WalletViews.label("wallet.screen.noEntries".localized, Fonts.textSM, Colors.gray500, lines: 0)
  private var months: [Int] = []
  private var monthIndex = 0
  private var rows: [WalletEntry] = []
  private var observer: NSObjectProtocol?
  private static let rowHeight: CGFloat = 67

  init(currency: String) {
    self.currency = currency
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { observer.map(NotificationCenter.default.removeObserver) }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Colors.gray100
    navigationController?.setNavigationBarHidden(true, animated: false)

    // Header like the dashboard's: a title on the left, the account switcher at the same place
    // (left of where the dashboard has its bell), on the same gray100 band.
    let header = UIView()
    header.backgroundColor = Colors.gray100
    header.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header)
    headerTitle.fontStyle = Fonts.titleSM
    headerTitle.textColor = Colors.gray700
    headerSubtitle.font = Fonts.textSM.font
    headerSubtitle.textColor = Colors.gray500
    let titles = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: [headerTitle, headerSubtitle])
    let headerRow = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [titles, switcher])
    headerRow.alignment = .center
    headerRow.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(headerRow)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      headerRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing3),
      headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Metrics.spacing5),
      // The dashboard's bell sits here; the switcher keeps the same distance from the edge.
      headerRow.trailingAnchor.constraint(
        equalTo: header.trailingAnchor, constant: -(Metrics.spacing5 + Metrics.logoutButtonSize + Metrics.spacing3)),
      headerRow.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -Metrics.spacing6),
    ])

    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.keyboardDismissMode = .onDrag
    view.addSubview(scroll)
    stack.axis = .vertical
    stack.spacing = Metrics.spacing5
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Metrics.spacing4),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing4),
      stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing4),
      stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),
    ])

    switcher.onSelect = { [weak self] code in
      guard let self else { return }
      if let code {
        if code != self.currency { WalletNavigator.showCurrencyDashboard(code, from: self) }
      } else {
        WalletNavigator.showMainDashboard(from: self)
      }
    }
    monthSelector.delegate = self
    // Fed like the dashboard's: five months across the bar.
    monthSelector.collectionView.dataSource = self
    monthSelector.collectionView.delegate = self
    monthSelector.collectionView.register(MonthCell.self, forCellWithReuseIdentifier: MonthCell.reuseID)
    monthSelector.translatesAutoresizingMaskIntoConstraints = false
    monthSelector.heightAnchor.constraint(equalToConstant: Metrics.spacing8).isActive = true  // As on the dashboard.
    searchInput.layer.backgroundColor = Colors.gray100.cgColor
    searchInput.textField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)

    let actions = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      actionButton("wallet.screen.transfer".localized, #selector(didTapTransfer)),
      actionButton("wallet.screen.addExpense".localized, #selector(didTapExpense)),
      actionButton("wallet.screen.addIncome".localized, #selector(didTapIncome)),
    ])
    actions.distribution = .fillEqually

    card.isUserInteractionEnabled = true
    card.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapCard)))

    table.register(TransactionCell.self, forCellReuseIdentifier: TransactionCell.reuseID)
    table.dataSource = self
    table.delegate = self
    table.isScrollEnabled = false
    table.rowHeight = Self.rowHeight
    table.separatorInset = .zero
    table.backgroundColor = Colors.gray100
    tableHeight = table.heightAnchor.constraint(equalToConstant: 0)
    tableHeight.isActive = true
    listHeader.layer.cornerRadius = 0
    listHeader.layer.borderWidth = 0
    let emptyWrap = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [emptyLabel])
    emptyWrap.isLayoutMarginsRelativeArrangement = true
    emptyWrap.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing5, bottom: Metrics.spacing4, right: Metrics.spacing5)
    let list = WalletViews.card([listHeader, WalletViews.divider(), table, emptyWrap], padded: false, spacing: 0)

    // Same order as the dashboard: month selector, card, then the list area.
    for v in [monthSelector, card, actions, searchInput, list] as [UIView] { stack.addArrangedSubview(v) }
    stack.setCustomSpacing(Metrics.spacing3, after: card)

    let current = Date().monthAnchor
    months = (-12...2).map { BudgetsViewModel.monthAnchor(current, plusMonths: $0) }
    monthIndex = 12
    observer = NotificationCenter.default.addObserver(forName: .walletDataChanged, object: nil, queue: .main) {
      [weak self] _ in self?.reload()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setNavigationBarHidden(true, animated: false)
    reload()
  }

  private var monthSelectorReady = false

  /// The selector's collection view needs a window before it can select a month (the dashboard sets
  /// it up the same way, after the page is on screen).
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !monthSelectorReady else { return }
    monthSelectorReady = true
    view.layoutIfNeeded()
    monthSelector.configure(
      months: months.map { WalletViewController.monthShort($0).uppercased() }, selectedIndex: monthIndex)
  }

  private func actionButton(_ title: String, _ action: Selector) -> UIButton {
    let b = Button(variant: .outlined, label: title)
    b.titleLabel?.font = Fonts.buttonSM.font
    b.titleLabel?.adjustsFontSizeToFitWidth = true
    b.heightAnchor.constraint(equalToConstant: Metrics.spacing10).isActive = true
    b.addTarget(self, action: action, for: .touchUpInside)
    return b
  }

  private var wallets: [Wallet] { service.wallets().filter { $0.currency == currency } }
  private var month: Int { months[monthIndex] }

  private func reload() {
    guard !wallets.isEmpty else {
      WalletNavigator.showMainDashboard(from: self)
      return
    }
    switcher.refresh(selected: currency)
    headerTitle.text = "wallet.screen.subtitle".localized(currency).uppercased()
    headerTitle.applyStyle()
    headerSubtitle.text = wallets.map(\.name).joined(separator: " · ")

    // The balance at the end of the month (today for the current month), like the dashboard card.
    let current = Date().monthAnchor
    let asOf: Date
    let caption: String
    if month == current {
      asOf = Date()
      caption = "wallet.card.balanceToday".localized(Calendar.current.component(.day, from: Date()))
    } else {
      let start = Date.fromMonthAnchor(BudgetsViewModel.monthAnchor(month, plusMonths: 1))
      asOf = start.addingTimeInterval(-1)
      caption = "wallet.card.balanceEnd".localized
    }
    let balance = wallets.reduce(0) { $0 + service.balance(walletUuid: $1.uuid, asOf: asOf) }
    card.configure(
      month: month, balanceCaption: caption, balance: balance,
      used: service.usedTotal(currency: currency, month: month),
      limit: service.budgetAmount(currency: currency, month: month), currency: currency)

    let query = (searchInput.textField.text ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    rows = service.entries(currency: currency)
      .filter { $0.monthAnchor == month }
      .filter { query.isEmpty || title(of: $0).lowercased().contains(query) }
      .sorted { ($0.date, $0.uuid) > ($1.date, $1.uuid) }
    listHeader.configure(headerTitle: "wallet.screen.entries".localized, itemsQuantity: String(rows.count))
    tableHeight.constant = CGFloat(rows.count) * Self.rowHeight
    emptyLabel.superview?.isHidden = !rows.isEmpty
    table.reloadData()
  }

  private func title(of e: WalletEntry) -> String {
    switch e.kind {
    case .transferIn: return "wallet.entry.fromMain".localized
    case .transferOut: return "wallet.entry.toMain".localized
    case .adjustment: return "wallet.entry.adjustment".localized
    case .income, .expense:
      return e.title?.isEmpty == false ? e.title! : (WalletText.categoryName(e.category) ?? "")
    }
  }

  // MARK: Table

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: TransactionCell.reuseID, for: indexPath) as! TransactionCell
    let e = rows[indexPath.row]
    let incoming = e.signedAmount >= 0
    let category: TransactionCategory = e.transferUuid != nil
      ? .transfer
      : (TransactionCategory.allCases.first { $0.key == e.category } ?? (incoming ? .salary : .miscellaneous))
    cell.configure(with: TransactionCellConfiguration(
      category: category, title: title(of: e), date: Date(timeIntervalSince1970: TimeInterval(e.date)),
      value: abs(e.signedAmount), transactionType: incoming ? .income : .expense, transactionMode: .normal,
      installmentNumber: nil, totalInstallments: nil, isCreditCardStatement: false,
      statementTransactionCount: nil, creditCardId: nil, showsFullDate: false, currencyCode: currency))
    cell.onDelete = { [weak self] completion in self?.confirmDelete(e, completion: completion) }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    WalletNavigator.showEntry(rows[indexPath.row].uuid, from: self)
  }

  private func confirmDelete(_ e: WalletEntry, completion: @escaping (Bool) -> Void) {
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
    present(alert, animated: true)
  }

  // MARK: Month selector

  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
    monthSelector.months.count
  }

  func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
    guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MonthCell.reuseID, for: indexPath)
      as? MonthCell else { return UICollectionViewCell() }
    cell.configure(title: monthSelector.months[indexPath.item])
    return cell
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    select(indexPath.item)
  }

  func collectionView(
    _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
    sizeForItemAt indexPath: IndexPath
  ) -> CGSize {
    let spacing = (collectionViewLayout as? UICollectionViewFlowLayout)?.minimumInteritemSpacing ?? 0
    return CGSize(width: (collectionView.bounds.width - spacing * 4) / 5, height: collectionView.bounds.height)
  }

  func didTapPrev() { select(monthIndex - 1) }
  func didTapNext() { select(monthIndex + 1) }
  func didSelectMonth(at index: Int) { select(index) }

  private func select(_ index: Int) {
    guard months.indices.contains(index) else { return }
    monthIndex = index
    reload()
    if monthSelectorReady { monthSelector.scrollToMonth(at: index, animated: true) }
  }

  // MARK: Actions

  /// The wallet to act on: the only one, or a choice when there are several of this currency.
  private func pickWallet(_ then: @escaping (Wallet) -> Void) {
    let list = wallets
    if list.count == 1 { return then(list[0]) }
    let sheet = UIAlertController(title: "wallet.transfer.pickWallet".localized, message: nil, preferredStyle: .actionSheet)
    for w in list {
      sheet.addAction(UIAlertAction(title: w.name, style: .default) { _ in then(w) })
    }
    sheet.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    sheet.popoverPresentationController?.sourceView = view
    present(sheet, animated: true)
  }

  @objc private func didTapTransfer() {
    pickWallet { [weak self] w in
      guard let self else { return }
      WalletNavigator.present(TransferFormViewController(from: .main, to: .wallet(w.uuid)), from: self)
    }
  }

  @objc private func didTapExpense() {
    pickWallet { [weak self] w in
      guard let self else { return }
      WalletNavigator.present(WalletEntryFormViewController(walletUuid: w.uuid, kind: .expense), from: self)
    }
  }

  @objc private func didTapIncome() {
    pickWallet { [weak self] w in
      guard let self else { return }
      WalletNavigator.present(WalletEntryFormViewController(walletUuid: w.uuid, kind: .income), from: self)
    }
  }

  @objc private func didTapCard() { WalletNavigator.showBudget(currency: currency, from: self) }

  @objc private func searchChanged() { reload() }
}
