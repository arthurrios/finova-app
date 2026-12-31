//
//  ActiveSpaceScopingTests.swift
//  FinovaTests
//
//  Family groups step 6a: the whole app shows the ACTIVE space. Personal rows and two groups' rows
//  in one real database; each read path returns only the active space, writes in a group are
//  tagged with it, a denied write changes nothing and a group delete is a tombstone.
//

import XCTest
@testable import Finova

final class ActiveSpaceScopingTests: XCTestCase {
    private let me = "uid-me"
    private let ana = "uid-ana"      // owner of g1
    private let bob = "uid-bob"      // another member of g1
    private let stranger = "uid-stranger"
    private let g1 = "group-one"
    private let g2 = "group-two"     // owned by me
    private let g3 = "group-three"   // I am not a member

    private var db: DBHelper!
    private var path: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var savedShared: ActiveSpace!
    private var savedUid: String?
    private var hydrated = true
    private let month = Date().monthAnchor

    override func setUp() {
        super.setUp()
        path = FileManager.default.temporaryDirectory
            .appendingPathComponent("ActiveSpace-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: "device-me")
        suite = "ActiveSpaceScopingTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        savedUid = UIDUserDefaultsManager.shared.currentUserUID
        UIDUserDefaultsManager.shared.currentUserUID = me
        savedShared = ActiveSpace.shared
        let db = self.db!
        ActiveSpace.shared = ActiveSpace(db: db, defaults: defaults, account: { [me] in me },
                                         isHydrated: { [weak self] _, _ in self?.hydrated ?? false })
        TransactionRepository.invalidateCache()

        // g1: Ana owns it, I am a member with the default switches (own rows only), Bob too.
        var one = FamilyGroup(id: g1, name: "Casa", ownerUid: ana, ownerName: "Ana")
        one.members.append(GroupMember(uid: me, name: "Me"))
        one.members.append(GroupMember(uid: bob, name: "Bob"))
        XCTAssertTrue(GroupSpaceStore.save(one, db: db, account: me))
        // g2: I own it.
        var two = FamilyGroup(id: g2, name: "Viagem", ownerUid: me, ownerName: "Me")
        two.members.append(GroupMember(uid: ana, name: "Ana"))
        XCTAssertTrue(GroupSpaceStore.save(two, db: db, account: me))
        // g3: on this phone, but I am not in it.
        XCTAssertTrue(GroupSpaceStore.save(FamilyGroup(id: g3, name: "Outro", ownerUid: stranger, ownerName: "X"),
                                           db: db, account: me))
        seed()
    }

    override func tearDown() {
        ActiveSpace.shared = savedShared
        UIDUserDefaultsManager.shared.currentUserUID = savedUid
        UserDefaults().removePersistentDomain(forName: suite)
        TransactionRepository.invalidateCache()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        super.tearDown()
    }

    // MARK: - Seed

    /// One row of every kind per space: mine (personal), another login's (personal), g1 (made by
    /// me and by Bob), g2, g3.
    private func seed() {
        func tx(_ title: String, user: String, group: String?, maker: String?) {
            XCTAssertTrue(db.runStatement("""
                INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, user_id,
                                          shared_group_id, created_by_uid)
                VALUES (?, 'market', 'expense', 1000, ?, ?, ?, ?, ?);
                """, [title, Int(Date().timeIntervalSince1970), month, user, group, maker]))
        }
        tx("mine", user: me, group: nil, maker: me)
        tx("stranger-personal", user: stranger, group: nil, maker: stranger)
        tx("g1-mine", user: me, group: g1, maker: me)
        tx("g1-bob", user: bob, group: g1, maker: bob)
        tx("g2-ana", user: ana, group: g2, maker: ana)
        tx("g3-x", user: stranger, group: g3, maker: stranger)

        func budget(_ amount: Int, user: String, group: String?) {
            XCTAssertTrue(db.runStatement("""
                INSERT INTO Budgets (uuid, month_date, amount, user_id, shared_group_id, created_by_uid)
                VALUES (?, ?, ?, ?, ?, ?);
                """, [UUID().uuidString, month, amount, user, group, user]))
        }
        budget(100, user: me, group: nil)
        budget(200, user: bob, group: g1)
        budget(300, user: ana, group: g2)

        func allocation(_ category: String, user: String, group: String?) {
            XCTAssertTrue(db.runStatement("""
                INSERT INTO BudgetAllocations (month_date, category_key, allocated_amount, user_id, shared_group_id, created_by_uid)
                VALUES (?, ?, 500, ?, ?, ?);
                """, [month, category, user, group, user]))
        }
        allocation("market", user: me, group: nil)
        allocation("food", user: bob, group: g1)
        allocation("transport", user: ana, group: g2)

        func card(_ name: String, user: String, group: String?) {
            XCTAssertTrue(db.runStatement("""
                INSERT INTO CreditCards (name, last_four_digits, card_brand, closing_day, due_day, card_color,
                                         user_id, is_deleted, is_default, created_at, updated_at, shared_group_id, created_by_uid)
                VALUES (?, '1234', 'visa', 1, 10, 'blue', ?, 0, 0, 0, 0, ?, ?);
                """, [name, user, group, user]))
        }
        card("personal-card", user: me, group: nil)
        card("g1-card-mine", user: me, group: g1)
        card("g2-card", user: ana, group: g2)
    }

    private func switchTo(_ space: SyncSpace) {
        XCTAssertTrue(ActiveSpace.shared.switchTo(space))
        TransactionRepository.invalidateCache()
    }

    private func titles() -> [String] {
        TransactionRepository(db: db).fetchAllTransactions().map(\.title).sorted()
    }

    private func scalar(_ sql: String, _ bindings: [Any?] = []) -> Any? {
        db.queryRows(sql, bindings).first?.values.first
    }

    // MARK: - Active space

    func testDefaultsToPersonalAndPersistsPerLogin() {
        XCTAssertEqual(ActiveSpace.shared.current, .personal)
        switchTo(.group(g1))
        XCTAssertEqual(ActiveSpace.shared.current, .group(g1))
        // A fresh object on the same defaults (next launch) keeps the pick.
        let db = self.db!
        let again = ActiveSpace(db: db, defaults: defaults, account: { [me] in me }, isHydrated: { _, _ in true })
        XCTAssertEqual(again.current, .group(g1))
        XCTAssertEqual(again.currentGroup?.name, "Casa")
        // Another login on the same phone has its own pick.
        let other = ActiveSpace(db: db, defaults: defaults, account: { [ana] in ana }, isHydrated: { _, _ in true })
        XCTAssertEqual(other.current, .personal)
    }

    func testSwitchPostsActiveSpaceChanged() {
        let posted = expectation(forNotification: .activeSpaceChanged, object: nil)
        switchTo(.group(g2))
        wait(for: [posted], timeout: 1)
    }

    func testGroupNotJoinedIsRefused() {
        XCTAssertFalse(ActiveSpace.shared.switchTo(.group(g3)))
        XCTAssertEqual(ActiveSpace.shared.current, .personal)
    }

    func testFallsBackToPersonalWhenTheGroupIsGoneOrIAmRemoved() {
        switchTo(.group(g1))
        // Removed from g1.
        db.runStatement("UPDATE FamilyGroupMembers SET is_removed = 1 WHERE shared_group_id = ? AND uid = ?;", [g1, me])
        NotificationCenter.default.post(name: .familyGroupsChanged, object: nil)
        XCTAssertEqual(ActiveSpace.shared.current, .personal)

        switchTo(.group(g2))
        db.runStatement("UPDATE FamilyGroups SET is_deleted = 1 WHERE uuid = ?;", [g2])
        NotificationCenter.default.post(name: .familyGroupsChanged, object: nil)
        XCTAssertEqual(ActiveSpace.shared.current, .personal)
        XCTAssertEqual(LedgerScope.active.groupId, nil)
    }

    // MARK: - Reads

    func testTransactionsFollowTheActiveSpace() {
        XCTAssertEqual(titles(), ["mine"])
        switchTo(.group(g1))
        XCTAssertEqual(titles(), ["g1-bob", "g1-mine"])
        switchTo(.group(g2))
        XCTAssertEqual(titles(), ["g2-ana"])
        switchTo(.personal)
        XCTAssertEqual(titles(), ["mine"])
    }

    func testPinnedPersonalRepositoryIgnoresTheSwitcher() {
        switchTo(.group(g1))
        XCTAssertEqual(TransactionRepository.personal(db: db).fetchAllTransactions().map(\.title), ["mine"])
        XCTAssertEqual(ActiveSpace.shared.performInPersonalSpace { titles() }, ["mine"])
        XCTAssertEqual(titles(), ["g1-bob", "g1-mine"])
    }

    // MARK: - Lost repeats

    /// Months 1...4 of a repeat in one space. `head` nil: single rows.
    private func months(_ group: String?, maker: String, repeats: Bool) throws -> [Int] {
        let repo = TransactionRepository(db: db)
        var ids: [Int] = []
        for offset in 1...4 {
            let anchor = Date().monthAnchor(offsetByMonths: offset)
            let date = Calendar.current.date(byAdding: .day, value: 9, to: Date.fromMonthAnchor(anchor))!
            let id = try repo.insertTransactionAndGetId(TransactionModel(
                title: "Phone", category: "utilities", amount: 5_000, type: "expense",
                dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: anchor,
                isRecurring: repeats && ids.isEmpty, parentTransactionId: repeats ? ids.first : nil, seriesPeriod: anchor))
            db.runStatement("UPDATE Transactions SET shared_group_id = ?, created_by_uid = ? WHERE id = ?;", [group, maker, id])
            ids.append(id)
        }
        if repeats { try repo.updateParentTransactionId(transactionId: ids[0], parentId: ids[0]) }
        TransactionRepository.invalidateCache()
        return ids
    }

    func testLostMonthsInAGroupCanBeLinked() throws {
        switchTo(.group(g2))
        let lost = try months(g2, maker: ana, repeats: false)
        _ = try months(nil, maker: me, repeats: false)
        let linker = LooseSeriesLinker(repo: TransactionRepository(db: db), db: db)
        let plan = try XCTUnwrap(linker.plan(from: lost[0]))
        XCTAssertEqual(Set([plan.headId] + plan.memberIds), Set(lost), "Only the group's rows")
        try linker.link(plan, repeats: true)
        let rows = TransactionRepository(db: db).fetchAllTransactions().filter { $0.title == "Phone" }
        XCTAssertTrue(rows.allSatisfy { $0.parentTransactionId == lost[0] })
    }

    func testOldCopiesInAGroupGoAndTheOtherSpaceStays() throws {
        switchTo(.group(g2))
        let old = try months(g2, maker: me, repeats: false)
        let kept = try months(g2, maker: me, repeats: true)
        let personal = try months(nil, maker: me, repeats: false)
        let linker = LooseSeriesLinker(repo: TransactionRepository(db: db), db: db)
        let plan = try XCTUnwrap(linker.oldCopies(besides: kept[2]))
        XCTAssertEqual(Set(plan.ids), Set(old))
        try linker.deleteOldCopies(plan)
        let left = TransactionRepository(db: db).fetchAllTransactions().filter { $0.title == "Phone" }.compactMap(\.id)
        XCTAssertEqual(Set(left), Set(kept))
        switchTo(.personal)
        let mine = TransactionRepository(db: db).fetchAllTransactions().filter { $0.title == "Phone" }.compactMap(\.id)
        XCTAssertEqual(Set(mine), Set(personal))
        XCTAssertNil(linker.oldCopies(besides: personal[0]))
    }

    /// A member may delete only their own rows here, so the other member's copies are not offered.
    func testAMemberIsNotOfferedCopiesTheyMayNotDelete() throws {
        switchTo(.group(g1))
        _ = try months(g1, maker: bob, repeats: false)
        let kept = try months(g1, maker: me, repeats: true)
        let linker = LooseSeriesLinker(repo: TransactionRepository(db: db), db: db)
        XCTAssertNil(linker.oldCopies(besides: kept[0]))
        let own = try months(g1, maker: me, repeats: false)
        XCTAssertEqual(Set(try XCTUnwrap(linker.oldCopies(besides: kept[0])).ids), Set(own))
    }

    func testBudgetsFollowTheActiveSpace() {
        XCTAssertEqual(BudgetRepository(db: db).fetchBudgets().map(\.amount), [100])
        switchTo(.group(g1))
        XCTAssertEqual(BudgetRepository(db: db).fetchBudgets().map(\.amount), [200])
        switchTo(.group(g2))
        XCTAssertEqual(BudgetRepository(db: db).fetchBudgets().map(\.amount), [300])
    }

    func testAllocationsFollowTheActiveSpace() {
        XCTAssertEqual(BudgetAllocationRepository(db: db).fetchAllAllocations().map(\.category.key), ["market"])
        switchTo(.group(g1))
        XCTAssertEqual(BudgetAllocationRepository(db: db).fetchAllAllocations().map(\.category.key), ["food"])
        switchTo(.group(g2))
        XCTAssertEqual(BudgetAllocationRepository(db: db).fetchAllAllocations().map(\.category.key), ["transport"])
    }

    func testCardsFollowTheActiveSpace() {
        let repo = CreditCardRepository(db: db)
        XCTAssertEqual(repo.fetchAllCards(userId: me).map(\.name), ["personal-card"])
        switchTo(.group(g1))
        XCTAssertEqual(repo.fetchAllCards(userId: me).map(\.name), ["g1-card-mine"])
        switchTo(.group(g2))
        // Every member's cards in a group, not only mine.
        XCTAssertEqual(repo.fetchAllCards(userId: me).map(\.name), ["g2-card"])
        // An explicit personal scope (personal reminders) ignores the switcher.
        XCTAssertEqual(repo.fetchAllCards(userId: me, scope: LedgerScope(groupId: nil, localUid: me)).map(\.name),
                       ["personal-card"])
    }

    func testScopeFilterSQL() {
        XCTAssertEqual(LedgerScope(groupId: nil, localUid: me).sqlFilter().sql, "shared_group_id IS NULL AND user_id = ?")
        XCTAssertEqual(LedgerScope(groupId: g1, localUid: me).sqlFilter(alias: "t").sql, "t.shared_group_id = ?")
        XCTAssertEqual(LedgerScope(groupId: g1, localUid: me).sqlFilter().bindings, [g1])
    }

    // MARK: - Writes

    func testWritesInAGroupCarryTheGroupAndTheMaker() throws {
        switchTo(.group(g1))
        let id = try TransactionRepository(db: db).insertTransactionAndGetId(
            TransactionTestFixtures.makeTransactionModel(title: "new-in-g1"))
        let row = db.queryRows("SELECT shared_group_id, created_by_uid, user_id FROM Transactions WHERE id = ?;", [id]).first
        XCTAssertEqual(row?["shared_group_id"] as? String, g1)
        XCTAssertEqual(row?["created_by_uid"] as? String, me)
        XCTAssertEqual(row?["user_id"] as? String, me)

        let nextMonth = Date().monthAnchor(offsetByMonths: 1)
        try BudgetRepository(db: db).insert(budget: BudgetModel(monthDate: nextMonth, amount: 900))
        XCTAssertEqual(scalar("SELECT shared_group_id FROM Budgets WHERE month_date = ? AND amount = 900;", [nextMonth]) as? String, g1)

        let allocationId = try BudgetAllocationRepository(db: db).insertAllocation(
            BudgetAllocationModel(monthDate: month, categoryKey: "health", allocatedAmount: 700))
        XCTAssertEqual(scalar("SELECT shared_group_id FROM BudgetAllocations WHERE id = ?;", [allocationId]) as? String, g1)
        XCTAssertEqual(scalar("SELECT created_by_uid FROM BudgetAllocations WHERE id = ?;", [allocationId]) as? String, me)

        // Personal stays untouched by the group writes.
        switchTo(.personal)
        XCTAssertEqual(titles(), ["mine"])
        XCTAssertEqual(BudgetRepository(db: db).fetchBudgets().map(\.amount), [100])
    }

    func testCardAndStatementInMyGroupJoinIt() {
        switchTo(.group(g2))
        let repo = CreditCardRepository(db: db)
        let card = CreditCard(name: "trip-card", lastFourDigits: "9999", cardBrand: .visa, closingDay: 5, dueDay: 15,
                              creditLimit: nil, cardColor: .blue, userId: me, isDeleted: false, isDefault: false,
                              createdAt: Date(), updatedAt: Date())
        guard let cardId = repo.insertCard(card) else { return XCTFail("owner may add cards") }
        XCTAssertEqual(scalar("SELECT shared_group_id FROM CreditCards WHERE id = ?;", [cardId]) as? String, g2)

        // The statement follows its card's space, whatever the screen.
        switchTo(.personal)
        let statementId = StatementRepository(db: db).insertStatement(CreditCardStatement(
            id: nil, creditCardId: cardId, closingDate: Date(), dueDate: Date(), totalAmount: 0, isPaid: false,
            paidDate: nil, paidAmount: nil, isDatesOverridden: false, userId: me, createdAt: Date(), updatedAt: Date()))
        XCTAssertNotNil(statementId)
        XCTAssertEqual(scalar("SELECT shared_group_id FROM CreditCardStatements WHERE id = ?;", [statementId]) as? String, g2)
    }

    func testDeniedCardCreateWritesNothing() {
        switchTo(.group(g1))  // Member default: no card switches.
        let before = scalar("SELECT COUNT(*) FROM CreditCards;") as? Int
        let card = CreditCard(name: "nope", lastFourDigits: "0000", cardBrand: .visa, closingDay: 5, dueDay: 15,
                              creditLimit: nil, cardColor: .blue, userId: me, isDeleted: false, isDefault: false,
                              createdAt: Date(), updatedAt: Date())
        XCTAssertNil(CreditCardRepository(db: db).insertCard(card))
        XCTAssertEqual(scalar("SELECT COUNT(*) FROM CreditCards;") as? Int, before)
    }

    func testDeniedDeleteWritesNothing() {
        switchTo(.group(g1))
        let bobsRow = scalar("SELECT id FROM Transactions WHERE title = 'g1-bob';") as! Int
        XCTAssertThrowsError(try TransactionRepository(db: db).delete(id: bobsRow)) { error in
            XCTAssertEqual((error as? GroupWriteDenied)?.denial, .noPermission)
        }
        XCTAssertEqual(scalar("SELECT is_deleted FROM Transactions WHERE id = ?;", [bobsRow]) as? Int, 0)
        // A batch with one denied row deletes none of them.
        let mine = scalar("SELECT id FROM Transactions WHERE title = 'g1-mine';") as! Int
        XCTAssertThrowsError(try TransactionRepository(db: db).deleteBatch(ids: [mine, bobsRow]))
        XCTAssertEqual(scalar("SELECT is_deleted FROM Transactions WHERE id = ?;", [mine]) as? Int, 0)
        // Editing Bob's row is refused too.
        XCTAssertFalse(GroupWriteGate.decideRow(.transactions, id: bobsRow, delete: false).isAllowed)
    }

    func testDeleteInAGroupIsATombstone() throws {
        switchTo(.group(g1))
        let mine = scalar("SELECT id FROM Transactions WHERE title = 'g1-mine';") as! Int
        // Even the "no tombstone" path (a series getting shorter) keeps the row in a group.
        try TransactionRepository(db: db).delete(id: mine, leaveTombstone: false)
        XCTAssertEqual(scalar("SELECT is_deleted FROM Transactions WHERE id = ?;", [mine]) as? Int, 1)
        XCTAssertEqual(titles(), ["g1-bob"])
    }

    func testNothingIsDeletedOrGeneratedBeforeTheFullPull() {
        hydrated = false
        switchTo(.group(g2))  // Even the owner waits.
        let row = scalar("SELECT id FROM Transactions WHERE title = 'g2-ana';") as! Int
        XCTAssertThrowsError(try TransactionRepository(db: db).delete(id: row)) { error in
            XCTAssertEqual((error as? GroupWriteDenied)?.denial, .notHydrated)
        }
        XCTAssertEqual(scalar("SELECT is_deleted FROM Transactions WHERE id = ?;", [row]) as? Int, 0)
        XCTAssertFalse(GroupWriteGate.mayGenerateRows())
        XCTAssertFalse(GroupWriteGate.mayRunAutomaticPass(.transactions))
        // Adding a row the user typed is fine before the pull.
        XCTAssertTrue(GroupWriteGate.allows(.create(.transactions)))
    }

    func testAutomaticPassesNeedDeleteEveryones() {
        switchTo(.group(g1))
        XCTAssertTrue(GroupWriteGate.mayGenerateRows())
        XCTAssertFalse(GroupWriteGate.mayRunAutomaticPass(.transactions))
        switchTo(.group(g2))
        XCTAssertTrue(GroupWriteGate.mayRunAutomaticPass(.transactions))
        switchTo(.personal)
        XCTAssertTrue(GroupWriteGate.mayRunAutomaticPass(.transactions))
    }

    func testBudgetEditAndDeleteStayInTheirSpace() throws {
        let repo = BudgetRepository(db: db)
        // Personal edit does not touch the group budgets of the same month.
        try repo.update(budget: BudgetModel(monthDate: month, amount: 111))
        XCTAssertEqual(scalar("SELECT amount FROM Budgets WHERE shared_group_id = ?;", [g1]) as? Int, 200)
        XCTAssertEqual(scalar("SELECT amount FROM Budgets WHERE shared_group_id IS NULL;") as? Int, 111)

        // g1's budget was set by Bob: I may not delete it, and nothing changes.
        switchTo(.group(g1))
        XCTAssertThrowsError(try repo.delete(monthDate: month))
        XCTAssertEqual(scalar("SELECT is_deleted FROM Budgets WHERE shared_group_id = ?;", [g1]) as? Int, 0)

        // In my own group a delete is a tombstone, and the personal budget stays.
        switchTo(.group(g2))
        try repo.delete(monthDate: month)
        XCTAssertEqual(scalar("SELECT is_deleted FROM Budgets WHERE shared_group_id = ?;", [g2]) as? Int, 1)
        XCTAssertEqual(scalar("SELECT is_deleted FROM Budgets WHERE shared_group_id IS NULL;") as? Int, 0)
    }

    func testDeniedMessageNamesTheOwner() {
        let group = GroupSpaceStore.load(groupId: g1, db: db)
        let text = GroupLockedAction.message(for: .noPermission, action: .delete(.transactions, createdBy: bob), group: group)
        XCTAssertTrue(text.contains("Ana"), text)
    }

    func testSwitcherListsPersonalAndMyGroupsOnly() {
        let rows = SpaceSwitcherViewController.rows(account: me, db: db)
        XCTAssertEqual(rows.map(\.space), [.personal, .group(g1), .group(g2)])
        XCTAssertEqual(SpaceSwitcherViewController.title(of: .group(g2), db: db), "Viagem")
    }
}
