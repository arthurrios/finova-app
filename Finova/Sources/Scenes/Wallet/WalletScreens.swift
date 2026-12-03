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
