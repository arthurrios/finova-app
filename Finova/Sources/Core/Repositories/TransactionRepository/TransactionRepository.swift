//
//  TransactionRepository.swift
//  FinanceApp
//
//  Created by Arthur Rios on 11/05/25.
//

import Foundation

final class TransactionRepository: TransactionRepositoryProtocol {
  /// Injectable so tests can point two repositories at two genuinely separate databases.
  /// Production always uses `.shared`.
  private let db: DBHelper
  /// The space this repository reads and writes. Nil = the ACTIVE space (`ActiveSpace`), read on
  /// every call, so every screen follows the space switcher. Pinned only by paths that must stay
  /// in one space whatever is on screen (personal reminders, tests).
  private let scopeProvider: () -> LedgerScope

  init(db: DBHelper = .shared, scope: LedgerScope? = nil) {
    self.db = db
    self.scopeProvider = scope.map { pinned in { pinned } } ?? { .active }
  }

  /// A repository that always reads the signed-in login's PERSONAL space, whatever is on screen
  /// (personal reminders: switching to a group must not drop them).
  static func personal(db: DBHelper = .shared) -> TransactionRepository {
    let repo = TransactionRepository(db: db, scopeProvider: { .personal })
    return repo
  }

  private init(db: DBHelper, scopeProvider: @escaping () -> LedgerScope) {
    self.db = db
    self.scopeProvider = scopeProvider
  }

  /// The space of this call.
  var scope: LedgerScope { scopeProvider() }

  // MARK: - In-Memory Cache
  private static var cachedTransactions: [Transaction]?
  /// The database this repository reads.
  var database: DBHelper { db }

  /// The scope the cached rows were read for (`LedgerScope.cacheKey`).
  private static var cacheUserUID: String?
  /// The database the cached rows came from. The cache is static, so without this a repository on
  /// one database could return rows read from another (for the same uid). Production has only
  /// `.shared`; tests use their own files while app-host observers read `.shared` in the background.
  private static weak var cacheDB: DBHelper?

  static func invalidateCache() {
    cachedTransactions = nil
    cacheUserUID = nil
    cacheDB = nil
  }

  /// The debits that paid a statement, in this repository's database. See
  /// `excludingStatementPayments`.
  /// Rows that move money between the user's own places and so are never spending: statement
  /// payments, and the main-currency legs of wallet transfers. They still count in the balance;
  /// every "used" / budget-usage / spend-history reader removes them with
  /// `excludingStatementPayments`.
  func statementPaymentDebitIds() -> Set<Int> {
    db.statementPaymentDebitIds().union(db.walletTransferLegIds())
  }

  func fetchTransactions() -> [Transaction] {
    let allTransactions = fetchAllTransactions()

    let filteredTransactions = allTransactions.filter { transaction in
      if transaction.isRecurring == true && transaction.parentTransactionId == nil {
        return false
      }
      if transaction.hasInstallments == true && transaction.parentTransactionId == nil {
        return false
      }
      return true
    }

    return filteredTransactions
  }

  func insertTransaction(_ transaction: TransactionModel) throws {
    try GroupWriteGate.checkCreate(.transactions)
    Self.invalidateCache()
    try db.insertTransaction(transaction)
    NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
  }

  /// What an import batch actually wrote.
  struct ImportInsertOutcome {
    let inserted: [(localId: Int, uuid: String)]
    /// True if the caller cancelled partway. Whatever had already committed is still in `inserted`,
    /// so the caller can undo exactly that much.
    let cancelled: Bool
  }

  /// A chunk failed after earlier chunks had already committed. `inserted` holds exactly those
  /// committed rows, so the caller can record them and take them back out (B8).
  struct PartialImportInsertError: Error {
    let inserted: [(localId: Int, uuid: String)]
    let underlying: Error
  }

  /// Writes an imported batch: chunked, one transaction per chunk, one notification for the lot.
  ///
  /// `insertTransaction` is the wrong tool at this size for three separate reasons, all of which
  /// this method fixes: it posts `.transactionDataChanged` per row (a thousand full ledger re-reads
  /// on the main thread), it prepares and finalizes a statement per row, and it calls
  /// `SyncChangeTracker.markDirty()` per row from inside whatever transaction is open. See
  /// `DBHelper.insertTransactionsBatch` for why that last one is the dangerous one.
  ///
  /// Every row is stamped with one identical `appliedAt`, which is what lets a later rollback
  /// distinguish "untouched since the import" from "the user has edited this" by exact equality.
  ///
  /// Chunked rather than run as a single transaction so that cancelling, or crashing, leaves a whole
  /// number of committed chunks rather than an all-or-nothing outcome on a long operation. The
  /// cancellation check sits BETWEEN chunks only — a chunk is one transaction, and interrupting it
  /// midway is what `inTransaction`'s ROLLBACK already handles.
  func insertImportedBatch(
    _ rows: [TransactionModel],
    batchUuid: String,
    appliedAt: Date,
    chunkSize: Int = 200,
    isCancelled: () -> Bool = { false },
    beforeChunk: (_ chunkIndex: Int) throws -> Void = { _ in },
    progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }
  ) throws -> ImportInsertOutcome {
    guard !rows.isEmpty else { return ImportInsertOutcome(inserted: [], cancelled: false) }

    Self.invalidateCache()

    let stampedAt = Int(appliedAt.timeIntervalSince1970)
    var inserted: [(localId: Int, uuid: String)] = []
    inserted.reserveCapacity(rows.count)
    var cancelled = false

    var offset = 0
    while offset < rows.count {
      if isCancelled() { cancelled = true; break }

      let chunk = Array(rows[offset..<min(offset + chunkSize, rows.count)])
      // Minted here rather than left to the SQL backstop trigger so the caller gets the uuids back
      // and can record batch membership without a second read.
      let uuids = chunk.map { _ in UUID().uuidString }

      var chunkResult: [(localId: Int, uuid: String)] = []
      do {
        try beforeChunk(offset / chunkSize)
        try db.inTransaction {
          chunkResult = try db.insertTransactionsBatch(
            chunk, uuids: uuids, importBatchUuid: batchUuid, stampedAt: stampedAt)
        }
      } catch {
        // The failed chunk rolled back as a unit; the chunks before it did not. Say which.
        Self.invalidateCache()
        if !inserted.isEmpty {
          NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
        }
        throw PartialImportInsertError(inserted: inserted, underlying: error)
      }
      inserted.append(contentsOf: chunkResult)

      offset += chunk.count
      progress(inserted.count, rows.count)
    }

    Self.invalidateCache()

    // One notification for the whole batch, posted once every chunk has committed.
    if !inserted.isEmpty {
      NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
    }

    return ImportInsertOutcome(inserted: inserted, cancelled: cancelled)
  }

  func delete(id: Int) throws {
    try deleteBatch(ids: [id])
  }

  /// `leaveTombstone: false` is only for a generated month that is no longer part of its series
  /// (the series got shorter). That is not a user delete: a tombstone would stop the month from
  /// coming back if the series gets longer again. The row is removed, and the delete trigger still
  /// records `_deleted` for its uuid. Rows CloudKit knows keep the old pendingDelete path.
  func delete(id: Int, leaveTombstone: Bool) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      try deleteBatch(ids: [id], leaveTombstone: leaveTombstone)
    }
  }

  /// Deletes several transactions as one unit.
  ///
  /// Series deletions ("this and remaining", "all occurrences") remove tens of rows at once. Doing
  /// that through repeated single deletes meant one cache invalidation, one statement recalculation
  /// and one `transactionDataChanged` broadcast *per row* — so a 36-month series fired 36 UI
  /// refreshes, each re-reading the whole ledger, and left the screen showing a half-deleted series
  /// in between.
  ///
  /// The per-row work is identical to `delete(id:)`; only the shared aftermath is hoisted out and run
  /// once.
  ///
  /// Deliberately NOT wrapped in `db.inTransaction`. That was the obvious next step — a partial
  /// failure would roll the whole batch back — but it silently lost deletes: rows that had been
  /// removed reappeared. The per-row writes go through `executeSyncUpdate`, which pokes
  /// `SyncChangeTracker` and wakes the sync engine on another thread mid-transaction, so an outer
  /// BEGIN/COMMIT around them is not currently safe. Losing a delete is far worse than not having
  /// atomicity here, so this stays a plain loop until that interaction is untangled.
  func deleteBatch(ids requested: [Int], leaveTombstone: Bool = true) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      guard !requested.isEmpty else { return }
      // Family groups (layer 1): a member without the delete switch for any of these rows deletes
      // none of them. Checked before the first write.
      try GroupWriteGate.checkRows(.transactions, ids: requested, delete: true)
      Self.invalidateCache()

      // An income split across wallets takes its parts with it: a part left behind would keep taking
      // money out of the main balance for an income that no longer exists. A series delete ("this and
      // future", "all") reaches here with exactly the months it removes, so only their parts go. A
      // single delete that keeps the parts unlinks them first (`WalletService.releaseSplit`).
      // The other side of a transfer with a family group goes too (`FamilyMoneyService`).
      let family = try DeleteAct.currentAccount.map { try FamilyMoneyService(account: $0, db: db).alsoDelete(requested) } ?? []
      let ids = requested + (splitPartLegIds(ofIncomeIds: requested) + family).filter { !requested.contains($0) }

      // Statement links have to be read before the rows go.
      let doomed = Set(ids)
      let affectedStatementIds = Set(
        fetchAllTransactions()
          .filter { $0.id.map(doomed.contains) ?? false }
          .compactMap { $0.statementId }
      )

      // Hoisted out of the loop for the same reason as everything else here, but with sharper teeth:
      // `removePendingNotificationRequests` makes a synchronous mach round-trip despite its
      // documentation, so one call per row is one XPC round-trip per row. At a few hundred rows — a
      // rolled-back CSV import, a long series — that saturates the connection and blocks indefinitely
      // on any host where the notification daemon is not answering.
      TransactionNotificationManager.shared.cancelNotifications(for: ids)

      // A wallet transfer is two legs; removing the main one from any screen removes the wallet one
      // too, so neither balance keeps half a transfer.
      let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
      let transferUuids = db.queryRows(
        "SELECT DISTINCT wallet_transfer_uuid AS t FROM Transactions WHERE id IN (\(marks)) AND wallet_transfer_uuid IS NOT NULL;",
        ids).compactMap { $0["t"] as? String }

      for id in ids {
        try deleteRow(id: id, leaveTombstone: leaveTombstone)
      }

      if !transferUuids.isEmpty {
        let tMarks = Array(repeating: "?", count: transferUuids.count).joined(separator: ",")
        db.runStatement("""
          UPDATE WalletEntries SET is_deleted = 1, updated_at = ?, sync_status = 'pending'
           WHERE transfer_uuid IN (\(tMarks));
          """, [Int(Date().timeIntervalSince1970)] + transferUuids)
        NotificationCenter.default.post(name: .walletDataChanged, object: nil)
      }

      Self.invalidateCache()

      for stmtId in affectedStatementIds {
        CreditCardService().recalculateStatementTotal(statementId: stmtId)
      }

      NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
    }
  }

  /// Main-ledger legs of the split parts of these incomes (parts still linked to them).
  private func splitPartLegIds(ofIncomeIds incomeIds: [Int]) -> [Int] {
    let marks = Array(repeating: "?", count: incomeIds.count).joined(separator: ",")
    return db.queryRows("""
      SELECT t.id AS id FROM Transactions t JOIN WalletEntries e ON e.transfer_uuid = t.wallet_transfer_uuid
       WHERE e.split_of_tx_id IN (\(marks)) AND e.is_deleted = 0 AND (t.is_deleted IS NULL OR t.is_deleted = 0);
      """, incomeIds).compactMap { $0["id"] as? Int }
  }

  /// Removes one row and the bookkeeping that belongs to it alone. Callers are responsible for the
  /// shared aftermath — see `deleteBatch`.
  private func deleteRow(id: Int, leaveTombstone: Bool = true) throws {
    logDebug("TransactionRepository: Deleting transaction with id \(id)")

    // If this row is an early-payment debit, put the installments it covered back on their own
    // statements FIRST. Deleting it while their `settled_by_transaction_id` still pointed here would
    // erase the amount from the ledger entirely — the installments stay excluded from every total,
    // and nothing charges for them any more. Done here rather than in each caller so removal by any
    // route (details screen, statement list, swipe-to-delete, cleanup option) is covered.
    if db.isEarlyPayment(transactionId: id) {
      EarlyPaymentService(transactionRepo: self).releaseInstallments(settledBy: id)
    }

    // Same reasoning for a cancellation credit: deleting it while the installments still pointed at it
    // would leave the purchase permanently flagged as cancelled with no refund backing it, and the
    // user could never cancel it again.
    if db.isCancellationRefund(transactionId: id) {
      InstallmentCancellationService(transactionRepo: self).releaseInstallments(cancelledBy: id)
    }

    // A statement payment is a pair — the debit that moved the money and the credit that reduced the
    // invoice — and neither half makes sense alone. Deleting the debit while its credit stood would
    // leave the invoice discounted by a payment nobody made; deleting the credit while its debit stood
    // would charge for a payment the invoice no longer records. Either half taken removes the other,
    // and the statement is reopened if it owes money again. The service holds a cascade guard so the
    // partner's own delete does not come back round here.
    if db.isStatementPayment(transactionId: id) || db.statementPaymentId(transactionId: id) != nil {
      StatementPaymentService(transactionRepo: self).handleDeletion(of: id)
    }

    // Notification cancellation is NOT done here — see `deleteBatch`, which cancels the whole set in
    // one call. Per-row it is one synchronous XPC round-trip each, which a few hundred rows will
    // block on.

    // Check if this record has been synced to CloudKit
    let ckName = fetchCKRecordName(for: id)
    if ckName != nil {
      // Soft-delete: mark as deleted and pendingDelete so SyncEngine can delete from CK
      db.executeSyncUpdate(
        "UPDATE Transactions SET is_deleted = 1, sync_status = 'pendingDelete' WHERE id = ?;",
        intBindings: [id]
      )
    } else {
      // Not synced yet: still a tombstone, never a removed row (sync plan step 3b). A group row
      // is always a tombstone: a removed row can not carry its delete to the other members.
      if leaveTombstone || GroupWriteGate.isGroupRow(.transactions, id: id) {
        try db.deleteTransaction(id: id)
      } else {
        db.runStatement("DELETE FROM Transactions WHERE id = ?;", [id])
      }
    }
  }

  func fetchAllTransactions() -> [Transaction] {
    let scope = self.scope
    let key = scope.cacheKey

    if let cached = Self.cachedTransactions, Self.cacheUserUID == key, Self.cacheDB === db {
      return cached
    }

    let transactions: [Transaction]
    if scope.localUid != nil || scope.groupId != nil {
      transactions = (try? db.getTransactions(in: scope)) ?? []
    } else {
      transactions = (try? db.getTransactions()) ?? []
    }

    Self.cachedTransactions = transactions
    Self.cacheUserUID = key
    Self.cacheDB = db
    return transactions
  }

  func fetchParentInstallmentTransactions() -> [Transaction] {
    return fetchAllTransactions()
      .filter { $0.hasInstallments == true }
  }

  func fetchRecurringTransactions() -> [Transaction] {
    return fetchAllTransactions().filter { $0.isRecurring == true }
  }

  func fetchTransactionInstancesForRecurring(_ recurringId: Int) -> [Transaction] {
    return fetchAllTransactions().filter {
      $0.parentTransactionId == recurringId && $0.id != recurringId
    }
  }

  func fetchAllRecurringInstances() -> [Transaction] {
    return fetchAllTransactions().filter { $0.parentTransactionId != nil }
  }

  // MARK: - Credit Card Fields

  func updateCreditCardFields(transactionId: Int, creditCardId: Int, statementId: Int, isCreditCardStatement: Bool) throws {
    Self.invalidateCache()
    try db.updateTransactionCreditCardFields(
      transactionId: transactionId,
      creditCardId: creditCardId,
      statementId: statementId,
      isCreditCardStatement: isCreditCardStatement
    )
  }

  func clearCreditCardFields(transactionId: Int) throws {
    Self.invalidateCache()
    try db.clearTransactionCreditCardFields(transactionId: transactionId)
  }

  // MARK: - Debug Methods

  func debugDuplicateTransactions() {
    // No-op in production
  }

  func insertTransactionAndGetId(_ transaction: TransactionModel) throws -> Int {
    try GroupWriteGate.checkCreate(.transactions)
    Self.invalidateCache()
    return try db.insertTransaction(transaction)
  }

  func updateTransactionDirectly(_ transaction: TransactionModel) throws {
    if let id = transaction.data.id { try GroupWriteGate.checkRows(.transactions, ids: [id], delete: false) }
    Self.invalidateCache()
    try db.updateTransaction(transaction)

    if let txId = transaction.data.id {
      TransactionNotificationManager.shared.rescheduleNotification(for: txId)
    }
    NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
  }

  func updateParentTransactionId(transactionId: Int, parentId: Int) throws {
    Self.invalidateCache()
    try db.updateTransactionParentId(transactionId: transactionId, parentId: parentId)
  }

  func updateDescriptors(transactionId: Int, title: String, category: String, type: String) {
    Self.invalidateCache()
    db.updateTransactionDescriptors(
      transactionId: transactionId, title: title, category: category, type: type)
  }

  func updateDateAndBudgetMonth(transactionId: Int, newDateTimestamp: Int, newBudgetMonthDate: Int) {
    Self.invalidateCache()
    db.updateTransactionDateAndBudgetMonth(
      transactionId: transactionId,
      newDateTimestamp: newDateTimestamp,
      newBudgetMonthDate: newBudgetMonthDate
    )
  }

  /// Puts a card transaction's ledger date on its statement's due date WITHOUT touching the month it
  /// is budgeted against. Every statement remap goes through here rather than
  /// `updateDateAndBudgetMonth`, so no path can silently move an expense out of the month it was
  /// spent in — see `DBHelper.updateTransactionDate`.
  func updateStatementDueDate(transactionId: Int, newDateTimestamp: Int) {
    Self.invalidateCache()
    db.updateTransactionDate(
      transactionId: transactionId,
      newDateTimestamp: newDateTimestamp
    )
  }

  func updateBudgetMonthDate(transactionId: Int, newBudgetMonthDate: Int) {
    Self.invalidateCache()
    db.updateTransactionBudgetMonthDate(
      transactionId: transactionId,
      newBudgetMonthDate: newBudgetMonthDate
    )
  }

  func updateTransaction(_ transaction: TransactionModel) throws {
    if let id = transaction.data.id { try GroupWriteGate.checkRows(.transactions, ids: [id], delete: false) }
    let allTransactions = fetchAllTransactions()
    guard
      let existingTransaction = allTransactions.first(where: { $0.id == transaction.data.id })
    else {
      throw TransactionError.transactionNotFound
    }

    if existingTransaction.isRecurring == true {
      try updateAllRecurringTransactions(
        templateTransaction: transaction, existingTransaction: existingTransaction)
    } else if existingTransaction.hasInstallments == true {
      try updateAllInstallmentTransactions(
        templateTransaction: transaction, existingTransaction: existingTransaction)
    } else {
      try updateTransactionDirectly(transaction)
    }
  }

  private func updateAllRecurringTransactions(
    templateTransaction: TransactionModel, existingTransaction: Transaction
  ) throws {
    let recurringGroupId = existingTransaction.parentTransactionId ?? existingTransaction.id
    let allTransactions = fetchAllTransactions()
    let relatedTransactions = allTransactions.filter { transaction in
      transaction.id == recurringGroupId || transaction.parentTransactionId == recurringGroupId
    }

    let calendar = Calendar.current
    let newDate = Date(timeIntervalSince1970: TimeInterval(templateTransaction.data.dateTimestamp))
    let newDay = calendar.component(.day, from: newDate)

    for relatedTransaction in relatedTransactions {
      let originalDate = Date(timeIntervalSince1970: TimeInterval(relatedTransaction.dateTimestamp))
      let originalMonth = calendar.component(.month, from: originalDate)
      let originalYear = calendar.component(.year, from: originalDate)

      var dateComponents = DateComponents()
      dateComponents.year = originalYear
      dateComponents.month = originalMonth
      dateComponents.day = newDay

      let adjustedDate: Date
      if let newDateForMonth = calendar.date(from: dateComponents) {
        adjustedDate = newDateForMonth
      } else {
        let lastDayOfMonth =
          calendar.range(of: .day, in: .month, for: originalDate)?.upperBound ?? 1
        dateComponents.day = lastDayOfMonth - 1
        adjustedDate = calendar.date(from: dateComponents) ?? originalDate
      }

      try updateSingleTransactionOnly(
        id: relatedTransaction.id!,
        title: templateTransaction.data.title,
        category: TransactionCategory.stored(templateTransaction.data.category) ?? .miscellaneous,
        type: TransactionType.allCases.first(where: {
          String(describing: $0) == templateTransaction.data.type
        }) ?? .expense,
        amount: templateTransaction.data.amount,
        date: adjustedDate
      )

      if let txId = relatedTransaction.id {
        TransactionNotificationManager.shared.rescheduleNotification(for: txId)
      }
    }
  }

  private func updateAllInstallmentTransactions(
    templateTransaction: TransactionModel, existingTransaction: Transaction
  ) throws {
    let calendar = Calendar.current
    // The template's UNADJUSTED date. Rebuilding from the stored (already shifted) one would move the
    // whole series a few days further on every edit that touches the amount or the count.
    let newDate = Date(
      timeIntervalSince1970: TimeInterval(
        templateTransaction.data.unadjustedDateTimestamp
          ?? templateTransaction.data.dateTimestamp))
    let newTotalAmount = templateTransaction.data.amount
    let newNumberOfInstallments = templateTransaction.data.totalInstallments ?? 1

    let allTransactions = fetchAllTransactions()

    let mainInstallmentTransactionId: Int
    if let parentId = existingTransaction.parentTransactionId {
      if allTransactions.first(where: {
        $0.hasInstallments == true && $0.parentTransactionId == nil && $0.id == parentId
      }) != nil {
        mainInstallmentTransactionId = parentId
      } else {
        let individualInstallmentMonth = existingTransaction.budgetMonthDate
        if let fallbackMainTransaction = allTransactions.first(where: {
          $0.hasInstallments == true && $0.parentTransactionId == nil
            && $0.budgetMonthDate == individualInstallmentMonth && $0.amount == 0
        }) {
          mainInstallmentTransactionId = fallbackMainTransaction.id ?? 0
        } else {
          mainInstallmentTransactionId = parentId
        }
      }
    } else {
      mainInstallmentTransactionId = existingTransaction.id ?? 0
    }

    let relatedTransactions = allTransactions.filter { transaction in
      transaction.id == mainInstallmentTransactionId
        || transaction.parentTransactionId == mainInstallmentTransactionId
    }

    // Even split with the remainder added to installment #1, matching the creation
    // path (AddTransactionModalViewModel). A plain `total / count` silently dropped
    // the remainder, which made installment #1 change while the rest looked untouched.
    let baseAmount = newTotalAmount / newNumberOfInstallments
    let remainder = newTotalAmount % newNumberOfInstallments

    let originalCreditCardId = relatedTransactions.first(where: { $0.creditCardId != nil })?.creditCardId
    let finalCreditCardId = templateTransaction.data.creditCardId ?? originalCreditCardId
    let oldStatementIds = Set(relatedTransactions.compactMap { $0.statementId })

    // Update the parent placeholder in place (never delete it — children would then
    // point at a soft-deleted parent). Keep its amount at 0 so it never affects totals,
    // matching how the parent is created.
    let parentModel = TransactionModel(
      id: mainInstallmentTransactionId,
      title: templateTransaction.data.title,
      category: templateTransaction.data.category,
      amount: 0,
      type: templateTransaction.data.type,
      dateTimestamp: Int(newDate.timeIntervalSince1970),
      budgetMonthDate: newDate.monthAnchor,
      isRecurring: false,
      hasInstallments: true,
      parentTransactionId: nil,
      originalAmount: newTotalAmount,
      installmentNumber: nil,
      totalInstallments: newNumberOfInstallments,
      creditCardId: finalCreditCardId,
      isCreditCardStatement: finalCreditCardId != nil ? false : nil
    )
    try updateTransactionDirectly(parentModel)
    markSyncPending(for: mainInstallmentTransactionId)

    let startDate = newDate
    let creditCardService = CreditCardService()
    let creditCardRepo = CreditCardRepository()
    let uid = AuthenticationManager.shared.currentUser?.uid

    // Build & insert ALL new children FIRST. Only after every child is created do we
    // delete the old ones — so a mid-loop failure can be rolled back, never leaving a
    // half-rebuilt series (the old "delete all, then recreate one-by-one" order left a
    // partial set when any insert/statement step threw).
    var insertedChildIds: [Int] = []
    var newStatementIds: Set<Int> = []
    // Track the previous installment's statement so each installment lands in the
    // billing cycle right after the previous one (consecutive cycles), matching the
    // creation path. Per-installment date routing could collapse two into one cycle.
    var previousStatement: CreditCardStatement? = nil

    do {
      for i in 0..<newNumberOfInstallments {
        // Through `OccurrenceDateCalculator` rather than raw `byAdding: .month`, so a rebuilt series
        // lands on the same dates a freshly created one would: same day clamping for months that are
        // too short, and the same noon anchoring that keeps a date from drifting across midnight.
        let targetDate = calendar.date(byAdding: .month, value: i, to: startDate) ?? startDate
        // The template's rule is carried into every rebuilt child. Without this a rebuild - changing
        // the amount, say - would silently reset the whole series to `.exact`.
        let installment = OccurrenceDateCalculator.occurrencePair(
          from: startDate,
          targetMonth: calendar.component(.month, from: targetDate),
          targetYear: calendar.component(.year, from: targetDate),
          rule: templateTransaction.data.businessDayRule,
          calendar: calendar
        )
        let installmentAmount = i == 0 ? baseAmount + remainder : baseAmount

        let installmentModel = TransactionModel(
          id: nil,
          title: templateTransaction.data.title,
          category: templateTransaction.data.category,
          amount: installmentAmount,
          type: templateTransaction.data.type,
          dateTimestamp: Int(installment.adjusted.timeIntervalSince1970),
          budgetMonthDate: installment.unadjusted.monthAnchor,
          isRecurring: false,
          hasInstallments: false,
          parentTransactionId: mainInstallmentTransactionId,
          originalAmount: newTotalAmount,
          installmentNumber: i + 1,
          totalInstallments: newNumberOfInstallments,
          businessDayRule: templateTransaction.data.businessDayRule,
          unadjustedDateTimestamp: Int(installment.unadjusted.timeIntervalSince1970),
          seriesPeriod: installment.unadjusted.monthAnchor
        )

        let insertedId = try insertTransactionAndGetId(installmentModel)
        insertedChildIds.append(insertedId)

        if let cardId = finalCreditCardId, let card = creditCardRepo.fetchCard(byId: cardId), let uid = uid {
          let statement: CreditCardStatement?
          if let prev = previousStatement {
            statement = creditCardService.nextStatement(after: prev, for: card, userId: uid)
          } else {
            statement = creditCardService.getOrCreateStatement(for: card, transactionDate: installment.unadjusted, userId: uid)
          }
          if let statement = statement, let stmtId = statement.id {
            try updateCreditCardFields(
              transactionId: insertedId,
              creditCardId: cardId,
              statementId: stmtId,
              isCreditCardStatement: false
            )
            newStatementIds.insert(stmtId)

            // Remap the installment onto the statement due date, BOTH columns: the month it is
            // billed in is also the month whose allocation it consumes.
            let dueDateTimestamp = Int(statement.dueDate.timeIntervalSince1970)
            updateDateAndBudgetMonth(
              transactionId: insertedId,
              newDateTimestamp: dueDateTimestamp,
              newBudgetMonthDate: statement.dueDate.monthAnchor
            )

            previousStatement = statement
          }
        }
      }
    } catch {
      // Roll back the children we just created so the original series stays intact.
      for newId in insertedChildIds {
        try? delete(id: newId)
      }
      logError("Failed to rebuild installments, rolled back \(insertedChildIds.count) new children: \(error)")
      throw error
    }

    // All new children created successfully — now remove the old individual children.
    for relatedTransaction in relatedTransactions {
      guard relatedTransaction.parentTransactionId != nil else { continue }
      if let id = relatedTransaction.id {
        try delete(id: id)
      }
    }

    // Recalculate totals for every affected statement (old that lost children + new).
    for stmtId in oldStatementIds.union(newStatementIds) {
      creditCardService.recalculateStatementTotal(statementId: stmtId)
    }

    // Reschedule consolidated installment notifications after editing
    InstallmentNotificationManager.shared.rescheduleNotifications(parentTransactionId: mainInstallmentTransactionId)
  }

  func updateSingleTransactionOnly(
    id: Int,
    title: String,
    category: TransactionCategory,
    type: TransactionType,
    amount: Int,
    date: Date
  ) throws {
    try GroupWriteGate.checkRows(.transactions, ids: [id], delete: false)
    Self.invalidateCache()
    let updatedTransaction = TransactionModel(
      id: id,
      title: title,
      category: category.key,
      amount: amount,
      type: String(describing: type),
      dateTimestamp: Int(date.timeIntervalSince1970),
      budgetMonthDate: date.monthAnchor,
      isRecurring: false,
      hasInstallments: false,
      parentTransactionId: nil,
      originalAmount: amount,
      installmentNumber: nil,
      totalInstallments: nil
    )

    try db.updateSingleTransaction(updatedTransaction)
    TransactionNotificationManager.shared.rescheduleNotification(for: id)
  }

  func updateTransactionParentId(transactionId: Int, parentId: Int) throws {
    Self.invalidateCache()
    try db.updateTransactionParentId(transactionId: transactionId, parentId: parentId)
  }

  func updateIsRecurring(transactionId: Int, isRecurring: Bool) throws {
    Self.invalidateCache()
    try db.updateIsRecurring(transactionId: transactionId, isRecurring: isRecurring)
    NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
  }

  func deleteTransactionAndRelated(id: Int) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      try GroupWriteGate.checkRows(.transactions, ids: [id], delete: true)
      let allTransactions = fetchAllTransactions()
      guard let transaction = allTransactions.first(where: { $0.id == id }) else {
        throw TransactionError.transactionNotFound
      }

      switch transaction.mode {
      case .recurring:
        try deleteRecurringTransactionAndInstances(transactionId: id)
        return

      case .installments:
        let parentId = transaction.parentTransactionId ?? id
        try deleteInstallmentTransactionAndSiblings(parentId: parentId)
        return

      case .normal:
        try delete(id: id)
      }
    }
  }

  func deleteTransactionWithOption(id: Int, option: RecurringCleanupOption) throws {
    // One act for the delete brake: the other devices get a note with the row count (`DeleteAct`).
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      try GroupWriteGate.checkRows(.transactions, ids: [id], delete: true)
      let transaction = fetchAllTransactions().first { $0.id == id }

      guard let transaction = transaction else {
        throw TransactionError.transactionNotFound
      }

      let isRecurringTransaction = transaction.mode == .recurring

      // A repeat with its own rule: "this and future" and "all" reach every day of it.
      if isRecurringTransaction, option != .currentSelection, RepeatSeries.rule(of: id, db: db) != nil {
        try RepeatSeries(repo: self, db: db).delete(id: id, option: option)
        return
      }

      switch option {
      case .currentSelection:
        // Deleting only a series' first occurrence: hand the series to the next one first, or
        // deleting the parent row would end the whole series.
        // A stopped series has a head too: it points at itself and does not repeat.
        if isRecurringTransaction,
          transaction.parentTransactionId == nil || transaction.parentTransactionId == id
        {
          RecurringTransactionManager(transactionRepo: self)
            .promoteNextOccurrenceBeforeDeletingParent(id)
        }
        try delete(id: id)
        // For a recurring instance, record the deleted month so lazy generation
        // doesn't immediately recreate it.
        if isRecurringTransaction {
          let parentId = transaction.parentTransactionId ?? id
          // The occurrence SLOT, matching what regeneration checks against.
          RecurringTransactionManager.trackDeletedInstance(
            parentId: parentId, monthAnchor: transaction.seriesPeriod)
        }

      case .futureOnly, .futureThisDay:
        if isRecurringTransaction {
          try deleteFutureRecurringInstances(transactionId: id)
        } else if transaction.mode == .installments {
          try deleteFutureInstallmentInstances(transactionId: id)
        } else {
          try delete(id: id)
        }

      case .all:
        if isRecurringTransaction {
          try deleteAllRecurringTransactionOccurrences(transactionId: id)
        } else if transaction.mode == .installments {
          let parentId = transaction.parentTransactionId ?? id
          try deleteInstallmentTransactionAndSiblings(parentId: parentId)
        } else {
          try delete(id: id)
        }
      }
    }
  }

  /// Removes a recurring transaction together with every occurrence of its series.
  ///
  /// This used to delete the single row it was handed, despite the name and despite being the branch
  /// `deleteTransactionAndRelated` routes recurring transactions to — so "delete" from the details,
  /// statement and allocation screens removed one month and silently left the rest of the series
  /// behind.
  private func deleteRecurringTransactionAndInstances(transactionId: Int) throws {
    try deleteAllRecurringTransactionOccurrences(transactionId: transactionId)
  }

  /// Every row of `transaction`'s recurring series, resilient to a parent that has gone missing.
  ///
  /// A series is normally found through `parentTransactionId`. But instances are regenerated (their
  /// ids change), parents get deleted or soft-deleted, and cross-device sync can land instances whose
  /// parent row never arrived — leaving siblings that point at an id nothing else shares. Filtering on
  /// that id then matches only the row the user opened, so "this and remaining" removed exactly one
  /// occurrence and looked like it had done nothing.
  ///
  /// The broadened match is deliberately narrow: same title, amount AND category, and recurring. For a
  /// delete, matching too much is far worse than matching too little, so it only kicks in when the
  /// parent row genuinely is not there.
  private func recurringSeriesMembers(of transaction: Transaction, in all: [Transaction])
    -> [Transaction]
  {
    let groupId = transaction.parentTransactionId ?? transaction.id
    let byParent = all.filter { tx in
      guard let txId = tx.id else { return false }
      return txId == groupId || tx.parentTransactionId == groupId
    }

    let parentExists = all.contains { $0.id == groupId }
    guard !parentExists else { return byParent }

    // Scope and anchor day join the predicate so this can never reach across ledgers, and never
    // sweep up a same-title series anchored on a different day of the month. Both are components of
    // series identity everywhere else (see `SeriesFingerprint`); leaving them out here meant a delete
    // could take more than the series the user was looking at.
    let scopeById = fetchSharedGroupIds()
    let ownScope = transaction.id.flatMap { scopeById[$0] } ?? ""
    let ownDay = SeriesDay.anchorDay(of: transaction)

    let siblings = all.filter { tx in
      guard let txId = tx.id else { return false }
      guard tx.mode == .recurring, tx.title == transaction.title,
        tx.amount == transaction.amount, tx.category == transaction.category
      else { return false }
      guard (scopeById[txId] ?? "") == ownScope else { return false }
      return SeriesDay.matches(
        SeriesDay.anchorDay(of: tx), inMonthOf: tx.unadjustedDate,
        ownDay, inMonthOf: transaction.unadjustedDate)
    }

    var byId: [Int: Transaction] = [:]
    for tx in byParent + siblings {
      if let id = tx.id { byId[id] = tx }
    }

    logDebug(
      "TransactionRepository: recurring parent \(groupId.map(String.init) ?? "nil") is missing — "
        + "resolved \(byId.count) series row(s) by title+amount+category instead of \(byParent.count)")

    return Array(byId.values)
  }

  private func deleteAllRecurringTransactionOccurrences(transactionId: Int) throws {
    let allTransactions = fetchAllTransactions()
    let currentTransaction = allTransactions.first { $0.id == transactionId }

    guard let current = currentTransaction else {
      throw TransactionError.transactionNotFound
    }

    let recurringGroupId = current.parentTransactionId ?? current.id

    logDebug("TransactionRepository: Deleting all recurring occurrences for transaction \(transactionId), recurringGroupId: \(String(describing: recurringGroupId))")

    // Re-attach orphaned occurrences first, so "delete all" genuinely takes the whole series instead
    // of leaving behind rows whose parent pointer is broken.
    if let groupId = recurringGroupId {
      RecurringSeriesLinker(transactionRepo: self).repairTransactionSeries(around: groupId)
    }

    let relatedTransactions = recurringSeriesMembers(of: current, in: fetchAllTransactions())

    logDebug("TransactionRepository: Found \(relatedTransactions.count) transactions to delete")

    try deleteBatch(ids: relatedTransactions.compactMap { $0.id })

    // The whole series is gone — clear its consolidated recurring reminders (per-tx cancels
    // above don't touch the month-bucketed notifications).
    if let gid = recurringGroupId {
      RecurringNotificationManager.shared.cancelNotifications(forParent: gid)
    }
  }

  private func deleteFutureRecurringInstances(transactionId: Int) throws {
    let allTransactions = fetchAllTransactions()
    let currentTransaction = allTransactions.first { $0.id == transactionId }

    guard let current = currentTransaction else {
      throw TransactionError.transactionNotFound
    }

    let recurringGroupId = current.parentTransactionId ?? current.id
    // The occurrence SLOT, matching the EDIT path (`editRecurringTransactionsFromDateSync`) exactly.
    //
    // This used to compare `budgetMonthDate`, which agrees with the slot only while the business-day
    // rule is `.exact`. Under `.previous`/`.next` an occurrence can be pushed across a month boundary,
    // and then the two disagree — so "delete this and future" and "edit this and future" selected
    // DIFFERENT sets of rows for the same series, and an occurrence at the boundary was either
    // deleted a month early or left behind.
    let currentAnchor = current.seriesPeriod

    logDebug("TransactionRepository: Deleting future recurring instances for transaction \(transactionId), recurringGroupId: \(String(describing: recurringGroupId)), currentAnchor: \(currentAnchor)")

    // Re-attach orphaned occurrences BEFORE selecting what to delete, or a row whose parent pointer
    // is broken survives the delete and reappears as a stray.
    if let groupId = recurringGroupId {
      RecurringSeriesLinker(transactionRepo: self).repairTransactionSeries(around: groupId)
    }

    // Before we stop the parent's recurrence below, materialize any months between the
    // parent and the cutoff that were never materialized — otherwise disabling
    // recurrence would prevent those (legitimately pre-cutoff) months from ever existing.
    if let groupId = recurringGroupId {
      RecurringTransactionManager().backfillRecurringMonths(
        parentTransactionId: groupId, cutoffAnchor: currentAnchor)
    }

    let relatedTransactions = recurringSeriesMembers(of: current, in: fetchAllTransactions())
      .filter { $0.seriesPeriod >= currentAnchor }

    logDebug("TransactionRepository: Found \(relatedTransactions.count) future transactions to delete")

    try deleteBatch(ids: relatedTransactions.compactMap { $0.id })

    // Stop recurrence on EVERY parent the deleted rows belonged to, not just the group id the user's
    // instance happened to point at. Future months are generated lazily from the parent, so a parent
    // left with `is_recurring = 1` simply recreates the months that were just deleted — which is what
    // made this look like nothing had been deleted at all. A drifted series has more than one parent,
    // so stopping only one of them leaves the rest generating.
    let parentIds = Set(
      relatedTransactions.compactMap { $0.parentTransactionId ?? $0.id }
        + [recurringGroupId].compactMap { $0 })

    for parentId in parentIds {
      let remainingInstances = fetchTransactionInstancesForRecurring(parentId)

      if remainingInstances.isEmpty {
        let updatedTransactions = fetchAllTransactions()
        if updatedTransactions.first(where: { $0.id == parentId && $0.isRecurring == true }) != nil {
          logDebug("TransactionRepository: Deleting orphaned parent \(parentId)")
          try delete(id: parentId)
        }
      } else if fetchAllTransactions().contains(where: { $0.id == parentId }) {
        logDebug("TransactionRepository: Stopping future recurrence for parent \(parentId)")
        try updateIsRecurring(transactionId: parentId, isRecurring: false)
      }
    }

    // Recompute the recurring series' consolidated reminders from the REMAINING instances.
    if let gid = recurringGroupId {
      RecurringNotificationManager.shared.rescheduleNotifications(parentTransactionId: gid)
    }
  }

  private func deleteFutureInstallmentInstances(transactionId: Int) throws {
    let allTransactions = fetchAllTransactions()
    let currentTransaction = allTransactions.first { $0.id == transactionId }

    guard let current = currentTransaction else {
      throw TransactionError.transactionNotFound
    }

    let installmentGroupId = current.parentTransactionId ?? current.id
    let currentInstallmentNumber = current.installmentNumber ?? 1

    logDebug("TransactionRepository: Deleting future installment instances for transaction \(transactionId), installmentGroupId: \(String(describing: installmentGroupId)), currentInstallment: \(currentInstallmentNumber)")

    let relatedTransactions = allTransactions.filter { transaction in
      guard let txId = transaction.id else { return false }
      let isInGroup = txId == installmentGroupId || transaction.parentTransactionId == installmentGroupId
      let isFutureOrCurrent = (transaction.installmentNumber ?? 0) >= currentInstallmentNumber
      return isInGroup && isFutureOrCurrent
    }

    logDebug("TransactionRepository: Found \(relatedTransactions.count) future installments to delete")

    try deleteBatch(ids: relatedTransactions.compactMap { $0.id })

    // If no installment children remain, remove the orphaned parent placeholder so it
    // doesn't linger invisibly (the parent has installmentNumber == nil, so the loop
    // above never covers it).
    if let groupId = installmentGroupId {
      let remainingChildren = fetchAllTransactions().filter {
        $0.parentTransactionId == groupId && $0.installmentNumber != nil
      }
      if remainingChildren.isEmpty,
         fetchAllTransactions().first(where: { $0.id == groupId && $0.hasInstallments == true }) != nil {
        logDebug("TransactionRepository: Deleting orphaned installment parent \(groupId)")
        try delete(id: groupId)
      }
      // Recompute the installment series' consolidated reminders from the REMAINING children.
      InstallmentNotificationManager.shared.rescheduleNotifications(parentTransactionId: groupId)
    }
  }

  private func deleteInstallmentTransactionAndSiblings(parentId: Int) throws {
    let allTransactions = fetchAllTransactions()

    logDebug("TransactionRepository: Deleting installment transaction and siblings for parentId \(parentId)")

    let installments = allTransactions.filter { transaction in
      guard let txParentId = transaction.parentTransactionId else { return false }
      return txParentId == parentId
    }

    logDebug("TransactionRepository: Found \(installments.count) installments to delete")

    // Children and the parent placeholder go together, in one batch — a partial series deletion
    // leaves orphaned children pointing at a parent that no longer exists.
    try deleteBatch(ids: installments.compactMap { $0.id } + [parentId])

    // The whole installment series is gone — clear its consolidated reminders.
    InstallmentNotificationManager.shared.cancelNotifications(forParent: parentId)
  }

  func fetchInstallmentTransactions(parentId: Int) -> [Transaction] {
    return fetchAllTransactions().filter { $0.parentTransactionId == parentId }
  }

  // MARK: - Test Helper Methods
  func clearAllTransactionsForTesting() {
    for _ in 0..<10 {
      let remainingTransactions = fetchAllTransactions()
      if remainingTransactions.isEmpty { break }

      for transaction in remainingTransactions {
        if let id = transaction.id {
          try? delete(id: id)
        }
      }
    }
  }

  func fetchSharedGroupId(for transactionId: Int) -> String? {
    return db.fetchSingleString(
      "SELECT shared_group_id FROM Transactions WHERE id = ?;",
      intBinding: transactionId
    )
  }

  /// Every row's ledger scope in one query, as `id -> sharedGroupId`. Rows absent from the result are
  /// personal.
  ///
  /// Materialization and series relinking both need scope for EVERY row they consider — scope is a
  /// required component of series identity, or a personal series and a group series that look alike
  /// merge. Asking `fetchSharedGroupId(for:)` per row made that a full table's worth of queries
  /// inside an already-serialized write pass.
  func fetchSharedGroupIds() -> [Int: String] {
    return db.fetchSharedGroupIdsForTransactions()
  }

  // MARK: - CloudKit Sync Methods

  /// Rows awaiting a CloudKit push.
  ///
  /// `updated_at` MUST be selected here: it is the ordering key for conflict resolution on the
  /// receiving device. Without it `Transaction.updatedAt` was nil and the CK adapter stamped every
  /// pushed record with `Date()` — the *push* time — while the receiving device compared that
  /// against its own real *edit* time. Any bulk re-push that doesn't represent a user edit (mirror
  /// reconcile, credit-card repair, force re-push, group-zone migration) therefore looked newer
  /// than a genuine edit on the other device and silently reverted it.
  func fetchPendingSync() -> [Transaction] {
    if let uid = UIDUserDefaultsManager.shared.currentUserUID {
      let query = """
        SELECT id, title, category, type, amount, date, budget_month_date,
               is_recurring, has_installments, parent_transaction_id,
               installment_number, total_installments, original_amount,
               credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
               updated_at,
               business_day_rule, unadjusted_date, series_period
        FROM Transactions WHERE sync_status = 'pending' AND user_id = ? AND (is_deleted IS NULL OR is_deleted = 0);
        """
      return (try? db.executeTransactionQueryPublicText(query, textBindings: [uid])) ?? []
    }
    let query = """
      SELECT id, title, category, type, amount, date, budget_month_date,
             is_recurring, has_installments, parent_transaction_id,
             installment_number, total_installments, original_amount,
             credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
             updated_at,
             business_day_rule, unadjusted_date, series_period
      FROM Transactions WHERE sync_status = 'pending' AND (is_deleted IS NULL OR is_deleted = 0);
      """
    return (try? db.executeTransactionQueryPublic(query)) ?? []
  }

  /// Clears the pending flag after a successful push.
  ///
  /// `pushedUpdatedAt` is the `updated_at` of the snapshot that was actually sent. If the row has
  /// been edited since (its `updated_at` is now newer), the flag is LEFT pending so the newer
  /// version is pushed on the next cycle. Clearing unconditionally — the old behaviour — silently
  /// destroyed any edit the user made while the push was in flight: the row was marked 'synced'
  /// while holding values CloudKit had never seen, so it was never pushed again.
  func markAsSynced(ckRecordName: String, pushedUpdatedAt: Date? = nil) {
    Self.invalidateCache()
    // Phase 3C: CK record name is pre-stored before push, so matching by ck_record_id is sufficient
    guard let pushedUpdatedAt = pushedUpdatedAt else {
      db.executeSyncUpdate(
        "UPDATE Transactions SET sync_status = 'synced' WHERE ck_record_id = ?;",
        textBindings: [ckRecordName]
      )
      return
    }
    // COALESCE so legacy rows with no updated_at still settle instead of looping forever.
    db.executeSyncUpdate(
      "UPDATE Transactions SET sync_status = 'synced' WHERE ck_record_id = ? AND COALESCE(updated_at, 0) <= ?;",
      textBindings: [ckRecordName],
      intBindings: [Int(pushedUpdatedAt.timeIntervalSince1970)]
    )
  }

  func setCKRecordId(for localId: Int, ckRecordName: String) {
    db.executeSyncUpdate(
      "UPDATE Transactions SET ck_record_id = ? WHERE id = ? AND ck_record_id IS NULL;",
      textBindings: [ckRecordName],
      intBindings: [localId]
    )
  }

  func overwriteCKRecordId(for localId: Int, ckRecordName: String) {
    db.executeSyncUpdate(
      "UPDATE Transactions SET ck_record_id = ? WHERE id = ?;",
      textBindings: [ckRecordName],
      intBindings: [localId]
    )
  }

  /// Deletes only soft-deleted rows (is_deleted=1) with the given CK record name.
  /// Used before re-linking a live record to a group-zone CK name, to avoid
  /// two rows sharing the same ck_record_id (stale duplicate + live re-linked).
  func deleteSoftDeletedByCKRecordName(_ recordName: String) {
    Self.invalidateCache()
    db.executeSyncUpdate(
      "DELETE FROM Transactions WHERE ck_record_id = ? AND is_deleted = 1;",
      textBindings: [recordName]
    )
  }

  func insertFromCloud(_ transaction: Transaction, ckRecordName: String, parentCKRecordName: String? = nil, sharedGroupId: String? = nil) {
    Self.invalidateCache()
    let category = transaction.category.key
    let type = String(describing: transaction.type)

    // Remove any existing row with this ck_record_id to prevent duplicates
    db.executeSyncUpdate(
      "DELETE FROM Transactions WHERE ck_record_id = ?;",
      textBindings: [ckRecordName]
    )

    let query = """
      INSERT INTO Transactions
        (title, category, type, amount, date, budget_month_date,
         is_recurring, has_installments, parent_transaction_id,
         installment_number, total_installments, original_amount,
         credit_card_id, statement_id, is_credit_card_statement,
         ck_record_id, sync_status, user_id, ck_modified_at, ck_parent_record_name,
         shared_group_id, updated_at, created_by_uid)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'synced', ?, ?, ?, ?, ?, ?);
      """

    db.executeCloudInsert(
      query,
      transaction: transaction,
      category: category,
      type: type,
      ckRecordName: ckRecordName,
      parentCKRecordName: parentCKRecordName,
      sharedGroupId: sharedGroupId,
      updatedAt: transaction.updatedAt,
      createdByUid: transaction.createdByUid
    )

    // Phase 4D: Remap parent ID via CK record name
    if let parentCKName = parentCKRecordName,
       let localParent = fetchTransaction(byCKRecordName: parentCKName) {
      // Find the newly inserted row by ck_record_id and update its parent_transaction_id
      if let insertedRow = fetchTransaction(byCKRecordName: ckRecordName),
         let insertedId = insertedRow.id,
         let parentId = localParent.id {
        db.executeSyncUpdate(
          "UPDATE Transactions SET parent_transaction_id = ? WHERE id = ?;",
          intBindings: [parentId, insertedId]
        )
      }
    }

    // A transaction created on another device must get a local notification here — the
    // inbound sync path previously scheduled nothing, so cross-device additions never reminded.
    if let inserted = fetchTransaction(byCKRecordName: ckRecordName), let insertedId = inserted.id {
      reconcileNotifications(forLocalId: insertedId)
    }
  }

  func updateFromCloud(_ transaction: Transaction, ckRecordName: String, sharedGroupId: String? = nil) {
    Self.invalidateCache()
    let category = transaction.category.key
    let type = String(describing: transaction.type)

    // Preserve a non-null local `shared_group_id` when the inbound value is nil (COALESCE):
    // an inbound pull with mirror mode off (or a record read from the plain private zone without
    // zone-name tag injection) must NOT strip a record's group tag — that hides it from the group
    // view. A real re-tag/un-share still arrives as a non-null value and overwrites correctly.
    let query = """
      UPDATE Transactions SET
        title = ?, category = ?, type = ?, amount = ?, date = ?,
        budget_month_date = ?, is_recurring = ?, has_installments = ?,
        parent_transaction_id = ?, installment_number = ?,
        total_installments = ?, original_amount = ?,
        credit_card_id = ?, statement_id = ?, is_credit_card_statement = ?,
        sync_status = 'synced', ck_modified_at = ?,
        shared_group_id = COALESCE(?, shared_group_id),
        updated_at = ?,
        created_by_uid = COALESCE(?, created_by_uid)
      WHERE ck_record_id = ?;
      """

    db.executeCloudUpdate(
      query,
      transaction: transaction,
      category: category,
      type: type,
      ckRecordName: ckRecordName,
      sharedGroupId: sharedGroupId,
      updatedAt: transaction.updatedAt,
      createdByUid: transaction.createdByUid
    )

    // A transaction edited on another device (amount/date/title) must update its local
    // notification content and fire date, instead of firing stale.
    if let updated = fetchTransaction(byCKRecordName: ckRecordName), let updatedId = updated.id {
      reconcileNotifications(forLocalId: updatedId)
    }
  }

  func markSyncPending(for id: Int) {
    let now = Int(Date().timeIntervalSince1970)
    db.executeSyncUpdate(
      "UPDATE Transactions SET sync_status = 'pending', ck_modified_at = ? WHERE id = ?;",
      intBindings: [now, id]
    )
  }

  /// Single entry point to (re)schedule the correct notification(s) for a transaction after it
  /// was created or changed — including changes arriving FROM the cloud (another device). Routes
  /// to the right manager by the transaction's kind so the identifier scheme stays consistent:
  /// installment/recurring children recompute their parent's consolidated notification (so an
  /// edited/added/removed item is reflected), one-off transactions reschedule their own, and
  /// parent placeholders (which never carry a user-facing notification) are skipped.
  func reconcileNotifications(forLocalId id: Int) {
    guard let tx = fetchTransaction(byId: id) else { return }
    if let parentId = tx.parentTransactionId, tx.installmentNumber != nil {
      InstallmentNotificationManager.shared.rescheduleNotifications(parentTransactionId: parentId)
    } else if let parentId = tx.parentTransactionId, tx.isRecurring == true {
      RecurringNotificationManager.shared.rescheduleNotifications(parentTransactionId: parentId)
    } else if tx.hasInstallments == true || tx.isRecurring == true {
      // Parent placeholder — no standalone notification of its own.
      return
    } else {
      TransactionNotificationManager.shared.rescheduleNotification(for: id)
    }
  }

  func deleteFromCloud(ckRecordName recordName: String) {
    Self.invalidateCache()
    // Capture the row (and its parent, if a child) BEFORE deleting so we can update the right
    // notification afterward — a transaction deleted on another device must clear/recompute its
    // reminder here (the inbound path previously only cancelled a per-tx id, missing the
    // consolidated installment/recurring month buckets).
    let doomed = fetchTransaction(byCKRecordName: recordName)

    // RECREATION-WINS — the delete-vs-edit policy, applied identically in all five repositories.
    //
    // If the local row has unpushed edits (sync_status = 'pending'), do NOT apply the remote delete:
    // the local change re-pushes and the record comes back. 'pendingDelete' still deletes (we agreed
    // to delete it too); 'synced' deletes normally.
    //
    // Why this is not ordered by `rev` like every other conflict: a CloudKit deletion carries no
    // record. `recordDeletedBlock` hands over a record ID and nothing else, so there is no version to
    // compare an edit against. Ordering the two would require tombstones on the wire — `isDeleted`
    // pushed as a field update instead of a delete — which only CreditCard currently has.
    //
    // So the choice is made under genuine ambiguity, on which failure is recoverable: a resurrected
    // row is visible and the user can delete it again, whereas a swallowed edit is money that
    // silently is not there. DeleteVsEditTests pins the behaviour AND that it converges — a rule that
    // kept the row on one device and dropped it on the other would be worse than either answer.
    if let localId = doomed?.id,
       db.fetchSingleString("SELECT sync_status FROM Transactions WHERE id = ?;", intBinding: localId) == "pending" {
      logWarning("[Sync] Skipping inbound delete of transaction \(localId) — unpushed local edit exists (recreation wins)")
      return
    }

    if let localId = doomed?.id {
      TransactionNotificationManager.shared.cancelNotification(for: localId)
    }
    db.executeSyncUpdate(
      "DELETE FROM Transactions WHERE ck_record_id = ?;",
      textBindings: [recordName]
    )
    // Recompute the parent's consolidated notification from the REMAINING children.
    if let parentId = doomed?.parentTransactionId {
      if doomed?.installmentNumber != nil {
        InstallmentNotificationManager.shared.rescheduleNotifications(parentTransactionId: parentId)
      } else if doomed?.isRecurring == true {
        RecurringNotificationManager.shared.rescheduleNotifications(parentTransactionId: parentId)
      }
    }
  }

  func fetchPendingDeletes() -> [(ckRecordName: String, localId: Int)] {
    var results: [(ckRecordName: String, localId: Int)] = []
    let query = "SELECT id, ck_record_id FROM Transactions WHERE sync_status = 'pendingDelete' AND ck_record_id IS NOT NULL;"
    if let rows = db.fetchIdAndCKRecordName(query) {
      results = rows
    }
    return results
  }

  func hardDeleteByCKRecordName(_ recordName: String) {
    Self.invalidateCache()
    // Cancel any scheduled notification before deleting the row
    if let localId = db.fetchSingleInt(
      "SELECT id FROM Transactions WHERE ck_record_id = ?;",
      textBinding: recordName
    ) {
      TransactionNotificationManager.shared.cancelNotification(for: localId)
    }
    db.executeSyncUpdate(
      "DELETE FROM Transactions WHERE ck_record_id = ?;",
      textBindings: [recordName]
    )
  }

  func fetchTransaction(byId id: Int) -> Transaction? {
    let query = """
      SELECT id, title, category, type, amount, date, budget_month_date,
             is_recurring, has_installments, parent_transaction_id,
             installment_number, total_installments, original_amount,
             credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
      business_day_rule, unadjusted_date, series_period
      FROM Transactions WHERE id = ?;
      """
    return (try? db.executeTransactionQueryPublic(query, bindValues: [id]))?.first
  }

  /// Gives a new installment the uuid every device derives for (parent, installment number)
  /// (sync plan step 3b). Skipped when the parent has no uuid; a clash (an older row already holds
  /// that uuid) keeps the random one the insert gave, which `assignDeterministicUuid` reports.
  func assignInstallmentIdentity(installmentId: Int, parentId: Int, installmentNumber: Int) {
    guard let parentUuid = db.uuidIdentity(table: "Transactions", localId: parentId)?.uuid else { return }
    db.assignDeterministicUuid(
      table: "Transactions", localId: installmentId,
      uuid: DeterministicIdentity.installment(parentUuid: parentUuid, installmentNumber: installmentNumber))
  }

  /// Local id to uuid of every transaction (see `DBHelper.transactionUuidsById`).
  func uuidsById() -> [Int: String] { db.transactionUuidsById() }

  func fetchCKRecordName(for id: Int) -> String? {
    return db.fetchSingleString(
      "SELECT ck_record_id FROM Transactions WHERE id = ?;",
      intBinding: id
    )
  }

  func fetchMatchingRecurringInstance(title: String, amount: Int, budgetMonthDate: Int) -> Transaction? {
    let query = """
      SELECT id, title, category, type, amount, date, budget_month_date,
             is_recurring, has_installments, parent_transaction_id,
             installment_number, total_installments, original_amount,
             credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
      business_day_rule, unadjusted_date, series_period
      FROM Transactions
      WHERE title = ? AND amount = ? AND budget_month_date = ?
        AND parent_transaction_id IS NOT NULL AND is_deleted = 0
      LIMIT 1;
      """
    return (try? db.executeTransactionQueryMixed(
      query, textBindings: [title], intBindings: [amount, budgetMonthDate]
    ))?.first
  }

  /// Matches any transaction (parent, instance, or normal) by title + amount + budget_month_date.
  /// Used as a last-resort fallback in ConflictResolver to prevent duplicate inserts.
  func fetchMatchingTransaction(title: String, amount: Int, budgetMonthDate: Int) -> Transaction? {
    let query = """
      SELECT id, title, category, type, amount, date, budget_month_date,
             is_recurring, has_installments, parent_transaction_id,
             installment_number, total_installments, original_amount,
             credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
      business_day_rule, unadjusted_date, series_period
      FROM Transactions
      WHERE title = ? AND amount = ? AND budget_month_date = ?
        AND (is_deleted IS NULL OR is_deleted = 0)
      LIMIT 1;
      """
    return (try? db.executeTransactionQueryMixed(
      query, textBindings: [title], intBindings: [amount, budgetMonthDate]
    ))?.first
  }

  func fetchRecurringInstance(parentId: Int, budgetMonthDate: Int) -> Transaction? {
    let query = """
      SELECT id, title, category, type, amount, date, budget_month_date,
             is_recurring, has_installments, parent_transaction_id,
             installment_number, total_installments, original_amount,
             credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
      business_day_rule, unadjusted_date, series_period
      FROM Transactions
      WHERE parent_transaction_id = ? AND budget_month_date = ? AND is_deleted = 0
      LIMIT 1;
      """
    return (try? db.executeTransactionQueryPublic(query, bindValues: [parentId, budgetMonthDate]))?.first
  }

  func fetchTransaction(byCKRecordName recordName: String) -> Transaction? {
    let query = """
      SELECT id, title, category, type, amount, date, budget_month_date,
             is_recurring, has_installments, parent_transaction_id,
             installment_number, total_installments, original_amount,
             credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
      business_day_rule, unadjusted_date, series_period
      FROM Transactions WHERE ck_record_id = ? AND (is_deleted IS NULL OR is_deleted = 0);
      """
    return (try? db.executeTransactionQueryPublicText(query, textBindings: [recordName]))?.first
  }

  /// Returns a mapping of parentTransactionId → Set<budgetMonthDate> for all soft-deleted
  /// (is_deleted=1) installment and recurring instances.
  /// Used by lazy generation to prevent recreating instances the user intentionally deleted.
  func fetchDeletedChildAnchors() -> [Int: Set<Int>] {
    let pairs = db.fetchIntIntPairs(
      // The tombstone's SLOT, not its accounting month: regeneration asks "is this occurrence
      // missing?", and a deleted occurrence whose date had been shifted into another month would
      // otherwise look like a different one and be recreated.
      "SELECT parent_transaction_id, COALESCE(series_period, budget_month_date) FROM Transactions WHERE is_deleted = 1 AND parent_transaction_id IS NOT NULL;"
    )
    var result: [Int: Set<Int>] = [:]
    for (parentId, anchor) in pairs {
      result[parentId, default: []].insert(anchor)
    }
    return result
  }

  /// If a soft-deleted record with this CK name exists (is_deleted=1), restores its sync_status
  /// to 'pendingDelete' so the next push cycle will remove it from CloudKit.
  /// Returns true if such a record was found (caller should skip re-insertion).
  func restorePendingDeleteIfNeeded(ckRecordName: String) -> Bool {
    let check = "SELECT id FROM Transactions WHERE ck_record_id = ? AND is_deleted = 1;"
    guard db.fetchSingleInt(check, textBinding: ckRecordName) != nil else { return false }
    db.executeSyncUpdate(
      "UPDATE Transactions SET sync_status = 'pendingDelete' WHERE ck_record_id = ? AND is_deleted = 1;",
      textBindings: [ckRecordName]
    )
    return true
  }

  /// If a tombstone (is_deleted=1, ck_record_id=NULL) exists for this parent+month,
  /// re-links it to the incoming CK record name and re-queues it as pendingDelete.
  /// Called by ConflictResolver when CloudKit re-sends a record whose local row was
  /// tombstoned by hardDeleteLocal (ck_record_id cleared), preventing re-insertion.
  func restoreTombstoneForInstance(parentId: Int, budgetMonthDate: Int, ckRecordName: String) -> Bool {
    let check = """
      SELECT id FROM Transactions
      WHERE parent_transaction_id = ? AND budget_month_date = ? AND is_deleted = 1
      LIMIT 1;
      """
    guard db.fetchSingleInt(check, intBindings: [parentId, budgetMonthDate]) != nil else { return false }
    // Do NOT re-link the tombstone (i.e. don't assign ck_record_id or mark pendingDelete).
    // Re-linking caused an infinite delete loop: after a successful CK delete hardDeleteLocal
    // clears ck_record_id, a stale-token pull re-delivers the live record, this function
    // re-queues it as pendingDelete, the next push deletes it again, and so on forever.
    // Returning true is enough: it prevents insertFromCloud from resurrecting the instance.
    // The tombstone remains (is_deleted=1, ck_record_id=NULL) to block lazy regeneration.
    // When CK's change token advances past our delete, the next pull will deliver it as a
    // deletion and processDeletedRecord will confirm the tombstone state.
    return true
  }

  func lastModifiedDate(for id: Int) -> Date? {
    let query = "SELECT updated_at FROM Transactions WHERE id = ?;"
    guard let timestamp = db.fetchSingleInt(query, intBinding: id), timestamp > 0 else {
      return nil
    }
    return Date(timeIntervalSince1970: TimeInterval(timestamp))
  }

  func fetchTransactionsForGroup(groupId: String) -> [Transaction] {
    let query = """
      SELECT id, title, category, type, amount, date, budget_month_date,
             is_recurring, has_installments, parent_transaction_id,
             installment_number, total_installments, original_amount,
             credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
      business_day_rule, unadjusted_date, series_period
      FROM Transactions WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0);
      """
    return (try? db.executeTransactionQueryPublicText(query, textBindings: [groupId])) ?? []
  }

  /// Fetches group transactions filtered for display — hides parent recurring/installment templates.
  /// Matches the same filtering as fetchTransactions() for personal view.
  func fetchDisplayTransactionsForGroup(groupId: String) -> [Transaction] {
    return fetchTransactionsForGroup(groupId: groupId).filter { tx in
      if tx.isRecurring == true && tx.parentTransactionId == nil { return false }
      if tx.hasInstallments == true && tx.parentTransactionId == nil { return false }
      return true
    }
  }

  /// DISABLED (data-safety): this deleted every cloud-linked transaction and stripped
  /// `ck_record_id` from the survivors, which destroyed data on a freshly-synced device and
  /// caused survivors to re-upload as duplicates. It is intentionally a no-op now — removing
  /// cloud-linked rows or detaching their CK identity can never be safe as a blanket operation.
  /// (No caller remains; kept neutered as a guard against reintroduction.)
  func removeCloudInsertedRecords() {
    logWarning("[TransactionRepository] removeCloudInsertedRecords is disabled (non-destructive)")
  }

  /// Fixes orphaned parent_transaction_id references, then deduplicates recurring instances.
  /// Must be called after processing all incoming CloudKit records.
  func fixAndDeduplicateAfterSync() {
    Self.invalidateCache()
    db.fixOrphanedParentTransactionIds()
    db.deduplicateRecurringTransactions()
    Self.invalidateCache()
  }

  func updateSharedGroupId(transactionId: Int, groupId: String?) {
    Self.invalidateCache()
    if let groupId = groupId {
      db.executeSyncUpdate(
        "UPDATE Transactions SET shared_group_id = ?, sync_status = 'pending' WHERE id = ?;",
        textBindings: [groupId],
        intBindings: [transactionId]
      )
    } else {
      db.executeSyncUpdate(
        "UPDATE Transactions SET shared_group_id = NULL, sync_status = 'pending' WHERE id = ?;",
        intBindings: [transactionId]
      )
    }
  }
}
