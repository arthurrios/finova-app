//
//  TransactionDetailsViewModel.swift
//  Finova
//
//  Created by Arthur Rios on 05/09/25.
//

import Foundation
import UIKit

final class TransactionDetailsViewModel {
  private let transactionRepository: TransactionRepositoryProtocol
  private(set) var transaction: Transaction

  init(transactionRepository: TransactionRepositoryProtocol, transaction: Transaction) {
    self.transactionRepository = transactionRepository
    self.transaction = transaction
  }

  /// Set when this row is one side of money between a Personal and a family group.
  var familyTransfer: FamilyTransferLink? {
    guard walletCurrency == nil, let id = transaction.id else { return nil }
    return FamilyMoneyService.current?.link(ofTransaction: id)
  }

  /// What the screen says about it: the note, whether the person took the money, and the other row.
  var familyTransferLines: [String] {
    guard let link = familyTransfer, let group = GroupSpaceStore.load(groupId: link.groupId, db: .shared) else { return [] }
    let person = group.members.first { $0.uid == link.person }.map(GroupText.displayName) ?? ""
    return [
      link.note, FamilyMoneyService.current?.isWaiting(link) == true ? "family.transfer.waiting".localized(person) : nil,
      "family.transfer.linked".localized(group.name),
    ].compactMap { $0 }
  }

  // MARK: - Wallet mode

  /// Set when this screen shows an income or expense of a wallet (the same screen as the main
  /// account, read through `WalletTransactionRepository`). Every amount is then in this currency.
  var walletCurrency: String? { (transactionRepository as? WalletTransactionRepository)?.currency }

  /// The wallet entry behind the transaction, in wallet mode.
  var walletEntry: WalletEntry? {
    guard walletCurrency != nil, let id = transaction.id, let uuid = WalletLedger.entryUuid(forId: id) else { return nil }
    return WalletService.shared.entry(uuid: uuid)
  }

  /// An income in a wallet of another currency has a value in the main currency the user can type.
  var canEnterWalletFinalValue: Bool {
    guard let entry = walletEntry, let currency = walletCurrency else { return false }
    return entry.kind == .income && entry.transferUuid == nil && currency != AppConfig.currencyCode
  }

  func deleteTransaction() -> Result<Void, Error> {
    guard let transactionId = transaction.id else {
      return .failure(
        NSError(
          domain: "TransactionDetails", code: 1,
          userInfo: [NSLocalizedDescriptionKey: "Invalid transaction ID"]))
    }

    do {
      try transactionRepository.deleteTransactionAndRelated(id: transactionId)

      return .success(())
    } catch {
      return .failure(error)
    }
  }

  func deleteTransactionWithOption(transactionId: Int, option: RecurringCleanupOption) -> Result<
    Void, Error
  > {
    do {
      // Use the same logic as the transactions table for consistency
      let allTransactions = transactionRepository.fetchAllTransactions()
      guard let transaction = allTransactions.first(where: { $0.id == transactionId }) else {
        return .failure(TransactionError.transactionNotFound)
      }

      // Handle simple transactions directly
      if transaction.isRecurring != true && transaction.parentTransactionId == nil
        && transaction.hasInstallments != true
      {
        try transactionRepository.delete(id: transactionId)
      } else {
        // For complex transactions, use the repository method that handles cleanup properly
        try transactionRepository.deleteTransactionWithOption(id: transactionId, option: option)
      }

      return .success(())
    } catch {
      return .failure(error)
    }
  }

  func deleteTransactionAsync(completion: @escaping (Result<Void, Error>) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else { return }
      let result = self.deleteTransaction()
      DispatchQueue.main.async { completion(result) }
    }
  }

  func deleteTransactionWithOptionAsync(
    transactionId: Int, option: RecurringCleanupOption,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else { return }
      let result = self.deleteTransactionWithOption(transactionId: transactionId, option: option)
      DispatchQueue.main.async { completion(result) }
    }
  }

  // MARK: - Lost series

  /// The months this single row can be linked with, or nil when there is nothing to link.
  func looseSeriesPlan() -> LooseSeriesPlan? {
    guard walletCurrency == nil, let id = transaction.id,
      let repo = transactionRepository as? TransactionRepository
    else { return nil }
    return LooseSeriesLinker(repo: repo).plan(from: id)
  }

  func linkLooseSeries(
    _ plan: LooseSeriesPlan, repeats: Bool, completion: @escaping (Result<Void, Error>) -> Void
  ) {
    RecurringTransactionManager().linkLooseSeries(plan, repeats: repeats, completion: completion)
  }

  /// Old single copies next to a repeat, opened from the repeat or from one of the copies.
  func oldCopiesPlan() -> OldCopiesPlan? {
    guard walletCurrency == nil, let id = transaction.id,
      let repo = transactionRepository as? TransactionRepository
    else { return nil }
    let linker = LooseSeriesLinker(repo: repo)
    return linker.oldCopies(besides: id) ?? linker.oldCopies(from: id)
  }

  func deleteOldCopies(
    _ plan: OldCopiesPlan, keepOldAmounts: Bool, completion: @escaping (Result<Void, Error>) -> Void
  ) {
    RecurringTransactionManager().deleteOldCopies(plan, keepOldAmounts: keepOldAmounts, completion: completion)
  }

  // MARK: - Family groups

  /// Who added this row and who changed what since. Nil for a personal row.
  func groupHistory(db: DBHelper = .shared) -> GroupRowHistory? {
    let me = UIDUserDefaultsManager.shared.currentUserUID
    if walletCurrency != nil {
      guard let entry = walletEntry else { return nil }
      return GroupRowHistoryReader.load(table: "wallet_entries", localTable: "WalletEntries", uuid: entry.uuid,
                                        me: me, db: db)
    }
    guard let id = transaction.id,
          let uuid = db.queryRows("SELECT uuid FROM Transactions WHERE id = ?;", [id]).first?["uuid"] as? String
    else { return nil }
    return GroupRowHistoryReader.load(table: "transactions", localTable: "Transactions", uuid: uuid, me: me, db: db)
  }

  func getFormattedAmount() -> String {
    return transaction.amount.currencyString(in: walletCurrency)
  }

  func getFormattedDate() -> String {
    return DateFormatter.displayDate.string(from: transaction.date)
  }

  func getCategoryDisplayName() -> String {
    return transaction.category.displayName
  }

  func getTransactionTypeColor() -> UIColor {
    return transaction.type == .income ? Colors.mainGreen : Colors.mainRed
  }

  func getCreditCard() -> CreditCard? {
    guard let cardId = transaction.creditCardId else { return nil }
    return CreditCardRepository().fetchCard(byId: cardId)
  }

  // MARK: - Statement Move

  func isCreditCardTransaction() -> Bool {
    return transaction.creditCardId != nil && transaction.isCreditCardStatement != true
  }

  func getCurrentStatement() -> CreditCardStatement? {
    guard let stmtId = transaction.statementId else { return nil }
    guard let cardId = transaction.creditCardId else { return nil }
    let statements = StatementRepository().fetchStatements(forCardId: cardId)
    return statements.first(where: { $0.id == stmtId })
  }

  func getAvailableStatements() -> [CreditCardStatement] {
    guard let cardId = transaction.creditCardId else { return [] }
    let statements = StatementRepository().fetchStatements(forCardId: cardId)
    return statements.sorted { $0.closingDate < $1.closingDate }
  }

  /// Returns month options (past 6 through future 2) for the move-to-statement picker.
  /// Each entry is a `(label, Date)` where `Date` is the 1st of that month.
  ///
  /// Each option is named by the DUE month of the statement it moves to, as the details row names
  /// the current one. Naming it by the month itself (the closing month) gave two statements the
  /// same name on a card due on or before its closing day (closes the 25th, due the 5th): the row
  /// said "November" while "November" in the list meant the invoice due in December. The option
  /// that lands on the current statement is left out, since it moves nothing.
  func getMonthOptionsForMove() -> [(label: String, firstOfMonth: Date)] {
    let calendar = Calendar.current
    let now = Date()
    let formatter = DateFormatter.monthYearFormatter
    let card = getCreditCard()
    let service = CreditCardService()
    var options: [(label: String, firstOfMonth: Date)] = []

    for offset in -6...2 {
      guard let refDate = calendar.date(byAdding: .month, value: offset, to: now) else { continue }
      let components = calendar.dateComponents([.year, .month], from: refDate)
      guard let firstOfMonth = calendar.date(from: components) else { continue }

      var labelDate = firstOfMonth
      let routingDate = service.routingDate(forStatementMonthOf: firstOfMonth)
      if let card = card {
        // Looked up, never created: the target is only created once the user picks it.
        if let target = service.getExistingStatement(for: card, transactionDate: routingDate) {
          if target.id == transaction.statementId { continue }
          labelDate = target.dueDate
        } else {
          labelDate = service.calculateDueDate(
            closingDate: service.calculateClosingDate(card: card, transactionDate: routingDate),
            card: card)
        }
      }
      options.append((label: formatter.string(from: labelDate), firstOfMonth: firstOfMonth))
    }

    return options
  }

  /// Moves a transaction to a statement for the given month, creating the statement if needed.
  func moveToStatementForMonth(_ firstOfMonth: Date) {
    guard let cardId = transaction.creditCardId else { return }
    guard let userId = AuthenticationManager.shared.currentUser?.uid else { return }
    let cardRepo = CreditCardRepository()
    guard let card = cardRepo.fetchCard(byId: cardId) else { return }

    let ccService = CreditCardService()
    guard let targetStatement = ccService.getOrCreateStatement(
      for: card, transactionDate: CreditCardService().routingDate(forStatementMonthOf: firstOfMonth), userId: userId
    ) else { return }

    moveToStatement(targetStatement)
  }

  func moveToStatement(_ targetStatement: CreditCardStatement) {
    guard let txId = transaction.id,
          let cardId = transaction.creditCardId,
          let targetId = targetStatement.id else { return }

    let creditCardService = CreditCardService()
    let repo = transactionRepository as? TransactionRepository ?? TransactionRepository()

    creditCardService.moveTransactionToStatement(
      transactionId: txId,
      creditCardId: cardId,
      toStatementId: targetId,
      fromStatementId: transaction.statementId,
      transactionRepo: repo
    )

    // Refresh transaction from DB to pick up the new statementId
    refreshTransaction()

  }

  func getTransactionModeDescription() -> String {
    switch transaction.mode {
    case .normal:
      return "transaction.mode.normal".localized
    case .recurring:
      return "transaction.mode.recurring".localized
    case .installments:
      if let installmentNumber = transaction.installmentNumber,
        let totalInstallments = transaction.totalInstallments
      {
        return String(
          format: "transaction.mode.installment".localized, installmentNumber, totalInstallments)
      }
      return "transaction.mode.installments".localized
    }
  }

  func getRelatedInstallments() -> [Transaction] {
    // If this is an installment transaction, find all related installments
    guard transaction.mode == .installments else { return [] }

    // Get the parent transaction ID (either this transaction's parent or this transaction itself if it's the parent)
    let parentId: Int?
    if let currentParentId = transaction.parentTransactionId {
      parentId = currentParentId
    } else if transaction.hasInstallments == true {
      parentId = transaction.id
    } else {
      return []
    }

    guard let targetParentId = parentId else { return [] }

    // Fetch all transactions and filter for the same parent
    let allTransactions = transactionRepository.fetchAllTransactions()
    var relatedInstallments = allTransactions.filter { tx in
      // Only include actual installment transactions (not the parent)
      return tx.parentTransactionId == targetParentId && tx.installmentNumber != nil
        && tx.totalInstallments != nil
    }

    // If no installments found with the current parent ID, try to find by title and date
    // This handles cases where the parent ID changed after an update
    if relatedInstallments.isEmpty {
      // Look for installments with the same title and total installments count
      if let totalInstallments = transaction.totalInstallments {
        relatedInstallments = allTransactions.filter { tx in
          return tx.title == transaction.title && tx.totalInstallments == totalInstallments
            && tx.installmentNumber != nil && tx.mode == .installments
        }
      }
    }

    // Sort by installment number
    return relatedInstallments.sorted { first, second in
      guard let firstInstallment = first.installmentNumber,
        let secondInstallment = second.installmentNumber
      else {
        return false
      }
      return firstInstallment < secondInstallment
    }
  }

  // MARK: - Early Installment Payment

  private let earlyPaymentService = EarlyPaymentService()

  /// How many installments of this series could still be brought forward. Zero hides the entry point.
  func getPayableInstallmentCount() -> Int {
    // Early payment moves installments between card statements; a wallet has none (yet).
    guard walletCurrency == nil else { return 0 }
    return earlyPaymentService.payableInstallments(for: transaction).count
  }

  /// True when this transaction is itself the debit created by an early payment.
  func isEarlyPayment() -> Bool {
    earlyPaymentService.isEarlyPayment(transaction)
  }

  /// The installments this debit paid for, in installment order. Empty unless it is an early payment.
  func getIncludedInstallments() -> [Transaction] {
    guard let id = transaction.id, isEarlyPayment() else { return [] }
    return earlyPaymentService.settledInstallments(forPayment: id)
  }

  /// Installments of this series that are still owed — everything not paid early.
  func getOutstandingInstallments() -> [Transaction] {
    getRelatedInstallments().excludingEarlyPaidInstallments()
  }

  func hasEarlyPaidInstallments() -> Bool {
    getOutstandingInstallments().count != getRelatedInstallments().count
  }

  /// Undoes an early payment: the installments return to their own statements and the debit is
  /// deleted. Reported as a `Result` so the screen can distinguish "done, pop back" from a failure.
  func undoEarlyPayment() -> Result<Void, Error> {
    guard let id = transaction.id else { return .failure(TransactionError.transactionNotFound) }
    do {
      try earlyPaymentService.cancelEarlyPayment(paymentId: id)
      return .success(())
    } catch {
      return .failure(error)
    }
  }

  // MARK: - Installment Purchase Cancellation

  private let cancellationService = InstallmentCancellationService()

  /// Whether the remainder of this purchase can still be cancelled.
  func canCancelPurchase() -> Bool {
    cancellationService.canCancel(transaction)
  }

  /// What would be credited back: the total of everything still to be billed.
  func getCancellationRefundAmount() -> Int {
    cancellationService.refundAmount(for: transaction)
  }

  func getRefundableInstallmentCount() -> Int {
    cancellationService.refundableInstallments(for: transaction).count
  }

  /// True when this transaction is the credit produced by cancelling a purchase.
  func isCancellationRefund() -> Bool {
    cancellationService.isCancellationRefund(transaction)
  }

  /// The installments this credit refunds, in installment order.
  func getRefundedInstallments() -> [Transaction] {
    guard let id = transaction.id, isCancellationRefund() else { return [] }
    return cancellationService.refundedInstallments(forRefund: id)
  }

  /// Whether the purchase this installment belongs to has already been cancelled.
  func isPurchaseCancelled() -> Bool {
    cancellationService.isCancelled(transaction)
  }

  func cancelPurchase() -> Result<Int, Error> {
    do {
      return .success(try cancellationService.cancelPurchase(for: transaction))
    } catch {
      return .failure(error)
    }
  }

  func undoCancellation() -> Result<Void, Error> {
    guard let id = transaction.id else { return .failure(TransactionError.transactionNotFound) }
    do {
      try cancellationService.undoCancellation(refundId: id)
      return .success(())
    } catch {
      return .failure(error)
    }
  }

  func getTransactionType(for transactionToCheck: Transaction) -> TransactionComplexityType {
    guard let transactionId = transactionToCheck.id else { return .simple }

    // Check if this is a recurring transaction instance
    if let parentId = transactionToCheck.parentTransactionId {
      // Special case: if parentTransactionId points to itself, treat it as a parent transaction
      if parentId == transactionId {
        // Continue to parent transaction checks below
      } else {
        let allTransactions = transactionRepository.fetchAllTransactions()
        let parentTransaction = allTransactions.first(where: { $0.id == parentId })

        if let parentTransaction {
          return .instance(of: transactionToCheck, parent: parentTransaction)
        }
        return .installmentInstance
      }
    }

    // Check if this is a parent recurring transaction
    if transactionToCheck.isRecurring == true {
      return .recurringParent
    }

    // Special case: if mode is recurring but isRecurring is false (data corruption), treat as recurring parent
    if transactionToCheck.mode == .recurring && transactionToCheck.isRecurring != true {
      return .recurringParent
    }

    // Check if this is a parent installment transaction (only if not recurring)
    if transactionToCheck.hasInstallments == true && transactionToCheck.isRecurring != true {
      return .installmentParent
    }

    return .simple
  }

  func refreshTransaction() {
    // Reload the transaction from the repository to get fresh data
    guard let transactionId = transaction.id else { return }

    let allTransactions = transactionRepository.fetchAllTransactions()

    // For installment transactions, we need to find the updated transaction by parent ID and installment number
    // since the individual installment IDs change when we recreate the installment series
    if transaction.mode == .installments,
      let parentId = transaction.parentTransactionId,
      let installmentNumber = transaction.installmentNumber
    {
      // First try to find by the same parent ID and installment number
      if let updatedTransaction = allTransactions.first(where: {
        $0.parentTransactionId == parentId && $0.installmentNumber == installmentNumber
      }) {
        self.transaction = updatedTransaction
        return
      }

      // If not found, the parent ID might have changed. Look for any installment with the same title and date
      if let updatedTransaction = allTransactions.first(where: {
        $0.title == transaction.title && $0.installmentNumber == installmentNumber
          && $0.mode == .installments
          && Calendar.current.isDate($0.date, inSameDayAs: transaction.date)
      }) {
        self.transaction = updatedTransaction
        return
      }
    } else {
      // For normal and recurring transactions, find by ID
      if let updatedTransaction = allTransactions.first(where: { $0.id == transactionId }) {
        self.transaction = updatedTransaction
      }
    }
  }

  func refreshRelatedInstallments() {
    // Force refresh of related installments data
    // This is called after updating installment transactions to ensure the additional details are correct
    if transaction.mode == .installments {
      _ = getRelatedInstallments()
    }
  }
}
