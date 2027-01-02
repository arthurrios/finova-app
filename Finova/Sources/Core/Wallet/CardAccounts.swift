//
//  CardAccounts.swift
//  Finova
//
//  Which account each card belongs to (2.0, Arthur 2027-01-01): a bank's card belongs to that bank's
//  wallet. Its purchases are that wallet's spending, and its statements leave that wallet's balance.
//
//  Nothing is stored twice. Purchases stay rows in Transactions; whose they are is worked out from the
//  statement they are on and from `CreditCards.accounts`, so a purchase and the statement that pays for
//  it never end in two accounts. With no card given to a wallet, everything here is empty.
//

import Foundation

/// `CreditCards.accounts`: "202702=<wallet uuid>,202705=main". Each entry holds from the statement that
/// closes in that month on. Before the first one, the card is the main account's.
struct CardAccountHistory: Equatable {
  static let main = WalletService.mainAccountId
  /// The past of a deleted wallet: it counts nowhere, like that wallet's own rows.
  static let none = "none"
  /// Before every statement: a card made in a wallet.
  static let start = 0

  struct Entry: Equatable {
    let from: Int
    var account: String
  }
  private(set) var entries: [Entry]

  init(_ text: String? = nil) {
    let parsed = (text ?? "").split(separator: ",").compactMap { part -> Entry? in
      let halves = part.split(separator: "=", maxSplits: 1)
      guard halves.count == 2, let from = Int(halves[0]), !halves[1].isEmpty else { return nil }
      return Entry(from: from, account: String(halves[1]))
    }
    entries = parsed.enumerated().sorted { ($0.element.from, $0.offset) < ($1.element.from, $1.offset) }.map(\.element)
  }

  /// Nil while the card has only ever been the main account's.
  var text: String? {
    entries.isEmpty ? nil : entries.map { String(format: "%06d", $0.from) + "=" + $0.account }.joined(separator: ",")
  }

  /// The account of the statement that closes in `closing` (yyyymm).
  func account(closing: Int) -> String { entries.last { $0.from <= closing }?.account ?? Self.main }
  /// The account of the next purchases.
  var current: String { entries.last?.account ?? Self.main }

  mutating func move(to account: String, from closing: Int) {
    entries = entries.filter { $0.from < closing } + [Entry(from: closing, account: account)]
    dropRepeats()
  }

  /// The card leaves `wallet`: statements from `closing` on go to the main account. `past` takes the
  /// earlier ones; nil leaves them where they are.
  mutating func leave(_ wallet: String, from closing: Int, past: String?) {
    if account(closing: closing) == wallet, !entries.contains(where: { $0.from == closing }) {
      entries.append(Entry(from: closing, account: Self.main))
      entries.sort { $0.from < $1.from }
    }
    for index in entries.indices where entries[index].account == wallet {
      if entries[index].from >= closing { entries[index].account = Self.main }
      else if let past { entries[index].account = past }
    }
    dropRepeats()
  }

  /// A copy of the card names the copies of the wallets. One that did not come along is the main account.
  mutating func rename(_ wallets: [String: String]) {
    for index in entries.indices where ![Self.main, Self.none].contains(entries[index].account) {
      entries[index].account = wallets[entries[index].account] ?? Self.main
    }
    dropRepeats()
  }

  private mutating func dropRepeats() {
    var last = Self.main
    entries = entries.filter { entry in
      defer { last = entry.account }
      return entry.account != last
    }
  }

  static func month(closing date: Date) -> Int { DeterministicIdentity.monthKey(date.monthAnchor) }
}

/// The accounts of every card of one space, read once.
struct CardAccounts {
  /// A card that was ever given to a wallet.
  struct Card {
    let id: Int
    let name: String
    let history: CardAccountHistory
    let statements: [CreditCardStatement]
  }
  let cards: [Card]
  private let byStatement: [Int: String]
  private let byCard: [Int: String]
  /// Payments and early payments, which name no card.
  private let byDebit: [Int: String]

  var isEmpty: Bool { cards.isEmpty }

  func account(of row: Transaction) -> String {
    guard !isEmpty else { return CardAccountHistory.main }
    if let card = row.creditCardId {
      return row.statementId.flatMap { byStatement[$0] } ?? byCard[card] ?? CardAccountHistory.main
    }
    return row.id.flatMap { byDebit[$0] } ?? CardAccountHistory.main
  }

  func isMain(_ row: Transaction) -> Bool { account(of: row) == CardAccountHistory.main }

  fileprivate init(db: DBHelper, space: (sql: String, args: [Any?]), mainCurrency: String) {
    let rows = db.queryRows("""
      SELECT id, name, accounts FROM CreditCards WHERE accounts IS NOT NULL AND accounts <> '' AND \(space.sql);
      """, space.args)
    guard !rows.isEmpty else {
      cards = []; byStatement = [:]; byCard = [:]; byDebit = [:]
      return
    }
    // A wallet that is gone, of another space or of another currency can't hold a card: the main account.
    let wallets = Set(db.queryRows(
      "SELECT uuid FROM Wallets WHERE is_deleted = 0 AND currency = ? AND \(space.sql);", [mainCurrency] + space.args)
      .compactMap { $0["uuid"] as? String } + [CardAccountHistory.none])
    func usable(_ account: String) -> String { wallets.contains(account) ? account : CardAccountHistory.main }

    let statements = StatementRepository(db: db)
    var byStatement: [Int: String] = [:], byCard: [Int: String] = [:]
    cards = rows.compactMap { row in
      guard let id = row["id"] as? Int else { return nil }
      let history = CardAccountHistory(row["accounts"] as? String)
      let list = statements.fetchStatements(forCardId: id)
      byCard[id] = usable(history.current)
      for statement in list {
        guard let statementId = statement.id else { continue }
        byStatement[statementId] = usable(history.account(closing: CardAccountHistory.month(closing: statement.closingDate)))
      }
      return Card(id: id, name: row["name"] as? String ?? "", history: history, statements: list)
    }

    var byDebit: [Int: String] = [:]
    // The credit of a payment is on the statement it pays; an early payment settles installments, and
    // the first statement among them decides.
    for row in db.queryRows("""
      SELECT p.id AS debit, r.statement_id AS statement, r.credit_card_id AS card
        FROM Transactions p JOIN Transactions r
          ON (p.is_statement_payment = 1 AND r.statement_payment_id = p.id)
          OR (p.is_early_payment = 1 AND p.credit_card_id IS NULL AND r.settled_by_transaction_id = p.id)
        LEFT JOIN CreditCardStatements s ON s.id = r.statement_id
       WHERE (p.is_deleted IS NULL OR p.is_deleted = 0) AND (r.is_deleted IS NULL OR r.is_deleted = 0)
         AND r.credit_card_id IS NOT NULL
       ORDER BY s.closing_date DESC;
      """, []) {
      guard let debit = row["debit"] as? Int, let card = row["card"] as? Int else { continue }
      byDebit[debit] = (row["statement"] as? Int).flatMap { byStatement[$0] } ?? byCard[card]
    }
    self.byStatement = byStatement
    self.byCard = byCard
    self.byDebit = byDebit
  }
}

/// A wallet's card rows, as its views and sums read them.
struct WalletCardRow {
  let walletUuid: String
  let transaction: Transaction
  enum Kind { case purchase, statement, payment, earlyPayment }
  let kind: Kind

  static let uuidPrefix = "card:"

  /// As an entry of the wallet. Its uuid is no row of WalletEntries.
  var entry: WalletEntry {
    var entry = WalletEntry(
      uuid: Self.uuidPrefix + String(transaction.id ?? 0), walletUuid: walletUuid,
      kind: transaction.type == .income ? .income : .expense, amountMinor: transaction.amount,
      date: transaction.dateTimestamp, title: transaction.title, category: transaction.category.key)
    entry.card = CardEntry(transaction: transaction, kind: kind)
    return entry
  }
}

/// What a wallet entry made from a card row stands for.
struct CardEntry: Equatable {
  let transaction: Transaction
  let kind: WalletCardRow.Kind

  /// A statement and the list's whole purchase are on their day; an installment in its budget month.
  var budgetMonth: Int {
    kind == .purchase && !MonthList.isWholePurchase(transaction) ? transaction.budgetMonthDate : transaction.date.monthAnchor
  }

  static func == (lhs: CardEntry, rhs: CardEntry) -> Bool {
    lhs.transaction.id == rhs.transaction.id && lhs.transaction.amount == rhs.transaction.amount && lhs.kind == rhs.kind
  }
}

/// Every wallet's card rows, read once.
struct WalletCards {
  let accounts: CardAccounts
  /// Spending: purchases and installments in their budget month, and early payments.
  let spending: [WalletCardRow]
  /// What moves the balance: statements on their due day, payments and early payments on their day.
  let cash: [WalletCardRow]
  /// What the lists show (`MonthList`): each purchase once at its full value, and the rows of `cash`.
  let listed: [WalletCardRow]
  /// Money owed on a card: the month it counts from, the month its statement falls due.
  let owed: [(walletUuid: String, row: BalanceCommitments.CardRow)]

  /// The row behind a list entry.
  func row(entryUuid uuid: String) -> WalletCardRow? {
    listed.first { $0.entry.uuid == uuid } ?? spending.first { $0.entry.uuid == uuid }
  }

  static func build(accounts: CardAccounts, db: DBHelper, rows all: [Transaction]) -> WalletCards {
    guard !accounts.isEmpty else { return WalletCards(accounts: accounts, spending: [], cash: [], listed: [], owed: []) }
    func wallet(_ row: Transaction) -> String? {
      let account = accounts.account(of: row)
      return account == CardAccountHistory.main || account == CardAccountHistory.none ? nil : account
    }
    let settled = db.settledInstallmentIds(), payments = db.statementPaymentDebitIds()
    let credits = db.statementPaymentCreditIds()
    let due = Dictionary(accounts.cards.flatMap(\.statements).compactMap { s in s.id.map { ($0, s.dueDate.monthAnchor) } },
                         uniquingKeysWith: { a, _ in a })

    var spending: [WalletCardRow] = [], cash: [WalletCardRow] = [], shown: [Transaction] = []
    var owed: [(walletUuid: String, row: BalanceCommitments.CardRow)] = []
    for row in all where row.isCreditCardStatement != true {
      let isParent = row.parentTransactionId == nil && (row.hasInstallments == true || row.isRecurring == true)
      guard !isParent, let account = wallet(row) else { continue }
      shown.append(row)
      guard !(row.id.map(settled.contains) ?? false) else { continue }
      if row.creditCardId == nil {
        let isPayment = row.id.map(payments.contains) ?? false
        let item = WalletCardRow(walletUuid: account, transaction: row, kind: isPayment ? .payment : .earlyPayment)
        cash.append(item)
        if !isPayment { spending.append(item) }
        continue
      }
      if row.type == .expense { spending.append(WalletCardRow(walletUuid: account, transaction: row, kind: .purchase)) }
      owed.append((account, BalanceCommitments.CardRow(
        countsFrom: row.type == .income ? row.date.monthAnchor : row.budgetMonthDate,
        settles: row.statementId.flatMap { due[$0] }, owed: row.type == .income ? -row.amount : row.amount)))
    }

    for card in accounts.cards {
      let statements = CreditCardService.statementRows(
        cardId: card.id, name: card.name, statements: card.statements, transactions: all, settled: settled)
      cash += statements.compactMap { row in
        wallet(row).map { WalletCardRow(walletUuid: $0, transaction: row, kind: .statement) }
      }
      shown += statements.filter { wallet($0) != nil }
    }
    let listed = MonthList.listed(
      shown, installmentParents: all.filter { $0.hasInstallments == true && $0.parentTransactionId == nil },
      paymentCreditIds: credits
    ).compactMap { row -> WalletCardRow? in
      guard let account = wallet(row) else { return nil }
      let kind: WalletCardRow.Kind = row.isCreditCardStatement == true ? .statement
        : row.creditCardId != nil ? .purchase : (row.id.map(payments.contains) ?? false) ? .payment : .earlyPayment
      return WalletCardRow(walletUuid: account, transaction: row, kind: kind)
    }
    return WalletCards(accounts: accounts, spending: spending, cash: cash, listed: listed, owed: owed)
  }

  /// What the wallets' cards owe past a month's balance, and the bills each month pays.
  func commitments(of wallets: Set<String>) -> (rows: [BalanceCommitments.CardRow], bills: [Int: Int]) {
    let rows = owed.filter { wallets.contains($0.walletUuid) }.map(\.row)
    let bills = cash.filter { wallets.contains($0.walletUuid) && $0.kind != .earlyPayment }
      .reduce(into: [Int: Int]()) { $0[$1.transaction.date.monthAnchor, default: 0] += $1.transaction.amount }
    return (rows, bills)
  }

  /// Purchases of `month` still to leave these wallets' balances after it.
  func deferred(month: Int, wallets: Set<String>) -> Int {
    spending.filter { item in
      guard wallets.contains(item.walletUuid), item.kind == .purchase, item.transaction.budgetMonthDate == month else { return false }
      let owedRow = item.transaction.statementId.flatMap { id in
        accounts.cards.lazy.flatMap(\.statements).first { $0.id == id }?.dueDate.monthAnchor
      }
      return owedRow.map { $0 > month } ?? true
    }.reduce(0) { $0 + $1.transaction.amount }
  }
}

// MARK: - Read once per change of the database

enum CardAccountsCache {
  private struct Key: Equatable {
    let db: ObjectIdentifier
    let space: String
    let currency: String
    let changes: Int
  }
  private static let lock = NSLock()
  private static var accounts: (key: Key, value: CardAccounts)?
  private static var cards: (key: Key, value: WalletCards)?

  private static func key(_ db: DBHelper, _ space: (sql: String, args: [Any?]), _ currency: String) -> Key {
    Key(db: ObjectIdentifier(db), space: space.args.map { ($0 as? String) ?? "-" }.joined() + space.sql,
        currency: currency, changes: db.totalChangeCount)
  }

  static func accounts(db: DBHelper, space: (sql: String, args: [Any?]), currency: String) -> CardAccounts {
    let key = key(db, space, currency)
    if let held = lock.withLock({ accounts }), held.key == key { return held.value }
    let value = CardAccounts(db: db, space: space, mainCurrency: currency)
    lock.withLock { accounts = (key, value) }
    return value
  }

  static func cards(db: DBHelper, space: (sql: String, args: [Any?]), currency: String, rows: () -> [Transaction]) -> WalletCards {
    let key = key(db, space, currency)
    if let held = lock.withLock({ cards }), held.key == key { return held.value }
    let accounts = accounts(db: db, space: space, currency: currency)
    let value = WalletCards.build(accounts: accounts, db: db, rows: accounts.isEmpty ? [] : rows())
    lock.withLock { cards = (key, value) }
    return value
  }
}

extension TransactionRepository {
  /// Whose card rows are whose, in this repository's space.
  func cardAccounts(in scope: LedgerScope? = nil, currency: String = AppConfig.currencyCode) -> CardAccounts {
    let scope = scope ?? self.scope
    let space: (sql: String, args: [Any?]) = scope.groupId.map { ("shared_group_id = ?", [$0]) }
      ?? ("shared_group_id IS NULL AND user_id IS ?", [scope.localUid])
    return CardAccountsCache.accounts(db: database, space: space, currency: currency)
  }

  /// The rows the main account's sums and lists count: all but those on a wallet's card.
  func mainAccountTransactions(in scope: LedgerScope? = nil) -> [Transaction] {
    let all = scope?.groupId.map { fetchTransactionsForGroup(groupId: $0) } ?? fetchAllTransactions()
    return keepingMainAccount(all, in: scope)
  }

  func keepingMainAccount(_ rows: [Transaction], in scope: LedgerScope? = nil) -> [Transaction] {
    let accounts = cardAccounts(in: scope)
    return accounts.isEmpty ? rows : rows.filter(accounts.isMain)
  }
}

// MARK: - The wallets' side

extension WalletService {
  /// The wallets' card rows. Empty while every card is the main account's.
  var cards: WalletCards {
    CardAccountsCache.cards(db: db, space: inSpace, currency: mainCurrency) {
      TransactionRepository(db: db, scope: LedgerScope(groupId: groupId, localUid: user)).fetchAllTransactions()
    }
  }

  /// A wallet's list: its entries and its cards' rows.
  func listEntries(walletUuid: String) -> [WalletEntry] {
    entries(walletUuid: walletUuid) + cards.listed.filter { $0.walletUuid == walletUuid }.map(\.entry)
  }

  /// The cards that belong to a wallet.
  func cards(ofWallet uuid: String) -> [CreditCard] {
    guard let user else { return [] }
    let mine = Set(cards.accounts.cards.filter { $0.history.current == uuid }.map(\.id))
    return mine.isEmpty ? [] : CreditCardRepository(db: db)
      .fetchAllCards(userId: user, scope: LedgerScope(groupId: groupId, localUid: user)).filter { mine.contains($0.id ?? -1) }
  }

  /// The wallets a card can belong to: open ones in the main currency (card amounts are in it).
  var cardWallets: [Wallet] { wallets().filter { $0.currency == mainCurrency } }

  /// The account a card's next purchases go to: a wallet's uuid, or `mainAccountId`.
  func account(ofCard id: Int) -> String {
    let account = history(ofCard: id).current
    return cardWallets.contains { $0.uuid == account } ? account : Self.mainAccountId
  }

  /// The account of the statement that closes on `closing`. `CardAccountHistory.none` for the past of a
  /// deleted wallet.
  func account(ofCard id: Int, closing: Date) -> String {
    let account = history(ofCard: id).account(closing: CardAccountHistory.month(closing: closing))
    if account == CardAccountHistory.none { return account }
    return wallets(includeArchived: true).contains { $0.uuid == account && $0.currency == mainCurrency } ? account : Self.mainAccountId
  }

  private func history(ofCard id: Int) -> CardAccountHistory {
    CardAccountHistory(db.queryRows("SELECT accounts FROM CreditCards WHERE id = ?;", [id]).first?["accounts"] as? String)
  }

  /// The first statement that goes along when a card moves: the one after the last that is due or has a
  /// payment on it. Nil `due` when the card has no such statement yet.
  func firstOpenStatement(ofCard id: Int) -> (closing: Int, due: Date?) {
    let paid = Set(db.queryRows("""
      SELECT DISTINCT statement_id FROM Transactions
       WHERE credit_card_id = ? AND statement_payment_id IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);
      """, [id]).compactMap { $0["statement_id"] as? Int })
    let today = Calendar.current.startOfDay(for: nowDate)
    let statements = StatementRepository(db: db).fetchStatements(forCardId: id).sorted { $0.closingDate < $1.closingDate }
    let closed = statements.lastIndex { $0.dueDate < today || $0.isPaid || paid.contains($0.id ?? -1) }
    if let next = statements.dropFirst(closed.map { $0 + 1 } ?? 0).first {
      return (CardAccountHistory.month(closing: next.closingDate), next.dueDate)
    }
    var closing = nowDate
    if let card = CreditCardRepository(db: db).fetchCard(byId: id) {
      closing = CreditCardService().calculateClosingDate(card: card, transactionDate: nowDate)
    }
    var month = CardAccountHistory.month(closing: closing)
    if let closed {
      let after = BudgetsViewModel.monthAnchor(statements[closed].closingDate.monthAnchor, plusMonths: 1)
      month = max(month, DeterministicIdentity.monthKey(after))
    }
    return (month, nil)
  }

  /// Gives a card to an account. A new card belongs to it from the start; one that was in use takes
  /// along what is not due and not paid, and leaves the rest where it was.
  func setAccount(_ account: String, ofCard id: Int, isNew: Bool = false) throws {
    var history = history(ofCard: id)
    guard history.current != account else { return }
    history.move(to: account, from: isNew ? CardAccountHistory.start : firstOpenStatement(ofCard: id).closing)
    guard write(history, card: id) else { throw WalletError.writeFailed }
    cardsChanged()
  }

  /// The cards of a wallet that closes. `isDeleted`: its past goes with it.
  func releaseCards(ofWallet uuid: String, isDeleted: Bool) -> Bool {
    let rows = db.queryRows("SELECT id, accounts FROM CreditCards WHERE accounts LIKE ?;", ["%\(uuid)%"])
    for row in rows {
      guard let id = row["id"] as? Int else { continue }
      var history = CardAccountHistory(row["accounts"] as? String)
      history.leave(uuid, from: firstOpenStatement(ofCard: id).closing, past: isDeleted ? CardAccountHistory.none : nil)
      guard write(history, card: id) else { return false }
    }
    if !rows.isEmpty { cardsChanged() }
    return true
  }

  private func write(_ history: CardAccountHistory, card id: Int) -> Bool {
    let epoch = Int(nowDate.timeIntervalSince1970)
    return db.runStatement(
      "UPDATE CreditCards SET accounts = ?, updated_at = ?, ck_modified_at = ?, sync_status = 'pending' WHERE id = ?;",
      [history.text, epoch, epoch, id])
  }

  private func cardsChanged() {
    NotificationCenter.default.post(name: .creditCardDataChanged, object: nil)
    notifyChanged(mainLedger: true)
  }

  /// Copied cards still name the wallets they came from (`wallets`: old uuid → new uuid).
  static func relinkCards(_ rows: [Int], wallets: [String: String], db: DBHelper) -> Bool {
    rows.allSatisfy { row in
      guard let text = db.queryRows("SELECT accounts FROM CreditCards WHERE id = ?;", [row]).first?["accounts"] as? String
      else { return true }
      var history = CardAccountHistory(text)
      history.rename(wallets)
      return db.runStatement("UPDATE CreditCards SET accounts = ? WHERE id = ?;", [history.text, row])
    }
  }
}
