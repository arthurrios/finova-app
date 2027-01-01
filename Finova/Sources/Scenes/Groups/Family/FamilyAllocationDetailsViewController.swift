//
//  FamilyAllocationDetailsViewController.swift
//  Finova
//
//  The app's allocation details (`BudgetAllocationDetailsView`) as one family member gets them, from
//  made-up data or in "See as". Someone who sees everything also gets how the allocation is divided between people; a
//  limited member gets only their own part (`FamilyAllocationDetail`).
//
//  Like `FamilyDashboardViewController`, it never writes the ledger. On the real dashboard the app's own
//  controller shows the same (`AllocationDetailsFace.source`).
//

import UIKit

final class FamilyAllocationDetailsViewController: UIViewController {
    private let store: FamilyStore
    private let personId: String
    private let key: String
    private let month: Date
    private let details = BudgetAllocationDetailsView()

    /// Nil when this person may not see the allocation.
    init?(store: FamilyStore, personId: String, key: String, month: Date) {
        self.store = store
        self.personId = personId
        self.key = key
        self.month = month
        super.init(nibName: nil, bundle: nil)
        guard detail != nil else { return nil }
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var person: FamilyPerson? { store.plan.person(personId) }
    private var detail: FamilyAllocationDetail? {
        person.flatMap { .make(key, for: $0, people: store.plan.people, ledger: store.ledger(in: month)) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupContentViewToBounds(contentView: details, respectingSafeArea: false)
        details.delegate = self
        store.observe(self) { [weak self] in self?.reload() }
        reload()
    }

    private func reload() {
        guard let person, let detail else { return didTapBack() }
        let (limit, used, summary) = detail.summary
        let model = BudgetAllocationDetailsViewModel(allocation: BudgetAllocation(
            monthDate: month.monthAnchor, category: TransactionCategory(key: key), allocatedAmount: limit, usedAmount: used))
        model.face = AllocationDetailsFace(
            summary: summary,
            parts: detail.parts(in: store),
            managesAccess: person.isOwner || person.access?.mayChangeAccess == true,
            showsActions: !store.isReal && (person.isOwner || (person.seesEverything && person.access?.edits == .all)),
            transactions: detail.entries.sorted { $0.date > $1.date }.map { FamilyDashboardViewController.transaction($0, in: store) },
            row: { [store] transaction in
                let entry = FamilyDashboardViewController.entry(transaction, in: store)
                var row = FamilyDashboardViewController.configuration(
                    entry ?? FamilyEntry(id: "", title: transaction.title, categoryKey: nil, amount: transaction.amount,
                                         isIncome: false, authorId: "", date: transaction.date),
                    author: entry.flatMap { store.plan.person($0.authorId) }, store: store,
                    canDelete: !store.isReal && entry.map { FamilyAccessRules.canEdit($0, person: person) } == true)
                // The details show the full date, as in the app.
                row.showsFullDate = true
                return row
            })
        details.configure(with: model)
    }

    private func sayNotConnected() {
        FamilyDashboardViewController.sayNotConnected(store, on: self)
    }
}

extension FamilyAllocationDetailsViewController: BudgetAllocationDetailsViewDelegate {
    func didTapBack() {
        if let navigationController, navigationController.viewControllers.count > 1 {
            navigationController.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    func didTapWhoSees() { openWhoSees(.allocation(key)) }

    func didTapTransaction(_ transaction: Transaction) {
        guard person?.isOwner == true || person?.access?.mayChangeAccess == true,
              let entry = FamilyDashboardViewController.entry(transaction, in: store) else { return }
        openWhoSees(.transaction(entry.id))
    }

    private func openWhoSees(_ item: FamilyWhoSeesViewController.Item) {
        present(GroupsUI.sheet(FamilyWhoSeesViewController(store: store, item: item)), animated: true)
    }

    func didRequestDeleteTransaction(_ transaction: Transaction, completion: @escaping (Bool) -> Void) {
        let store = store
        showConfirmation(
            title: "transaction.delete.title".localized, message: "delete.confirmation".localized,
            okTitle: "alert.delete".localized,
            onOk: {
                completion(false)
                FamilyDashboardViewController.entry(transaction, in: store).map { store.remove($0.id) }
            }, onCancel: { completion(false) })
    }

    func didTapEdit() { sayNotConnected() }
    func didTapDelete() { sayNotConnected() }
    func didTapCreateAllocation() { sayNotConnected() }
    func didTapHistory() { sayNotConnected() }
}
