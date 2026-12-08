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

  /// A stable negative id for one wallet entry (for this run of the app). Real ids are positive.
  static func id(for uuid: String) -> Int {
    lock.lock(); defer { lock.unlock() }
    if let id = idsByUuid[uuid] { return id }
    let id = -(idsByUuid.count + 1)
    idsByUuid[uuid] = id
    uuidsById[id] = uuid
    return id
  }

  static func entryUuid(forId id: Int) -> String? {
    guard id < 0 else { return nil }
    lock.lock(); defer { lock.unlock() }
    return uuidsById[id]
  }

  static func isWalletId(_ id: Int?) -> Bool { (id ?? 0) < 0 }

  /// Runs a wallet write on the main thread. The main screens delete from a background queue, and
  /// the wallet service posts its change notice on the calling thread, which the wallet views
  /// observe to redraw.
  static func onMain<T>(_ work: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try work() }
    return try DispatchQueue.main.sync(execute: work)
  }

  static func category(_ key: String?, type: TransactionType) -> TransactionCategory {
    TransactionCategory.allCases.first { $0.key == key } ?? (type == .income ? .salary : .miscellaneous)
  }

  /// An income or expense as a `Transaction`. Transfers, adjustments and split parts are not
  /// transactions of the wallet's own and return nil.
  static func transaction(_ e: WalletEntry) -> Transaction? {
    guard e.transferUuid == nil, e.splitOfTransactionId == nil,
          e.kind == .income || e.kind == .expense else { return nil }
    let type: TransactionType = e.kind == .income ? .income : .expense
    let cat = category(e.category, type: type)
    let title = e.title?.isEmpty == false ? e.title! : cat.rawValue.localized
    return Transaction(data: UITransactionData(
      id: id(for: e.uuid), title: title, amount: e.amountMinor, dateTimestamp: e.date,
      budgetMonthDate: e.monthAnchor, isRecurring: false, hasInstallments: false,
      parentTransactionId: nil, installmentNumber: nil, totalInstallments: nil, originalAmount: nil,
      category: cat, type: type))
  }
}

/// The wallets of one currency, read through `TransactionRepositoryProtocol`. Only reads and
/// deletes: adding and changing go through `WalletService` (the add/edit sheet does that itself).
final class WalletTransactionRepository: TransactionRepositoryProtocol {
  let currency: String
  private let service: WalletService

  init(currency: String, service: WalletService = .shared) {
    self.currency = currency
    self.service = service
  }

  func fetchTransactions() -> [Transaction] { fetchAllTransactions() }

  func fetchAllTransactions() -> [Transaction] {
    service.entries(currency: currency).compactMap(WalletLedger.transaction)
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
    guard let uuid = WalletLedger.entryUuid(forId: id) else { throw TransactionError.transactionNotFound }
    try WalletLedger.onMain { try service.deleteEntry(uuid: uuid) }
  }

  func deleteTransactionAndRelated(id: Int) throws { try delete(id: id) }

  func deleteTransactionWithOption(id: Int, option: RecurringCleanupOption) throws { try delete(id: id) }
}
