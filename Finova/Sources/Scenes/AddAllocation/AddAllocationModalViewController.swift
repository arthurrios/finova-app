//
//  AddAllocationModalViewController.swift
//  Finova
//
//  Created by Arthur Rios on 02/02/26.
//

import UIKit

protocol AddAllocationModalFlowDelegate: AnyObject {
    func dismissAllocationModal()
    func didSaveAllocation()
}

final class AddAllocationModalViewController: UIViewController {

    // MARK: - Properties

    private let contentView = AddAllocationModalView()
    private let allocationService: BudgetAllocationService
    private let monthAnchor: Int
    private let allocationToEdit: BudgetAllocation?
    private let preselectedCategory: TransactionCategory?
    /// Set for a wallet's budget: the plan the allocation goes to, a currency's or one wallet's own
    /// (`WalletPlans.swift`).
    private let walletCurrency: String?
    /// A new allocation filled in from a transaction (same category, amount and repeat).
    private let draft: AllocationDraft?
    weak var flowDelegate: AddAllocationModalFlowDelegate?

    private var isEditMode: Bool {
        allocationToEdit != nil
    }

    // MARK: - Initialization

    init(
        monthAnchor: Int,
        allocationToEdit: BudgetAllocation? = nil,
        preselectedCategory: TransactionCategory? = nil,
        walletCurrency: String? = nil,
        draft: AllocationDraft? = nil,
        allocationService: BudgetAllocationService = BudgetAllocationService()
    ) {
        self.walletCurrency = walletCurrency
        self.monthAnchor = monthAnchor
        self.allocationToEdit = allocationToEdit
        self.preselectedCategory = preselectedCategory ?? draft?.category
        self.draft = draft
        self.allocationService = allocationService
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        contentView.delegate = self
        contentView.accessibilityIdentifier = CoachMarkTarget.allocationSheet.rawValue
        setupView()
        // A repeat starts in the month being allocated.
        contentView.setBaseMonth(monthAnchor)
        if let walletCurrency { contentView.setWalletCurrency(WalletService.shared.planCurrency(walletCurrency)) }

        if let allocation = allocationToEdit {
            let isRecurring = walletPlan(for: allocation.category).map { $0.series(at: monthAnchor) != nil }
                ?? allocation.dbId.map(allocationService.isPartOfRecurringSeries) ?? allocation.repeats
            contentView.configureForEdit(
                allocation: allocation, isRecurring: isRecurring || allocation.repeatRule != nil)
        } else {
            configureAvailableCategories()
            if let draft { contentView.fill(from: draft) }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startModalKeyboardObservers()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopModalKeyboardObservers()
    }

    // MARK: - Setup

    private func setupView() {
        let blurEffect = UIBlurEffect(style: .dark)
        let blurEffectView = UIVisualEffectView(effect: blurEffect)
        blurEffectView.frame = view.bounds
        blurEffectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        // Add tap gesture to dismiss on background tap
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped))
        blurEffectView.addGestureRecognizer(tapGesture)

        view.addSubview(blurEffectView)
        view.addSubview(contentView)
        contentView.translatesAutoresizingMaskIntoConstraints = false

        setupConstraints()
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate(contentView.readableSheetHorizontalConstraints(in: view))
        NSLayoutConstraint.activate([
            contentView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // PREFERRED (not fixed) height. This must YIELD to the content: the repeat button
        // and the line under it appear/disappear, so the sheet has to grow. At the
        // old priority of 999 it outranked contentStackView's vertical compression resistance
        // (751), so the extra rows were squashed into the row above — the control ended
        // up underneath the switch and untappable. Sitting below 751 lets tall content win, while
        // the >= 320 / <= 0.6 clamps below still bound the sheet.
        let heightConstraint = contentView.heightAnchor.constraint(
            equalTo: view.heightAnchor, multiplier: 0.42)
        heightConstraint.priority = UILayoutPriority(700)
        heightConstraint.isActive = true

        // Minimum and maximum height. The cap was 0.6, which on a short screen (the iPhone Duo's
        // outer one, 678 pt: 407 pt) is less than the form needs, and this sheet does not scroll,
        // so "Repeat monthly" was cut in half. On every iPhone the form fits well under 0.85, so
        // the cap never binds there and nothing moves.
        contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        contentView.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.85)
            .isActive = true
    }

    private func configureAvailableCategories() {
        if let walletCurrency {
            let allocated = Set(WalletService.shared.categoryLines(currency: walletCurrency, month: monthAnchor)
                .filter { $0.allocated > 0 }.map(\.categoryKey))
            contentView.configure(
                availableCategories: TransactionCategory.allCases.filter { !allocated.contains($0.key) },
                preselectedCategory: preselectedCategory)
            return
        }
        let availableCategories = allocationService.getAvailableCategoriesForAllocation(monthAnchor: monthAnchor)
        contentView.configure(availableCategories: availableCategories, preselectedCategory: preselectedCategory)
    }

    @objc private func backgroundTapped() {
        flowDelegate?.dismissAllocationModal()
    }
}

// MARK: - AddAllocationModalViewDelegate

extension AddAllocationModalViewController: AddAllocationModalViewDelegate {

    func didTapClose() {
        flowDelegate?.dismissAllocationModal()
    }

    func didRequestRepeatOptions(
        pattern: RepeatPattern, start: DayNumber, completion: @escaping (RepeatPattern, DayNumber) -> Void
    ) {
        contentView.endEditing(true)
        var picked = start
        // No weekend question: an allocation is for a month, not for a day.
        let options = RepeatOptionsViewController(
            pattern: pattern, date: RepeatCalendar.date(start) ?? Date(), workdayRule: nil,
            onStart: { picked = RepeatCalendar.number($0) },
            onDone: { pattern, _, _ in completion(pattern, picked) })
        present(GroupsUI.sheet(options), animated: true)
    }

    func didTapSave(category: TransactionCategory, amount: Int, pattern: RepeatPattern?, start: DayNumber) {
        if let allocation = allocationToEdit {
            saveEdit(of: allocation, amount: amount, pattern: pattern, start: start)
        } else if let pattern {
            create(category: category, amount: amount, pattern: pattern, start: start)
        } else {
            createOnce(category: category, amount: amount)
        }
    }

    // MARK: - Create

    private func createOnce(category: TransactionCategory, amount: Int) {
        let month = monthAnchor
        perform(errorTitle: "allocation.add.error.save.title") {
            [allocationService = self.allocationService, walletCurrency = self.walletCurrency] in
            if let walletCurrency {
                try WalletService.shared.createAllocation(
                    currency: walletCurrency, month: month, categoryKey: category.key, amount: amount, isRecurring: false)
            } else {
                try allocationService.createAllocation(
                    category: category, amount: amount, monthAnchor: month, isRecurring: false)
            }
        }
    }

    /// A new repeat takes the place of the category's later allocations. The user sees which first.
    private func create(category: TransactionCategory, amount: Int, pattern: RepeatPattern, start: DayNumber) {
        let month = monthAnchor
        let effect = walletCurrency.map {
            WalletService.shared.repeatEffect(
                currency: $0, month: month, categoryKey: category.key, pattern: pattern, start: start, changing: false)
        } ?? allocationService.repeatEffect(category: category, pattern: pattern, start: start)

        let save: (Bool) -> Void = { [weak self] overwrite in
            guard let self else { return }
            self.perform(errorTitle: "allocation.add.error.save.title") {
                [allocationService = self.allocationService, walletCurrency = self.walletCurrency] in
                if let walletCurrency {
                    try WalletService.shared.createRepeating(
                        currency: walletCurrency, month: month, categoryKey: category.key, amount: amount,
                        pattern: pattern, start: start, overwrite: overwrite)
                } else {
                    try allocationService.createRepeating(
                        category: category, amount: amount, pattern: pattern, start: start, overwrite: overwrite)
                }
            }
        }
        guard !effect.isEmpty else { return save(true) }

        let alert = UIAlertController(
            title: "allocation.repeat.effect.title".localized,
            message: "allocation.repeat.effect.message".localized(category.displayName) + "\n\n" + effect.text,
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "allocation.repeat.effect.replace".localized, style: .destructive) { _ in
            save(true)
        })
        alert.addAction(UIAlertAction(title: "allocation.recurring.conflict.keepExisting".localized, style: .default) { _ in
            save(false)
        })
        let times = AllocationRepeat.times(
            RepeatRule(group: "once", pattern: pattern, from: start), in: DeterministicIdentity.monthKey(month))
        if times > 0 {
            alert.addAction(UIAlertAction(title: "allocation.recurring.conflict.thisMonthOnly".localized, style: .default) {
                [weak self] _ in self?.createOnce(category: category, amount: amount * times)
            })
        }
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        present(alert, animated: true)
    }

    // MARK: - Edit

    private func saveEdit(of allocation: BudgetAllocation, amount: Int, pattern: RepeatPattern?, start: DayNumber) {
        let month = allocation.monthDate
        guard let pattern else { return updateAmount(of: allocation, to: amount, option: .currentOnly) }

        let oldPattern = allocation.repeatRule?.pattern.forAllocation ?? RepeatPattern(days: [.day(1)])
        let oldStart = allocation.repeatRule.flatMap { AllocationRepeat.start(editing: $0, inMonth: month) }
            ?? AllocationRepeat.firstDay(ofMonth: month)
        guard pattern != oldPattern || start != oldStart else {
            return showRecurringEditOptions(
                months: { [weak self] in self?.seriesMonths(of: allocation) ?? [] },
                apply: { [weak self] option in self?.updateAmount(of: allocation, to: amount, option: option) })
        }

        // A new repeat: from this month on, never in a past one.
        let first = AllocationRepeat.start(
            of: RepeatRule(group: "new", pattern: pattern, from: start), onOrAfterMonth: max(month, Date().monthAnchor))
        guard let first else {
            return handleError(
                title: "allocation.edit.error.save.title".localized,
                message: "allocation.repeat.error.noDates".localized)
        }
        let key = allocation.category.key
        let effect = walletCurrency.map {
            WalletService.shared.repeatEffect(
                currency: $0, month: month, categoryKey: key, pattern: pattern, start: start, changing: true)
        } ?? allocation.dbId.map {
            allocationService.repeatEffect(changing: $0, category: allocation.category, pattern: pattern, start: start)
        } ?? AllocationRepeat.Effect()
        let newAmount = amount == allocation.amountPerTime ? nil : amount

        let message = "allocation.repeat.change.message".localized(
            Self.monthNames([AllocationRepeat.anchor(first / 100)]).first ?? "")
        let alert = UIAlertController(
            title: "repeat.change.title".localized,
            message: effect.isEmpty ? message : message + "\n\n" + effect.text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "repeat.change.action".localized, style: .default) { [weak self] _ in
            guard let self else { return }
            self.perform(errorTitle: "allocation.edit.error.save.title") {
                [allocationService = self.allocationService, walletCurrency = self.walletCurrency] in
                if let walletCurrency {
                    try WalletService.shared.changeRepeat(
                        currency: walletCurrency, month: month, categoryKey: key, pattern: pattern, start: start,
                        newAmount: newAmount)
                } else if let id = allocation.dbId {
                    try allocationService.changeRepeat(
                        id: id, category: allocation.category, pattern: pattern, start: start, newAmount: newAmount)
                }
            }
        })
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        present(alert, animated: true)
    }

    /// `amount` is per time when the allocation repeats.
    private func updateAmount(of allocation: BudgetAllocation, to amount: Int, option: AllocationEditOption) {
        let month = monthAnchor
        perform(errorTitle: "allocation.edit.error.save.title") {
            [allocationService = self.allocationService, walletCurrency = self.walletCurrency] in
            if let walletCurrency {
                try WalletService.shared.editAllocation(
                    currency: walletCurrency, month: month, categoryKey: allocation.category.key, amount: amount,
                    option: option)
            } else if let id = allocation.dbId {
                try allocationService.updateAllocationWithOption(id: id, newAmount: amount, option: option)
            }
        }
    }

    /// The months of the allocation's series from the edited one on.
    private func seriesMonths(of allocation: BudgetAllocation) -> [Int] {
        let month = allocation.monthDate
        if let group = allocation.repeatRule?.group {
            let repeats = walletCurrency.map(WalletService.shared.allocationRepeat) ?? AllocationRepeat()
            return repeats.months(ofGroup: group, category: allocation.category.key).filter { $0 >= month }
        }
        if let plan = walletPlan(for: allocation.category) {
            return plan.seriesMonths(from: month, limit: RecurringTransactionManager.horizonMonths)
        }
        let parent = allocation.parentAllocationId ?? allocation.dbId
        let months = BudgetAllocationRepository().fetchAllAllocations()
            .filter { ($0.dbId == parent || $0.parentAllocationId == parent) && $0.monthDate >= month }
            .map(\.monthDate)
        return Array(Set(months)).sorted()
    }

    /// The stored months of a category in the wallet's currency. Nil on the main account.
    private func walletPlan(for category: TransactionCategory) -> WalletAllocationPlan? {
        walletCurrency.map { WalletService.shared.allocationPlan(currency: $0, categoryKey: category.key) }
    }

    // MARK: - Save

    /// Runs a write with a loading state, then closes the form. The main account's writes can touch
    /// some 40 rows, so they run off the main thread; the wallet service is used on it.
    private func perform(errorTitle: String, _ write: @escaping () throws -> Void) {
        let finish: (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            self.contentView.saveButton.stopLoading()
            switch result {
            case .success:
                self.flowDelegate?.didSaveAllocation()
            case .failure(let error):
                logError("AddAllocationModal: save failed with error: \(error)")
                self.handleError(title: errorTitle.localized, message: AllocationRepeat.message(for: error))
            }
        }
        contentView.saveButton.startLoading()
        guard walletCurrency == nil else { return finish(Result { try write() }) }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try write() }
            DispatchQueue.main.async { finish(result) }
        }
    }

    /// Month names in calendar order: sorting the formatted names put "April 2027" before
    /// "December 2026".
    static func monthNames(_ anchors: [Int]) -> [String] {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MMMM yyyy"
        return Set(anchors).sorted().map {
            dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval($0)))
        }
    }

    /// - Parameter months: the series' months from the edited one on, for "through which month?".
    private func showRecurringEditOptions(
        months: @escaping () -> [Int], apply: @escaping (AllocationEditOption) -> Void
    ) {
        let alert = UIAlertController(
            title: "allocation.edit.recurring.title".localized,
            message: "allocation.edit.recurring.message".localized,
            preferredStyle: .alert
        )

        // Edit only this month
        alert.addAction(UIAlertAction(
            title: "allocation.edit.recurring.current".localized,
            style: .default
        ) { _ in apply(.currentOnly) })

        // Edit this and all future months
        alert.addAction(UIAlertAction(
            title: "allocation.edit.recurring.future".localized,
            style: .default
        ) { _ in apply(.futureOnly) })

        // Edit this month through a chosen end month (bounded)
        alert.addAction(UIAlertAction(
            title: "allocation.edit.scope.through".localized,
            style: .default
        ) { [weak self] _ in
            self?.promptForEndMonth(months: months(), apply: apply)
        })

        // Edit all occurrences (past, present, and future)
        alert.addAction(UIAlertAction(
            title: "allocation.edit.recurring.all".localized,
            style: .default
        ) { _ in apply(.all) })

        alert.addAction(UIAlertAction(
            title: "alert.cancel".localized,
            style: .cancel
        ))

        present(alert, animated: true)
    }

    /// Lets the user pick the last month a bounded edit should apply to. Only offers months that
    /// actually exist in this series from the edited month forward — never a month that would
    /// silently do nothing.
    private func promptForEndMonth(months uniqueMonths: [Int], apply: @escaping (AllocationEditOption) -> Void) {
        guard !uniqueMonths.isEmpty else { return }

        let sheet = UIAlertController(
            title: "allocation.edit.scope.throughTitle".localized,
            message: nil,
            preferredStyle: .actionSheet)

        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = "MMM yyyy"
        formatter.timeZone = TimeZone(abbreviation: "UTC")

        for anchor in uniqueMonths {
            let title = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(anchor)))
            sheet.addAction(UIAlertAction(title: title, style: .default) { _ in
                apply(.throughMonth(anchor))
            })
        }
        sheet.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))

        if let popover = sheet.popoverPresentationController {
            popover.sourceView = contentView.saveButton
            popover.sourceRect = contentView.saveButton.bounds
        }
        present(sheet, animated: true)
    }

    func handleError(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - Keyboard Handling

extension AddAllocationModalViewController {

    func startModalKeyboardObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(modalKeyboardWillShow(notification:)),
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(modalKeyboardWillHide(notification:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    func stopModalKeyboardObservers() {
        NotificationCenter.default.removeObserver(
            self, name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.removeObserver(
            self, name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func modalKeyboardWillShow(notification: Notification) {
        guard
            let keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey]
                as? CGRect,
            let animationDuration = notification.userInfo?[
                UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
        else {
            return
        }

        let keyboardHeight = keyboardFrame.height
        let viewHeight = view.frame.height
        let keyboardTopY = viewHeight - keyboardHeight

        let modalBottomY = contentView.frame.maxY

        if modalBottomY > keyboardTopY {
            let overlap = modalBottomY - keyboardTopY
            let shiftAmount = min(overlap * 0.7, 200)

            UIView.animate(withDuration: animationDuration, delay: 0, options: [.curveEaseInOut]) {
                self.contentView.transform = CGAffineTransform(translationX: 0, y: -shiftAmount)
            }
        }
    }

    @objc private func modalKeyboardWillHide(notification: Notification) {
        guard
            let animationDuration = notification.userInfo?[
                UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
        else { return }

        UIView.animate(withDuration: animationDuration, delay: 0, options: [.curveEaseInOut]) {
            self.contentView.transform = .identity
        }
    }
}

extension AllocationRepeat.Effect {
    /// What changes, one line for each kind of month.
    var text: String {
        [("allocation.repeat.effect.replaced", replaced), ("allocation.repeat.effect.erased", erased),
         ("allocation.repeat.effect.ownExpenses", ownExpenses)]
            .filter { !$0.1.isEmpty }
            .map { key, months in
                let names = AddAllocationModalViewController.monthNames(months)
                let more = names.count > 3 ? " (+\(names.count - 3))" : ""
                return key.localized(names.prefix(3).joined(separator: ", ") + more)
            }
            .joined(separator: "\n")
    }
}

extension AllocationRepeat {
    static func message(for error: Error) -> String {
        error as? TransactionError == .repeatHasNoDates
            ? "allocation.repeat.error.noDates".localized : error.localizedDescription
    }
}
