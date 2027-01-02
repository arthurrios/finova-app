//
//  CardAccountsTests.swift
//  FinovaTests
//
//  A card that belongs to a wallet: the cases every app checks itself against (all-wallets/sample.json
//  "cards" and "cardMoves"). Same made-up month as `AllWalletsTests`, with the Dinner on a card of Main.
//

import XCTest

@testable import Finova

final class CardAccountsTests: XCTestCase {
  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!
  private var uid: String!
  private var nubank: Wallet!
  private var bradesco: Wallet!
  private var wise: Wallet!
  private var cardId = 0

  private func day(_ day: Int, _ month: Int = 1, year: Int = 2027, hour: Int = 12) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
  }
  private var january: Int { day(15).monthAnchor }
  private var repo: TransactionRepository { TransactionRepository(db: db) }

  override func setUpWithError() throws {
    uid = "cards_\(UUID().uuidString)"
    UIDUserDefaultsManager.shared.currentUserUID = uid
    dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("FinovaCards-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    TransactionRepository.invalidateCache()
    suiteName = "cards-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    let currency = AppConfig.currencyCode
    wallets = WalletService(
      db: db, mainCurrency: { currency }, defaults: defaults, now: { [unowned self] in self.day(15) })
    nubank = try wallets.createWallet(name: "Nubank", currency: currency, openingBalanceMinor: 50_000)
    bradesco = try wallets.createWallet(name: "Bradesco", currency: currency, openingBalanceMinor: 0)
    wise = try wallets.createWallet(name: "Wise", currency: "JPY", openingBalanceMinor: 100)
    try addMain("Salary", 800_000, "income", day(5), "salary")
    try wallets.transfer(from: .main, to: .wallet(nubank.uuid), sentMinor: 200_000, receivedMinor: 200_000, date: day(6))
    try addMain("Market", 60_000, "expense", day(8), "groceries")
    try addMain("Rent", 150_000, "expense", day(20), "housing")
    try spend(nubank, 45_000, 10, "groceries")
    try wallets.transfer(
      from: .wallet(nubank.uuid), to: .wallet(bradesco.uuid), sentMinor: 70_000, receivedMinor: 70_000, date: day(12))
    try spend(bradesco, 20_000, 13, "transportation")
    let mainCard = try addCard("Main card")
    try buy(30_000, day(9), on: mainCard, closing: day(3, 2), "restaurants")
    cardId = try addCard("Nubank Visa")
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix)) }
    TransactionRepository.invalidateCache()
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  // MARK: - Made-up rows

  private func addMain(_ title: String, _ amount: Int, _ type: String, _ date: Date, _ category: String) throws {
    try repo.insertTransaction(TransactionModel(
      title: title, category: category, amount: amount, type: type,
      dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor))
    TransactionRepository.invalidateCache()
  }

  private func spend(_ wallet: Wallet, _ amount: Int, _ d: Int, _ category: String) throws {
    try wallets.addEntry(
      walletUuid: wallet.uuid, kind: .expense, amountMinor: amount, date: day(d), title: "x", category: category)
  }

  private func addCard(_ name: String) throws -> Int {
    try db.insertCreditCard(
      name: name, lastFourDigits: "1234", cardBrand: "visa", closingDay: 3, dueDay: 10, creditLimit: nil,
      cardColor: "blue", userId: uid)
  }

  /// The card's statement that closes on `closing`, due a week later.
  private func statement(_ card: Int, closing: Date) throws -> Int {
    let held = StatementRepository(db: db).fetchStatements(forCardId: card).first { $0.closingDate == closing }?.id
    return try held ?? db.insertStatement(
      creditCardId: card, closingDate: Int(closing.timeIntervalSince1970),
      dueDate: Int(closing.addingTimeInterval(7 * 86_400).timeIntervalSince1970), totalAmount: 0, userId: uid)
  }

  @discardableResult
  private func buy(
    _ amount: Int, _ date: Date, on card: Int, closing: Date, _ category: String, type: String = "expense"
  ) throws -> Int {
    let id = try repo.insertTransactionAndGetId(TransactionModel(
      title: "Card", category: category, amount: amount, type: type,
      dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor))
    try repo.updateCreditCardFields(
      transactionId: id, creditCardId: card, statementId: statement(card, closing: closing), isCreditCardStatement: false)
    TransactionRepository.invalidateCache()
    return id
  }

  private func pay(_ amount: Int, _ date: Date, closing: Date) throws {
    let debit = try repo.insertTransactionAndGetId(TransactionModel(
      title: "Payment", category: TransactionCategory.creditCard.key, amount: amount, type: "expense",
      dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor))
    XCTAssertTrue(db.setStatementPaymentFlag(transactionId: debit, isStatementPayment: true))
    let credit = try buy(amount, date, on: cardId, closing: closing, TransactionCategory.creditCard.key, type: "income")
    XCTAssertTrue(db.setStatementPaymentLink(transactionId: credit, paymentId: debit))
    TransactionRepository.invalidateCache()
  }

  private func accounts(_ text: String?) {
    XCTAssertTrue(db.runStatement("UPDATE CreditCards SET accounts = ? WHERE id = ?;", [text, cardId]))
  }
  private func accounts() -> String? {
    db.queryRows("SELECT accounts FROM CreditCards WHERE id = ?;", [cardId]).first?["accounts"] as? String
  }

  // MARK: - What the screens read

  private var ledger: TransactionLedgerService {
    let cards = CreditCardService(
      cardRepo: CreditCardRepository(db: db), stmtRepo: StatementRepository(db: db), transactionRepo: repo)
    return TransactionLedgerService(
      transactionRepo: repo, budgetRepo: BudgetRepository(), creditCardService: cards, statementUserId: { [uid] in uid })
  }

  /// Main's balance: R$ 1,000.00 to start with, and its rows up to that day.
  private func mainBalance(_ date: Date) -> Int {
    100_000 + ledger.cashTransactionsForBalance().filter { $0.date <= date }
      .reduce(0) { $0 + ($1.type == .income ? $1.amount : -$1.amount) }
  }
  private var mainUsed: Int {
    BudgetAllocationService(transactionRepo: repo).getUnallocatedCategoriesWithSpending(
      forMonth: january, in: LedgerScope(groupId: nil, localUid: uid)).reduce(0) { $0 + $1.spentAmount }
  }
  private func used(_ wallet: Wallet) -> Int {
    wallets.usedTotal(currency: BudgetKey.wallet(wallet.uuid), month: january)
  }
  private func all(out: Set<String> = []) -> AllWallets {
    AllWallets(service: wallets, todayRate: { _ in nil }, closeRate: { _, _ in nil }, now: day(15), leftOut: out)
  }
  /// Without the Wise wallet of the sample (R$ 432.00 in every balance, R$ 108.00 in used), which has no card.
  private func balances(_ all: AllWallets) -> [Int] {
    [day(15, hour: 23), day(31, hour: 23), day(10, 2, hour: 23)].map {
      all.balances().total(main: mainBalance($0), asOf: $0).minor
    }
  }
  private func allUsed(_ all: AllWallets) -> Int {
    all.month(january, main: AllWallets.MainMonth(used: mainUsed)).used.minor
  }
  private func onFeb10() -> [Int] {
    let end = day(10, 2, hour: 23)
    return [mainBalance(end), wallets.balance(walletUuid: nubank.uuid, asOf: end), wallets.balance(walletUuid: bradesco.uuid, asOf: end)]
  }

  private func check(
    balance: [Int], feb10: [Int], used expected: [Int], all total: Int, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(balances(all()), balance, file: file, line: line)
    XCTAssertEqual(onFeb10(), feb10, file: file, line: line)
    XCTAssertEqual([mainUsed, used(nubank), used(bradesco)], expected, file: file, line: line)
    XCTAssertEqual(allUsed(all()), total, file: file, line: line)
  }

  private func market() throws { try buy(25_000, day(11), on: cardId, closing: day(3, 2), "groceries") }

  // MARK: - The cases

  func testACardOfAWalletFromTheStart() throws {
    try market()
    accounts("000000=\(nubank.uuid)")
    check(balance: [825_000, 675_000, 620_000], feb10: [460_000, 110_000, 50_000],
          used: [240_000, 70_000, 20_000], all: 330_000)
    // The list: the purchase on its day, the statement on its due day, with the wallet's name.
    let january = all().rows(month: january, mainRows: repo.mainAccountTransactions())
    XCTAssertEqual(january.filter { if case .entry(let e, let w) = $0 { return e.card != nil && w.uuid == nubank.uuid } else { return false } }.count, 1)
    XCTAssertEqual(wallets.listEntries(walletUuid: nubank.uuid).compactMap(\.card).map(\.kind).filter { $0 == .statement }.count, 1)
    // Its own screen opens the purchase itself.
    let rows = WalletTransactionRepository(plan: BudgetKey.wallet(nubank.uuid), service: wallets).fetchTransactions()
    XCTAssertEqual(rows.filter { ($0.id ?? 0) > 0 }.map(\.amount), [25_000])
    // What is on the card still has to leave: Main's dinner is not in this sum.
    let m = all().month(self.january, main: AllWallets.MainMonth(used: mainUsed))
    XCTAssertEqual(m.commitments?.outstandingCard, 25_000)
  }

  func testWithNoAccountTheCardIsMains() throws {
    try market()
    check(balance: [825_000, 675_000, 620_000], feb10: [435_000, 135_000, 50_000],
          used: [265_000, 45_000, 20_000], all: 330_000)
    XCTAssertTrue(wallets.cards.accounts.isEmpty)
  }

  func testAMovedCardLeavesWhatWasDue() throws {
    try buy(10_000, day(20, 12, year: 2026), on: cardId, closing: day(3), "shopping")
    try market()
    XCTAssertEqual(wallets.firstOpenStatement(ofCard: cardId).closing, 202702)
    try wallets.setAccount(nubank.uuid, ofCard: cardId)
    XCTAssertEqual(accounts(), "202702=\(nubank.uuid)")
    XCTAssertEqual(wallets.cards(ofWallet: nubank.uuid).compactMap(\.id), [cardId])
    check(balance: [815_000, 665_000, 610_000], feb10: [450_000, 110_000, 50_000],
          used: [240_000, 70_000, 20_000], all: 330_000)
  }

  // MARK: - The wallet field of a new entry (rules.md, sections 8 and 4)

  func testTheFormStartsWithWhatIsOpenOrWasUsedLast() throws {
    let main = WalletService.mainAccountId
    XCTAssertEqual(wallets.entryAccounts.map(\.id), [main, nubank.uuid, bradesco.uuid, wise.uuid])
    XCTAssertEqual(wallets.startingAccount(shown: nil), main)
    XCTAssertEqual(wallets.startingAccount(shown: bradesco.uuid), bradesco.uuid)
    XCTAssertEqual(wallets.startingAccount(shown: AllWallets.accountId), main, "nothing used yet")
    let view = try XCTUnwrap(wallets.createView(name: "Banks", accounts: [nubank.uuid, wise.uuid]))
    XCTAssertEqual(wallets.startingAccount(shown: view.id), nubank.uuid, "the view's first: Main is not in it")

    wallets.rememberEntryAccount(wise.uuid)
    XCTAssertEqual(wallets.startingAccount(shown: AllWallets.accountId), wise.uuid)
    XCTAssertEqual(wallets.startingAccount(shown: view.id), wise.uuid)
    XCTAssertEqual(wallets.startingAccount(shown: nil), main, "one account open: that one")
    wallets.rememberEntryAccount(bradesco.uuid)
    XCTAssertEqual(wallets.startingAccount(shown: view.id), nubank.uuid, "used last, but not in the view")
    try wallets.setArchived(uuid: bradesco.uuid, true)
    XCTAssertEqual(wallets.startingAccount(shown: AllWallets.accountId), main, "the last one was archived")
  }

  func testACardSaysItsWalletOnlyWhenThereIsAChoice() throws {
    try wallets.setAccount(nubank.uuid, ofCard: cardId)
    let card = try XCTUnwrap(CreditCardRepository(db: db).fetchCard(byId: cardId))
    XCTAssertEqual(wallets.cardAccountOptions.map(\.id), [WalletService.mainAccountId, nubank.uuid, bradesco.uuid])
    XCTAssertEqual(wallets.label(of: card), "Nubank Visa ****1234 · Nubank")
    // It moved: a statement from before is still Main's.
    XCTAssertEqual(wallets.accountName(ofCard: cardId, closing: day(3, 1)), wallets.mainAccountName)
    XCTAssertEqual(wallets.accountName(ofCard: cardId, closing: day(3, 3)), "Nubank")
    try wallets.setArchived(uuid: nubank.uuid, true)
    try wallets.setArchived(uuid: bradesco.uuid, true)
    XCTAssertEqual(wallets.label(of: card), "Nubank Visa ****1234")
  }

  func testAnotherCurrencyKeepsTheNumber() {
    XCTAssertEqual(CurrencyUtils.sameNumber(5_000, from: "BRL", to: "USD"), 5_000)
    XCTAssertEqual(CurrencyUtils.sameNumber(5_025, from: "BRL", to: "JPY"), 50)
    XCTAssertEqual(CurrencyUtils.sameNumber(50, from: "JPY", to: "BRL"), 5_000)
  }

  func testAPaymentLeavesTheWalletAndIsNoSpending() throws {
    try market()
    try pay(10_000, day(14), closing: day(3, 2))
    accounts("000000=\(nubank.uuid)")
    check(balance: [815_000, 665_000, 620_000], feb10: [460_000, 110_000, 50_000],
          used: [240_000, 70_000, 20_000], all: 330_000)
    // A statement with a payment on it does not go along to another account.
    XCTAssertEqual(wallets.firstOpenStatement(ofCard: cardId).closing, 202703)
  }

  func testAWalletLeftOutTakesItsCardAlong() throws {
    try market()
    accounts("000000=\(nubank.uuid)")
    XCTAssertEqual(balances(all(out: [nubank.uuid])), [690_000, 540_000, 510_000])
    XCTAssertEqual(allUsed(all(out: [nubank.uuid])), 260_000)
  }

  func testAnUnknownWalletOrOneInAnotherCurrencyIsMain() throws {
    try market()
    for account in ["not-a-wallet", wise.uuid] {
      accounts("000000=\(account)")
      check(balance: [825_000, 675_000, 620_000], feb10: [435_000, 135_000, 50_000],
            used: [265_000, 45_000, 20_000], all: 330_000)
    }
  }

  func testNoneCountsNowhere() throws {
    try market()
    accounts("000000=none")
    check(balance: [825_000, 675_000, 645_000], feb10: [460_000, 135_000, 50_000],
          used: [240_000, 45_000, 20_000], all: 305_000)
  }

  // MARK: - Moves

  func testMoves() {
    func moved(_ before: String?, to account: String, from closing: Int) -> String? {
      var history = CardAccountHistory(before)
      history.move(to: account, from: closing)
      return history.text
    }
    XCTAssertEqual(moved(nil, to: "nubank", from: 202702), "202702=nubank")
    XCTAssertEqual(moved("202702=nubank", to: "bradesco", from: 202704), "202702=nubank,202704=bradesco")
    XCTAssertNil(moved("202702=nubank", to: "main", from: 202702))
    XCTAssertEqual(moved("000000=nubank", to: "main", from: 202702), "000000=nubank,202702=main")

    func left(_ before: String, past: String?) -> String? {
      var history = CardAccountHistory(before)
      history.leave("nubank", from: 202702, past: past)
      return history.text
    }
    XCTAssertEqual(left("000000=nubank", past: "none"), "000000=none,202702=main")
    XCTAssertEqual(left("000000=nubank", past: nil), "000000=nubank,202702=main")
    XCTAssertEqual(left("202612=nubank,202704=bradesco", past: "none"), "202612=none,202702=main,202704=bradesco")
    XCTAssertNil(left("202703=nubank", past: "none"))
    XCTAssertNil(CardAccountHistory("nonsense,=x,202702=").text)
  }

  func testClosingAWalletSendsItsCardToMain() throws {
    try buy(10_000, day(20, 12, year: 2026), on: cardId, closing: day(3), "shopping")
    try market()
    try wallets.setAccount(nubank.uuid, ofCard: cardId, isNew: true)
    XCTAssertEqual(accounts(), "000000=\(nubank.uuid)")
    try wallets.setArchived(uuid: nubank.uuid, true)
    XCTAssertEqual(accounts(), "000000=\(nubank.uuid),202702=main")
    XCTAssertEqual(mainUsed, 265_000)
    try wallets.deleteWallet(uuid: nubank.uuid)
    XCTAssertEqual(accounts(), "000000=none,202702=main")
  }

  func testACopyNamesTheCopiedWallets() {
    XCTAssertTrue(db.runStatement("UPDATE CreditCards SET accounts = ? WHERE id = ?;", ["000000=a,202702=b,202703=c", cardId]))
    XCTAssertTrue(WalletService.relinkCards([cardId], wallets: ["a": "x", "c": "y"], db: db))
    XCTAssertEqual(accounts(), "000000=x,202702=main,202703=y")
  }
}
