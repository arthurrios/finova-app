//
//  BudgetsTabViewController.swift
//  Finova
//
//  The 2nd tab, "Budgets", for every wallet (docs/plans/all-wallets-budget-tab-2.0.md §2a, §7).
//
//  Header: ORÇAMENTOS and the picked item's name on the left; on the right the header account switch
//  (in its Budgets mode: "Todas as carteiras", then one row per currency), the eye and the gear. No
//  other control: the currency is picked in the header (Arthur, 2026-12-08).
//
//  Content: one child, swapped with a cross-fade - "All" shows every currency stacked in the main
//  currency; a currency shows its budget history, the same screen the month card used to open. Each
//  child is kept while the tab lives, so its month and range survive a switch.
//

import SwiftUI
import UIKit

protocol BudgetsTabFlowDelegate: AnyObject {
    /// The main currency's budget settings (the Budgets screen), pushed over the tab.
    func openMainBudgetSettings()
    /// "Gerenciar carteiras": the Carteiras tab.
    func openWalletsTab()
    /// A main transaction from the history lists.
    func navigateToTransactionDetails(transaction: Transaction)
}

final class BudgetsTabViewController: UIViewController {

    typealias Item = AccountSwitcher.BudgetItem

    weak var flowDelegate: BudgetsTabFlowDelegate?

    private let wallets: WalletService
    private let defaults: UserDefaults
    private let loader: AllCurrenciesBudgetLoader
    private(set) var selected: Item = .all
    private(set) var items: [Item] = []

    private lazy var allViewModel = makeSumModel(loader, view: nil)
    /// The person's own views: the same screen as "All", with only their accounts.
    private var views: [WalletView] = []
    private var viewPages: [String: (view: WalletView, model: AllCurrenciesBudgetViewModel, controller: UIViewController)] = [:]

    private func makeSumModel(_ loader: AllCurrenciesBudgetLoader, view: WalletView?) -> AllCurrenciesBudgetViewModel {
        let viewModel = AllCurrenciesBudgetViewModel(loader: loader)
        viewModel.onOpenCurrency = { [weak self] code, month in
            guard code != BudgetKey.total else { self?.splitTotal(month: month, view: view); return }
            self?.show(.currency(code), month: month)
        }
        return viewModel
    }

    private func loadViews() {
        views = items.contains(.all) ? wallets.views : []
        for view in views {
            // A changed view gets a new page: its accounts are fixed when it is made.
            if viewPages[view.id]?.view != view {
                let model = makeSumModel(AllCurrenciesBudgetLoader(wallets: wallets, view: view), view: view)
                viewPages[view.id] = (view, model, UIHostingController(rootView: AllCurrenciesBudgetContentView(viewModel: model)))
            }
            viewPages[view.id]?.model.load()
        }
        let ids = Set(views.map(\.id))
        viewPages = viewPages.filter { ids.contains($0.key) }
        items += views.map { .view($0.id) }
    }
    private lazy var allController = UIHostingController(rootView: AllCurrenciesBudgetContentView(viewModel: allViewModel))
    private var historyControllers: [String: BudgetHistoryViewController] = [:]
    private weak var currentChild: UIViewController?
    private var observers: [NSObjectProtocol] = []
    private var hasAppeared = false

    /// Subscriptions (2.0): "All currencies" is Plus. Tests pass their own answer.
    private let allCurrenciesAllowed: () -> Bool

    init(wallets: WalletService = .shared, defaults: UserDefaults = .standard,
         allCurrenciesAllowed: @escaping () -> Bool = { Entitlements.shared.canUseAllCurrencyBudgets }) {
        self.wallets = wallets
        self.defaults = defaults
        self.allCurrenciesAllowed = allCurrenciesAllowed
        self.loader = AllCurrenciesBudgetLoader(wallets: wallets)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: - Header

    private let headerContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let headerItemsView: UIView = {
        let view = UIView()
        view.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing4, leading: Metrics.spacing5, bottom: Metrics.spacing5, trailing: Metrics.spacing5)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let headerBorderView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray300
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.textColor = Colors.gray700
        label.text = "budgetsTab.title".localized
        label.applyStyle()
        return label
    }()

    private let subtitleLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = Colors.gray500
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    let accountSwitcher = AccountSwitcher(compact: true)
    /// The switcher's rows show amounts: hiding or showing values rebuilds them.
    private var visibilityObservation: ValueVisibilityObservation?
    private let hideValuesButton = HideValuesButton(style: .onHeader)
    let gearButton = HeaderGlassIconButton(
        image: UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
        accessibilityLabel: "budgetsTab.a11y.settings".localized)

    /// Both end `railRoom` before the right edge, where the header background still runs.
    private lazy var contentTrailingConstraint = contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    private lazy var headerItemsTrailingConstraint = headerItemsView.trailingAnchor.constraint(
        equalTo: headerContainerView.trailingAnchor)

    private let contentContainer: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        visibilityObservation = ValueVisibilityStore.shared.observe { [weak self] _ in self?.refreshSwitcher() }
        navigationController?.setNavigationBarHidden(true, animated: false)
        view.backgroundColor = Colors.gray200
        setupHeader()
        accountSwitcher.accessibilityIdentifier = CoachMarkTarget.budgetsAccounts.rawValue
        accountSwitcher.onManage = { [weak self] in self?.flowDelegate?.openWalletsTab() }
        gearButton.addTarget(self, action: #selector(didTapGear), for: .touchUpInside)

        let center = NotificationCenter.default
        for name in [Notification.Name.walletDataChanged, .transactionDataChanged, .fxRateUpdated] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                self.reload()
            })
        }
        // The header runs to the right edge behind the side rail; the content ends before it.
        observers.append(center.addObserver(forName: .tabRailDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.view.setNeedsLayout()
        })
        reload()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let room = -tabRailRoom
        if contentTrailingConstraint.constant != room { contentTrailingConstraint.constant = room }
        if headerItemsTrailingConstraint.constant != room { headerItemsTrailingConstraint.constant = room }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        // viewDidLoad already read everything for the first appearance.
        if hasAppeared { reload() }
        hasAppeared = true
    }

    // MARK: - Items

    private var selectionKey: String {
        "budgetsTab.selected." + (UIDUserDefaultsManager.shared.currentUserUID ?? "local")
    }

    private var mainCurrency: String { wallets.mainCurrency }

    /// Reads the items again, keeps the picked one if it still exists (else "All", or the main
    /// currency alone), and reloads what is on screen.
    func reload() {
        let currencies = loader.currencies()
        items = AccountSwitcher.budgetItems(mainCurrency: mainCurrency, walletCurrencies: Array(currencies.dropFirst()))
        loadViews()
        let saved = defaults.string(forKey: selectionKey).map(Item.init(storageValue:)) ?? .all
        var target = items.contains(saved) ? saved : (items.first ?? .currency(mainCurrency))
        // Subscriptions (2.0): "All currencies" is Plus. Free opens on the main currency.
        if Self.isSum(target), !allCurrenciesAllowed() { target = .currency(mainCurrency) }
        // The guide about the history walks through one plan's chart, which "All" does not have.
        if CoachMarkCenter.shared.session?.guide == .budgetHistory { target = .currency(mainCurrency) }
        // Read every currency once: "All" shows it, and the switcher's rows say each month's figures.
        allViewModel.load()
        display(target, month: nil, animated: false)
        refreshSwitcher()
    }

    /// Opens an item, optionally on a month. Saved as the last item used.
    func show(_ item: Item, month: Int?) {
        guard items.contains(item) else { return }
        if Self.isSum(item), !Entitlements.shared.requirePlus(
            .allCurrencyBudgets, allowed: allCurrenciesAllowed(), from: self) { return }
        defaults.set(item.storageValue, forKey: selectionKey)
        display(item, month: month, animated: true)
        refreshSwitcher()
    }

    private static func isSum(_ item: Item) -> Bool {
        if case .view = item { return true }
        return item == .all
    }

    private func display(_ item: Item, month: Int?, animated: Bool) {
        var changed = item != selected || currentChild == nil
        if case .view(let id) = item, viewPages[id]?.controller !== currentChild { changed = true }
        selected = item
        subtitleLabel.text = Self.subtitle(for: item, mainCurrency: mainCurrency)

        let child: UIViewController
        switch item {
        case .all:
            child = allController
            if let month { allViewModel.select(month: month) }
        case .view(let id):
            guard let page = viewPages[id] else { return }
            child = page.controller
            if let month { page.model.select(month: month) }
        case .currency(let code):
            let history = historyController(for: code)
            child = history
            if history.isViewLoaded { history.viewModel.load() }
            if let month {
                if !history.isViewLoaded { history.viewModel.load() }
                history.viewModel.select(month: month)
            }
        }
        if changed { swap(to: child, animated: animated) }
    }

    private func historyController(for code: String) -> BudgetHistoryViewController {
        if let existing = historyControllers[code] { return existing }
        let controller = ViewControllersFactory.makeEmbeddedBudgetHistoryViewController(
            currency: code, mainCurrency: mainCurrency)
        controller.flowDelegate = self
        controller.viewModel.onSetBudget = { [weak self] in self?.openSettings(for: code) }
        historyControllers[code] = controller
        return controller
    }

    private func swap(to child: UIViewController, animated: Bool) {
        let old = currentChild
        guard old !== child else { return }
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        child.view.backgroundColor = .clear
        contentContainer.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            child.view.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            child.view.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        child.didMove(toParent: self)
        currentChild = child

        let finish = {
            old?.willMove(toParent: nil)
            old?.view.removeFromSuperview()
            old?.removeFromParent()
        }
        guard animated, let old else { return finish() }
        child.view.alpha = 0
        UIView.animate(withDuration: 0.2, animations: {
            child.view.alpha = 1
            old.view.alpha = 0
        }, completion: { _ in
            old.view.alpha = 1
            finish()
        })
    }

    private func refreshSwitcher() {
        // "All", then each view with its budgets inside, then the budgets in no view.
        func row(_ item: Item, step: Int) -> AccountSwitcher.BudgetRow {
            AccountSwitcher.BudgetRow(item: item, title: Self.title(for: item, mainCurrency: mainCurrency),
                                      subtitle: monthLine(for: item), step: step)
        }
        let hasAll = items.contains(.all)
        var rows = hasAll ? [row(.all, step: 0)] : []
        var inside = Set<String>()
        for view in views {
            rows.append(row(.view(view.id), step: 1))
            let codes = Set(AllCurrenciesBudgetLoader(wallets: wallets, view: view).currencies())
            inside.formUnion(codes)
            for case .currency(let code) in items where codes.contains(code) { rows.append(row(.currency(code), step: 2)) }
        }
        for case .currency(let code) in items where !inside.contains(code) {
            rows.append(row(.currency(code), step: hasAll ? 1 : 0))
        }
        accountSwitcher.refreshBudgets(selected: selected, rows: rows) { [weak self] item in
            self?.show(item, month: nil)
        }
        accountSwitcher.isHidden = items.count < 2
    }

    /// "R$ 12.480 de R$ 14.000": the open month's spending of its plan, from the All summary. A
    /// currency's row reads its own money, so it does not need a rate.
    private func monthLine(for item: Item) -> String? {
        if ValueMask.isActive { return ValueMask.placeholder }
        var summary = allViewModel.summary
        if case .view(let id) = item, let own = viewPages[id]?.model.summary { summary = own }
        guard let month = summary.month(summary.currentAnchor) else { return nil }
        switch item {
        case .all, .view:
            guard month.hasPlan || month.totalUsed > 0 else { return nil }
            let prefix = month.isApproximate ? "≈ " : ""
            guard month.totalBudget > 0 else {
                return prefix + AccountSwitcher.whole(month.totalUsed, mainCurrency) + " " + "budgetsTab.all.noLimit".localized
            }
            return String(
                format: "budgetsTab.all.ofPlain".localized,
                prefix + AccountSwitcher.whole(month.totalUsed, mainCurrency),
                prefix + AccountSwitcher.whole(month.totalBudget, mainCurrency))
        case .currency(let code):
            // Its own money, so a currency with no rate (left out of All) still has its line.
            guard let own = month.ownFigures(code) else { return nil }
            guard own.budget > 0 else {
                return AccountSwitcher.whole(own.used, own.currency) + " " + "budgetsTab.all.noLimit".localized
            }
            return String(
                format: "budgetsTab.all.ofPlain".localized,
                AccountSwitcher.whole(own.used, own.currency), AccountSwitcher.whole(own.budget, own.currency))
        }
    }

    // MARK: - Texts

    /// The menu row: "Todas as carteiras", "Conta principal", "Dólar americano".
    static func title(for item: Item, mainCurrency: String) -> String {
        switch item {
        case .all: return "budgetsTab.all".localized
        case .view(let id): return WalletService.shared.view(id: id)?.name ?? "budgetsTab.all".localized
        case .currency(let code) where code == mainCurrency: return WalletService.shared.mainAccountName
        case .currency(let code) where BudgetKey.isMainWallets(code):
            return "wallet.balances.currencyGroup".localized(ForeignCurrencyService.symbol(for: BudgetKey.currency(code)))
        case .currency(let code) where BudgetKey.walletUuid(code) != nil: return WalletService.shared.planName(code)
        case .currency(let code): return currencyName(code)
        }
    }

    /// Under ORÇAMENTOS: "Todas as carteiras", "Conta principal · R$", "Dólar americano · US$".
    static func subtitle(for item: Item, mainCurrency: String) -> String {
        switch item {
        case .all, .view: return title(for: item, mainCurrency: mainCurrency)
        case .currency(let code) where BudgetKey.isMainWallets(code):
            return title(for: item, mainCurrency: mainCurrency)
        case .currency(let code):
            return title(for: item, mainCurrency: mainCurrency) + " · "
                + ForeignCurrencyService.symbol(for: WalletService.shared.planCurrency(code))
        }
    }

    static func currencyName(_ code: String) -> String {
        let name = Locale.autoupdatingCurrent.localizedString(forCurrencyCode: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    // MARK: - Gear (Q4 = A)

    @objc private func didTapGear() {
        switch selected {
        case .currency(let code):
            openSettings(for: code)
        case .view(let id):
            guard let view = viewPages[id]?.view else { return }
            splitTotal(month: Date().monthAnchor, view: view)
        case .all:
            let sheet = UIAlertController(
                title: "budgetsTab.settings.pick".localized, message: nil, preferredStyle: .actionSheet)
            // The total for every wallet first, with its split.
            sheet.addAction(UIAlertAction(title: Self.title(for: .all, mainCurrency: mainCurrency), style: .default) {
                [weak self] _ in self?.splitTotal(month: Date().monthAnchor)
            })
            for case .currency(let code) in items {
                sheet.addAction(UIAlertAction(
                    title: Self.subtitle(for: .currency(code), mainCurrency: mainCurrency), style: .default
                ) { [weak self] _ in self?.openSettings(for: code) })
            }
            sheet.addAction(UIAlertAction(title: "common.cancel".localized, style: .cancel))
            sheet.popoverPresentationController?.sourceView = gearButton
            sheet.popoverPresentationController?.sourceRect = gearButton.bounds
            present(sheet, animated: true)
        }
    }

    /// The month limit for every wallet, or for a view's, and the part of each.
    private func splitTotal(month: Int, view: WalletView? = nil) {
        guard GroupLockedAction.ensure(.create(.budgets), from: self) else { return }
        let limit = BudgetRepository().fetchBudgets().first { $0.monthDate == month }?.amount
        var own = AllWallets.MainMonth()
        own.limit = limit.flatMap { $0 > 0 ? $0 : nil }
        own.used = allViewModel.summary.month(month)?.ownFigures(mainCurrency)?.used ?? 0
        WalletNavigator.present(PlanSplitFormViewController(subject: .limit, month: month, main: own, view: view), from: self)
    }

    func openSettings(for code: String) {
        if code == mainCurrency {
            flowDelegate?.openMainBudgetSettings()
        } else {
            WalletNavigator.showBudget(plan: BudgetKey.currency(code), from: self)
        }
    }

    // MARK: - Layout

    private func setupHeader() {
        let textStack = UIStackView(
            axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        let buttons = UIStackView(
            axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [accountSwitcher, hideValuesButton, gearButton])
        buttons.alignment = .center
        buttons.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(contentContainer)
        view.addSubview(headerContainerView)
        headerContainerView.setHeaderHeight()
        headerContainerView.addSubview(headerItemsView)
        headerContainerView.addSubview(headerBorderView)
        headerItemsView.addSubview(textStack)
        headerItemsView.addSubview(buttons)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        NSLayoutConstraint.activate([
            headerContainerView.topAnchor.constraint(equalTo: view.topAnchor),
            headerContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            headerItemsView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            headerItemsView.leadingAnchor.constraint(equalTo: headerContainerView.leadingAnchor),
            headerItemsTrailingConstraint,
            headerItemsView.bottomAnchor.constraint(equalTo: headerContainerView.bottomAnchor),

            headerBorderView.leadingAnchor.constraint(equalTo: headerContainerView.leadingAnchor),
            headerBorderView.trailingAnchor.constraint(equalTo: headerContainerView.trailingAnchor),
            headerBorderView.bottomAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
            headerBorderView.heightAnchor.constraint(equalToConstant: 1),

            textStack.leadingAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.leadingAnchor),
            textStack.topAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.topAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -Metrics.spacing3),

            buttons.trailingAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.trailingAnchor),
            buttons.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),

            contentContainer.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentTrailingConstraint,
            contentContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // An iPad window's corner buttons sit where ORÇAMENTOS starts.
        textStack.keepClearOfWindowControls()
    }
}

extension BudgetsTabViewController: BudgetHistoryFlowDelegate {
    func dismissBudgetHistory() {}

    func navigateToTransactionDetails(transaction: Transaction) {
        flowDelegate?.navigateToTransactionDetails(transaction: transaction)
    }
}

/// Like the dashboard, the header background runs to the right edge behind the side rail.
extension BudgetsTabViewController: LeavesRoomForRailItself {}

/// A tab root has no back button.
extension BudgetsTabViewController: TabRootScreen {
    func hideBackButtonForTabRoot() {}
}

/// A round glass icon button for the light headers, the same size and look as `HideValuesButton`'s
/// `.onHeader` style.
final class HeaderGlassIconButton: UIControl {
    private let iconView = UIImageView()

    init(image: UIImage?, accessibilityLabel: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.accessibilityLabel = accessibilityLabel
        accessibilityTraits = .button
        iconView.image = image?.withRenderingMode(.alwaysTemplate)
        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        applyClearGlass(cornerRadius: Metrics.hideValuesButtonSize / 2)
        if #available(iOS 26.0, *) {
            iconView.tintColor = Colors.gray700
        } else {
            iconView.tintColor = Colors.gray500
        }
        addSubview(iconView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Metrics.hideValuesButtonSize),
            heightAnchor.constraint(equalToConstant: Metrics.hideValuesButtonSize),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Metrics.hideValuesIconSize),
            iconView.heightAnchor.constraint(equalToConstant: Metrics.hideValuesIconSize),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// An interactive glass effect wins the hit test against the control it decorates; claiming every
    /// touch inside the bounds is the fix (see `HideValuesButton`).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return nil }
        return bounds.contains(point) ? self : nil
    }
}
