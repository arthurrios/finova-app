//
//  CategoryNameTranslationTests.swift
//  FinovaTests
//
//  Category names in the phone's language (plan §3.4): the pass picks up category names next to
//  tag names, and a name resolves as the user's fix → machine translation → typed name. Uses the
//  fake translator from TagTranslationTests.
//

import Foundation
import XCTest

@testable import Finova

@MainActor
final class CategoryNameTranslationTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var cache: TagTranslationCache!
    private var service: AllocationTagService!
    private var fake: FakeTagNameTranslator!
    private var db: DBHelper!
    private var dbPath: URL!
    private var catalog: CategoryCatalog!

    private let portuguese = Locale.Language(identifier: "pt-BR")
    private let spanish = Locale.Language(identifier: "es-ES")

    override func setUp() {
        super.setUp()
        suiteName = "categorytranslation-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        UIDUserDefaultsManager.shared.currentUserUID = "cattr_\(UUID().uuidString)"
        cache = TagTranslationCache(defaults: defaults)
        service = AllocationTagService(store: UserDefaultsAllocationTagStore(defaults: defaults))
        fake = FakeTagNameTranslator()
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaCategoryNames-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        catalog = CategoryCatalog(repository: CategoryRepository(db: db))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    private func coordinator(_ language: Locale.Language) -> AllocationTagTranslationCoordinator {
        let catalog = self.catalog!
        return AllocationTagTranslationCoordinator(
            service: service, cache: cache, translator: fake,
            language: { language }, isEnabled: { true },
            otherNames: { CategoryNameTranslation.translatableNames(catalog: catalog) },
            watchDelays: [.milliseconds(1)])
    }

    private func shown(_ category: TransactionCategory, in language: Locale.Language,
                       enabled: Bool = true) -> String? {
        guard let entry = catalog.entry(for: category),
              let source = CategoryNameTranslation.source(of: entry) else { return nil }
        return CategoryNameTranslation.displayName(
            for: entry, text: source.text, in: language, cache: cache, isEnabled: enabled)
    }

    private var sentTexts: [String] { fake.translateCalls.flatMap(\.texts) }

    // MARK: - The pass

    func testACustomNameIsTranslatedIntoThePhonesLanguage() async throws {
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil, language: "en")
        fake.translationsByText["Pets"] = "Animais"

        await coordinator(portuguese).runPassNow()

        XCTAssertEqual(shown(pets, in: portuguese), "Animais")
        XCTAssertEqual(catalog.entry(for: pets)?.customName, "Pets", "the typed name is never overwritten")
    }

    func testANameAlreadyInThePhonesLanguageIsNotSent() async throws {
        let pets = try catalog.create(name: "Mascotas", iconAsset: nil, colorIndex: nil, language: "es")

        await coordinator(spanish).runPassNow()

        XCTAssertFalse(sentTexts.contains("Mascotas"))
        XCTAssertEqual(shown(pets, in: spanish), "Mascotas")
    }

    func testRenamingRequeuesTheCategory() async throws {
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil, language: "en")
        await coordinator(portuguese).runPassNow()

        try catalog.update(pets, name: "Pet care", iconAsset: nil, colorIndex: nil, language: "en")
        await coordinator(portuguese).runPassNow()

        XCTAssertEqual(sentTexts.filter { $0 == "Pets" }.count, 1)
        XCTAssertTrue(sentTexts.contains("Pet care"))
        XCTAssertEqual(shown(pets, in: portuguese), "«pt» Pet care")
    }

    /// "Works in any language" for the defaults too: the app ships en and pt-BR only, so on a
    /// Spanish phone the default names go through the same pass.
    func testDefaultNamesAreTranslatedForALanguageTheAppDoesNotShip() async throws {
        try XCTSkipIf(CategoryNameTranslation.shippedLanguage.hasPrefix("es"), "the host app runs in Spanish")
        await coordinator(spanish).runPassNow()

        let market = BuiltInCategory.market.localizedName
        XCTAssertTrue(sentTexts.contains(market))
        XCTAssertEqual(shown(.market, in: spanish), "«es» \(market)")
    }

    func testTagsAndCategoriesShareOnePassAndKeepTheirOwnEntries() async throws {
        let tag = service.createTag(name: "Essentials")!
        cache.storeSourceLanguage("en", forTagId: tag.id, name: "Essentials")
        cache.setOverride("Básicos", forTagId: tag.id, language: "pt")
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil, language: "en")

        await coordinator(portuguese).runPassNow()

        XCTAssertEqual(cache.override(forTagId: tag.id, language: "pt"), "Básicos", "a tag fix is never lost")
        XCTAssertFalse(sentTexts.contains("Essentials"), "an overridden tag is not sent")
        XCTAssertEqual(shown(pets, in: portuguese), "«pt» Pets")
    }

    // MARK: - Resolution order

    func testTheUsersFixWinsOverTheTranslationAndTheSwitch() async throws {
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil, language: "en")
        await coordinator(portuguese).runPassNow()

        cache.setOverride("Bichos", forTagId: CategoryNameTranslation.cacheId(pets), language: "pt")

        XCTAssertEqual(shown(pets, in: portuguese), "Bichos")
        XCTAssertEqual(shown(pets, in: portuguese, enabled: false), "Bichos")
    }

    func testTheSwitchOffShowsTheTypedName() async throws {
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil, language: "en")
        await coordinator(portuguese).runPassNow()

        XCTAssertEqual(shown(pets, in: portuguese, enabled: false), "Pets")
    }

    func testNoTranslationYetShowsTheTypedName() throws {
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil, language: "en")
        XCTAssertEqual(shown(pets, in: portuguese), "Pets")
    }

    func testForgettingADeletedCategoryDropsItsFix() throws {
        let pets = try catalog.create(name: "Pets", iconAsset: nil, colorIndex: nil, language: "en")
        let id = CategoryNameTranslation.cacheId(pets)
        cache.setOverride("Bichos", forTagId: id, language: "pt")

        CategoryNameTranslation.forget(pets, cache: cache)

        XCTAssertNil(cache.override(forTagId: id, language: "pt"))
    }
}
