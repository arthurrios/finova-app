//
//  TransactionDetailsViewController.swift
//  Finova
//
//  Created by Arthur Rios on 05/09/25.
//

import Foundation
import UIKit

final class TransactionDetailsViewController: UIViewController {
  let contentView: TransactionDetailsView
  let viewModel: TransactionDetailsViewModel
  weak var flowDelegate: TransactionDetailsFlowDelegate?

  init(
    contentView: TransactionDetailsView,
    viewModel: TransactionDetailsViewModel,
    flowDelegate: TransactionDetailsFlowDelegate
  ) {
    self.contentView = contentView
    self.viewModel = viewModel
    self.flowDelegate = flowDelegate
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    setup()
  }

  func refreshTransactionData() {
    // Reload the transaction data from the repository
    viewModel.refreshTransaction()

    // For installment transactions, also refresh related installments data
    if viewModel.transaction.mode == .installments {
      viewModel.refreshRelatedInstallments()
    }

    contentView.configure(with: viewModel)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setNavigationBarHidden(true, animated: false)
  }

  private func setup() {
    view.addSubview(contentView)
    buildHierarchy()
    setupDelegates()
    contentView.configure(with: viewModel)
    applyGroupLocks()
    // A wallet's income or expense is changed by the wallet service, not the main repository.
    if viewModel.walletCurrency != nil {
      NotificationCenter.default.addObserver(
        self, selector: #selector(walletDataChanged), name: .walletDataChanged, object: nil)
    }
  }

  @objc private func walletDataChanged() {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.viewModel.walletEntry != nil else { return }
      self.refreshTransactionData()
    }
  }

  /// Family groups (layer 1): lock Edit / Delete when this member may not change this row.
  private func applyGroupLocks() {
    guard viewModel.walletCurrency == nil else { return }
    let id = viewModel.transaction.id
    contentView.setGroupLocks(
      edit: !GroupLockedAction.decision(.transactions, id: id, delete: false).isAllowed,
      delete: !GroupLockedAction.decision(.transactions, id: id, delete: true).isAllowed)
  }

  private func buildHierarchy() {
    setupContentViewToBounds(contentView: contentView, respectingSafeArea: false)
  }

  private func setupDelegates() {
    contentView.delegate = self
    contentView.onOpenSplitPart = { [weak self] uuid in
      guard let self else { return }
      WalletNavigator.showEntry(uuid, from: self)
    }
  }
}

// MARK: - TransactionDetailsViewDelegate
extension TransactionDetailsViewController: TransactionDetailsViewDelegate {
  func didTapEdit() {
    if viewModel.walletCurrency == nil,
       !GroupLockedAction.ensure(.transactions, id: viewModel.transaction.id, delete: false, from: self) { return }
    if let link = viewModel.familyTransfer { return editFamilyTransfer(link) }
    flowDelegate?.editTransaction(viewModel.transaction)
  }

  /// Both rows change together, so it opens its own sheet. Only who may change the group's row can.
  private func editFamilyTransfer(_ link: FamilyTransferLink) {
    guard let service = FamilyMoneyService.current, service.mayChange(link),
      let form = FamilyTransferViewController(service: service, editing: link, onDone: { [weak self] in self?.refreshTransactionData() })
    else {
      let group = GroupSpaceStore.load(groupId: link.groupId, db: .shared)
      return showConfirmation(
        title: "groups.denied.title".localized,
        message: "family.transfer.error.change".localized(group?.name ?? ""), okTitle: "alert.ok".localized, onOk: {})
    }
    WalletNavigator.present(form, from: self)
  }

  func didTapDelete() {
    if viewModel.walletCurrency == nil,
       !GroupLockedAction.ensure(.transactions, id: viewModel.transaction.id, delete: true, from: self) { return }
    let transactionType = viewModel.getTransactionType(for: viewModel.transaction)

    if transactionType == .simple {
      // A split income asks what to do with its parts instead.
      if SplitDeleteAlert.askIfSplit(
        incomeId: viewModel.transaction.id, from: self, proceed: { [weak self] in self?.deleteTransaction() }) {
        return
      }
      // Handle simple transactions with basic confirmation
      showConfirmation(
        title: "transactionDetails.delete.title".localized,
        message: viewModel.familyTransfer.map { link in
          "family.transfer.delete".localized(GroupSpaceStore.load(groupId: link.groupId, db: .shared)?.name ?? "")
        } ?? "transactionDetails.delete.message".localized,
        okTitle: "alert.delete".localized,
        onOk: { [weak self] in
          self?.deleteTransaction()
        }
      )
    } else {
      // Handle complex transactions with user choice (current/future/all)
      showInstallmentDeletionOptions(
        transaction: viewModel.transaction, transactionType: transactionType)
    }
  }

  func didTapBack() {
    flowDelegate?.dismissTransactionDetails()
  }

  func didTapMoveToStatement() {
    // Already leaves out the option that lands on the current statement.
    let monthOptions = viewModel.getMonthOptionsForMove()

    guard !monthOptions.isEmpty else { return }

    let alert = UIAlertController(
      title: "transactionDetails.moveToStatement.title".localized,
      message: "transactionDetails.moveToStatement.message".localized,
      preferredStyle: .actionSheet
    )

    for option in monthOptions {
      alert.addAction(UIAlertAction(title: option.label, style: .default) { [weak self] _ in
        self?.viewModel.moveToStatementForMonth(option.firstOfMonth)
        self?.contentView.configure(with: self!.viewModel)
      })
    }

    alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
    present(alert, animated: true)
  }

  func didTapLinkSeries() {
    if let copies = viewModel.oldCopiesPlan() { return confirmDeleteOldCopies(copies) }
    guard let plan = viewModel.looseSeriesPlan() else { return }
    let months = DateFormatter.monthYearFormatter
    var message = "linkSeries.message".localized(
      plan.count, months.string(from: Date.fromMonthAnchor(plan.firstMonth)),
      months.string(from: Date.fromMonthAnchor(plan.lastMonth)))
    if plan.extraCopies > 0 {
      message += "\n\n" + "linkSeries.extraCopies".localized(plan.extraCopies)
    }
    switch plan.overlap {
    case .none: break
    case .otherDay: message += "\n\n" + "linkSeries.overlapOtherDay".localized
    case .sameDay: message += "\n\n" + "linkSeries.overlap".localized
    }
    if plan.overlap != .sameDay, plan.monthsToAdd > 0 {
      message += "\n\n" + "linkSeries.monthsToAdd".localized(plan.monthsToAdd)
    }

    let alert = UIAlertController(
      title: "linkSeries.title".localized, message: message, preferredStyle: .alert)
    if plan.overlap != .sameDay {
      alert.addAction(UIAlertAction(title: "linkSeries.repeat".localized, style: .default) { [weak self] _ in
        self?.linkSeries(plan, repeats: true)
      })
    }
    alert.addAction(UIAlertAction(title: "linkSeries.linkOnly".localized, style: .default) { [weak self] _ in
      self?.linkSeries(plan, repeats: false)
    })
    alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
    present(alert, animated: true)
  }

  private func linkSeries(_ plan: LooseSeriesPlan, repeats: Bool) {
    view.isUserInteractionEnabled = false
    viewModel.linkLooseSeries(plan, repeats: repeats) { [weak self] result in
      guard let self else { return }
      self.view.isUserInteractionEnabled = true
      self.refreshTransactionData()
      if case .failure(let error) = result {
        logError("[SeriesLink] \(error)")
        self.showErrorAlert(message: "linkSeries.error".localized)
      }
    }
  }

  private func confirmDeleteOldCopies(_ plan: OldCopiesPlan) {
    let months = DateFormatter.monthYearFormatter
    var message = "oldCopies.message".localized(
      plan.ids.count, months.string(from: Date.fromMonthAnchor(plan.firstMonth)),
      months.string(from: Date.fromMonthAnchor(plan.lastMonth)))
    if !plan.otherAmounts.isEmpty { message += "\n\n" + "oldCopies.otherAmounts".localized(plan.otherAmounts.count) }
    if plan.extraCopies > 0 { message += "\n\n" + "linkSeries.extraCopies".localized(plan.extraCopies) }
    let alert = UIAlertController(
      title: "oldCopies.title".localized, message: message, preferredStyle: .alert)
    if plan.otherAmounts.isEmpty {
      alert.addAction(UIAlertAction(title: "oldCopies.delete".localized, style: .destructive) { [weak self] _ in
        self?.deleteOldCopies(plan, keepOldAmounts: false)
      })
    } else {
      alert.addAction(UIAlertAction(title: "oldCopies.keepOld".localized, style: .destructive) { [weak self] _ in
        self?.deleteOldCopies(plan, keepOldAmounts: true)
      })
      alert.addAction(UIAlertAction(title: "oldCopies.keepNew".localized, style: .destructive) { [weak self] _ in
        self?.deleteOldCopies(plan, keepOldAmounts: false)
      })
    }
    alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
    present(alert, animated: true)
  }

  private func deleteOldCopies(_ plan: OldCopiesPlan, keepOldAmounts: Bool) {
    view.isUserInteractionEnabled = false
    viewModel.deleteOldCopies(plan, keepOldAmounts: keepOldAmounts) { [weak self] result in
      guard let self else { return }
      self.view.isUserInteractionEnabled = true
      if case .success = result, let id = self.viewModel.transaction.id, plan.ids.contains(id) {
        Haptics.play(.deleted)
        self.flowDelegate?.didDeleteTransaction()
        return
      }
      self.refreshTransactionData()
      if case .failure(let error) = result {
        logError("[SeriesLink] \(error)")
        self.showErrorAlert(message: "oldCopies.error".localized)
      }
    }
  }

  func didTapPayInstallmentsEarly() {
    flowDelegate?.payInstallmentsEarly(for: viewModel.transaction)
  }

  func didTapUndoEarlyPayment() {
    showConfirmation(
      title: "earlyPayment.undo.title".localized,
      message: "earlyPayment.undo.message".localized,
      okTitle: "earlyPayment.undo.action".localized
    ) { [weak self] in
      guard let self = self else { return }
      switch self.viewModel.undoEarlyPayment() {
      case .success:
        // The debit no longer exists, so this screen has nothing left to show.
        Haptics.play(.deleted)
        self.flowDelegate?.didDeleteTransaction()
      case .failure(let error):
        self.showErrorAlert(message: error.localizedDescription)
      }
    }
  }

  func didTapCancelPurchase() {
    let count = viewModel.getRefundableInstallmentCount()
    let amount = viewModel.getCancellationRefundAmount()

    // The message states the net effect explicitly. "You get R$ X back" on its own would read as a
    // windfall, when in fact the remaining installments keep being charged and the two offset.
    showConfirmation(
      title: "cancellation.confirm.title".localized,
      message: String(
        format: count == 1
          ? "cancellation.confirm.message.singular".localized
          : "cancellation.confirm.message.plural".localized,
        count, amount.currencyString),
      okTitle: "cancellation.confirm.action".localized
    ) { [weak self] in
      guard let self = self else { return }
      switch self.viewModel.cancelPurchase() {
      case .success(let refundId):
        self.flowDelegate?.didCancelInstallmentPurchase(refundId: refundId)
      case .failure(let error):
        self.showErrorAlert(message: "cancellation.error.generic".localized)
        logError("Cancelling installment purchase failed: \(error)")
      }
    }
  }

  func didTapUndoCancellation() {
    showConfirmation(
      title: "cancellation.undo.title".localized,
      message: "cancellation.undo.message".localized,
      okTitle: "cancellation.undo.action".localized
    ) { [weak self] in
      guard let self = self else { return }
      switch self.viewModel.undoCancellation() {
      case .success:
        // The credit is gone, so this screen has nothing left to show.
        Haptics.play(.deleted)
        self.flowDelegate?.didDeleteTransaction()
      case .failure(let error):
        self.showErrorAlert(message: error.localizedDescription)
      }
    }
  }

  private func deleteTransaction() {
    contentView.startDeleteLoading()
    viewModel.deleteTransactionAsync { [weak self] result in
      self?.contentView.stopDeleteLoading()
      switch result {
      case .success:
        Haptics.play(.deleted)
        self?.flowDelegate?.didDeleteTransaction()
      case .failure(let error):
        self?.showErrorAlert(message: error.localizedDescription)
      }
    }
  }

  private func showErrorAlert(message: String) {
    showConfirmation(
      title: "alert.error".localized,
      message: message,
      okTitle: "alert.ok".localized,
      cancelTitle: "",
      onOk: {}
    )
  }

  private func showInstallmentDeletionOptions(
    transaction: Transaction, transactionType: TransactionComplexityType
  ) {
    let content = getDeletionPromptContent(for: transactionType)

    let alertController = UIAlertController(
      title: content.title,
      message: content.message,
      preferredStyle: .alert
    )

    let deleteCurrentAction = UIAlertAction(
      title: content.currentTitle,
      style: .default
    ) { [weak self] _ in
      self?.performInstallmentDeletion(transaction: transaction, cleanupOption: .currentSelection)
    }

    let deleteFutureAction = UIAlertAction(
      title: content.futureTitle,
      style: .default
    ) { [weak self] _ in
      self?.performInstallmentDeletion(transaction: transaction, cleanupOption: .futureOnly)
    }

    let cancelAction = UIAlertAction(
      title: "alert.cancel".localized,
      style: .cancel
    )

    let deleteAllAction = UIAlertAction(
      title: content.allTitle,
      style: .destructive
    ) { [weak self] _ in
      self?.performInstallmentDeletion(transaction: transaction, cleanupOption: .all)
    }

    alertController.addAction(deleteCurrentAction)
    if let title = RepeatSeries.oneDayTitle(for: transaction.id, deleting: true) {
      alertController.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
        self?.performInstallmentDeletion(transaction: transaction, cleanupOption: .futureThisDay)
      })
    }
    alertController.addAction(deleteFutureAction)
    alertController.addAction(deleteAllAction)
    alertController.addAction(cancelAction)

    present(alertController, animated: true)
  }

  private func performInstallmentDeletion(
    transaction: Transaction, cleanupOption: RecurringCleanupOption
  ) {
    guard let transactionId = transaction.id else {
      showErrorAlert(message: "Invalid transaction ID")
      return
    }

    contentView.startDeleteLoading()
    viewModel.deleteTransactionWithOptionAsync(
      transactionId: transactionId, option: cleanupOption
    ) { [weak self] result in
      self?.contentView.stopDeleteLoading()
      switch result {
      case .success:
        Haptics.play(.deleted)
        self?.flowDelegate?.didDeleteTransaction()
      case .failure(let error):
        self?.showErrorAlert(message: error.localizedDescription)
      }
    }
  }

  private func getDeletionPromptContent(for transactionType: TransactionComplexityType)
    -> DeletionPromptContent
  {
    switch transactionType {
    case .recurringParent, .recurringInstance:
      return DeletionPromptContent(
        title: "recurring.delete.title".localized,
        message: "recurring.delete.message".localized,
        currentTitle: "recurring.delete.current".localized,
        futureTitle: "recurring.delete.future".localized,
        allTitle: "recurring.delete.all".localized  // Enable "All Occurrences" option
      )
    case .installmentParent, .installmentInstance:
      return DeletionPromptContent(
        title: "installment.delete.title".localized,
        message: "installment.delete.message".localized,
        currentTitle: "installment.delete.current".localized,
        futureTitle: "installment.delete.remaining".localized,
        allTitle: "installment.delete.all".localized
      )
    case .simple:
      return DeletionPromptContent(
        title: "transaction.delete.title".localized,
        message: "delete.confirmation".localized,
        currentTitle: "alert.delete".localized,
        futureTitle: "alert.delete".localized,
        allTitle: "alert.delete".localized
      )
    }
  }
}

private struct DeletionPromptContent {
  let title: String
  let message: String
  let currentTitle: String
  let futureTitle: String
  let allTitle: String?  // Optional - not all transaction types have "delete all" option
}

// MARK: - Foreign-currency income

extension TransactionDetailsViewController {
  func didTapSendToWallet() {
    guard let wallet = WalletService.shared.wallets().first else { return }
    WalletNavigator.present(
      TransferFormViewController(from: .main, to: .wallet(wallet.uuid), sentMinor: viewModel.transaction.amount),
      from: self)
  }

  /// "Enter final value", at any time. The typed value locks this row: rate updates and the payday
  /// lock leave it alone. Only this row changes, never the other months of its series.
  func didTapEnterAmountReceived() {
    if viewModel.walletCurrency != nil { return enterWalletFinalValue() }
    guard GroupLockedAction.ensure(.transactions, id: viewModel.transaction.id, delete: false, from: self),
      let id = viewModel.transaction.id, let fx = viewModel.transaction.foreign
    else { return }
    let app = AppConfig.currencyCode
    // A split income: the final value is only for the share that stayed in the main account (the
    // money the bank converted). With nothing left there, it is for the whole income.
    let parts = WalletService.shared.splitParts(incomeId: id).map(\.sourceMinor)
    let restMinor = fx.amount - parts.reduce(0, +)
    guard restMinor >= 0 else { return }
    let legs = restMinor == 0 ? 0 : WalletService.shared.splitTotals()[id]?.mainMinor ?? 0
    askFinalValue(
      foreignText: ForeignCurrencyService.format(amountMinor: restMinor == 0 ? fx.amount : restMinor, currency: fx.currency),
      currentMinor: viewModel.transaction.amount - legs,
      onSave: { [weak self] typed in
        // Read again: a rate pass or sync may have written the row while the question was open.
        guard let self, let now = DBHelper.shared.fetchForeignAmounts()[id],
          let result = FxEditPlanner.received(
            old: now, typedAmount: typed, appCurrency: app, splitPartsMinor: parts)
        else { return }
        ForeignCurrencyService.shared.save(result, transactionId: id)
        self.refreshTransactionData()
      },
      onUseRate: !fx.isReceivedAmount ? nil : { [weak self] in
        guard let self,
          let result = FxEditPlanner.followRateAgain(
            old: fx, appCurrency: app,
            liveRateMicros: ForeignCurrencyService.shared.cachedLatest(for: fx.currency)?.rateMicros)
        else { return }
        ForeignCurrencyService.shared.save(result, transactionId: id)
        self.refreshTransactionData()
        // A payday that came already locks again now, with that day's rate.
        Task { @MainActor [weak self] in
          await ForeignCurrencyService.shared.refresh()
          self?.refreshTransactionData()
        }
      })
  }

  /// The same for an income kept in a wallet of another currency: its value in the main currency.
  private func enterWalletFinalValue() {
    guard viewModel.canEnterWalletFinalValue, let entry = viewModel.walletEntry, let currency = viewModel.walletCurrency
    else { return }
    func save(_ value: Int?) {
      do {
        try WalletService.shared.setFinalValue(uuid: entry.uuid, mainMinor: value)
        refreshTransactionData()
      } catch {
        logError("[Wallet] final value not saved: \(error)")
        let alert = UIAlertController(title: "wallet.form.failed".localized, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
        present(alert, animated: true)
      }
    }
    askFinalValue(
      foreignText: ForeignCurrencyService.format(amountMinor: entry.amountMinor, currency: currency),
      currentMinor: entry.counterAmountMinor, onSave: { save($0) },
      onUseRate: entry.hasFinalValue ? { save(nil) } : nil)
  }

  private func askFinalValue(
    foreignText: String, currentMinor: Int?, onSave: @escaping (Int) -> Void, onUseRate: (() -> Void)?
  ) {
    let app = AppConfig.currencyCode
    let alert = UIAlertController(
      title: "fx.received.title".localized, message: "fx.received.message".localized(foreignText),
      preferredStyle: .alert)
    alert.addTextField { field in
      field.keyboardType = .decimalPad
      field.placeholder = currentMinor?.currencyString
    }
    alert.addAction(UIAlertAction(title: "fx.received.save".localized, style: .default) { _ in
      if let typed = Self.minorUnits(from: alert.textFields?.first?.text ?? "", currency: app) { onSave(typed) }
    })
    if let onUseRate {
      alert.addAction(UIAlertAction(title: "fx.received.useRate".localized, style: .default) { _ in onUseRate() })
    }
    alert.addAction(UIAlertAction(title: "fx.cancel".localized, style: .cancel))
    present(alert, animated: true)
  }

  /// "28.900,00" / "28900" / "28,900.00" → minor units of `currency`.
  static func minorUnits(from text: String, currency: String) -> Int? {
    let digits = CurrencyUtils.fractionDigits(for: currency)
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.locale = .autoupdatingCurrent
    let cleaned = text.trimmingCharacters(in: .whitespaces)
    guard let number = formatter.number(from: cleaned)
      ?? Decimal(string: cleaned.replacingOccurrences(of: ",", with: ".")).map({ NSDecimalNumber(decimal: $0) })
    else { return nil }
    let value = number.decimalValue * pow(10, digits)
    let minor = FxMath.roundHalfEven(value)
    return minor > 0 ? minor : nil
  }
}
