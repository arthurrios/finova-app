//
//  DeadStatementLinkTests.swift
//  FinovaTests
//
//  Card purchases whose `statement_id` points at a statement that no longer exists, with no statement
//  uuid to resolve them by. `DBHelper.relinkDeadStatementLinks` puts each on the live statement of its
//  card whose period holds it. All data here is made up.
//

import XCTest

@testable import Finova

final class DeadStatementLinkTests: XCTestCase {
    private var db: DBHelper!
    private var dbPath: URL!
    private var userUID: String!
    private var txRepo: TransactionRepository!
    private var cardId = 0
    /// Closes 1 Feb, due 5 Feb.
    private var feb = 0
    /// Closes 1 Mar, due 5 Mar.
    private var mar = 0
    /// Closes 1 Apr, due 5 Apr.
    private var apr = 0
    private let dead = 72

    private let calendar = Calendar.current

    override func setUp() {
        super.setUp()
        userUID = "deadlinks_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = userUID
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaDeadLinks-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        txRepo = TransactionRepository(db: db)
        TransactionRepository.invalidateCache()

        cardId = CreditCardRepository(db: db).insertCard(
            CreditCard(
                name: "Test Card", lastFourDigits: "0000", cardBrand: .visa,
                closingDay: 1, dueDay: 5, creditLimit: 500_000,
                cardColor: .blue, userId: userUID,
                isDeleted: false, isDefault: false, createdAt: Date(), updatedAt: Date())
        ) ?? 0
        XCTAssertGreaterThan(cardId, 0, "setup: card insert failed")
        feb = statement(closing: day(2026, 2, 1), due: day(2026, 2, 5))
        mar = statement(closing: day(2026, 3, 1), due: day(2026, 3, 5))
        apr = statement(closing: day(2026, 4, 1), due: day(2026, 4, 5))
        XCTAssertNil(
            db.fetchSingleInt("SELECT id FROM CreditCardStatements WHERE id = ?;", intBinding: dead),
            "setup: the dead id must not exist")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    // MARK: - Fixture

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    private func statement(closing: Date, due: Date) -> Int {
        let id = (try? db.insertStatement(
            creditCardId: cardId, closingDate: Int(closing.timeIntervalSince1970),
            dueDate: Int(due.timeIntervalSince1970), totalAmount: 0, userId: userUID)) ?? 0
        XCTAssertGreaterThan(id, 0, "setup: statement insert failed")
        return id
    }

    /// A purchase on the card whose statement link is `statementId` (dead by default).
    @discardableResult
    private func purchase(
        _ title: String, on date: Date, amount: Int = 10_000, statementId: Int? = nil,
        installment: Int? = nil
    ) -> Int {
        try? txRepo.insertTransaction(
            TransactionTestFixtures.makeTransactionModel(
                title: title, amount: amount,
                dateTimestamp: Int(date.timeIntervalSince1970),
                budgetMonthDate: date.monthAnchor,
                hasInstallments: installment != nil ? true : nil,
                installmentNumber: installment,
                totalInstallments: installment != nil ? 10 : nil,
                creditCardId: cardId))
        guard let id = db.fetchSingleInt("SELECT id FROM Transactions WHERE title = ?;", textBinding: title) else {
            XCTFail("setup: could not insert \(title)")
            return 0
        }
        // The state the old iCloud recovery left: an integer to nothing, no statement uuid.
        db.executeSyncUpdate(
            "UPDATE Transactions SET statement_id = ?, statement_uuid = NULL, sync_status = 'synced' WHERE id = ?;",
            intBindings: [statementId ?? dead, id])
        return id
    }

    private func statementId(of tx: Int) -> Int? {
        db.fetchSingleInt("SELECT statement_id FROM Transactions WHERE id = ?;", intBinding: tx)
    }

    private func relink() -> Int {
        let moved = db.relinkDeadStatementLinks(userId: userUID)
        TransactionRepository.invalidateCache()
        return moved
    }

    // MARK: - Where a purchase goes

    func testAPurchaseGoesOnTheStatementWhosePeriodHoldsIt() {
        let midFeb = purchase("Mid February", on: day(2026, 2, 10))
        let lateFeb = purchase("Late February", on: day(2026, 2, 28))

        XCTAssertEqual(relink(), 2)
        XCTAssertEqual(statementId(of: midFeb), mar)
        XCTAssertEqual(statementId(of: lateFeb), mar)
    }

    func testAPurchaseOnTheClosingDayIsOnTheNextStatement() {
        let onClosing = purchase("On closing day", on: day(2026, 3, 1))

        relink()
        XCTAssertEqual(statementId(of: onClosing), apr, "as calculateClosingDate routes it")
    }

    func testTheFirstStatementTakesTheMonthBeforeItsClosing() {
        let january = purchase("January", on: day(2026, 1, 15))
        let tooOld = purchase("Too old", on: day(2025, 11, 15))

        XCTAssertEqual(relink(), 1)
        XCTAssertEqual(statementId(of: january), feb)
        XCTAssertEqual(statementId(of: tooOld), dead, "no statement holds it: left as it was")
    }

    func testAPurchaseAfterTheLastStatementIsLeftAlone() {
        let later = purchase("After every statement", on: day(2026, 4, 20))

        XCTAssertEqual(relink(), 0)
        XCTAssertEqual(statementId(of: later), dead)
    }

    func testAnInstallmentGoesOnTheStatementDueThatDay() {
        // Installments are dated to their statement's due date, which the period rule would put on
        // the next statement.
        let second = purchase("Speakers (2/10)", on: day(2026, 3, 5), installment: 2)

        relink()
        XCTAssertEqual(statementId(of: second), mar)
    }

    // MARK: - What the move writes

    func testTheMoveWritesTheUuidAndIsSentBySync() throws {
        let tx = purchase("Groceries", on: day(2026, 2, 10), amount: 12_345)

        relink()
        let marUuid = try XCTUnwrap(
            db.fetchSingleString("SELECT uuid FROM CreditCardStatements WHERE id = ?;", intBinding: mar))
        XCTAssertEqual(
            db.fetchSingleString("SELECT statement_uuid FROM Transactions WHERE id = ?;", intBinding: tx),
            marUuid, "only the uuid travels; without it the move reverts on the next resolve")
        XCTAssertEqual(
            db.fetchSingleString("SELECT sync_status FROM Transactions WHERE id = ?;", intBinding: tx),
            "pending")
        XCTAssertEqual(db.resolveUuidForeignKeys(), 0, "the uuid and the integer agree")
        XCTAssertEqual(statementId(of: tx), mar)
    }

    func testTheStatementTotalTakesThePurchase() {
        purchase("Groceries", on: day(2026, 2, 10), amount: 12_345)
        purchase("Fuel", on: day(2026, 2, 12), amount: 5_000)

        relink()
        XCTAssertEqual(
            db.fetchSingleInt("SELECT total_amount FROM CreditCardStatements WHERE id = ?;", intBinding: mar),
            17_345)
    }

    func testRunningTwiceMovesNothingTheSecondTime() {
        purchase("Groceries", on: day(2026, 2, 10))

        XCTAssertEqual(relink(), 1)
        XCTAssertEqual(relink(), 0)
    }

    // MARK: - What it must not touch

    func testALiveLinkIsNotTouched() {
        let tx = purchase("Already fine", on: day(2026, 2, 10), statementId: feb)

        XCTAssertEqual(relink(), 0)
        XCTAssertEqual(statementId(of: tx), feb, "a live link is the user's, even if the dates disagree")
    }

    func testARowWhoseUuidStillResolvesIsLeftToTheResolver() throws {
        let tx = purchase("Uuid ok", on: day(2026, 2, 10))
        let aprUuid = try XCTUnwrap(
            db.fetchSingleString("SELECT uuid FROM CreditCardStatements WHERE id = ?;", intBinding: apr))
        db.executeSyncUpdate(
            "UPDATE Transactions SET statement_uuid = ? WHERE id = ?;", textBindings: [aprUuid], intBindings: [tx])

        XCTAssertEqual(relink(), 0, "the uuid is authoritative")
    }

    func testAUuidOfAStatementNotHereYetIsKept() {
        // The statement is still arriving: the resolver links it later. Overwriting the uuid would
        // send a wrong link to every device.
        let tx = purchase("Arriving", on: day(2026, 2, 10))
        db.executeSyncUpdate(
            "UPDATE Transactions SET statement_uuid = 'AAAAAAAA-0000-4000-8000-000000000001' WHERE id = ?;",
            intBindings: [tx])

        XCTAssertEqual(relink(), 0)
        XCTAssertEqual(
            db.fetchSingleString("SELECT statement_uuid FROM Transactions WHERE id = ?;", intBinding: tx),
            "AAAAAAAA-0000-4000-8000-000000000001")
    }

    func testAUuidOfADeletedStatementIsRelinked() throws {
        let gone = statement(closing: day(2026, 3, 2), due: day(2026, 3, 6))
        let goneUuid = try XCTUnwrap(
            db.fetchSingleString("SELECT uuid FROM CreditCardStatements WHERE id = ?;", intBinding: gone))
        db.executeSyncUpdate("UPDATE CreditCardStatements SET is_deleted = 1 WHERE id = ?;", intBindings: [gone])
        let tx = purchase("On a deleted statement", on: day(2026, 2, 10), statementId: gone)
        db.executeSyncUpdate(
            "UPDATE Transactions SET statement_uuid = ? WHERE id = ?;", textBindings: [goneUuid], intBindings: [tx])

        XCTAssertEqual(relink(), 1)
        XCTAssertEqual(statementId(of: tx), mar)
    }

    func testAPaidStatementIsNeverATarget() {
        db.executeSyncUpdate(
            "UPDATE CreditCardStatements SET is_paid = 1, paid_amount = 0 WHERE id = ?;", intBindings: [mar])
        let inPaidPeriod = purchase("In a paid period", on: day(2026, 2, 10))
        let afterIt = purchase("After it", on: day(2026, 3, 10))

        XCTAssertEqual(relink(), 1)
        XCTAssertEqual(statementId(of: inPaidPeriod), dead, "its total would pass what was paid")
        XCTAssertEqual(statementId(of: afterIt), apr, "a paid statement still marks the periods")
    }

    func testAGroupRowIsNotTouched() {
        let tx = purchase("Group purchase", on: day(2026, 2, 10))
        db.executeSyncUpdate(
            "UPDATE Transactions SET shared_group_id = 'grp-other' WHERE id = ?;", intBindings: [tx])

        XCTAssertEqual(relink(), 0, "another member may own it")
        XCTAssertEqual(statementId(of: tx), dead)
    }

    func testAnotherAccountsRowIsNotTouched() {
        let tx = purchase("Someone else", on: day(2026, 2, 10))
        db.executeSyncUpdate(
            "UPDATE Transactions SET user_id = 'another-account' WHERE id = ?;", intBindings: [tx])

        XCTAssertEqual(relink(), 0)
    }

    func testAHandPlacedRowIsLeftWhenItsGroupDisagrees() {
        // Two purchases were on the same dead statement, but their dates now point at two different
        // live ones. The one the user moved by hand keeps its (lost) intent: not guessed.
        let normal = purchase("Normal", on: day(2026, 2, 10))
        let placed = purchase("Placed by hand", on: day(2026, 3, 10))
        db.executeSyncUpdate(
            "UPDATE Transactions SET is_statement_overridden = 1 WHERE id = ?;", intBindings: [placed])

        XCTAssertEqual(relink(), 1)
        XCTAssertEqual(statementId(of: normal), mar)
        XCTAssertEqual(statementId(of: placed), dead)
    }

    func testAHandPlacedRowMovesWhenItsGroupAgrees() {
        let a = purchase("Hand A", on: day(2026, 2, 3))
        let b = purchase("Hand B", on: day(2026, 2, 8))
        db.executeSyncUpdate(
            "UPDATE Transactions SET is_statement_overridden = 1 WHERE id IN (?, ?);", intBindings: [a, b])

        XCTAssertEqual(relink(), 2)
        XCTAssertEqual(statementId(of: a), mar)
        XCTAssertEqual(statementId(of: b), mar)
    }

    // MARK: - The pure rule

    func testTwoStatementsClosingTheSameDayAreAmbiguous() {
        let s = [
            StatementPeriodMatcher.Statement(id: 1, closingDate: day(2026, 2, 1), dueDate: day(2026, 2, 5)),
            StatementPeriodMatcher.Statement(id: 2, closingDate: day(2026, 3, 1), dueDate: day(2026, 3, 5)),
            StatementPeriodMatcher.Statement(id: 3, closingDate: day(2026, 3, 1), dueDate: day(2026, 3, 5)),
        ]
        XCTAssertNil(StatementPeriodMatcher.statement(for: day(2026, 2, 10), isInstallment: false, in: s))
        XCTAssertNil(StatementPeriodMatcher.statement(for: day(2026, 3, 5), isInstallment: true, in: s))
        XCTAssertEqual(StatementPeriodMatcher.statement(for: day(2026, 1, 20), isInstallment: false, in: s)?.id, 1)
    }
}
