//
//  WalletLedger.swift
//  Finova
//
//  Shows a wallet's incomes and expenses to the main account's screens (Transaction Details,
//  Allocation Details, the add/edit sheet) as `Transaction`s, so a wallet uses those same screens
//  instead of copies. The rows never enter the Transactions table: each one gets a negative id
//  that only lives in memory and maps back to its wallet entry.
//

import Foundation

enum WalletLedger {
  private static var idsByUuid: [String: Int] = [:]
  private static var uuidsById: [Int: String] = [:]
  private static let lock = NSLock()

  /// Wallet ids start here and go down. Real ids are positive, and the main card statement rows
  /// use small negative ids (`-(statementId * 1000 + cardId)`), so this range keeps clear of both.
  static let idBase = -1_000_000_000

  /// A stable negative id for one wallet entry (for this run of the app).
  static func id(for uuid: String) -> Int {
    lock.lock(); defer { lock.unlock() }
    if let id = idsByUuid[uuid] { return id }
    let id = idBase - idsByUuid.count
    idsByUuid[uuid] = id
    uuidsById[id] = uuid
    return id
  }

  static func entryUuid(forId id: Int) -> String? {
    guard isWalletId(id) else { return nil }
    lock.lock(); defer { lock.unlock() }
    return uuidsById[id]
  }

  static func isWalletId(_ id: Int?) -> Bool { (id ?? 0) <= idBase }

  /// Runs a wallet write on the main thread. The main screens delete from a background queue, and
  /// the wallet service posts its change notice on the calling thread, which the wallet views
  /// observe to redraw.
  static func onMain<T>(_ work: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try work() }
    return try DispatchQueue.main.sync(execute: work)
  }

  static func category(_ key: String?, type: TransactionType) -> TransactionCategory {
    TransactionCategory.stored(key) ?? (type == .income ? .salary : .miscellaneous)
  }

  /// An income or expense as a `Transaction`. Transfers, adjustments and split parts are not
  /// transactions of the wallet's own and return nil.
  static func transaction(_ e: WalletEntry) -> Transaction? {
    // A row of the wallet's card is a transaction already.
    if let card = e.card { return card.transaction }
    guard e.transferUuid == nil, e.splitOfTransactionId == nil,
          e.kind == .income || e.kind == .expense else { return nil }
    let type: TransactionType = e.kind == .income ? .income : .expense
    let cat = category(e.category, type: type)
    let title = e.title?.isEmpty == false ? e.title! : cat.description
    // A repeat or installment row looks like the main account's: the same mode, "Parcela 3/10",
    // and the picked date and rule for the edit sheet.
    let series = e.series
    let installment = series?.kind == .installments ? series : nil
    let number = installment?.installmentNumber
    return Transaction(data: UITransactionData(
      id: id(for: e.uuid), title: title, amount: e.amountMinor, dateTimestamp: e.date,
      budgetMonthDate: e.monthAnchor, isRecurring: series?.kind == .recurring,
      // Every installment, the first included, points at the first one (its uuid is the series
      // uuid), so the details screen finds all of them as siblings.
      hasInstallments: false,
      parentTransactionId: installment.map { id(for: $0.uuid) },
      installmentNumber: number, totalInstallments: installment?.totalInstallments,
      originalAmount: installment?.originalAmountMinor,
      businessDayRule: e.businessDayRule ?? .exact, unadjustedDateTimestamp: e.unadjustedDate,
      seriesPeriod: series?.period, category: cat, type: type))
  }
}

/// The wallets of one plan, read through `TransactionRepositoryProtocol`. Only reads and
/// deletes: adding and changing go through `WalletService` (the add/edit sheet does that itself).
final class WalletTransactionRepository: TransactionRepositoryProtocol {
  /// The plan whose entries it reads (`WalletPlans.swift`): a currency's shared one, or a wallet's own.
  let plan: String
  /// The currency of its money.
  var currency: String { service.planCurrency(plan) }
  private let service: WalletService

  init(plan: String, service: WalletService = .shared) {
    self.plan = plan
    self.service = service
  }

  func fetchTransactions() -> [Transaction] { fetchAllTransactions() }

  func fetchAllTransactions() -> [Transaction] {
    service.entries(currency: plan).compactMap(WalletLedger.transaction)
  }

  func fetchParentInstallmentTransactions() -> [Transaction] { [] }

  func insertTransaction(_ transaction: TransactionModel) throws { throw TransactionError.repositoryUnavailable }
  func updateTransaction(_ transaction: TransactionModel) throws { throw TransactionError.repositoryUnavailable }
  func updateTransactionDirectly(_ transaction: TransactionModel) throws { throw TransactionError.repositoryUnavailable }

  func updateSingleTransactionOnly(
    id: Int, title: String, category: TransactionCategory, type: TransactionType, amount: Int, date: Date
  ) throws {
    guard let uuid = WalletLedger.entryUuid(forId: id) else { throw TransactionError.transactionNotFound }
    try WalletLedger.onMain {
      try service.updateEntry(uuid: uuid, amountMinor: amount, date: date, title: title, category: category.key)
    }
  }

  func updateTransactionParentId(transactionId: Int, parentId: Int) throws {}

  func delete(id: Int) throws {
    // A purchase on the wallet's card is a row of the main ledger.
    guard WalletLedger.isWalletId(id) else { return try TransactionRepository().delete(id: id) }
    guard let uuid = WalletLedger.entryUuid(forId: id) else { throw TransactionError.transactionNotFound }
    try WalletLedger.onMain { try service.deleteEntry(uuid: uuid) }
  }

  func deleteTransactionAndRelated(id: Int) throws {
    guard WalletLedger.isWalletId(id) else { return try TransactionRepository().deleteTransactionAndRelated(id: id) }
    try delete(id: id)
  }

  /// A repeat or installment row deletes with the scope the user picked; any other row alone.
  func deleteTransactionWithOption(id: Int, option: RecurringCleanupOption) throws {
    guard let uuid = WalletLedger.entryUuid(forId: id) else { throw TransactionError.transactionNotFound }
    guard service.entry(uuid: uuid)?.series != nil else { return try delete(id: id) }
    try WalletLedger.onMain { try service.deleteSeries(entryUuid: uuid, scope: option) }
  }
}
