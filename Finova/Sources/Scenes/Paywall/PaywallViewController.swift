//
//  PaywallViewController.swift
//  Finova
//
//  Subscriptions (2.0): the Nituva Plus / Família paywall. Shown only when the user taps a locked
//  thing or the "Nituva Plus" row in Settings, never in the middle of a flow or at launch.
//  Store rules it follows (plan 5e): the billed price is the biggest price, trial terms are clear,
//  Restore, Terms and Privacy are on the screen, and the close button is always visible.
//

import StoreKit
import UIKit

final class PaywallViewController: UIViewController {
    enum Plan: Int { case plus, family }

    private let feature: PaidFeature
    private var plan: Plan = .plus
    private var products: [Product] = []
    private var trialEligible: [String: Bool] = [:]
    private var selectedID: String = PurchaseProducts.plusYearly
    private var observer: NSObjectProtocol?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let titleLabel = UILabel()
    private let reasonLabel = UILabel()
    private let statusLabel = UILabel()
    private let featuresStack = UIStackView()
    private let planControl = UISegmentedControl(items: ["paywall.plan.plus".localized, "paywall.plan.family".localized])
    private let optionsStack = UIStackView()
    private let messageLabel = UILabel()
    private let buyButton = Button(label: "paywall.buy".localized)
    private let restoreButton = UIButton(type: .system)
    private let manageButton = UIButton(type: .system)
    private let legalLabel = UILabel()
    private let linksStack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    // MARK: Present

    static func present(for feature: PaidFeature, from presenter: UIViewController) {
        var top = presenter
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        if top is PaywallViewController { return }
        let paywall = PaywallViewController(feature: feature)
        let nav = UINavigationController(rootViewController: paywall)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController { sheet.detents = [.large()] }
        logInfo("paywall_shown source=\(feature.rawValue)")
        top.present(nav, animated: true)
    }

    init(feature: PaidFeature) {
        self.feature = feature
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    // MARK: Life cycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.sheetSurface
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(closeTapped))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "paywall.close".localized
        if feature == .familyGroup { plan = .family }
        setupViews()
        observer = NotificationCenter.default.addObserver(
            forName: Entitlements.didChange, object: nil, queue: .main
        ) { [weak self] _ in self?.render() }
        render()
        load()
    }

    // MARK: Views

    private func setupViews() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = Metrics.spacing4
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.spacing2),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing8),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing6),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing6),
        ])
        // Keep the column readable on iPad and open Duo.
        stack.widthAnchor.constraint(lessThanOrEqualToConstant: 560).isActive = true

        titleLabel.font = Fonts.titleLG.font
        titleLabel.textColor = Colors.gray700
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.accessibilityTraits = .header

        reasonLabel.font = Fonts.textSM.font
        reasonLabel.textColor = Colors.gray600
        reasonLabel.numberOfLines = 0

        statusLabel.font = Fonts.textSMBold.font
        statusLabel.textColor = Colors.accentText
        statusLabel.numberOfLines = 0

        featuresStack.axis = .vertical
        featuresStack.spacing = Metrics.spacing3

        planControl.selectedSegmentIndex = plan.rawValue
        planControl.addTarget(self, action: #selector(planChanged), for: .valueChanged)

        optionsStack.axis = .vertical
        optionsStack.spacing = Metrics.spacing2

        messageLabel.font = Fonts.textSM.font
        messageLabel.textColor = Colors.gray600
        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = .center

        buyButton.delegate = self

        restoreButton.setTitle("paywall.restore".localized, for: .normal)
        restoreButton.setTitleColor(Colors.accentText, for: .normal)
        restoreButton.titleLabel?.font = Fonts.textSMBold.font
        restoreButton.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)

        manageButton.setTitle("paywall.manage".localized, for: .normal)
        manageButton.setTitleColor(Colors.accentText, for: .normal)
        manageButton.titleLabel?.font = Fonts.textSMBold.font
        manageButton.addTarget(self, action: #selector(manageTapped), for: .touchUpInside)

        legalLabel.font = Fonts.textXS.font
        legalLabel.textColor = Colors.gray500
        legalLabel.numberOfLines = 0
        legalLabel.text = "paywall.legal".localized

        linksStack.axis = .horizontal
        linksStack.distribution = .fillEqually
        linksStack.addArrangedSubview(linkButton("paywall.terms".localized, #selector(termsTapped)))
        linksStack.addArrangedSubview(linkButton("paywall.privacy".localized, #selector(privacyTapped)))

        spinner.hidesWhenStopped = true

        for item in [titleLabel, reasonLabel, statusLabel, featuresStack, planControl, optionsStack, spinner,
                     messageLabel, buyButton, restoreButton, manageButton, legalLabel, linksStack] as [UIView] {
            stack.addArrangedSubview(item)
        }
        stack.setCustomSpacing(Metrics.spacing2, after: titleLabel)
        stack.setCustomSpacing(Metrics.spacing6, after: featuresStack)
        stack.setCustomSpacing(Metrics.spacing2, after: buyButton)
    }

    private func linkButton(_ title: String, _ action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(Colors.accentText, for: .normal)
        button.titleLabel?.font = Fonts.textXS.font
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func featureRow(symbol: String, text: String) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = Colors.iconAccent
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let label = UILabel()
        label.text = text
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = Metrics.spacing3
        row.alignment = .center
        return row
    }

    // MARK: Render

    private func render() {
        let entitlements = Entitlements.shared
        let familyOffer = entitlements.showsFamilyOffer
        if !familyOffer { plan = .plus }
        planControl.isHidden = !familyOffer
        planControl.selectedSegmentIndex = plan.rawValue

        titleLabel.text = plan == .family ? "paywall.title.family".localized : "paywall.title.plus".localized
        reasonLabel.text = reasonText()
        reasonLabel.isHidden = reasonLabel.text?.isEmpty ?? true

        // What the user has now.
        let tier = entitlements.tier
        let alreadyHasPlan: Bool
        switch (plan, tier) {
        case (.family, .familyOwner?): alreadyHasPlan = true
        case (.plus, _): alreadyHasPlan = entitlements.hasPlus && (entitlements.isFounder || tier?.hasPlusFeatures == true)
        default: alreadyHasPlan = false
        }
        if entitlements.isFounder, plan == .plus {
            statusLabel.text = "paywall.status.founder".localized
        } else if alreadyHasPlan {
            statusLabel.text = plan == .family ? "paywall.status.family".localized : "paywall.status.plus".localized
        } else {
            statusLabel.text = nil
        }
        statusLabel.isHidden = statusLabel.text == nil

        featuresStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var rows: [(String, String)] = [
            ("nosign", "paywall.feature.noAds"),
            ("wallet.pass", "paywall.feature.wallets"),
            ("doc.text.viewfinder", "paywall.feature.pdf"),
            ("square.grid.2x2", "paywall.feature.categories"),
            ("chart.pie", "paywall.feature.budgets"),
            ("arrow.triangle.2.circlepath.icloud", "paywall.feature.sync"),
        ]
        if plan == .family {
            rows.insert(("person.3", "paywall.feature.family"), at: 0)
            rows.append(("iphone", "paywall.feature.familyDevices"))
        }
        rows.forEach { featuresStack.addArrangedSubview(featureRow(symbol: $0.0, text: $0.1.localized)) }

        optionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let shown = visibleProducts()
        if !shown.contains(where: { $0.id == selectedID }), let first = shown.first { selectedID = first.id }
        for product in shown { optionsStack.addArrangedSubview(optionCard(product)) }
        optionsStack.isHidden = alreadyHasPlan || shown.isEmpty
        buyButton.isHidden = alreadyHasPlan || shown.isEmpty
        manageButton.isHidden = !(alreadyHasPlan && tier?.hasPlusFeatures == true)
        if let selected = shown.first(where: { $0.id == selectedID }) {
            buyButton.setTitle(buyTitle(for: selected), for: .normal)
        }
    }

    private func reasonText() -> String {
        let limits = Entitlements.shared.freeLimits
        switch feature {
        case .extraWallet: return "paywall.reason.wallet".localized(limits.extraWallets)
        case .pdfImport: return "paywall.reason.pdf".localized(limits.pdfImportsPerMonth)
        case .customCategory: return "paywall.reason.categories".localized(limits.customCategories)
        case .allCurrencyBudgets: return "paywall.reason.budgets".localized
        case .cloudSync: return "paywall.reason.sync".localized
        case .familyGroup: return "paywall.reason.family".localized
        case .noAds, .settings: return ""
        }
    }

    private func visibleProducts() -> [Product] {
        let ids: [String] = plan == .family
            ? [PurchaseProducts.familyYearly, PurchaseProducts.familyMonthly]
            : [PurchaseProducts.plusYearly, PurchaseProducts.plusMonthly, PurchaseProducts.plusLifetime]
        return ids.compactMap { id in products.first { $0.id == id } }
    }

    /// The billed amount is the biggest text; the trial and the per-month hint are smaller (5e).
    private func optionCard(_ product: Product) -> UIView {
        let selected = product.id == selectedID
        let card = UIControl()
        card.backgroundColor = Colors.sheetRow
        card.layer.cornerRadius = CornerRadius.extraLarge
        card.layer.borderWidth = selected ? 2 : 1
        card.dynamicBorderColor = selected ? Colors.mainMagenta : Colors.gray300
        card.accessibilityTraits = selected ? [.button, .selected] : .button

        let name = UILabel()
        name.font = Fonts.textSMBold.font
        name.textColor = Colors.gray700
        name.text = optionName(product)
        let price = UILabel()
        price.font = Fonts.titleMD.font
        price.textColor = Colors.gray700
        price.text = priceText(product)
        let detail = UILabel()
        detail.font = Fonts.textXS.font
        detail.textColor = Colors.gray600
        detail.numberOfLines = 0
        detail.text = detailText(product)
        detail.isHidden = detail.text?.isEmpty ?? true

        let column = UIStackView(arrangedSubviews: [name, price, detail])
        column.axis = .vertical
        column.spacing = Metrics.spacing1
        column.isUserInteractionEnabled = false
        column.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: card.topAnchor, constant: Metrics.spacing3),
            column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Metrics.spacing3),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Metrics.spacing4),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Metrics.spacing4),
        ])
        card.isAccessibilityElement = true
        card.accessibilityLabel = [name.text, price.text, detail.text].compactMap { $0 }.joined(separator: ", ")
        card.addAction(UIAction { [weak self] _ in
            self?.selectedID = product.id
            self?.render()
        }, for: .touchUpInside)
        return card
    }

    private func optionName(_ product: Product) -> String {
        switch product.id {
        case PurchaseProducts.plusYearly, PurchaseProducts.familyYearly: return "paywall.option.yearly".localized
        case PurchaseProducts.plusMonthly, PurchaseProducts.familyMonthly: return "paywall.option.monthly".localized
        default: return "paywall.option.lifetime".localized
        }
    }

    private func priceText(_ product: Product) -> String {
        switch product.subscription?.subscriptionPeriod.unit {
        case .year?: return "paywall.price.year".localized(product.displayPrice)
        case .month?: return "paywall.price.month".localized(product.displayPrice)
        default: return "paywall.price.once".localized(product.displayPrice)
        }
    }

    private func detailText(_ product: Product) -> String {
        if let days = trialDays(product) {
            return "paywall.trial".localized(days, priceText(product))
        }
        if product.id == PurchaseProducts.plusLifetime { return "paywall.option.lifetime.detail".localized }
        return ""
    }

    /// Days of free trial this Apple ID may still get on `product`, or nil.
    private func trialDays(_ product: Product) -> Int? {
        guard trialEligible[product.id] == true,
              let offer = product.subscription?.introductoryOffer, offer.paymentMode == .freeTrial
        else { return nil }
        let period = offer.period
        switch period.unit {
        case .day: return period.value
        case .week: return period.value * 7
        case .month: return period.value * 30
        case .year: return period.value * 365
        @unknown default: return nil
        }
    }

    private func buyTitle(for product: Product) -> String {
        trialDays(product) != nil ? "paywall.buy.trial".localized : "paywall.buy".localized
    }

    // MARK: Load

    private func load() {
        spinner.startAnimating()
        messageLabel.isHidden = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let products = try await Entitlements.shared.loadProducts()
                var eligible: [String: Bool] = [:]
                for product in products {
                    if let subscription = product.subscription {
                        eligible[product.id] = await subscription.isEligibleForIntroOffer
                    }
                }
                await MainActor.run {
                    self.products = products
                    self.trialEligible = eligible
                    self.spinner.stopAnimating()
                    if products.isEmpty { self.showMessage("paywall.error.load".localized) }
                    self.render()
                }
            } catch {
                logWarning("Paywall products: \(error.localizedDescription)")
                await MainActor.run {
                    self.spinner.stopAnimating()
                    self.showMessage("paywall.error.load".localized)
                    self.render()
                }
            }
        }
    }

    private func showMessage(_ text: String) {
        messageLabel.text = text
        messageLabel.isHidden = false
    }

    // MARK: Actions

    @objc private func closeTapped() { dismiss(animated: true) }

    @objc private func planChanged() {
        plan = Plan(rawValue: planControl.selectedSegmentIndex) ?? .plus
        selectedID = plan == .family ? PurchaseProducts.familyYearly : PurchaseProducts.plusYearly
        render()
    }

    @objc private func restoreTapped() {
        spinner.startAnimating()
        Task { [weak self] in
            do {
                try await Entitlements.shared.restore()
                await MainActor.run {
                    self?.spinner.stopAnimating()
                    let has = Entitlements.shared.hasPlus
                    self?.showMessage(has ? "paywall.restore.done".localized : "paywall.restore.none".localized)
                    self?.render()
                }
            } catch {
                await MainActor.run {
                    self?.spinner.stopAnimating()
                    self?.showMessage("paywall.error.restore".localized)
                }
            }
        }
    }

    @objc private func manageTapped() {
        guard let scene = view.window?.windowScene else {
            UIApplication.shared.open(PurchaseProducts.manageURL)
            return
        }
        Task { try? await AppStore.showManageSubscriptions(in: scene) }
    }

    @objc private func termsTapped() { UIApplication.shared.open(PurchaseProducts.termsURL) }
    @objc private func privacyTapped() { UIApplication.shared.open(PurchaseProducts.privacyURL) }
}

extension PaywallViewController: ButtonDelegate {
    func buttonAction() {
        guard let product = products.first(where: { $0.id == selectedID }) else { return }
        buyButton.startLoading()
        Task { [weak self] in
            do {
                let outcome = try await Entitlements.shared.purchase(product)
                await MainActor.run {
                    self?.buyButton.stopLoading()
                    switch outcome {
                    case .purchased:
                        logInfo("purchase_completed product=\(product.id)")
                        self?.dismiss(animated: true)
                    case .pending:
                        self?.showMessage("paywall.pending".localized)
                    case .cancelled:
                        break
                    }
                }
            } catch {
                logWarning("Purchase failed: \(error.localizedDescription)")
                await MainActor.run {
                    self?.buyButton.stopLoading()
                    self?.showMessage("paywall.error.buy".localized)
                }
            }
        }
    }
}
