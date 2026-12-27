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
    /// Set for a wallet's budget (US$, €): the allocation goes to that currency's budget.
    private let walletCurrency: String?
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
        allocationService: BudgetAllocationService = BudgetAllocationService()
    ) {
        self.walletCurrency = walletCurrency
        self.monthAnchor = monthAnchor
        self.allocationToEdit = allocationToEdit
        self.preselectedCategory = preselectedCategory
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
        // Duration presets ("6 months") resolve relative to the month being allocated.
        contentView.setBaseMonth(monthAnchor)
        if let walletCurrency { contentView.setWalletCurrency(walletCurrency) }

        if let allocation = allocationToEdit {
            let isRecurring = walletPlan(for: allocation.category).map { $0.series(at: monthAnchor) != nil }
                ?? (allocation.isRecurring || allocation.parentAllocationId != nil)
            contentView.configureForEdit(allocation: allocation, isRecurring: isRecurring)
        } else {
            configureAvailableCategories()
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

        // PREFERRED (not fixed) height. This must YIELD to the content: the recurrence duration
        // row and its "Until <month>" caption appear/disappear, so the sheet has to grow. At the
        // old priority of 999 it outranked contentStackView's vertical compression resistance
        // (751), so the extra rows were squashed into the row above — the duration control ended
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

    func didTapSave(
        category: TransactionCategory, amount: Int, isRecurring: Bool, recurrenceEndMonth: Int?
    ) {
        if let walletCurrency {
            saveWalletAllocation(
                currency: walletCurrency, category: category, amount: amount, isRecurring: isRecurring,
                recurrenceEndMonth: recurrenceEndMonth)
            return
        }
        if let allocation = allocationToEdit, let allocationId = allocation.dbId {
            // Edit mode - check if recurring to show options. Uses the service check so a BOUNDED
            // series (parent already stopped recurring, but still owns children) still prompts.
            let isRecurringAllocation = allocationService.isPartOfRecurringSeries(allocationId: allocationId)

            if isRecurringAllocation {
                showRecurringEditOptions(
                    months: { [weak self] in self?.seriesMonths(allocationId: allocationId) ?? [] },
                    apply: { [weak self] option in
                        self?.performUpdate(allocationId: allocationId, newAmount: amount, option: option)
                    })
            } else {
                // Non-recurring allocation - update directly
                performUpdate(allocationId: allocationId, newAmount: amount, option: .currentOnly)
            }
        } else {
            // Create mode - check for conflicts if recurring
            if isRecurring {
                let conflicts = checkForFutureAllocationConflicts(
                    category: category, recurrenceEndMonth: recurrenceEndMonth)
                if !conflicts.months.isEmpty {
                    showRecurringConflictAlert(
                        category: category,
                        conflictingMonths: conflicts.months,
                        // Overwrite: delete conflicting future allocations, then create the recurring
                        // series, keeping the end the user picked (without it the series never stopped).
                        onOverwrite: { [weak self] in
                            self?.performCreateAllocation(
                                category: category, amount: amount, isRecurring: true,
                                recurrenceEndMonth: recurrenceEndMonth,
                                deletingConflictingIds: conflicts.allocationIds)
                        },
                        // Generation skips months that already have an allocation for this category.
                        onKeepExisting: { [weak self] in
                            self?.performCreateAllocation(
                                category: category, amount: amount, isRecurring: true,
                                recurrenceEndMonth: recurrenceEndMonth)
                        },
                        onThisMonthOnly: { [weak self] in
                            self?.performCreateAllocation(category: category, amount: amount, isRecurring: false)
                        }
                    )
                    return
                }
            }

            // Create new allocation (backgrounded with a loading state — recurring creation now
            // eagerly materializes the full horizon + pushes, which is too heavy for the main thread).
            performCreateAllocation(
                category: category, amount: amount, isRecurring: isRecurring,
                recurrenceEndMonth: recurrenceEndMonth)
        }
    }

    /// Creates an allocation off the main thread with a loading state, optionally deleting
    /// conflicting future allocations first. Recurring creation eagerly generates the whole
    /// horizon and pushes, so it must not run on the main thread. Callbacks land on main.
    private func performCreateAllocation(
        category: TransactionCategory,
        amount: Int,
        isRecurring: Bool,
        recurrenceEndMonth: Int? = nil,
        deletingConflictingIds conflictingIds: [Int] = []
    ) {
        contentView.saveButton.startLoading()
        let monthAnchor = self.monthAnchor
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                // Conflict deletes and the create as ONE transaction and ONE UI notification —
                // otherwise each delete committed and posted separately, and the carousel reloaded
                // against a ledger where the old rows were gone but the new series did not exist yet.
                let repository = BudgetAllocationRepository()
                try repository.performBulk {
                    for allocationId in conflictingIds {
                        try repository.deleteAllocation(id: allocationId)
                    }
                    try self.allocationService.createAllocation(
                        category: category,
                        amount: amount,
                        monthAnchor: monthAnchor,
                        isRecurring: isRecurring,
                        recurrenceEndMonth: recurrenceEndMonth
                    )
                }
                DispatchQueue.main.async {
                    self.contentView.saveButton.stopLoading()
                    self.flowDelegate?.didSaveAllocation()
                }
            } catch {
                DispatchQueue.main.async {
                    self.contentView.saveButton.stopLoading()
                    self.handleError(
                        title: "allocation.add.error.save.title".localized,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    /// Checks if creating a recurring allocation would conflict with existing allocations in future months
    /// Returns tuple with month names for display and allocation IDs for deletion
    private func checkForFutureAllocationConflicts(
        category: TransactionCategory, recurrenceEndMonth: Int?
    ) -> (months: [String], allocationIds: [Int]) {
        // Only the months the new series will actually reach — see `recurringConflicts`.
        let futureConflicts = BudgetAllocationService.recurringConflicts(
            category: category, from: monthAnchor, through: recurrenceEndMonth,
            in: BudgetAllocationRepository().fetchAllAllocations())

        // Collect allocation IDs for deletion
        let allocationIds = futureConflicts.compactMap { $0.dbId }

        let conflictingMonths = Self.monthNames(futureConflicts.map(\.monthDate))

        return (conflictingMonths, allocationIds)
    }

    /// Month names in calendar order: sorting the formatted names put "April 2027" before
    /// "December 2026".
    private static func monthNames(_ anchors: [Int]) -> [String] {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MMMM yyyy"
        return Set(anchors).sorted().map {
            dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval($0)))
        }
    }

    /// Shows alert when recurring allocation would conflict with existing future allocations
    private func showRecurringConflictAlert(
        category: TransactionCategory,
        conflictingMonths: [String],
        onOverwrite: @escaping () -> Void,
        onKeepExisting: @escaping () -> Void,
        onThisMonthOnly: @escaping () -> Void
    ) {
        let monthsList = conflictingMonths.prefix(3).joined(separator: ", ")
        let additionalCount = conflictingMonths.count > 3 ? " (+\(conflictingMonths.count - 3))" : ""

        let message = String(
            format: "allocation.recurring.conflict.message".localized,
            category.displayName,
            monthsList + additionalCount
        )

        let alert = UIAlertController(
            title: "allocation.recurring.conflict.title".localized,
            message: message,
            preferredStyle: .alert
        )

        alert.addAction(UIAlertAction(
            title: "allocation.recurring.conflict.overwrite".localized,
            style: .destructive
        ) { _ in onOverwrite() })

        // Keep existing and create recurring (ignore conflicts)
        alert.addAction(UIAlertAction(
            title: "allocation.recurring.conflict.keepExisting".localized,
            style: .default
        ) { _ in onKeepExisting() })

        // Create as non-recurring (this month only)
        alert.addAction(UIAlertAction(
            title: "allocation.recurring.conflict.thisMonthOnly".localized,
            style: .default
        ) { _ in onThisMonthOnly() })

        alert.addAction(UIAlertAction(
            title: "alert.cancel".localized,
            style: .cancel
        ))

        present(alert, animated: true)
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

    /// The months of a main-account series from the edited one on.
    private func seriesMonths(allocationId: Int) -> [Int] {
        let all = BudgetAllocationRepository().fetchAllAllocations()
        guard let current = all.first(where: { $0.dbId == allocationId }) else { return [] }
        let parentId = current.parentAllocationId ?? allocationId
        let months = all
            .filter {
                ($0.dbId == parentId || $0.parentAllocationId == parentId)
                    && $0.monthDate >= current.monthDate
            }
            .map { $0.monthDate }
        return Array(Set(months)).sorted()
    }

    // MARK: - Wallet currency

    /// The stored months of a category in the wallet's currency. Nil on the main account.
    private func walletPlan(for category: TransactionCategory) -> WalletAllocationPlan? {
        walletCurrency.map { WalletService.shared.allocationPlan(currency: $0, categoryKey: category.key) }
    }

    /// The same questions as the main account, answered with the wallet currency's own rows.
    private func saveWalletAllocation(
        currency: String, category: TransactionCategory, amount: Int, isRecurring: Bool, recurrenceEndMonth: Int?
    ) {
        guard let plan = walletPlan(for: category) else { return }
        let month = monthAnchor
        let limit = RecurringTransactionManager.horizonMonths

        if allocationToEdit != nil {
            let apply: (AllocationEditOption) -> Void = { [weak self] option in
                self?.performWalletWrite {
                    try WalletService.shared.editAllocation(
                        currency: currency, month: month, categoryKey: category.key, amount: amount, option: option)
                }
            }
            if plan.series(at: month) != nil {
                showRecurringEditOptions(months: { plan.seriesMonths(from: month, limit: limit) }, apply: apply)
            } else {
                apply(.currentOnly)
            }
            return
        }

        func create(isRecurring: Bool, overwrite: Bool = false) {
            performWalletWrite {
                try WalletService.shared.createAllocation(
                    currency: currency, month: month, categoryKey: category.key, amount: amount,
                    isRecurring: isRecurring, through: isRecurring ? recurrenceEndMonth : nil, overwrite: overwrite)
            }
        }
        let conflicts = isRecurring ? plan.conflicts(from: month, through: recurrenceEndMonth, limit: limit) : []
        guard !conflicts.isEmpty else { return create(isRecurring: isRecurring) }
        showRecurringConflictAlert(
            category: category, conflictingMonths: Self.monthNames(conflicts),
            onOverwrite: { create(isRecurring: true, overwrite: true) },
            onKeepExisting: { create(isRecurring: true) },
            onThisMonthOnly: { create(isRecurring: false) })
    }

    private func performWalletWrite(_ write: () throws -> Void) {
        do {
            try write()
            flowDelegate?.didSaveAllocation()
        } catch {
            let title = allocationToEdit == nil ? "allocation.add.error.save.title" : "allocation.edit.error.save.title"
            handleError(title: title.localized, message: error.localizedDescription)
        }
    }

    private func performUpdate(allocationId: Int, newAmount: Int, option: AllocationEditOption) {
        logDebug("AddAllocationModal: performUpdate - allocationId: \(allocationId), newAmount: \(newAmount), option: \(option)")
        // Backgrounded with a loading state — a "future"/"all" edit can touch many rows.
        contentView.saveButton.startLoading()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                try self.allocationService.updateAllocationWithOption(
                    id: allocationId,
                    newAmount: newAmount,
                    option: option
                )
                DispatchQueue.main.async {
                    self.contentView.saveButton.stopLoading()
                    self.flowDelegate?.didSaveAllocation()
                }
            } catch {
                logError("AddAllocationModal: Update failed with error: \(error)")
                DispatchQueue.main.async {
                    self.contentView.saveButton.stopLoading()
                    self.handleError(
                        title: "allocation.edit.error.save.title".localized,
                        message: error.localizedDescription
                    )
                }
            }
        }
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
