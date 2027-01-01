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
    dashboard.didSelectAccount(walletUuid, animated: false)
  }

  static func showWallets(from vc: UIViewController) {
    push(WalletsListViewController(), from: vc)
  }

  static func showEntry(_ uuid: String, from vc: UIViewController) {
    // A purchase, statement or payment of a wallet's card is a row of the main ledger: its own screen.
    if uuid.hasPrefix(WalletCardRow.uuidPrefix) {
      let row = WalletService.shared.cards.row(entryUuid: uuid)
      if let row, let dashboard = dashboard(from: vc) { dashboard.allWalletsOpenMain(row.transaction) }
      return
    }
    // A part of a split income is that income: open it, never a transfer screen.
    if let income = WalletService.shared.entry(uuid: uuid)?.splitOfTransactionId {
      NotificationCenter.default.post(name: .openTransactionDetails, object: nil, userInfo: ["transactionId": income])
      return
    }
    // An income or expense made in the wallet: the main account's Transaction Details screen, in
    // the wallet's currency. Transfers and adjustments keep their own screen (two legs, costs).
    if let entry = WalletService.shared.entry(uuid: uuid), let wallet = WalletService.shared.wallet(uuid: entry.walletUuid),
       let transaction = WalletLedger.transaction(entry) {
      push(transactionDetails(transaction, plan: BudgetKey.wallet(wallet.uuid)), from: vc)
      return
    }
    push(WalletEntryDetailsViewController(entryUuid: uuid), from: vc)
  }

  static func dashboard(from vc: UIViewController) -> DashboardViewController? {
    let nav = vc.navigationController ?? (vc as? UINavigationController)
    return nav?.viewControllers.last { $0 is DashboardViewController } as? DashboardViewController
  }

  /// The main Allocation Details screen on a category of a wallet plan (`WalletPlans.swift`).
  static func allocationDetails(_ viewModel: BudgetAllocationDetailsViewModel, plan: String, from vc: UIViewController) {
    let flow = WalletAllocationFlow(plan: plan)
    let screen = BudgetAllocationDetailsViewController(viewModel: viewModel)
    screen.flowDelegate = flow
    flow.screen = screen
    objc_setAssociatedObject(screen, &WalletAllocationFlow.key, flow, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    push(screen, from: vc)
  }

  /// The main Transaction Details screen on a wallet's income or expense.
  static func transactionDetails(_ transaction: Transaction, plan: String) -> UIViewController {
    let flow = WalletTransactionFlow()
    let screen = TransactionDetailsViewController(
      contentView: TransactionDetailsView(),
      viewModel: TransactionDetailsViewModel(
        transactionRepository: WalletTransactionRepository(plan: plan), transaction: transaction),
      flowDelegate: flow)
    flow.screen = screen
    objc_setAssociatedObject(screen, &WalletTransactionFlow.key, flow, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return screen
  }

  static func showBudget(plan: String, from vc: UIViewController) {
    // The main account's Budgets screen, on this plan's budgets (same look and features).
    let flow = WalletBudgetsFlow()
    let screen = BudgetsViewController(
      contentView: BudgetsView(), viewModel: {
        let store = WalletBudgetsStore(currency: plan)
        return BudgetsViewModel(budgetRepo: store, followIncome: store)
      }(), flowDelegate: flow)
    flow.screen = screen
    objc_setAssociatedObject(screen, &WalletBudgetsFlow.key, flow, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    push(screen, from: vc)
  }

  /// The plan a change in a wallet's own view is for. A budget it shares with other wallets is asked
  /// about first: only this wallet, or all of them.
  static func choosePlan(
    of walletUuid: String, month: Int, from vc: UIViewController, _ run: @escaping (String) -> Void
  ) {
    let service = WalletService.shared
    guard let wallet = service.wallet(uuid: walletUuid) else { return }
    let key = service.planKey(for: wallet, month: month)
    guard key != BudgetKey.wallet(walletUuid), service.isShared(key, month: month) else { return run(key) }
    AccountChoice.show("allWallets.choose.budget".localized, [
      (name: "allWallets.only".localized(wallet.name), run: { run(BudgetKey.wallet(walletUuid)) }),
      (name: service.planName(key, month: month), run: { run(key) }),
    ], from: vc)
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

/// Back, edit and delete for the main Transaction Details screen on a wallet's income or expense.
/// Kept alive by the screen it serves.
final class WalletTransactionFlow: TransactionDetailsFlowDelegate, AddTransactionModalFlowDelegate {
  static var key: UInt8 = 0
  weak var screen: UIViewController?

  func dismissTransactionDetails() { pop() }
  func didDeleteTransaction() { pop() }

  /// The main add/edit sheet, locked to the wallet and changing this entry.
  func editTransaction(_ transaction: Transaction) {
    guard let screen, let id = transaction.id, let uuid = WalletLedger.entryUuid(forId: id),
          let entry = WalletService.shared.entry(uuid: uuid) else { return }
    let sheet = AddTransactionModalViewController.forEdit(transaction: transaction, flowDelegate: self)
    SaveFeedbackFlowDelegate.install(on: sheet)
    sheet.contentView.lockToWallet(walletUuid: entry.walletUuid, editingEntryUuid: uuid)
    sheet.modalPresentationStyle = .overCurrentContext
    sheet.modalTransitionStyle = .crossDissolve
    (screen.navigationController ?? screen).present(sheet, animated: false) { sheet.animateShow() }
  }

  // A wallet entry has no installments, cards or splits of its own.
  func payInstallmentsEarly(for transaction: Transaction) {}
  func didCancelInstallmentPurchase(refundId: Int) {}
  func didAddTransaction() {}
  func didUpdateTransaction() {}

  private func pop() {
    guard let screen, let nav = screen.navigationController else { return }
    if nav.topViewController === screen { nav.popViewController(animated: true) }
  }
}

/// Back, transactions, edit, create and delete for the main Allocation Details screen on a wallet
/// currency's category. Kept alive by the screen it serves.
final class WalletAllocationFlow: BudgetAllocationDetailsFlowDelegate, AddAllocationModalFlowDelegate {
  static var key: UInt8 = 0
  weak var screen: BudgetAllocationDetailsViewController?
  let plan: String

  init(plan: String) { self.plan = plan }

  func dismissAllocationDetails() { pop() }
  func didDeleteAllocation() { pop() }
  func didUpdateAllocation() { screen?.refreshAfterEdit() }

  func navigateToTransactionDetails(transaction: Transaction) {
    guard let screen else { return }
    // A card purchase is a row of the main ledger.
    if let uuid = transaction.id.flatMap(WalletLedger.entryUuid) { WalletNavigator.showEntry(uuid, from: screen) }
    else { WalletNavigator.dashboard(from: screen)?.allWalletsOpenMain(transaction) }
  }

  func editAllocation(_ allocation: BudgetAllocation) {
    present(AddAllocationModalViewController(
      monthAnchor: allocation.monthDate, allocationToEdit: allocation, walletCurrency: plan))
  }

  func createAllocation(forCategory category: TransactionCategory, monthAnchor: Int) {
    present(AddAllocationModalViewController(
      monthAnchor: monthAnchor, preselectedCategory: category, walletCurrency: plan))
  }

  /// Budget history reads the main ledger only; the screen hides its entry point for a wallet.
  func navigateToBudgetHistory(category: TransactionCategory, monthAnchor: Int, ledgerScope: LedgerScope) {}

  func dismissAllocationModal() { screen?.presentedViewController?.dismiss(animated: true) }

  func didSaveAllocation() {
    guard let screen else { return }
    screen.presentedViewController?.dismiss(animated: true)
    // A plan made for a category with no plan: this screen showed "no plan", so go back to the
    // card, which now lists it (as the main account does).
    if screen.isUnallocatedMode { pop() } else { screen.refreshAfterEdit() }
  }

  private func present(_ sheet: AddAllocationModalViewController) {
    guard let screen else { return }
    sheet.flowDelegate = self
    sheet.modalPresentationStyle = .overCurrentContext
    sheet.modalTransitionStyle = .crossDissolve
    screen.present(sheet, animated: true)
  }

  private func pop() {
    guard let screen, let nav = screen.navigationController else { return }
    if nav.topViewController === screen { nav.popViewController(animated: true) }
  }
}

/// Back and Tags for a wallet's Budgets screen. Kept alive by the screen it serves.
final class WalletBudgetsFlow: BudgetsFlowDelegate {
  static var key: UInt8 = 0
  weak var screen: UIViewController?

  func navBackToDashboard() {
    guard let screen else { return }
    if let nav = screen.navigationController, nav.viewControllers.first !== screen {
      nav.popViewController(animated: true)
    } else {
      screen.dismiss(animated: true)
    }
  }

  /// Tags belong to categories, so they are the same for every currency: open the main Tags screen.
  func navigateToAllocationTags() {
    let dashboard = screen?.navigationController?.viewControllers.compactMap { $0 as? DashboardViewController }.first
    dashboard?.flowDelegate?.navigateToAllocationTags()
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
  /// The total card. Kept across reloads, so its number rolls from the old total to the new one.
  private var totalCard: BalancesTotalCard?
  /// The month the "Income this month" card shows. The current month each time the screen opens.
  private var incomeMonth = Date().monthAnchor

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

  /// The letter under a bar: the month's first letter ("M" for March), and "Today"'s for today.
  static func barTitle(months: Int, now: Date = Date(), calendar: Calendar = .current) -> String {
    guard months > 0 else { return String("wallet.balances.asOfToday".localized.prefix(1)).uppercased() }
    let f = DateFormatter()
    f.locale = Locale.current
    f.calendar = calendar
    f.dateFormat = "MMMMM"
    return f.string(from: readDate(projectionMonths: months, now: now, calendar: calendar)).uppercased()
  }

  private func makeTotalCard() -> BalancesTotalCard {
    if let totalCard { return totalCard }
    let card = BalancesTotalCard(
      caption: "wallet.balances.totalTitle".localized, noRateText: "wallet.balances.noRate".localized,
      shortNote: "wallet.balances.estimateShort".localized,
      maxMonths: Self.maxAheadMonths,
      monthTitle: { Self.aheadTitle(months: $0) }, barTitle: { Self.barTitle(months: $0) })
    // On release the rows above follow too.
    card.onSelect = { [weak self] months in
      guard let self, months != self.aheadMonths else { return }
      self.aheadMonths = months
      self.reload()
    }
    card.onToday = { [weak self] in
      self?.aheadMonths = 0
      self?.reload()
    }
    totalCard = card
    return card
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
      title: service.mainAccountName,
      subtitle: service.mainCurrency,
      amount: WalletText.shown(WalletText.main(main)), chevron: true, action: open(nil))]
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
        amount: WalletText.shown(WalletText.money(group.totalMinor, group.currency)), chevron: true,
        action: open(group.wallets[0].uuid)))
      if several {
        for w in group.wallets {
          rows.append(WalletViews.row(
            icon: nil, title: "    " + w.name, subtitle: nil,
            amount: WalletText.shown(WalletText.money(service.balance(walletUuid: w.uuid, asOf: asOf), w.currency)),
            chevron: true, background: Colors.gray200, action: open(w.uuid)))
        }
      }
      if group.currency == service.mainCurrency {
        // A wallet in the main currency adds 1 = 1: no rate line.
      } else if let quote = ForeignCurrencyService.shared.cachedLatest(for: group.currency) {
        let line = ForeignCurrencyService.rateText(
          rateMicros: quote.rateMicros, currency: group.currency, appCurrency: service.mainCurrency)
          + " · " + ForeignCurrencyService.sourceText(quote)
        rateNote = rateNote.map { $0 + "\n" + line } ?? line
      } else {
        missingRate = true
        Task { await ForeignCurrencyService.shared.latest(for: group.currency) }
      }
    }
    let list = WalletViews.listCard(title: "wallet.balances.byCurrency".localized, count: nil, rows: rows)
    list.accessibilityIdentifier = CoachMarkTarget.walletsList.rawValue
    stack.addArrangedSubview(list)
    if service.canNameMainAccount {
      let rename = UIButton(type: .system)
      rename.setTitle("allWallets.rename.action".localized, for: .normal)
      rename.setTitleColor(Colors.accentText, for: .normal)
      rename.titleLabel?.font = Fonts.textSMBold.font
      rename.contentHorizontalAlignment = .leading
      rename.addTarget(self, action: #selector(renameMainAccount), for: .touchUpInside)
      rename.accessibilityIdentifier = CoachMarkTarget.walletsRename.rawValue
      stack.addArrangedSubview(rename)
    }
    let transferButton = WalletViews.ghostButton(
      "wallet.screen.transfer".localized, target: self, action: #selector(transfer))
    transferButton.accessibilityIdentifier = CoachMarkTarget.walletsTransfer.rawValue
    let newButton = WalletViews.ghostButton(
      "wallet.balances.newWallet".localized, target: self, action: #selector(newWallet))
    newButton.accessibilityIdentifier = CoachMarkTarget.walletsNew.rawValue

    if service.hasWallets {
      // Today and the end of each month ahead, for the line and the rolling number.
      let totals: [Int]? = missingRate ? nil : {
        let all = (0...Self.maxAheadMonths).map {
          totalInMain(asOf: Self.readDate(projectionMonths: $0 == 0 ? nil : $0))
        }
        return all.contains(where: { $0 == nil }) ? nil : all.compactMap { $0 }
      }()
      let card = makeTotalCard()
      card.update(
        totals: totals, months: aheadMonths,
        notes: [rateNote, "wallet.balances.estimateNote".localized].compactMap { $0 },
        isValuesHidden: ValueMask.isActive)
      card.accessibilityIdentifier = CoachMarkTarget.walletsTotal.rawValue
      stack.addArrangedSubview(card)
      let income = makeIncomeCard()
      income.accessibilityIdentifier = CoachMarkTarget.walletsIncome.rawValue
      stack.addArrangedSubview(income)
      let buttons = UIStackView(
        axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [transferButton, newButton])
      buttons.distribution = .fillEqually
      stack.addArrangedSubview(buttons)
    } else {
      stack.addArrangedSubview(WalletViews.card([
        WalletViews.label("wallet.balances.emptyTitle".localized, Fonts.textSMBold),
        WalletViews.label("wallet.balances.emptyBody".localized, Fonts.textSM, Colors.gray500, lines: 0),
      ]))
      if FamilyMoneyService.current?.groups.isEmpty == false {
        // In a group there is always somewhere to move money to.
        let buttons = UIStackView(
          axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [transferButton, newButton])
        buttons.distribution = .fillEqually
        stack.addArrangedSubview(buttons)
      } else {
        stack.addArrangedSubview(newButton)
      }
    }
    // People of the group who share their own money with the owner. Never in the total above.
    if let linked = FamilyLinkedAccounts.card(
      open: { [weak self] in self?.navigationController?.pushViewController($0, animated: true) },
      total: { [weak self] in
        let today = Self.readDate(projectionMonths: nil)
        return self?.totalInMain(asOf: today) ?? TransactionLedgerService().balanceAsOf(today)
      }) {
      linked.accessibilityIdentifier = CoachMarkTarget.walletsLinked.rawValue
      stack.addArrangedSubview(linked)
    }
  }

  /// The bank the main account is, for someone with one wallet per bank.
  @objc private func renameMainAccount() {
    let alert = UIAlertController(
      title: "allWallets.rename.title".localized, message: "allWallets.rename.body".localized, preferredStyle: .alert)
    alert.addTextField { [service] field in
      field.text = service.customMainAccountName
      field.placeholder = "wallet.balances.main".localized
      field.autocapitalizationType = .words
      field.clearButtonMode = .whileEditing
    }
    alert.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    alert.addAction(UIAlertAction(title: "wallet.save".localized, style: .default) { [weak self, weak alert] _ in
      self?.service.setMainAccountName(alert?.textFields?.first?.text ?? "")
      self?.reload()
    })
    present(alert, animated: true)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    for name in [Notification.Name.familyGroupsChanged, .transactionDataChanged] {
      NotificationCenter.default.addObserver(self, selector: #selector(familyMoneyChanged), name: name, object: nil)
    }
  }

  @objc private func familyMoneyChanged() {
    // The notice can come from a background thread.
    DispatchQueue.main.async { [weak self] in
      guard let self, ActiveSpace.shared.groupId != nil, self.viewIfLoaded?.window != nil else { return }
      self.reload()
    }
  }

  /// "December 2026" in the phone's language.
  static func incomeMonthTitle(_ anchor: Int) -> String {
    let f = DateFormatter()
    f.locale = Locale.current
    f.setLocalizedDateFormatFromTemplate("MMMMyyyy")
    let text = f.string(from: Date.fromMonthAnchor(anchor))
    return text.prefix(1).uppercased() + text.dropFirst()
  }

  /// Every account's income in `incomeMonth`: one total in the main currency and one row per
  /// account in its own currency (the converted value under it).
  private func makeIncomeCard() -> UIView {
    let summary = service.monthIncome(month: incomeMonth)
    let main = service.mainCurrency

    func arrow(_ symbol: String, _ label: String, _ action: Selector) -> UIButton {
      let b = UIButton(type: .system)
      b.setImage(UIImage(systemName: symbol), for: .normal)
      b.tintColor = Colors.gray700
      b.accessibilityLabel = label
      b.addTarget(self, action: action, for: .touchUpInside)
      b.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        b.widthAnchor.constraint(equalToConstant: Metrics.buttonHeight),
        b.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
      ])
      return b
    }
    let monthLabel = WalletViews.label(Self.incomeMonthTitle(incomeMonth), Fonts.textSMBold)
    monthLabel.textAlignment = .center
    monthLabel.accessibilityTraits = .header
    let monthRow = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      arrow("chevron.left", "wallet.income.previous".localized, #selector(previousIncomeMonth)),
      monthLabel,
      arrow("chevron.right", "wallet.income.next".localized, #selector(nextIncomeMonth)),
    ])
    monthRow.alignment = .center

    let totalText = (summary.isEstimate ? "≈ " : "") + WalletText.money(summary.totalMainMinor, main)
    var top: [UIView] = [
      WalletViews.caption("wallet.income.title".localized.uppercased()),
      monthRow,
      WalletViews.big(totalText),
      WalletViews.label("wallet.income.total".localized(main), Fonts.textXS, Colors.gray500, lines: 0),
    ]
    top[2].accessibilityLabel = totalText

    var rows: [UIView] = []
    for row in summary.rows {
      let own = WalletText.money(row.ownMinor, row.currency)
      var subtitle = row.currency
      if !row.isMain {
        if let value = row.mainMinor {
          subtitle += " · " + (row.isEstimate ? "≈ " : "") + WalletText.money(value, main)
        } else {
          subtitle += " · " + "wallet.income.noRateShort".localized
        }
      }
      let r = WalletViews.row(
        icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: row.currency)),
        title: row.name ?? service.mainAccountName, subtitle: subtitle,
        amount: own, amountColor: row.ownMinor > 0 ? Colors.mainGreen : Colors.gray700)
      r.isAccessibilityElement = true
      r.accessibilityLabel = [row.name ?? service.mainAccountName, own, subtitle].joined(separator: ", ")
      rows.append(r)
    }

    var notes: [String] = []
    if !summary.missingRateCurrencies.isEmpty {
      notes.append("wallet.income.missingRate".localized(summary.missingRateCurrencies.joined(separator: ", ")))
      Task { [weak self] in
        for code in summary.missingRateCurrencies { await ForeignCurrencyService.shared.latest(for: code) }
        await MainActor.run { if self?.view.window != nil { self?.reload() } }
      }
    }
    if summary.isEstimate { notes.append("wallet.income.estimateNote".localized) }
    notes.append("wallet.income.transfersNote".localized)
    let noteViews = notes.map { WalletViews.label($0, Fonts.textXS, Colors.gray500, lines: 0) }

    let topCard = UIStackView(axis: .vertical, spacing: Metrics.spacing2, arrangedSubviews: top)
    topCard.isLayoutMarginsRelativeArrangement = true
    topCard.layoutMargins = UIEdgeInsets(
      top: Metrics.spacing4, left: Metrics.spacing5, bottom: Metrics.spacing2, right: Metrics.spacing5)
    let noteStack = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: noteViews)
    noteStack.isLayoutMarginsRelativeArrangement = true
    noteStack.layoutMargins = UIEdgeInsets(
      top: Metrics.spacing3, left: Metrics.spacing5, bottom: Metrics.spacing4, right: Metrics.spacing5)
    var views: [UIView] = [topCard]
    for r in rows {
      views.append(WalletViews.divider())
      views.append(r)
    }
    views.append(WalletViews.divider())
    views.append(noteStack)
    return WalletViews.card(views, padded: false, spacing: 0)
  }

  @objc private func previousIncomeMonth() {
    incomeMonth = Date.fromMonthAnchor(incomeMonth).monthAnchor(offsetByMonths: -1)
    reload()
  }

  @objc private func nextIncomeMonth() {
    incomeMonth = Date.fromMonthAnchor(incomeMonth).monthAnchor(offsetByMonths: 1)
    reload()
  }

  @objc private func newWallet() {
    // Family groups: only the owner makes the group's wallets.
    guard GroupLockedAction.ensure(.manageWallets, from: self) else { return }
    // Subscriptions (2.0): extra wallets are Plus only.
    let open = WalletService.shared.wallets().count
    guard Entitlements.shared.requirePlus(
      .extraWallet, allowed: Entitlements.shared.canCreateWallet(existing: open), from: self) else { return }
    WalletNavigator.present(WalletEditFormViewController(wallet: nil), from: self)
  }

  @objc private func transfer() {
    guard let first = service.wallets().first else {
      FamilyTransferViewController.present(from: self) { [weak self] in self?.reload() }
      return
    }
    WalletNavigator.present(TransferFormViewController(from: .main, to: .wallet(first.uuid)), from: self)
  }
}

// MARK: - Wallet (mockup c)

final class WalletViewController: WalletScreenViewController {
  private let service: WalletService
  private let walletUuid: String

  init(walletUuid: String, service: WalletService = .shared) {
    self.walletUuid = walletUuid
    self.service = service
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
    dark.backgroundColor = Colors.inverseSurface
    dark.layer.cornerRadius = CornerRadius.extraLarge
    dark.applyDarkCardEdge()
    dark.isLayoutMarginsRelativeArrangement = true
    dark.layoutMargins = UIEdgeInsets(top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing5, right: Metrics.spacing5)
    dark.addArrangedSubview(WalletViews.caption("wallet.screen.balance".localized, color: Colors.OnDark.secondary))
    dark.addArrangedSubview(WalletViews.big(WalletText.shown(WalletText.money(balance, wallet.currency)), color: Colors.OnDark.text))
    var note = "wallet.screen.notInMain".localized
    if wallet.currency != service.mainCurrency, let quote = ForeignCurrencyService.shared.cachedLatest(for: wallet.currency) {
      let approx = FxConversion.convert(
        fxAmount: balance, currency: wallet.currency, rateMicros: quote.rateMicros, appCurrency: service.mainCurrency)
      note = "wallet.screen.approxToday".localized(WalletText.shown(WalletText.main(approx))) + " · " + note
    }
    dark.addArrangedSubview(WalletViews.label(note, Fonts.textSM, Colors.OnDark.secondary, lines: 0))
    let transfer = actionButton("wallet.screen.transfer".localized, primary: true, action: #selector(didTapTransfer))
    let expense = actionButton("wallet.screen.addExpense".localized, primary: false, action: #selector(didTapExpense))
    let income = actionButton("wallet.screen.addIncome".localized, primary: false, action: #selector(didTapIncome))
    let buttons = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [transfer, expense, income])
    buttons.distribution = .fillProportionally
    dark.setCustomSpacing(Metrics.spacing4, after: dark.arrangedSubviews.last!)
    dark.addArrangedSubview(buttons)
    stack.addArrangedSubview(dark)

    // Budget summary of the plan this wallet follows: its own, or the one of its currency.
    let month = Date().monthAnchor
    let plan = service.planKey(for: wallet, month: month)
    let used = service.usedTotal(currency: plan, month: month)
    let budget = service.budgetAmount(currency: plan, month: month)
    let follow = service.followSettings(currency: plan)
    var budgetViews: [UIView] = [
      UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
        WalletViews.caption("wallet.budget.cardTitle".localized(wallet.currency, Self.monthShort(month))),
        WalletViews.chevron(),
      ]),
    ]
    let amounts = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, arrangedSubviews: [
      // Masked while values are hidden, like the main budget card.
      WalletViews.big(WalletText.shown(WalletText.money(used, wallet.currency))),
      WalletViews.label(budget.map { "wallet.budget.of".localized(WalletText.shown(WalletText.money($0, wallet.currency))) }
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
    let entries = service.listEntries(walletUuid: walletUuid).sorted { ($0.date, $0.uuid) > ($1.date, $1.uuid) }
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
      title = service.transferTitle(of: e)
      if service.otherSide(of: e) != .main {
        // Straight between two wallets: what the other one sent or received, when it is not the same.
        if let counter = e.counterAmountMinor, let currency = e.counterCurrency,
           counter != e.amountMinor || currency != wallet.currency {
          subtitle += " · " + (e.kind == .transferIn ? "allWallets.sent" : "allWallets.received")
            .localized(WalletText.shown(WalletText.money(counter, currency)))
        }
      } else if let counter = e.counterAmountMinor, let rate = e.rateMicros {
        let key = e.kind == .transferIn ? "wallet.entry.sentDetail" : "wallet.entry.receivedDetail"
        subtitle += " · " + key.localized(WalletText.shown(WalletText.main(counter)), WalletText.rate(rate))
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
    // Masked while values are hidden, like the main transaction list.
    let text = WalletText.shown(e.kind == .transferIn || e.kind == .transferOut
      ? (signed < 0 ? "\u{2212}" : "+") + WalletText.money(abs(signed), wallet.currency)
      : WalletText.signed(signed, wallet.currency))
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
    b.setTitleColor(primary ? Colors.textOnColor : Colors.gray100, for: .normal)
    b.backgroundColor = primary ? Colors.accentFill : Colors.gray600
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
    WalletNavigator.choosePlan(of: wallet.uuid, month: Date().monthAnchor, from: self) { [weak self] plan in
      if let self { WalletNavigator.showBudget(plan: plan, from: self) }
    }
  }

  @objc private func didTapEdit() {
    guard let wallet = service.wallet(uuid: walletUuid),
          GroupLockedAction.ensure(.manageWallets, from: self) else { return }
    WalletNavigator.present(WalletEditFormViewController(wallet: wallet), from: self)
  }
}

// MARK: - Settings → Carteiras: every wallet, archived ones apart

final class WalletsListViewController: WalletScreenViewController {
  private let service: WalletService

  init(service: WalletService = .shared) {
    self.service = service
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
      amount: WalletText.shown(WalletText.money(
        service.balance(walletUuid: w.uuid, asOf: BalancesViewController.readDate(projectionMonths: nil)), w.currency)),
      amountColor: w.isArchived ? Colors.gray500 : Colors.gray700, chevron: true,
      action: { [weak self] in
        guard let self else { return }
        WalletNavigator.showWallet(w.uuid, from: self)
      })
  }

  @objc private func newWallet() {
    // Family groups: only the owner makes the group's wallets.
    guard GroupLockedAction.ensure(.manageWallets, from: self) else { return }
    // Subscriptions (2.0): extra wallets are Plus only.
    let open = WalletService.shared.wallets().count
    guard Entitlements.shared.requirePlus(
      .extraWallet, allowed: Entitlements.shared.canCreateWallet(existing: open), from: self) else { return }
    WalletNavigator.present(WalletEditFormViewController(wallet: nil), from: self)
  }

  @objc private func showBalances() {
    WalletNavigator.showBalances(from: self)
  }
}

// MARK: - One wallet entry (details, edit, delete). A transfer shows both legs.

final class WalletEntryDetailsViewController: WalletScreenViewController {
  private let service: WalletService
  private let entryUuid: String

  init(entryUuid: String, service: WalletService = .shared) {
    self.entryUuid = entryUuid
    self.service = service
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
      // Masked while values are hidden, like Transaction Details.
      WalletViews.big(WalletText.shown(amountText), color: color),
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
      info.append(WalletViews.keyValue(
        (e.hasFinalValue ? "fx.received.title" : "wallet.details.valueThen").localized,
        WalletText.shown((e.hasFinalValue ? "" : "≈ ") + WalletText.main(counter)), bold: false))
    }
    stack.addArrangedSubview(WalletViews.card(info, spacing: Metrics.spacing3))

    // A part of a split income: "Parte de <título> (<total>)", linked to the income.
    if let incomeId = e.splitOfTransactionId, let parent = service.splitIncome(transactionId: incomeId) {
      let total = WalletText.shown(WalletText.money(parent.income.sourceMinor, parent.income.currency))
      stack.addArrangedSubview(WalletViews.card([WalletViews.row(
        icon: WalletViews.icon(UIImage(systemName: "arrow.triangle.branch")),
        title: "wallet.split.partOf".localized(parent.title, total), subtitle: nil, amount: nil, chevron: true,
        action: {
          NotificationCenter.default.post(name: .openTransactionDetails, object: nil, userInfo: ["transactionId": incomeId])
        })], padded: false))
    }

    if isTransfer, let transfer = e.transferUuid {
      // Both legs.
      let other = service.otherSide(of: e)
      let leg = other == .main ? service.mainLeg(transferUuid: transfer) : nil
      let otherCurrency = other == .main ? main : (e.counterCurrency ?? main)
      let toWallet = e.kind == .transferIn
      let mainText = WalletText.money(leg?.amount ?? e.counterAmountMinor ?? 0, otherCurrency)
      let walletText = WalletText.money(e.amountMinor, wallet.currency)
      stack.addArrangedSubview(WalletViews.listCard(
        title: "wallet.details.legs".localized, count: 2,
        rows: [
          WalletViews.row(
            icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: otherCurrency)),
            title: service.name(of: other),
            subtitle: (toWallet ? "wallet.details.legOut" : "wallet.details.legIn").localized,
            amount: WalletText.shown((toWallet ? "\u{2212}" : "+") + mainText)),
          WalletViews.row(
            icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: wallet.currency)),
            title: wallet.name,
            subtitle: (toWallet ? "wallet.details.legIn" : "wallet.details.legOut").localized,
            amount: WalletText.shown((toWallet ? "+" : "\u{2212}") + walletText)),
        ]))

      var costs: [UIView] = [WalletViews.caption("wallet.details.costs".localized)]
      let foreign = wallet.currency == main ? otherCurrency : wallet.currency
      if let rate = e.rateMicros, other == .main || foreign != main {
        costs.append(WalletViews.keyValue(
          "wallet.transfer.rateUsed".localized,
          ForeignCurrencyService.rateText(rateMicros: rate, currency: foreign, appCurrency: main)))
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
            e.feeMainMinor.map { WalletText.shown(WalletText.main($0)) } ?? "—", bold: false))
        }
        if let iof = c.iofBps, iof > 0 {
          costs.append(WalletViews.keyValue(
            "wallet.costs.iofLine".localized(AddTransactionModalView.feeDisplay(iof)),
            e.iofMainMinor.map { WalletText.shown(WalletText.main($0)) } ?? "—", bold: false))
        }
        if c.fixedFeeMinor > 0 {
          costs.append(WalletViews.keyValue(
            "wallet.costs.fixedLine".localized,
            WalletText.shown(WalletText.money(c.fixedFeeMinor, c.fixedFeeCurrency ?? wallet.currency)),
            bold: false))
        }
      }
      // Between two wallets in one currency there is no rate and no cost to show.
      if other == .main || costs.count > 1 {
        costs.append(WalletViews.label("wallet.details.costsNote".localized, Fonts.textXS, Colors.gray500, lines: 0))
        stack.addArrangedSubview(WalletViews.card(costs, spacing: Metrics.spacing3))
      }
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
    delete.dynamicBorderColor = Colors.mainRed
    delete.backgroundColor = .clear
    stack.addArrangedSubview(delete)
  }

  private func kindName(_ e: WalletEntry) -> String {
    switch e.kind {
    case .income: return "wallet.details.kindIncome".localized
    case .expense: return "wallet.details.kindExpense".localized
    case .transferIn, .transferOut: return service.transferTitle(of: e)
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
  /// The plan this wallet's budget side compares with (`WalletPlans.swift`): its own, or its currency's.
  private var plan: String {
    service.wallet(uuid: walletUuid).map { service.planKey(for: $0, month: month) } ?? currency
  }
  var isShowingBudget: Bool { showingBudget }
  var month: Int {
    willSet {
      // The old page stays on screen as a picture while the new one slides in beside it.
      if newValue != month, !isSliding { outgoingPage = snapshotPage() }
    }
    didSet {
      // A new month's list starts at its top. The old month's scroll offset was kept, so a short
      // month opened with its first rows scrolled out of sight above the header.
      if month != oldValue {
        // A search is of every month. The next month's page starts without one.
        if searchParts != nil { closeSearch(animated: false) }
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
      }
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
  weak var host: UIViewController? { didSet { if isAll { reload() } } }

  /// Several accounts added up, in place of one wallet: "All wallets", or one of the person's views.
  var isAll: Bool { walletUuid == AllWallets.accountId || BudgetKey.viewUuid(walletUuid) != nil }
  /// The person's view on screen. Nil for "All wallets" and for one wallet.
  var ownView: WalletView? { BudgetKey.viewUuid(walletUuid) == nil ? nil : service.view(id: walletUuid) }
  private var allHost: AllWalletsHost? { host as? AllWalletsHost }
  private var allRows: [AllWallets.Row] = []
  private var allSearchIndex: SearchIndex<AllWallets.Row>?
  private var searchIndex: SearchIndex<WalletEntry>?
  /// While there is text in the search: its parts, every month together. The rows are in `rows` or
  /// `allRows`, one part after the other.
  private var searchParts: [(heading: String, count: Int)]?
  private var allMonth: AllWallets.Month?
  /// The month's own figures have money from another currency in them.
  private var isMonthApproximate = false
  /// Rates asked for since this view opened, so a rate nobody has is not asked for on every reload.
  private var askedRates = Set<String>()
  private var rowCount: Int { isAll ? allRows.count : rows.count }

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
  private var shortListCheckPending = false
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
  private let emptyStateText = UILabel()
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
      [weak self] _ in
      guard let self else { return }
      if BudgetKey.viewUuid(self.walletUuid) != nil, self.ownView == nil, let allHost = self.allHost {
        // Deleted here or on another phone, or its last wallet is gone.
        return allHost.allWalletsViewIsGone()
      }
      self.reload()
    })
    visibility = ValueVisibilityStore.shared.observe { [weak self] _ in self?.reload() }
    reload()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  func setWallet(_ uuid: String) {
    let isSame = uuid == walletUuid
    walletUuid = uuid
    currency = service.wallet(uuid: uuid)?.currency ?? service.mainCurrency
    // Shown again, as on the way back from a row's details: a search stays.
    if isSame, searchParts != nil { return reload() }
    if !isSame { askedRates = [] }
    kindFilter = nil
    searchInput.textField.text = nil
    if isSearchOpen { closeSearch(animated: false) }
    setFolded(false, animated: false)
    reload()
  }

  /// The dashboard this page is shown in, if any.
  private var dashboardView: DashboardView? {
    var view = superview
    while let current = view, !(current is DashboardView) { view = current.superview }
    return view as? DashboardView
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
    // The list's size or the room for it may have changed (rotation, the Duo opening): look again.
    guard !shortListCheckPending else { return }
    shortListCheckPending = true
    DispatchQueue.main.async { [weak self] in
      self?.shortListCheckPending = false
      self?.updateShortList()
    }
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
    card.flipDelegate = self
    card.setFlipControlHidden(false)
    card.setShowingBudgetView(false)

    searchInput.dynamicLayerBackgroundColor = Colors.gray100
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
    tableHeader.dynamicBorderColor = Colors.gray300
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
    tableHeader.accessibilityIdentifier = CoachMarkTarget.dashboardTransactions.rawValue
    addSubview(tableHeader)

    table.register(TransactionCell.self, forCellReuseIdentifier: TransactionCell.reuseID)
    table.dataSource = self
    table.delegate = self
    table.rowHeight = Self.rowHeight
    table.sectionHeaderTopPadding = 0
    table.backgroundColor = Colors.gray100
    table.layer.borderWidth = 1
    table.dynamicBorderColor = Colors.gray300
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
    emptyState.dynamicBorderColor = Colors.gray300
    emptyState.layer.cornerRadius = CornerRadius.extraLarge
    emptyState.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    emptyState.translatesAutoresizingMaskIntoConstraints = false
    let icon = UIImageView(image: UIImage(named: "iconBankSlip"))
    icon.tintColor = Colors.gray400
    icon.contentMode = .scaleAspectFit
    icon.translatesAutoresizingMaskIntoConstraints = false
    let text = emptyStateText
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
      // Ends with the card: on the closed Duo the row moves up under the status capsule while the
      // header is folded away for a search, and Cancel must stay clear of it.
      searchRow.trailingAnchor.constraint(equalTo: card.trailingAnchor),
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
    budgetCard.onProjectionTapped = { [weak self] in self?.explainProjectionTapped() }
    budgetCard.isHidden = true
    addSubview(budgetCard)

    allocHeader.isHidden = true
    allocHeader.layer.borderWidth = 1
    allocHeader.dynamicBorderColor = Colors.gray300
    allocHeader.explainButton.addTarget(self, action: #selector(explainProjectionTapped), for: .touchUpInside)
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
    allocTable.dynamicBorderColor = Colors.gray300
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
    // As on the main account: a row opens its Allocation Details screen.
    allocList.onAllocation = { [weak self] in self?.didTapAllocation($0) }
    allocList.onSpending = { [weak self] in self?.didTapUnallocatedSpending($0) }
    allocEmpty.backgroundColor = Colors.gray100
    allocEmpty.layer.borderWidth = 1
    allocEmpty.dynamicBorderColor = Colors.gray300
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
    if isAll { return updateAllBudgetFace(model: model) }
    let plan = plan
    let lines = service.categoryLines(currency: plan, month: month)
    func category(_ key: String) -> TransactionCategory? { TransactionCategory.stored(key)}
    let allocations = lines.filter { $0.allocated > 0 }.compactMap { line in
      category(line.categoryKey).map {
        BudgetAllocation(
          monthDate: month, category: $0, allocatedAmount: line.allocated,
          repeatRule: service.allocationRule(currency: plan, month: month, categoryKey: line.categoryKey),
          usedAmount: line.used)
      }
    }
    let spending = lines.filter { $0.allocated == 0 && $0.used > 0 }.compactMap { line in
      category(line.categoryKey).map { UnallocatedCategorySpending(category: $0, spentAmount: line.used, monthDate: month) }
    }
    let summary = UnallocatedBudgetSummary(
      monthDate: month, totalBudget: service.budgetAmount(currency: plan, month: month) ?? 0,
      totalAllocated: allocations.reduce(0) { $0 + $1.allocatedAmount },
      totalUsedInUnallocatedCategories: spending.reduce(0) { $0 + $1.spentAmount })
    // A shared plan is the currency's, so its figures start from every wallet that follows it.
    let history = WalletBudgetHistoryService(currency: plan, wallets: service)
    projectionBreakdown = history.commitments(through: month)[month]
    var model = model
    model.finalBalance = history.closingBalance(month: month) ?? model.finalBalance
    budgetCard.isApproximate = false
    showBudgetFace(
      model: model, allocations: allocations, spending: spending, summary: summary,
      reservedPlan: projectionBreakdown?.reservedPlan)
  }

  private func showBudgetFace(
    model: MonthBudgetCardType, allocations: [BudgetAllocation], spending: [UnallocatedCategorySpending],
    summary: UnallocatedBudgetSummary, deferredCardSpending: Int = 0, reservedPlan: Int?, note: String? = nil
  ) {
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
      month: model.month,
      year: String(Calendar.current.component(.year, from: start)) + (note.map { " · " + $0 } ?? ""),
      allocations: allocations, unallocatedSummary: summary, unallocatedSpending: spending,
      monthAnchor: month, monthData: model, tagBreakdown: tagBreakdown,
      deferredCardSpending: deferredCardSpending, reservedPlan: reservedPlan)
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
  /// The parts of the plan the projection takes off, for "How this is worked out".
  private var projectionBreakdown: BalanceCommitments.Month?

  /// The main account's explainer, in this currency and with this currency's closed months.
  @objc private func explainProjectionTapped() {
    guard let host, let projection = budgetCard.projection, let basis = budgetCard.balanceBasis else { return }
    let history = isAll ? nil : WalletBudgetHistoryService(currency: plan, wallets: service)
    let month = month
    let sheet = ViewControllersFactory.makeProjectionExplainerViewController(
      projection: projection, balanceDay: basis.dayOfMonth, allocations: budgetAllocations, monthAnchor: month,
      ledgerScope: .active, breakdown: .some(projectionBreakdown), currencyCode: currency,
      walletHistories: { history?.spendHistories(before: month) ?? [:] })
    sheet.modalPresentationStyle = .pageSheet
    host.present(sheet, animated: true)
  }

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
      // The allocation list too: left out, it stayed on screen under the "Lançamentos" header
      // after flipping back, in place of the transactions.
      if !budget {
        [self.allocEmpty, self.allocHeader, self.tagStrip, self.allocTable].forEach { $0.isHidden = true }
      }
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
    searchIndex = nil
    allSearchIndex = nil
    updateCard()
    reloadList()
  }

  /// The list, its count and the card's filtered sum. A search or filter change needs only this.
  private func reloadList() {
    if isAll { return reloadAllList() }
    let query = (searchInput.textField.text ?? "").searchText
    let isKept: (WalletEntry) -> Bool = { [kindFilter] in
      kindFilter == nil || (kindFilter == .income) == ($0.signedAmount >= 0)
    }
    guard query.isEmpty else {
      let index = searchIndex ?? SearchIndex(
        service.listEntries(walletUuid: walletUuid).sorted { $0.uuid > $1.uuid },
        title: title(of:), date: { $0.date }, series: { $0.searchSeries })
      searchIndex = index
      let found = index.search(query, where: isKept)
      rows = found.rows
      searchParts = found.parts.map { (heading: $0.heading, count: $0.rows.count) }
      card.updateFilteredState(isActive: true, sum: found.done.reduce(0) { $0 + $1.signedAmount }, isSearch: true)
      return showList()
    }
    searchIndex = nil
    searchParts = nil
    rows = service.listEntries(walletUuid: walletUuid)
      .filter { $0.monthAnchor == month }
      .filter(isKept)
      .sorted { ($0.date, $0.uuid) > ($1.date, $1.uuid) }
    // Like the main card: while a filter is on, the card shows the listed rows' sum.
    if kindFilter == nil {
      card.clearFilteredState()
    } else {
      card.updateFilteredState(isActive: true, sum: rows.reduce(0) { $0 + $1.signedAmount })
    }
    showList()
  }

  /// All the rows, and the headings of a search.
  private var listHeight: CGFloat {
    CGFloat(rowCount) * Self.rowHeight + CGFloat(searchParts?.count ?? 0) * SearchHeading.height
  }

  /// Where a table row is in `rows` or `allRows`.
  private func rowIndex(_ indexPath: IndexPath) -> Int {
    (searchParts ?? []).prefix(indexPath.section).reduce(indexPath.row) { $0 + $1.count }
  }

  private func showList() {
    refreshFoldBar()
    countLabel.text = String(rowCount)
    emptyState.isHidden = showingBudget || rowCount > 0
    table.isHidden = showingBudget || rowCount == 0
    tableHeight.constant = listHeight
    emptyStateText.text =
      (searchParts == nil ? "transactions.emptyState.description" : "search.nothingFound").localized
    table.reloadData()
    updateShortList()
  }

  /// The card reads like the main one: "Saldo no dia X" is this wallet's balance at the end of
  /// that day, and "Usado" / "Limite" are its plan's.
  private func updateCard() {
    card.showsBalanceWithoutBudget = isAll
    if isAll { return updateAllCard() }
    card.isApproximate = false
    card.captionNote = nil
    let source = WalletBalanceSource(walletUuid: walletUuid, service: service)
    let calendar = Calendar.current
    let start = Date.fromMonthAnchor(month)
    let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 31
    let isCurrent = month == Date().monthAnchor
    let monthKey = "month.\(DateFormatter.monthFormatter.string(from: start).lowercased())"
    card.currencyCode = currency
    card.balanceSource = source
    let plan = plan
    let model = MonthBudgetCardType(
      date: start, month: monthKey.localized,
      usedValue: service.usedTotal(currency: plan, month: month),
      budgetLimit: service.budgetAmount(currency: plan, month: month),
      finalBalance: source.balance(day: days, monthAnchor: month),
      currentBalance: isCurrent ? source.balance(day: calendar.component(.day, from: Date()), monthAnchor: month) : nil,
      previousBalance: source.balance(day: 0, monthAnchor: month))
    showCard(model)
  }

  private func showCard(_ model: MonthBudgetCardType) {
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
    case .transferIn, .transferOut: return service.transferTitle(of: e)
    case .adjustment: return "wallet.entry.adjustment".localized
    case .income, .expense:
      return e.title?.isEmpty == false ? e.title! : (WalletText.categoryName(e.category) ?? "")
    }
  }

  func numberOfSections(in tableView: UITableView) -> Int { searchParts?.count ?? 1 }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    searchParts?[section].count ?? rowCount
  }

  func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    searchParts == nil ? 0 : SearchHeading.height
  }

  func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    (searchParts?[section].heading).map(SearchHeading.view)
  }

  /// A row's cell. In a search its date has the month and the year.
  private func show(_ configuration: TransactionCellConfiguration, in cell: TransactionCell) {
    cell.configure(with: searchParts == nil ? configuration : configuration.inSearch)
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: TransactionCell.reuseID, for: indexPath) as! TransactionCell
    if isAll { return configureAll(cell, row: allRows[rowIndex(indexPath)]) }
    return configure(cell, entry: rows[rowIndex(indexPath)])
  }

  private func configure(_ cell: TransactionCell, entry e: WalletEntry, wallet: Wallet? = nil) -> TransactionCell {
    if let row = e.card, let allHost { return configure(cell, card: row, name: wallet?.name, host: allHost) }
    let incoming = e.signedAmount >= 0
    let splitRow = e.splitOfTransactionId.flatMap { service.splitIncomeRow(transactionId: $0) }
    let categoryKey = splitRow?.category ?? e.category
    let category: TransactionCategory = e.transferUuid != nil && splitRow == nil
      ? .transfer
      : (TransactionCategory.stored(categoryKey) ?? (incoming ? .salary : .miscellaneous))
    show(TransactionCellConfiguration(
      category: category, title: title(of: e), date: Date(timeIntervalSince1970: TimeInterval(e.date)),
      value: abs(e.signedAmount), transactionType: incoming ? .income : .expense, transactionMode: .normal,
      installmentNumber: nil, totalInstallments: nil, isCreditCardStatement: false,
      statementTransactionCount: nil, creditCardId: nil, showsFullDate: false, currencyCode: wallet?.currency ?? currency,
      isSplit: splitRow != nil, addedByUid: GroupFaces.shared.maker(ofEntry: e.uuid), accountName: wallet?.name), in: cell)
    cell.selectionStyle = .default
    cell.onDelete = { [weak self] completion in self?.confirmDelete(e, completion: completion) }
    return cell
  }

  /// A row of this wallet's card: the main list's own cell. A statement is never deleted.
  private func configure(_ cell: TransactionCell, card row: CardEntry, name: String?, host: AllWalletsHost) -> TransactionCell {
    var configuration = host.allWalletsMainCell(row.transaction)
    configuration.accountName = name
    show(configuration, in: cell)
    cell.selectionStyle = .default
    cell.onDelete = row.kind == .statement ? nil : { [weak host] completion in
      guard let host else { return completion(false) }
      host.allWalletsDeleteMain(row.transaction, completion: completion)
    }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if isAll { return openAll(allRows[rowIndex(indexPath)]) }
    if let host { WalletNavigator.showEntry(rows[rowIndex(indexPath)].uuid, from: host) }
  }

  private func confirmDelete(_ e: WalletEntry, completion: @escaping (Bool) -> Void) {
    // Family groups: a refused delete says why, before any question.
    do { try service.requireEntryRight(e.uuid, delete: true) } catch {
      if let host { GroupsUI.showError(error, from: host) }
      completion(false)
      return
    }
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
    // An income or expense: the same prompt as a main-account row.
    if !isTransfer, e.kind == .income || e.kind == .expense {
      host?.showConfirmation(
        title: "transaction.delete.title".localized, message: "delete.confirmation".localized,
        okTitle: "alert.delete".localized,
        onOk: { [weak self] in
          do { try self?.service.deleteEntry(uuid: e.uuid); completion(true) } catch { completion(false) }
        },
        onCancel: { completion(false) })
      return
    }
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

  @objc private func searchChanged() {
    reloadList()
    // Each letter makes a new list, and it starts at its top.
    table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
  }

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
    if isAll { return chooseBudget() }
    WalletNavigator.choosePlan(of: walletUuid, month: month, from: host) { [weak host] plan in
      if let host { WalletNavigator.showBudget(plan: plan, from: host) }
    }
  }

  func didTapDefineBudgetButton(budgetDate: Date) { didTapConfigButton() }

  /// The pencil on the card: the main account's adjust sheet, on this wallet's balance today.
  func didRequestBalanceAdjustment() {
    if isAll { return chooseBalance() }
    adjustBalance(of: walletUuid)
  }

  fileprivate func adjustBalance(of walletUuid: String) {
    guard let host else { return }
    let sheet = AdjustBalanceModalViewController(
      currentBalance: service.balance(walletUuid: walletUuid, asOf: Date()), walletUuid: walletUuid)
    sheet.flowDelegate = WalletAdjustFlow.shared
    sheet.modalPresentationStyle = .overCurrentContext
    sheet.modalTransitionStyle = .crossDissolve
    host.present(sheet, animated: true)
  }
}

// MARK: - All wallets

/// The main account's side of "All wallets", which the dashboard has: its rows, figures and screens.
protocol AllWalletsHost: AnyObject {
  /// The main account's list of a month, or of every month (nil), a split income with its whole amount.
  func allWalletsMainRows(month: Int?) -> [Transaction]
  /// The main account's card data of a month.
  func allWalletsMainCard(month: Int) -> MonthBudgetCardType?
  func allWalletsMainCell(_ transaction: Transaction) -> TransactionCellConfiguration
  func allWalletsOpenMain(_ transaction: Transaction)
  func allWalletsDeleteMain(_ transaction: Transaction, completion: @escaping (Bool) -> Void)
  func allWalletsOpenMain(_ allocation: BudgetAllocation)
  func allWalletsOpenMain(_ spending: UnallocatedCategorySpending)
  func allWalletsAdjustMainBalance()
  /// The person's view on screen does not exist any more.
  func allWalletsViewIsGone()
}

/// The month card's balances: the main account's day balances plus every wallet's. Both are read once.
final class AllWalletsBalanceSource: MonthBalanceSource {
  private let balances: AllWallets.Balances
  private let card: MonthBudgetCardType?
  private let now: Date
  private var mainDays: [Int: [Int]] = [:]

  init(balances: AllWallets.Balances, card: MonthBudgetCardType?, now: Date = Date()) {
    self.balances = balances
    self.card = card
    self.now = now
  }

  /// The main account's day balances, as its own card draws them.
  private func main(_ monthAnchor: Int) -> [Int] {
    if let known = mainDays[monthAnchor] { return known }
    let start = Date.fromMonthAnchor(monthAnchor)
    let days = Calendar.current.range(of: .day, in: .month, for: start)?.count ?? 31
    var list = TransactionLedgerService().dailyBalances(
      monthAnchor: monthAnchor, previousMonthBalance: card?.previousBalance ?? 0, days: days)
    if monthAnchor == now.monthAnchor {
      let today = Calendar.current.component(.day, from: now)
      if let current = card?.currentBalance, list.indices.contains(today - 1) { list[today - 1] = current }
    } else if let final = card?.finalBalance, !list.isEmpty {
      list[list.count - 1] = final
    }
    mainDays[monthAnchor] = list
    return list
  }

  /// Day 0 is the end of the previous month.
  func total(day: Int, monthAnchor: Int) -> AllWallets.Total {
    let list = main(monthAnchor)
    let own = day < 1 || list.isEmpty ? (card?.previousBalance ?? 0) : list[min(day, list.count) - 1]
    let start = Date.fromMonthAnchor(monthAnchor)
    let end = Calendar.current.date(byAdding: .day, value: day, to: start) ?? start
    return balances.total(main: own, asOf: end.addingTimeInterval(-1))
  }

  func balance(day: Int, monthAnchor: Int) -> Int { total(day: day, monthAnchor: monthAnchor).minor }

  func dailyBalances(monthAnchor: Int, days: Int) -> [Int] {
    (1...max(1, days)).map { balance(day: $0, monthAnchor: monthAnchor) }
  }
}

extension WalletAccountView {
  /// The main account's rows or figures changed.
  func mainAccountChanged() { if isAll { reload() } }

  fileprivate func updateAllCard() {
    guard let allHost else { return }
    let all = AllWallets(view: ownView)
    let mainCard = allHost.allWalletsMainCard(month: month)
    let source = AllWalletsBalanceSource(balances: all.balances(), card: mainCard)
    let figures = all.month(
      month, main: allMainMonth(month, card: mainCard, includesPlan: showingBudget), includesPlan: showingBudget,
      mainMonth: { [weak self] month in
        self?.allMainMonth(month, card: self?.allHost?.allWalletsMainCard(month: month), includesPlan: true) ?? .init()
      })
    allMonth = figures

    let calendar = Calendar.current
    let start = Date.fromMonthAnchor(month)
    let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 31
    let closing = source.total(day: days, monthAnchor: month)
    let missing = Array(Set(closing.missing + figures.missing)).sorted()
    card.currencyCode = currency
    card.balanceSource = source
    isMonthApproximate = closing.isConverted || figures.isConverted
    card.isApproximate = isMonthApproximate
    card.captionNote = AllWallets.note(missing: missing)
    let model = MonthBudgetCardType(
      date: start, month: "month.\(DateFormatter.monthFormatter.string(from: start).lowercased())".localized,
      usedValue: figures.used.minor, budgetLimit: figures.limit?.minor, finalBalance: closing.minor,
      currentBalance: month == Date().monthAnchor
        ? source.balance(day: calendar.component(.day, from: Date()), monthAnchor: month) : nil,
      previousBalance: source.balance(day: 0, monthAnchor: month))
    showCard(model)
    askForRates(missing: missing)
  }

  /// The main account's month. Its allocations only for what shows or splits them.
  private func allMainMonth(
    _ month: Int, card: MonthBudgetCardType?, includesPlan: Bool
  ) -> AllWallets.MainMonth {
    var own = AllWallets.MainMonth()
    own.used = card?.usedValue ?? 0
    own.limit = card?.budgetLimit.flatMap { $0 > 0 ? $0 : nil }
    guard includesPlan else { return own }
    let budgets = BudgetAllocationService()
    let scope = LedgerScope.active
    own.allocations = budgets.getAllocationsWithUsage(forMonth: month, in: scope)
    own.spending = budgets.getUnallocatedCategoriesWithSpending(forMonth: month, in: scope)
    own.commitments = BalanceCommitmentsCache.shared.commitments(in: scope)[month]
    if own.commitments == nil { own.deferredCardSpending = budgets.deferredCardSpending(forMonth: month, in: scope) }
    return own
  }

  fileprivate func updateAllBudgetFace(model: MonthBudgetCardType) {
    guard let figures = allMonth else { return }
    let allocations = figures.lines.filter { $0.allocated > 0 }.map {
      BudgetAllocation(
        monthDate: month, category: $0.category, allocatedAmount: $0.allocated, repeatRule: $0.repeatRule,
        usedAmount: $0.used)
    }
    let spending = figures.lines.filter { $0.allocated == 0 && $0.used > 0 }.map {
      UnallocatedCategorySpending(category: $0.category, spentAmount: $0.used, monthDate: month)
    }
    projectionBreakdown = figures.commitments
    budgetCard.isApproximate = card.isApproximate
    showBudgetFace(
      model: model, allocations: allocations, spending: spending,
      summary: UnallocatedBudgetSummary(
        monthDate: month, totalBudget: figures.limit?.minor ?? 0,
        totalAllocated: allocations.reduce(0) { $0 + $1.allocatedAmount },
        totalUsedInUnallocatedCategories: spending.reduce(0) { $0 + $1.spentAmount }),
      deferredCardSpending: figures.deferredCardSpending, reservedPlan: figures.commitments?.reservedPlan,
      note: card.captionNote)
  }

  /// A currency with no rate yet, and a past month's closing rate: asked for once, then shown.
  private func askForRates(missing: [String]) {
    let month = month
    var wanted: [(key: String, currency: String, day: String?)] = missing.map { ($0, $0, nil) }
    if month < Date().monthAnchor {
      let day = RateBook.closeDay(of: month)
      for code in Set(service.budgetCurrencies(since: month).map(BudgetKey.currency)) where code != currency {
        if ForeignCurrencyService.shared.cachedClose(for: code, day: day) == nil { wanted.append((code + day, code, day)) }
      }
    }
    wanted = wanted.filter { askedRates.insert($0.key).inserted }
    guard !wanted.isEmpty else { return }
    Task { [weak self, wanted] in
      var arrived = false
      for item in wanted {
        if let day = item.day {
          if await ForeignCurrencyService.shared.historical(for: item.currency, day: day) != nil { arrived = true }
        } else if await ForeignCurrencyService.shared.latest(for: item.currency) != nil {
          arrived = true
        }
      }
      let changed = arrived
      await MainActor.run { if changed { self?.mainAccountChanged() } }
    }
  }

  fileprivate func reloadAllList() {
    guard let allHost else { return }
    let all = AllWallets(view: ownView)
    let query = (searchInput.textField.text ?? "").searchText
    guard query.isEmpty else {
      let index = allSearchIndex ?? all.searchIndex(mainRows: allHost.allWalletsMainRows(month: nil))
      allSearchIndex = index
      let found = index.search(query) { [kindFilter] in AllWallets.isKept($0, type: kindFilter) }
      allRows = found.rows
      searchParts = found.parts.map { (heading: $0.heading, count: $0.rows.count) }
      let total = all.total(of: found.done)
      card.isApproximate = total.isConverted
      card.updateFilteredState(isActive: true, sum: total.minor, isSearch: true)
      return showList()
    }
    allSearchIndex = nil
    searchParts = nil
    allRows = all.filter(
      all.rows(month: month, mainRows: allHost.allWalletsMainRows(month: month)), type: kindFilter)
    card.isApproximate = isMonthApproximate
    if kindFilter == nil {
      card.clearFilteredState()
    } else {
      card.updateFilteredState(isActive: true, sum: all.total(of: allRows).minor)
    }
    showList()
  }

  // MARK: Rows

  fileprivate func configureAll(_ cell: TransactionCell, row: AllWallets.Row) -> TransactionCell {
    switch row {
    case .entry(let entry, let wallet):
      return configure(cell, entry: entry, wallet: wallet)
    case .transfer(let transfer):
      show(TransactionCellConfiguration(
        category: .transfer, title: AllWallets().title(of: transfer),
        date: Date(timeIntervalSince1970: TimeInterval(transfer.date)), value: transfer.sentMinor,
        transactionType: .expense, transactionMode: .normal, installmentNumber: nil, totalInstallments: nil,
        isCreditCardStatement: false, statementTransactionCount: nil, creditCardId: nil, showsFullDate: false,
        currencyCode: transfer.sentCurrency, addedByUid: GroupFaces.shared.maker(ofEntry: transfer.entryUuid),
        accountName: "wallet.details.transferTitle".localized, isOwnTransfer: true), in: cell)
      cell.onDelete = { [weak self] completion in
        guard let self, let entry = self.service.entry(uuid: transfer.entryUuid) else { return completion(false) }
        self.confirmDelete(entry, completion: completion)
      }
      cell.selectionStyle = .default
    case .main(let transaction):
      guard let allHost else { return cell }
      var configuration = allHost.allWalletsMainCell(transaction)
      configuration.accountName = service.mainAccountName
      show(configuration, in: cell)
      cell.selectionStyle = .none
      cell.onDelete = transaction.isCreditCardStatement == true ? nil : { [weak self] completion in
        guard let allHost = self?.allHost else { return completion(false) }
        allHost.allWalletsDeleteMain(transaction, completion: completion)
      }
    }
    return cell
  }

  fileprivate func openAll(_ row: AllWallets.Row) {
    guard let host else { return }
    switch row {
    case .entry(let entry, _): WalletNavigator.showEntry(entry.uuid, from: host)
    case .transfer(let transfer): WalletNavigator.showEntry(transfer.entryUuid, from: host)
    case .main(let transaction): allHost?.allWalletsOpenMain(transaction)
    }
  }

  // MARK: Which account

  /// A category opens its sheet: what is left of the total, and each wallet's part.
  fileprivate func openAll(_ category: TransactionCategory) {
    guard let host, let line = allMonth?.lines.first(where: { $0.category == category }) else { return }
    let sheet = PlanCategoryViewController(line: line, month: month, note: card.captionNote)
    sheet.onPart = { [weak self] part in self?.open(part, of: category) }
    sheet.onChange = { [weak self] in self?.splitPlan(.category(category), opensSplit: line.hasTotal) }
    WalletNavigator.present(sheet, from: host)
  }

  /// The form for a total and its parts. `subject` nil: a category with no total yet.
  func splitPlan(_ subject: PlanSplit.Subject?, opensSplit: Bool = false) {
    guard let host, GroupLockedAction.ensure(.create(.budgets), from: host) else { return }
    let own = allMainMonth(month, card: allHost?.allWalletsMainCard(month: month), includesPlan: true)
    WalletNavigator.present(
      PlanSplitFormViewController(subject: subject, month: month, main: own, view: ownView, opensSplit: opensSplit), from: host)
  }

  private func open(_ part: AllWallets.Part, of category: TransactionCategory) {
    let isMain = part.key == service.mainCurrency
    let plan = BudgetKey.currency(part.key)
    if part.allocated > 0 {
      let allocation = BudgetAllocation(
        monthDate: month, category: category, allocatedAmount: part.allocated, usedAmount: part.used)
      if isMain { allHost?.allWalletsOpenMain(allocation) } else { openAllocation(allocation, plan: plan) }
    } else {
      let spending = UnallocatedCategorySpending(category: category, spentAmount: part.used, monthDate: month)
      if isMain { allHost?.allWalletsOpenMain(spending) } else { openSpending(spending, plan: plan) }
    }
  }

  /// The gear: the month's total for every wallet, and its split.
  fileprivate func chooseBudget() { splitPlan(.limit) }

  fileprivate func chooseBalance() {
    guard let host else { return }
    AccountChoice.showAccounts("allWallets.choose.balance".localized, in: ownView, from: host) { [weak self] id in
      if let id { self?.adjustBalance(of: id) } else { self?.allHost?.allWalletsAdjustMainBalance() }
    }
  }
}

/// "Which wallet?": asked in "All wallets" before something that belongs to one account.
enum AccountChoice {
  typealias Option = (name: String, run: () -> Void)

  /// With one option there is nothing to ask.
  static func show(_ title: String, _ options: [Option], from vc: UIViewController) {
    guard options.count > 1 else { options.first?.run(); return }
    let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
    for option in options { sheet.addAction(UIAlertAction(title: option.name, style: .default) { _ in option.run() }) }
    sheet.addAction(UIAlertAction(title: "wallet.cancel".localized, style: .cancel))
    // On an iPad an action sheet needs a place to point at.
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = vc.view
      popover.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 0, height: 0)
      popover.permittedArrowDirections = []
    }
    vc.present(sheet, animated: true)
  }

  /// Every account, or those of a view: nil is the main one.
  static func showAccounts(
    _ title: String, in view: WalletView? = nil, from vc: UIViewController, _ run: @escaping (String?) -> Void
  ) {
    let service = WalletService.shared
    let out = view.map(service.accountsLeftOut(of:)) ?? []
    var options: [Option] = out.contains(WalletService.mainAccountId)
      ? [] : [(name: service.mainAccountName, run: { run(nil) })]
    for wallet in service.wallets() where !out.contains(wallet.uuid) { options.append((name: wallet.name, run: { run(wallet.uuid) })) }
    show(title, options, from: vc)
  }
}

/// Closes the adjust sheet opened from a wallet card. The card redraws on the wallet change notice.
final class WalletAdjustFlow: AdjustBalanceModalFlowDelegate {
  static let shared = WalletAdjustFlow()
  func dismissAdjustBalanceModal() { topSheet()?.dismiss(animated: true) }
  func didAdjustBalance() { topSheet()?.dismiss(animated: true) }

  private func topSheet() -> UIViewController? {
    let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
    var top = windows.first?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top is AdjustBalanceModalViewController ? top : nil
  }
}

extension WalletAccountView: MonthCardFlipDelegate {
  func didRequestFlip(isShowingBudgetView: Bool) { setBudgetFace(isShowingBudgetView, animated: true) }
  func didSelectAllocationCategory(_ category: TransactionCategory) {}
  func didSelectAllocationTag(_ tagId: String?) { selectTag(tagId) }
  /// The main account's Allocation Details screen, in this currency.
  func didTapAllocation(_ allocation: BudgetAllocation) {
    if isAll { return openAll(allocation.category) }
    openAllocation(allocation, plan: plan)
  }

  fileprivate func openAllocation(_ allocation: BudgetAllocation, plan: String) {
    guard let host else { return }
    WalletNavigator.allocationDetails(
      BudgetAllocationDetailsViewModel(
        allocation: allocation, transactionRepository: WalletTransactionRepository(plan: plan)),
      plan: plan, from: host)
  }
  func didTapUnallocatedSpending(_ spending: UnallocatedCategorySpending) {
    if isAll { return openAll(spending.category) }
    openSpending(spending, plan: plan)
  }

  fileprivate func openSpending(_ spending: UnallocatedCategorySpending, plan: String) {
    guard let host else { return }
    WalletNavigator.allocationDetails(
      BudgetAllocationDetailsViewModel(
        unallocatedSpending: spending, transactionRepository: WalletTransactionRepository(plan: plan)),
      plan: plan, from: host)
  }
  func didTapBudgetsConfig(forMonth monthAnchor: Int) { didTapConfigButton() }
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
  var onAllocation: ((BudgetAllocation) -> Void)?
  var onSpending: ((UnallocatedCategorySpending) -> Void)?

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
    if indexPath.row < allocations.count {
      onAllocation?(allocations[indexPath.row])
    } else if spending.indices.contains(indexPath.row - allocations.count) {
      onSpending?(spending[indexPath.row - allocations.count])
    }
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
      Haptics.play(.selection)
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
    // The results are of every month, so a swipe does not change the month under them.
    guard searchParts == nil else { return false }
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

// MARK: - P8 folding card, P9 magnifier search

extension WalletAccountView: UITextFieldDelegate {
  /// Every iPhone folds the card, like the main account (the Duo pattern). The budget face does not.
  private var canFold: Bool { traitCollection.userInterfaceIdiom == .phone && !showingBudget }

  /// Arthur: a short list needs no more room. True when all its rows fit under the full card, above
  /// the bottom menu. Then the card does not fold and the list does not scroll.
  var listFitsUnderFullCard: Bool {
    guard bounds.height > 0 else { return true }
    // A folded card moves the list up by the card's height less the bar's.
    let shift = isFolded ? max(0, card.frame.maxY - foldBar.frame.maxY) : 0
    let room = bounds.height - (table.frame.minY + shift)
    let content = listHeight + FinovaTabBar.height + Metrics.spacing4
    return content <= room
  }

  /// A short list does not scroll, and a card folded over it opens. A search keeps its fold: the
  /// field and the results sit above the keyboard.
  fileprivate func updateShortList() {
    let fits = listFitsUnderFullCard
    let scrolls = !fits || isSearchOpen
    if table.isScrollEnabled != scrolls { table.isScrollEnabled = scrolls }
    guard fits, isFolded, !isSearchOpen else { return }
    table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
    setFolded(false, animated: window != nil)
  }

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
    foldBar.configure(
      caption: summary.caption, value: summary.value, currencyCode: currency, isApproximate: card.isApproximate)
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
    if !isFolded, y > 24, !reopenedAtTopThisScroll, !listFitsUnderFullCard {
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
    if move.y < 0, !isFolded, !listFitsUnderFullCard {
      setFolded(true, animated: true)
    } else if move.y > 0, isFolded, !isSearchOpen {
      let atTop = table.contentOffset.y + table.adjustedContentInset.top <= 0
      if atTop || foldBar.frame.contains(pan.location(in: self)) { setFolded(false, animated: true) }
    }
  }

  /// A tap on the slim bar gives one tick. Folds that come from a scroll stay silent.
  @objc private func foldBarTapped() {
    if isFolded { Haptics.play(.selection) }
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
    // Guide section 6: on a phone the dashboard header (greeting, month row) folds up too, so the
    // results stay visible above the keyboard.
    if canFold, !LayoutMetrics.isWide(window?.bounds.width ?? bounds.width) {
      dashboardView?.setPageHeaderHiddenForSearch(true, animated: true)
    }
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
    dashboardView?.setPageHeaderHiddenForSearch(false, animated: animated && window != nil)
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
    updateShortList()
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
