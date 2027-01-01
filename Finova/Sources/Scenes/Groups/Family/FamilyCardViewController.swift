//
//  FamilyCardViewController.swift
//  Finova
//
//  A card of the group on a limited person's phone: their own purchases this month and the installments
//  still to come. The bill, its total and the limit are not on this phone.
//

import UIKit

final class FamilyCardViewController: WalletScreenViewController {
    private let card: CreditCard
    private let account: String
    private let rows: () -> [Transaction]
    private let today: Date

    init(card: CreditCard, account: String = ActiveSpace.shared.currentAccount ?? "", today: Date = Date(),
         rows: @escaping () -> [Transaction] = { TransactionRepository().fetchAllTransactions() }) {
        self.card = card
        self.account = account
        self.today = today
        self.rows = rows
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .transactionDataChanged, object: nil)
    }

    /// The notice can come from a background thread: a limited person deletes a repeating purchase from
    /// this page, and drawing there closed the app.
    @objc private func changed() {
        DispatchQueue.main.async { [weak self] in self?.reload() }
    }

    override func reload() {
        let currency = ActiveSpace.shared.currentGroup?.currency ?? AppConfig.currencyCode
        func money(_ amount: Int) -> String { WalletText.shown(WalletText.money(amount, currency)) }
        titleLabel.text = card.name
        titleLabel.applyStyle()
        subtitleLabel.text = FamilyUI.monthTitle(today)
        clear()

        let cell = CreditCardCell()
        cell.configure(with: card)
        cell.isUserInteractionEnabled = false
        stack.addArrangedSubview(cell)

        let use = FamilyCardUse.make(rows(), cardId: card.id ?? -1, person: account, today: today)
        var mine = [WalletViews.row(icon: nil, title: "family.card.youSpent".localized, subtitle: nil, amount: money(use.current.total))]
        mine += use.current.purchases.map { purchase in
            WalletViews.row(
                icon: WalletViews.icon(WalletText.categoryIcon(purchase.categoryKey, type: purchase.isIncome ? .income : .expense)),
                title: purchase.title, subtitle: Self.detail(purchase),
                amount: purchase.isIncome ? "\u{2212}" + money(purchase.amount) : money(purchase.amount), chevron: true) { [id = purchase.id] in
                    NotificationCenter.default.post(name: .openTransactionDetails, object: nil, userInfo: ["transactionId": id])
                }
        }
        stack.addArrangedSubview(WalletViews.listCard(title: "family.card.month".localized, count: use.current.purchases.count, rows: mine))
        if !use.next.isEmpty {
            stack.addArrangedSubview(WalletViews.listCard(title: "family.card.next".localized, count: nil, rows: use.next.map { month in
                WalletViews.row(icon: nil, title: FamilyUI.monthTitle(Date.fromMonthAnchor(month.anchor)),
                                subtitle: month.purchases.map(Self.short).joined(separator: ", "), amount: money(month.total))
            }))
        }
        stack.addArrangedSubview(WalletViews.label("family.card.note".localized, Fonts.textXS, Colors.gray500, lines: 0))
    }

    private static func detail(_ purchase: FamilyCardUse.Purchase) -> String {
        let date = WalletText.fullDate(purchase.date)
        guard let number = purchase.number, let of = purchase.of else { return date }
        return "family.card.installment".localized(number, of) + " · " + date
    }

    /// "Laptop 4/10"
    private static func short(_ purchase: FamilyCardUse.Purchase) -> String {
        guard let number = purchase.number, let of = purchase.of else { return purchase.title }
        return "\(purchase.title) \(number)/\(of)"
    }
}
