//
//  CustomCategoriesTests.swift
//  FinovaTests
//
//  Custom categories (docs/plans/custom-categories-2.0.md): keys are kept as stored, the 27
//  defaults seed once per user and never overwrite a change, and the catalog rules (names, hide,
//  delete only when unused, order).
//

import XCTest

@testable import Finova

final class CustomCategoriesTests: XCTestCase {
    private var db: DBHelper!
    private var dbPath: URL!
    private var catalog: CategoryCatalog!
    private var txRepo: TransactionRepository!

    override func setUp() {
        super.setUp()
        UIDUserDefaultsManager.shared.currentUserUID = "categories_\(UUID().uuidString)"
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaCategories-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        TransactionRepository.invalidateCache()
        txRepo = TransactionRepository(db: db)
        catalog = CategoryCatalog(repository: CategoryRepository(db: db))
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    private func addExpense(_ key: String, amount: Int = 1_000) throws {
        let now = Date()
        try txRepo.insertTransaction(TransactionModel(
            title: UUID().uuidString, category: key, amount: amount, type: "expense",
            dateTimestamp: Int(now.timeIntervalSince1970), budgetMonthDate: now.monthAnchor))
        TransactionRepository.invalidateCache()
    }

    // MARK: - Keys

    func testLegacySpellingsNormalizeAndUnknownKeysAreKept() {
        XCTAssertEqual(TransactionCategory(key: "market"), .market)
        XCTAssertEqual(TransactionCategory(key: "category.market"), .market)
        XCTAssertEqual(TransactionCategory(key: "PersonalCare"), .personalCare)
        XCTAssertEqual(TransactionCategory(key: ""), .miscellaneous)
        XCTAssertEqual(TransactionCategory(key: "custom_abc").key, "custom_abc")
        XCTAssertNil(TransactionCategory(key: "custom_abc").builtIn)
    }

    func testCodableRoundTripKeepsAnUnknownKey() throws {
        let data = try JSONEncoder().encode([TransactionCategory(key: "custom_xyz"), .meals])
        let decoded = try JSONDecoder().decode([TransactionCategory].self, from: data)
        XCTAssertEqual(decoded.map(\.key), ["custom_xyz", "meals"])
        // The old enum encoded its localization key; that still decodes.
        let legacy = try JSONDecoder().decode([TransactionCategory].self, from: Data(#"["category.travel"]"#.utf8))
        XCTAssertEqual(legacy, [.travel])
    }

    /// The data-loss guard: a row whose category the catalog does not know is read with its key
    /// intact, so writing it back cannot re-file it under Miscellaneous.
    func testReadingARowWithAnUnknownCategoryKeepsItsKey() throws {
        try addExpense("custom_not_loaded_yet")
        let tx = try XCTUnwrap(txRepo.fetchAllTransactions().first)
        XCTAssertEqual(tx.category.key, "custom_not_loaded_yet")
        XCTAssertEqual(TransactionCategory.stored(tx.category.key)?.key, "custom_not_loaded_yet")
        XCTAssertNil(TransactionCategory.lookup("custom_not_loaded_yet"), "outside sources only get known keys")
    }

    // MARK: - Seeding

    func testDefaultsSeedOnceAndAChangeSurvivesReopening() throws {
        XCTAssertEqual(catalog.allEntries.map(\.category.key), BuiltInCategory.allCases.map(\.rawValue))
        try catalog.update(.meals, name: "Eating out", iconAsset: nil, colorIndex: 2)
        try catalog.setHidden(.education, true)

        let reopened = DBHelper(path: dbPath)
        let again = CategoryCatalog(repository: CategoryRepository(db: reopened))
        XCTAssertEqual(again.allEntries.count, 27)
        XCTAssertEqual(again.displayName(for: .meals), "Eating out")
        XCTAssertEqual(again.entry(for: .meals)?.colorIndex, 2)
        XCTAssertEqual(again.entry(for: .education)?.isHidden, true)
        XCTAssertFalse(again.visibleCategories.contains(.education))
    }

    func testOldDatabaseRowsAreUntouched() throws {
        try addExpense("market", amount: 500)
        _ = catalog.allEntries
        let tx = try XCTUnwrap(txRepo.fetchAllTransactions().first)
        XCTAssertEqual(tx.category, .market)
        XCTAssertEqual(tx.amount, 500)
    }

    // MARK: - Create, names

    func testCreateAddsAtTheEndAndRejectsDuplicates() throws {
        let pets = try catalog.create(name: "  Pets ", iconAsset: "lucide_iconGifts", colorIndex: 0, language: "en")
        XCTAssertTrue(pets.key.hasPrefix("custom_"))
        XCTAssertEqual(catalog.visibleCategories.last, pets)
        XCTAssertEqual(catalog.displayName(for: pets), "Pets")
        XCTAssertEqual(catalog.entry(for: pets)?.nameLanguage, "en")

        XCTAssertThrowsError(try catalog.create(name: "pets", iconAsset: nil, colorIndex: nil))
        XCTAssertThrowsError(try catalog.create(name: "PÉTS", iconAsset: nil, colorIndex: nil))
        let builtInName = BuiltInCategory.market.localizedName.uppercased()
        XCTAssertThrowsError(try catalog.create(name: builtInName, iconAsset: nil, colorIndex: nil))
        XCTAssertThrowsError(try catalog.create(name: "   ", iconAsset: nil, colorIndex: nil))
        XCTAssertThrowsError(try catalog.create(name: String(repeating: "a", count: 25), iconAsset: nil, colorIndex: nil))
    }

    func testADuplicateOfAHiddenCategoryIsReportedAsHidden() throws {
        let gym = try catalog.create(name: "Gym", iconAsset: nil, colorIndex: nil)
        try catalog.setHidden(gym, true)
        guard case .failure(.duplicateName(let existing, let isHidden)) = catalog.validateName("gym") else {
            return XCTFail("expected a duplicate")
        }
        XCTAssertEqual(existing, gym)
        XCTAssertTrue(isHidden)
    }

    func testRenamingADefaultBackToItsNameResetsIt() throws {
        try catalog.update(.travel, name: "Trips", iconAsset: nil, colorIndex: nil)
        XCTAssertEqual(catalog.entry(for: .travel)?.customName, "Trips")
        try catalog.update(.travel, name: BuiltInCategory.travel.localizedName, iconAsset: nil, colorIndex: nil)
        XCTAssertNil(catalog.entry(for: .travel)?.customName)
    }

    // MARK: - Hide, delete, order

    func testSystemCategoriesCannotBeHidden() {
        XCTAssertThrowsError(try catalog.setHidden(.miscellaneous, true))
        XCTAssertThrowsError(try catalog.setHidden(.creditCard, true))
        XCTAssertThrowsError(try catalog.setHidden(.transfer, true))
        XCTAssertNoThrow(try catalog.setHidden(.salary, true))
    }

    func testPickableLeavesOutSystemAndHiddenButKeepsTheCurrentValue() throws {
        try catalog.setHidden(.gifts, true)
        let pickable = catalog.pickable()
        XCTAssertFalse(pickable.contains(.creditCard))
        XCTAssertFalse(pickable.contains(.transfer))
        XCTAssertFalse(pickable.contains(.gifts))
        XCTAssertTrue(catalog.pickable(including: .gifts).contains(.gifts))
    }

    func testAUsedCategoryCannotBeDeletedButAnUnusedOneCan() throws {
        let used = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil)
        let unused = try catalog.create(name: "Kids", iconAsset: nil, colorIndex: nil)
        try addExpense(used.key)

        XCTAssertThrowsError(try catalog.delete(used)) { error in
            XCTAssertEqual(error as? CategoryError, .inUse(count: 1))
        }
        XCTAssertThrowsError(try catalog.delete(.market))

        try catalog.delete(unused)
        XCTAssertNil(catalog.allEntries.first { $0.category == unused })
        XCTAssertEqual(catalog.displayName(for: unused), "categories.unknown".localized)
        // Deleted, not erased: the row stays for a future sync.
        XCTAssertEqual(CategoryRepository(db: db).entries().first { $0.category == unused }?.isDeleted, true)
    }

    func testReorderWritesTheNewOrder() throws {
        var order = catalog.allEntries.map(\.category)
        order.swapAt(0, 1)
        try catalog.reorder(order)
        XCTAssertEqual(catalog.allEntries.prefix(2).map(\.category), [.meals, .market])
    }

    func testAHiddenCategoryStillCountsInTheBalance() throws {
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil)
        try addExpense(pets.key, amount: 2_500)
        try catalog.setHidden(pets, true)
        let total = txRepo.fetchAllTransactions().filter { $0.category == pets }.reduce(0) { $0 + $1.amount }
        XCTAssertEqual(total, 2_500)
    }
}
