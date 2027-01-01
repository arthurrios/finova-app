//
//  AddTransactionViewController.swift
//  FinanceApp
//
//  Created by Arthur Rios on 20/05/25.
//

import Foundation
import UIKit

final class AddTransactionModalViewController: UIViewController {
  /// Keeps the add-card screen's delegate alive while it is open over this form.
  private var addCardFlow: InlineAddCardFlow?
  let viewModel: AddTransactionModalViewModel
  let contentView: AddTransactionModalView
  weak var flowDelegate: AddTransactionModalFlowDelegate?

  // Track if we're in edit mode for keyboard handling
  private var isEditMode = false

  // Used to cancel the hide-reset when the user switches directly between fields
  private var keyboardHideWorkItem: DispatchWorkItem?

  init(
    contentView: AddTransactionModalView, flowDelegate: AddTransactionModalFlowDelegate,
    viewModel: AddTransactionModalViewModel
  ) {
    self.contentView = contentView
    self.flowDelegate = flowDelegate
    self.viewModel = viewModel
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // MARK: - Edit Mode Factory
  static func forEdit(
    transaction: Transaction,
    flowDelegate: AddTransactionModalFlowDelegate
  ) -> AddTransactionModalViewController {
    let contentView = AddTransactionModalView()
    let viewModel = AddTransactionModalViewModel()
    let viewController = AddTransactionModalViewController(
      contentView: contentView,
      flowDelegate: flowDelegate,
      viewModel: viewModel
    )

    // Set edit mode with transaction data
    viewController.configureForEdit(with: transaction)
    return viewController
  }

  private func configureForEdit(with transaction: Transaction) {
    isEditMode = true
    contentView.configureForEdit(with: transaction)

    // For installment transactions, set the total amount instead of individual amount
    if transaction.mode == .installments {
      // Calculate total amount from all related installments
      let allTransactions = TransactionRepository().fetchAllTransactions()
      let installmentGroupId = transaction.parentTransactionId ?? transaction.id
      let relatedTransactions = allTransactions.filter { t in
        t.id == installmentGroupId || t.parentTransactionId == installmentGroupId
      }

      if !relatedTransactions.isEmpty {
        let totalAmount = relatedTransactions.reduce(0) { $0 + $1.amount }
        contentView.setTotalAmountForInstallment(totalAmount)
      }

      if let startDate = AddTransactionModalViewModel.installmentSeriesStartDate(
        groupId: installmentGroupId, related: relatedTransactions)
      {
        contentView.setInitialDateForInstallment(startDate)
      }
    }
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    contentView.delegate = self
    contentView.incomeSelectorButton.delegate = self
    contentView.expenseSelectorButton.delegate = self

    setupView()
    loadCreditCards()
  }

  private func loadCreditCards() {
    let cardRepo = CreditCardRepository()
    guard let uid = AuthenticationManager.shared.currentUser?.uid else { return }
    let cards = cardRepo.fetchAllCards(userId: uid)
    contentView.loadAvailableCards(cards)
    // A wallet's form offers its cards only when it has some.
    if contentView.lockedWalletUuid != nil, !isEditMode {
      contentView.showPaymentMethodSection(contentView.expenseSelectorButton.variant == .selected)
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    startCustomKeyboardObservers()
    if !isEditMode, FamilyMoneyService.current?.groups.isEmpty == false { contentView.addTransferChoice(delegate: self) }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    stopKeyboardObservers()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
  }

  private func setupView() {
    let blurEffect = UIBlurEffect(style: .dark)
    let blurEffectView = UIVisualEffectView(effect: blurEffect)
    blurEffectView.frame = view.bounds
    blurEffectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]

    setupGesture(viewTapped: blurEffectView)

    view.addSubview(blurEffectView)
    view.addSubview(contentView)
    contentView.translatesAutoresizingMaskIntoConstraints = false
    contentView.accessibilityIdentifier = CoachMarkTarget.transactionSheet.rawValue

    setupConstraints()
  }

  private func setupConstraints() {
    NSLayoutConstraint.activate(contentView.readableSheetHorizontalConstraints(in: view))
    NSLayoutConstraint.activate([
      contentView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    // Modal auto-sizes to fit content (driven by self-sizing scroll view).
    // Only cap with a max height — scroll kicks in if content exceeds it.
    // 0.92, not 0.85: an expense paid by card and split into installments is the tallest the
    // form gets — 759pt of content plus the 34pt home-indicator inset on a 874pt screen. At
    // 0.85 that did not fit, so Save opened below the safe area, half under the home bar, and
    // you had to scroll to reach it. 0.92 still leaves the sheet clearly short of full screen.
    contentView.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.92)
      .isActive = true
  }

  private func setupGesture(viewTapped: UIView) {
    let tapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(dismissModal))
    viewTapped.addGestureRecognizer(tapGestureRecognizer)
  }

  @objc
  private func dismissModal() {
    dismiss(animated: true)
  }

  func animateShow() {
    view.layoutIfNeeded()
    contentView.transform = CGAffineTransform(translationX: 0, y: contentView.frame.height)
    UIView.animate(
      withDuration: 0.3,
      animations: {
        self.contentView.transform = .identity
        self.view.layoutIfNeeded()
      })
  }
}

extension AddTransactionModalViewController: AddTransactionModalViewDelegate,
  TransactionTypeSelectorDelegate
{

  func canCreateAllocation(category: TransactionCategory, month: Int) -> Bool {
    GroupWriteGate.allows(.create(.budgets))
      && BudgetAllocationService().getAvailableCategoriesForAllocation(monthAnchor: month).contains(category)
  }

  func sendInstallmentTransactionData(_ data: InstallmentTransactionData) {
    confirmAllocation(data.allocation) { [weak self] overwrite in
      self?.performInstallmentCreate(data, overwritingAllocations: overwrite)
    }
  }

  /// The allocation made with a transaction takes the place of the category's later ones. The user
  /// sees which before anything is saved; Cancel goes back to the form.
  private func confirmAllocation(_ draft: AllocationDraft?, then save: @escaping (_ overwrite: Bool) -> Void) {
    guard let draft else { return save(false) }
    let effect = BudgetAllocationService().repeatEffect(
      category: draft.category, pattern: draft.pattern, start: draft.start)
    guard !effect.isEmpty else { return save(true) }
    let alert = UIAlertController(
      title: "allocation.repeat.effect.title".localized,
      message: "allocation.repeat.effect.message".localized(draft.category.displayName) + "\n\n" + effect.text,
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "allocation.repeat.effect.replace".localized, style: .destructive) { _ in
      save(true)
    })
    alert.addAction(UIAlertAction(title: "allocation.recurring.conflict.keepExisting".localized, style: .default) { _ in
      save(false)
    })
    alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
    present(alert, animated: true)
  }

  /// The transaction is saved: creates its allocation, if asked for, and closes the form.
  private func finishAdding(_ draft: AllocationDraft?, overwritingAllocations overwrite: Bool) {
    let close: () -> Void = { [weak self] in
      self?.dismissModal()
      self?.flowDelegate?.didAddTransaction()
    }
    guard let draft else { return close() }
    contentView.saveButton.startLoading()
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result {
        try BudgetAllocationService().createRepeating(
          category: draft.category, amount: draft.amount, pattern: draft.pattern, start: draft.start,
          overwrite: overwrite)
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.contentView.saveButton.stopLoading()
        guard case .failure(let error) = result else { return close() }
        logError("AddTransactionModal: allocation not created: \(error)")
        let alert = UIAlertController(
          title: "allocation.fromTransaction.failed.title".localized,
          message: "allocation.fromTransaction.failed.message".localized(AllocationRepeat.message(for: error)),
          preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default) { _ in close() })
        self.present(alert, animated: true)
      }
    }
  }

  private func performInstallmentCreate(_ data: InstallmentTransactionData, overwritingAllocations overwrite: Bool) {
    // Show loading state
    contentView.saveButton.startLoading()
    let lastIdBefore = WalletService.shared.lastTransactionId()

    // Use async version
    viewModel.addTransactionWithInstallmentsAsync(data) { [weak self] result in
      DispatchQueue.main.async {
        self?.contentView.saveButton.stopLoading()

        switch result {
        case .success:
          self?.saveNewSeriesSplit(
            parts: data.splitParts, type: data.transactionType, title: data.title,
            installments: true, lastIdBefore: lastIdBefore)
          self?.finishAdding(data.allocation, overwritingAllocations: overwrite)
        case .failure(let error):
          let message: String
          switch error {
          case TransactionError.invalidDateFormat:
            message = "alert.error.invalidDateFormat".localized
          case TransactionError.invalidCategory:
            message = "alert.error.invalidCategory".localized
          case TransactionError.invalidType:
            message = "alert.error.invalidTransactionType".localized
          case TransactionError.invalidInstallmentCount:
            message = "alert.error.invalidInstallmentCount".localized
          default:
            message = "alert.error.defaultMessage".localized
          }
          self?.handleError(title: "alert.error.title".localized, message: message)
        }
      }
    }
  }

  func didRequestBusinessDayRulePicker(
    current: BusinessDayRule, completion: @escaping (BusinessDayRule) -> Void
  ) {
    let alert = UIAlertController(
      title: "addTransactionModal.businessDay.label".localized,
      // No region argument: the rule moves dates off WEEKENDS only. Holidays were dropped because a
      // national table is wrong for anyone whose bank or country differs from the device locale,
      // and because updating it would silently re-date occurrences already stored.
      message: "settings.businessDay.picker.message".localized,
      preferredStyle: .actionSheet)

    for rule in BusinessDayRule.allCases {
      let action = UIAlertAction(title: rule.title, style: .default) { _ in completion(rule) }
      if rule == current { action.setValue(true, forKey: "checked") }
      alert.addAction(action)
    }
    alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))

    if let popover = alert.popoverPresentationController {
      popover.sourceView = contentView
      popover.sourceRect = contentView.bounds
    }
    present(alert, animated: true)
  }

  func didRequestRepeatOptions(
    pattern: RepeatPattern, date: Date, workdayRule: BusinessDayRule?, editing: Transaction?,
    completion: @escaping (RepeatPattern, Set<Int>, BusinessDayRule?) -> Void
  ) {
    contentView.endEditing(true)
    let joinable = editing?.id.map(viewModel.joinableSeries) ?? []
    let options = RepeatOptionsViewController(
      pattern: pattern, date: date, joinable: joinable, workdayRule: workdayRule, onDone: completion)
    present(GroupsUI.sheet(options), animated: true)
  }

  func handleError(title: String, message: String) {
    let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
    let retryAction = UIAlertAction(title: "alert.ok".localized, style: .default)
    alertController.addAction(retryAction)
    self.present(alertController, animated: true)
  }

  /// Runs the write off the main thread and only dismisses once it has fully landed.
  ///
  /// Every save/update path goes through here. They used to call the view model synchronously on
  /// main, which both blocked the UI and — because statement recalculation and notification
  /// reconciliation happen inside those calls — meant the dashboard could be told to refresh while
  /// the work was still in flight.
  private func performWrite(
    _ work: @escaping () -> Result<Void, Error>,
    onSuccess: @escaping () -> Void
  ) {
    contentView.saveButton.startLoading()
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = work()
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.contentView.saveButton.stopLoading()
        switch result {
        case .success:
          onSuccess()
        case .failure(let error):
          self.handleError(
            title: "alert.error.title".localized, message: Self.message(for: error))
        }
      }
    }
  }

  private static func message(for error: Error) -> String {
    switch error {
    case TransactionError.invalidDateFormat:
      return "alert.error.invalidDateFormat".localized
    case TransactionError.invalidCategory:
      return "alert.error.invalidCategory".localized
    case TransactionError.invalidType:
      return "alert.error.invalidTransactionType".localized
    case TransactionError.invalidInstallmentCount:
      return "alert.error.invalidInstallmentCount".localized
    default:
      return "alert.error.defaultMessage".localized
    }
  }

  func sendTransactionData(_ data: AddTransactionData) {
    performWrite({ [viewModel] in
      viewModel.addTransaction(
        title: data.title,
        amount: data.amount,
        dateString: data.date,
        categoryKey: data.category,
        typeRaw: data.transactionType,
        creditCardId: data.creditCardId,
        businessDayRule: data.businessDayRule,
        foreign: data.foreign)
    }) { [weak self] in
      Self.refreshForeignIfNeeded(data)
      self?.saveSplitIfNeeded(data, incomeId: nil)
      self?.dismissModal()
      self?.flowDelegate?.didAddTransaction()
    }
  }

  func sendRecurringTransactionData(_ data: AddTransactionData) {
    // Recurring generation now dedupes by title + month + DAY, so a same-title series on a
    // different day coexists and generates its full horizon — no confirmation needed.
    confirmAllocation(data.allocation) { [weak self] overwrite in
      self?.performRecurringCreate(data, overwritingAllocations: overwrite)
    }
  }

  private func performRecurringCreate(_ data: AddTransactionData, overwritingAllocations overwrite: Bool) {
    // Show loading state
    contentView.saveButton.startLoading()
    let lastIdBefore = WalletService.shared.lastTransactionId()

    // Use async version that waits for instance generation
    viewModel.addRecurringTransactionAsync(
      title: data.title,
      amount: data.amount,
      dateString: data.date,
      categoryKey: data.category,
      typeRaw: data.transactionType,
      creditCardId: data.creditCardId,
      businessDayRule: data.businessDayRule,
      foreign: data.foreign,
      pattern: data.repeatPattern
    ) { [weak self] result in
      DispatchQueue.main.async {
        self?.contentView.saveButton.stopLoading()

        switch result {
        case .success:
          Self.refreshForeignIfNeeded(data)
          self?.saveNewSeriesSplit(
            parts: data.splitParts, type: data.transactionType, title: data.title,
            installments: false, lastIdBefore: lastIdBefore)
          self?.finishAdding(data.allocation, overwritingAllocations: overwrite)
        case .failure(let error):
          let message: String
          switch error {
          case TransactionError.invalidDateFormat:
            message = "alert.error.invalidDateFormat".localized
          case TransactionError.invalidCategory:
            message = "alert.error.invalidCategory".localized
          case TransactionError.invalidType:
            message = "alert.error.invalidTransactionType".localized
          case TransactionError.repeatHasNoDates:
            message = "repeat.preview.none".localized
          default:
            message = "alert.error.defaultMessage".localized
          }
          self?.handleError(title: "alert.error.title".localized, message: message)
        }
      }
    }
  }

  func updateTransactionData(id: Int, _ data: AddTransactionData) {
    performWrite({ [viewModel] in
      let result = viewModel.updateTransaction(
        id: id,
        title: data.title,
        amount: data.amount,
        dateString: data.date,
        categoryKey: data.category,
        typeRaw: data.transactionType,
        creditCardId: data.creditCardId,
        businessDayRule: data.businessDayRule
      )
      Self.saveForeignIfNeeded(result, id: id, data: data)
      return result
    }) { [weak self] in
      Self.refreshForeignIfNeeded(data)
      self?.saveSplitIfNeeded(data, incomeId: id)
      self?.dismissModal()
      self?.flowDelegate?.didUpdateTransaction()
    }
  }

  /// Scoped recurring edits go through `updateRecurringTransactionDataWithOption`; this delegate
  /// method is unreachable from the edit sheet (see `AddTransactionModalView`, which routes only to
  /// single / `.futureOnly` / `.all`). Kept as a conformance stub that behaves like "edit all"
  /// rather than the legacy whole-series rewrite it used to call, which rebuilt every occurrence's
  /// date from the ALREADY-ADJUSTED timestamp and so walked a business-day series forward a few days
  /// on every edit.
  func updateRecurringTransactionData(id: Int, _ data: AddTransactionData) {
    updateRecurringTransactionDataWithOption(id: id, data, editOption: .all)
  }

  func updateInstallmentTransactionData(id: Int, _ data: InstallmentTransactionData) {
    performWrite({ [viewModel] in
      viewModel.updateTransactionWithInstallments(id: id, data)
    }) { [weak self] in
      self?.dismissModal()
      self?.flowDelegate?.didUpdateTransaction()
    }
  }

  func updateSingleRecurringTransactionData(id: Int, _ data: AddTransactionData) {
    performWrite({ [viewModel] in
      let result = viewModel.updateSingleTransaction(
        id: id,
        title: data.title,
        amount: data.amount,
        dateString: data.date,
        categoryKey: data.category,
        typeRaw: data.transactionType,
        creditCardId: data.creditCardId,
        businessDayRule: data.businessDayRule
      )
      Self.saveForeignIfNeeded(result, id: id, data: data)
      return result
    }) { [weak self] in
      Self.refreshForeignIfNeeded(data)
      // "Only this one": the split goes with this occurrence (its id does not change).
      self?.saveSplitIfNeeded(data, incomeId: id)
      self?.dismissModal()
      self?.flowDelegate?.didUpdateTransaction()
    }
  }

  func updateSingleInstallmentTransactionData(id: Int, _ data: InstallmentTransactionData) {
    performWrite({ [viewModel] in
      viewModel.updateSingleTransactionWithInstallments(id: id, data)
    }) { [weak self] in
      self?.dismissModal()
      self?.flowDelegate?.didUpdateTransaction()
    }
  }

  func updateRecurringTransactionDataWithOption(
    id: Int, _ data: AddTransactionData, editOption: RecurringEditOption
  ) {
    // Show loading state
    contentView.saveButton.startLoading()

    // Run editing in background
    viewModel.updateRecurringTransactionWithOptionAsync(
      id: id,
      title: data.title,
      amount: data.amount,
      dateString: data.date,
      categoryKey: data.category,
      typeRaw: data.transactionType,
      creditCardId: data.creditCardId,
      editOption: editOption,
      businessDayRule: data.businessDayRule,
      foreign: data.foreign,
      change: data.repeatChange
    ) { [weak self] result in
      DispatchQueue.main.async {
        self?.contentView.saveButton.stopLoading()

        switch result {
        case .success:
          Self.refreshForeignIfNeeded(data)
          // A split set in this edit goes to every month in the chosen scope. If one month cannot
          // take it (its income is smaller than the parts, or a part has no rate), nothing is
          // written and the user is told; the income edit itself is already saved.
          if let parts = data.splitParts, data.splitEdited, editOption != .currentSelection {
            do {
              try WalletService.shared.applySplitToSeries(
                editedIncomeId: id, parts: parts, futureOnly: editOption != .all,
                onlyThisDay: editOption == .futureThisDay, previousDate: data.splitPreviousDate)
            } catch {
              logError("Series split not saved: \(error)")
              self?.flowDelegate?.didUpdateTransaction()
              self?.handleError(
                title: "wallet.split.seriesFailedTitle".localized, message: "wallet.split.seriesFailedBody".localized)
              return
            }
          } else if editOption == .currentSelection {
            self?.saveSplitIfNeeded(data, incomeId: id)
          }
          // A series edit updates each month's row in place; a month that was split gets its
          // parts re-priced if its amount changed.
          // Other members' group incomes are left alone (their phones keep them), except the series
          // this person just edited: a write here would go out under this login's name.
          WalletService.shared.resyncSplits(incomeIds: ForeignCurrencyService.splitIncomesToResync(
            all: WalletService.shared.splitIncomeIds(), editedId: id, db: DBHelper.shared,
            me: UIDUserDefaultsManager.shared.currentUserUID ?? ""))
          self?.dismissModal()
          self?.flowDelegate?.didUpdateTransaction()
        case .failure(let error):
          // Show error alert, keep modal open for retry
          self?.handleError(
            title: "alert.error.title".localized,
            message: "alert.error.defaultMessage".localized
          )
        }
      }
    }
  }

  private func handleTransactionResult(_ result: Result<Void, Error>) {
    switch result {
    case .success:
      dismissModal()
      flowDelegate?.didAddTransaction()
    case .failure(let error):
      let message: String
      switch error {
      case TransactionError.invalidDateFormat:
        message = "alert.error.invalidDateFormat".localized
      case TransactionError.invalidCategory:
        message = "alert.error.invalidCategory".localized
      case TransactionError.invalidType:
        message = "alert.error.invalidTransactionType".localized
      case TransactionError.invalidInstallmentCount:
        message = "alert.error.invalidInstallmentCount".localized
      default:
        message = "alert.error.defaultMessage".localized
      }
      handleError(title: "alert.error.title".localized, message: message)
    }
  }

  private func handleUpdateResult(_ result: Result<Void, Error>) {
    switch result {
    case .success:
      dismissModal()
      flowDelegate?.didUpdateTransaction()  // Refresh both dashboard and transaction details
    case .failure(let error):
      let message: String
      switch error {
      case TransactionError.invalidDateFormat:
        message = "alert.error.invalidDateFormat".localized
      case TransactionError.invalidCategory:
        message = "alert.error.invalidCategory".localized
      case TransactionError.invalidType:
        message = "alert.error.invalidTransactionType".localized
      case TransactionError.invalidInstallmentCount:
        message = "alert.error.invalidInstallmentCount".localized
      default:
        message = "alert.error.defaultMessage".localized
      }
      handleError(title: "alert.error.title".localized, message: message)
    }
  }

  /// This form closes and the transfer sheet takes its place.
  private func openFamilyTransfer() {
    guard let host = presentingViewController else { return }
    view.endEditing(true)
    dismiss(animated: true) { FamilyTransferViewController.present(from: host) }
  }

  func transactionTypeSelectorDidSelect(_ selector: TransactionTypeSelector) {
    if selector.isTransfer { return openFamilyTransfer() }
    defer { CoachMarkCenter.shared.post(.fieldFilled(.transactionType)) }
    if selector.variant == .selected {
      contentView.incomeSelectorButton.variant = .normal
      contentView.expenseSelectorButton.variant = .normal
    } else {
      if selector.transactionType == .income {
        contentView.incomeSelectorButton.variant = .selected
        contentView.expenseSelectorButton.variant = .unselected
      } else {
        contentView.expenseSelectorButton.variant = .selected
        contentView.incomeSelectorButton.variant = .unselected
      }
    }

    // Show payment method section only for expenses
    let isExpense = contentView.expenseSelectorButton.variant == .selected
    contentView.showPaymentMethodSection(isExpense)
    // The currency picker is for income only.
    contentView.updateCurrencyAvailability()
  }

  // MARK: - Foreign-currency income

  /// Writes the foreign columns after a single-row edit. `updateTransaction` leaves them alone.
  private static func saveForeignIfNeeded(_ result: Result<Void, Error>, id: Int, data: AddTransactionData) {
    guard case .success = result, data.foreignTouched else { return }
    DBHelper.shared.updateForeign(transactionId: id, foreign: data.foreign, amount: data.amount)
    TransactionRepository.invalidateCache()
    ForeignCurrencyService.shared.reconcileNotifications(for: [id])
  }

  /// A foreign income dated today or earlier locks right away, not at the next launch.
  private static func refreshForeignIfNeeded(_ data: AddTransactionData) {
    guard data.foreign != nil else { return }
    Task { await ForeignCurrencyService.shared.refresh() }
  }

  /// Opens "Dividir entre carteiras" over the form.
  func didRequestSplit(income: SplitIncome, parts: [IncomeSplitPart], completion: @escaping ([IncomeSplitPart]) -> Void) {
    let sheet = SplitIncomeViewController(income: income, parts: parts, onDone: completion)
    let nav = UINavigationController(rootViewController: sheet)
    nav.setNavigationBarHidden(true, animated: false)
    nav.modalPresentationStyle = .pageSheet
    if let presentation = nav.sheetPresentationController {
      presentation.detents = [.large()]
      presentation.preferredCornerRadius = CornerRadius.bottomSheet
    }
    present(nav, animated: true)
  }

  /// A new repeating or installment income with a split: every month (or installment) gets the
  /// parts. The income is already saved; if a month cannot take the parts, nothing is written and
  /// the user is told.
  private func saveNewSeriesSplit(
    parts: [IncomeSplitPart]?, type: String, title: String, installments: Bool, lastIdBefore: Int
  ) {
    guard let parts, !parts.isEmpty, type == String(describing: TransactionType.income) else { return }
    do {
      try WalletService.shared.applySplitToNewSeries(
        title: title, installments: installments, createdAfter: lastIdBefore, parts: parts)
    } catch {
      logError("New series split not saved: \(error)")
      // The sheet closes (the income is saved; a second Save would add it twice), so the screen
      // under it shows the message.
      let host = presentingViewController
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        let alert = UIAlertController(
          title: "wallet.split.seriesFailedTitle".localized, message: "wallet.split.seriesFailedBody".localized,
          preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
        (host?.presentedViewController == nil ? host : host?.presentedViewController)?.present(alert, animated: true)
      }
    }
  }

  /// Writes the parts of a split income after the income itself is saved. A new income is found by
  /// its title (the newest income with it, just written).
  private func saveSplitIfNeeded(_ data: AddTransactionData, incomeId: Int?) {
    guard let parts = data.splitParts, data.transactionType == String(describing: TransactionType.income) else { return }
    let id = incomeId ?? DBHelper.shared.fetchSingleInt(
      "SELECT MAX(id) FROM Transactions WHERE type = 'income' AND title = ? AND (is_deleted IS NULL OR is_deleted = 0);",
      textBinding: data.title)
    guard let id else { return }
    if parts.isEmpty && WalletService.shared.splitEntries(incomeId: id).isEmpty { return }
    do {
      // An edit may change the income's amount or rate: parts whose legs no longer match are rewritten.
      try WalletService.shared.saveSplit(
        incomeId: id, parts: parts, previousDate: incomeId == nil ? nil : data.splitPreviousDate)
    } catch {
      logError("Split parts not saved: \(error)")
    }
  }

  func didRequestManualRate(currency: String, completion: @escaping (Int?) -> Void) {
    let app = AppConfig.currencyCode
    let alert = UIAlertController(
      title: "fx.manualRate.title".localized,
      message: "fx.manualRate.message".localized(
        ForeignCurrencyService.symbol(for: currency), ForeignCurrencyService.symbol(for: app)),
      preferredStyle: .alert)
    alert.addTextField { field in
      field.keyboardType = .decimalPad
      field.placeholder = "5\(Locale.current.decimalSeparator ?? ".")7651"
    }
    alert.addAction(UIAlertAction(title: "fx.cancel".localized, style: .cancel) { _ in completion(nil) })
    alert.addAction(
      UIAlertAction(title: "fx.manualRate.save".localized, style: .default) { _ in
        let text = alert.textFields?.first?.text ?? ""
        let rate = Decimal(string: text, locale: Locale.current)
          ?? Decimal(string: text.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
        guard let rate = rate, rate > 0 else { return completion(nil) }
        completion(FxMath.micros(fromRate: rate))
      })
    present(alert, animated: true)
  }

  /// The new card opens over this form, and the form keeps what was typed (Arthur, 2026-12-14).
  /// After the save the form lists the new card and picks it.
  func didTapCreateCreditCard() {
    view.endEditing(true)
    let known = Set(currentCardIds())
    let flow = InlineAddCardFlow()
    let addCard = ViewControllersFactory().makeAddCreditCardViewController(flowDelegate: flow, cardToEdit: nil)
    addCard.openingAccount = contentView.lockedWalletUuid
    let nav = UINavigationController(rootViewController: addCard)
    nav.modalPresentationStyle = .fullScreen
    flow.host = nav
    flow.onSaved = { [weak self] in
      guard let self else { return }
      self.loadCreditCards()
      let cards = self.currentCards()
      if let new = cards.first(where: { !known.contains($0.id ?? -1) }) { self.contentView.selectNewCard(new) }
    }
    addCardFlow = flow
    present(nav, animated: true)
  }


  private func currentCards() -> [CreditCard] {
    guard let uid = AuthenticationManager.shared.currentUser?.uid else { return [] }
    return CreditCardRepository().fetchAllCards(userId: uid)
  }

  private func currentCardIds() -> [Int] { currentCards().compactMap(\.id) }

  func closeModal() {
    dismissModal()
  }

  // MARK: - Custom Keyboard Handling
  private func startCustomKeyboardObservers() {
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

  private func stopKeyboardObservers() {
    NotificationCenter.default.removeObserver(
      self, name: UIResponder.keyboardWillShowNotification, object: nil)
    NotificationCenter.default.removeObserver(
      self, name: UIResponder.keyboardWillHideNotification, object: nil)
  }

  @objc private func modalKeyboardWillShow(notification: Notification) {
    // If the user switched directly from one field to another, cancel the pending
    // hide-reset so the modal doesn't jump down then back up.
    keyboardHideWorkItem?.cancel()
    keyboardHideWorkItem = nil

    guard
      let keyboardTop = UIView.keyboardTopInWindow(notification, window: view.window),
      let animationDuration = notification.userInfo?[
        UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
      let field = contentView.focusedInput
    else {
      return
    }

    // Lift exactly enough so the active input clears the keyboard with 16 pt padding: less lets
    // the keyboard cover the input and take its touches, more throws the title off the top.
    let lift = contentView.keyboardLift(toShow: field, keyboardTop: keyboardTop)
    UIView.animate(withDuration: animationDuration, delay: 0, options: [.curveEaseInOut]) {
      self.contentView.transform = CGAffineTransform(translationX: 0, y: -lift)
    }
  }

  @objc private func modalKeyboardWillHide(notification: Notification) {
    guard
      let animationDuration = notification.userInfo?[
        UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
    else { return }

    // Delay the reset slightly. If another keyboardWillShow arrives within that window
    // (user switched fields), the work item is cancelled and the modal stays put.
    let workItem = DispatchWorkItem { [weak self] in
      UIView.animate(withDuration: animationDuration, delay: 0, options: [.curveEaseInOut]) {
        self?.contentView.transform = .identity
      }
    }
    keyboardHideWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: workItem)
  }
}

/// The add-card screen opened from the transaction form: it closes back onto the form.
private final class InlineAddCardFlow: AddCreditCardFlowDelegate {
  weak var host: UIViewController?
  var onSaved: (() -> Void)?

  func dismissAddCreditCard() { host?.dismiss(animated: true) }

  func didSaveCreditCard() {
    CoachMarkCenter.shared.post(.creditCardSaved)
    let saved = onSaved
    host?.dismiss(animated: true) { saved?() }
  }
}
