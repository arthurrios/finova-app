//
//  FamilyAllocationDetailsViewController.swift
//  Finova
//
//  The app's allocation details (`BudgetAllocationDetailsView`) as one family member gets them, from
//  made-up data. Someone who sees everything also gets how the allocation is divided between people; a
//  limited member gets only their own part (`FamilyAllocationDetail`).
//
//  NOT CONNECTED YET: like `FamilyDashboardViewController`, it never reads or writes the ledger. It does
//  not use the app's own controller, which deletes real rows.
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
        let limit: Int, used: Int, summary: AllocationDetailsFace.Summary
        switch detail.amounts {
        case .group(let amount, let spent): (limit, used, summary) = (amount, spent, .group)
        case .own(let amount, let spent): (limit, used, summary) = (amount, spent, .ownLimit)
        // Only the ring reads these two: no amount reaches the screen.
        case .percent(let percent): (limit, used, summary) = (100, percent, .percent(percent))
        case .spent(let spent): (limit, used, summary) = (0, spent, .spent)
        }
        let model = BudgetAllocationDetailsViewModel(allocation: BudgetAllocation(
            monthDate: month.monthAnchor, category: TransactionCategory(key: key), allocatedAmount: limit, usedAmount: used))
        model.face = AllocationDetailsFace(
            summary: summary,
            parts: detail.parts.map { part in
                let owner = part.personId.flatMap(store.plan.person)
                return AllocationDetailsFace.Part(
                    name: owner?.firstName ?? "family.split.rest".localized, face: owner.map(FamilyDashboardViewController.face),
                    limit: max(0, part.limit), used: part.used)
            },
            managesAccess: person.isOwner || person.access?.mayChangeAccess == true,
            showsActions: person.isOwner || (person.seesEverything && person.access?.edits == .all),
            transactions: detail.entries.sorted { $0.date > $1.date }.map { FamilyDashboardViewController.transaction($0, in: store) },
            row: { [store] transaction in
                let entry = FamilyDashboardViewController.entry(transaction, in: store)
                var row = FamilyDashboardViewController.configuration(
                    entry ?? FamilyEntry(id: "", title: transaction.title, categoryKey: nil, amount: transaction.amount,
                                         isIncome: false, authorId: "", date: transaction.date),
                    author: entry.flatMap { store.plan.person($0.authorId) },
                    canDelete: entry.map { FamilyAccessRules.canEdit($0, person: person) } ?? false)
                // The details show the full date, as in the app.
                row.showsFullDate = true
                return row
            })
        details.configure(with: model)
    }

    private func sayNotConnected() {
        FamilyDashboardViewController.say("family.preview.title".localized, "family.preview.footer".localized, on: self)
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
