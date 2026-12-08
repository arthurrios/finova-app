//
//  CategoryIconLibraryTests.swift
//  FinovaTests
//
//  The category and tag icon library (2.0): 180 Lucide outline icons in 16 groups, generated from
//  tools/category-icons/icons.json. Saved rows store the asset name, so the names must never change.
//

import XCTest

@testable import Finova

final class CategoryIconLibraryTests: XCTestCase {

    /// The icons that shipped before 2.0. Rows on users' phones store these names.
    private let originalAssets = [
        "lucide_iconBankSlip", "lucide_iconClothing", "lucide_iconCommunication", "lucide_iconCreditCard",
        "lucide_iconDollar", "lucide_iconDonations", "lucide_iconEducation", "lucide_iconEntertainment",
        "lucide_iconFitness", "lucide_iconGifts", "lucide_iconGroceries", "lucide_iconHealthcare",
        "lucide_iconHomeMaintenance", "lucide_iconInsurance", "lucide_iconInvestments", "lucide_iconLoans",
        "lucide_iconMarket", "lucide_iconMeals", "lucide_iconPersonalCare", "lucide_iconSalary",
        "lucide_iconSavings", "lucide_iconSubscriptions", "lucide_iconTaxes", "lucide_iconTransportation",
        "lucide_iconTravel", "lucide_iconUtilities",
    ]

    /// The names reserved for 2.0 before the icons existed. Android and older test data use them.
    private let reservedAssets = [
        "lucide_iconPets", "lucide_iconKids", "lucide_iconCar", "lucide_iconHome", "lucide_iconCoffee",
        "lucide_iconGames", "lucide_iconMusic", "lucide_iconBooks", "lucide_iconPhone", "lucide_iconGym",
        "lucide_iconBeauty", "lucide_iconBar", "lucide_iconBike", "lucide_iconPlant", "lucide_iconTools",
        "lucide_iconBaby", "lucide_iconGiftCard", "lucide_iconParking", "lucide_iconFuel",
        "lucide_iconLaundry", "lucide_iconStreaming", "lucide_iconTicket", "lucide_iconMedicine",
        "lucide_iconWork",
    ]

    private func assets(_ groups: [CategoryIconLibrary.Group]) -> [String] {
        groups.flatMap(\.icons).map(\.asset)
    }

    // MARK: - The library

    func testEveryIconHasAnImage() {
        XCTAssertEqual(CategoryIconLibrary.allIcons.count, 180)
        for icon in CategoryIconLibrary.allIcons {
            XCTAssertNotNil(UIImage(named: icon.asset), "missing asset \(icon.asset)")
        }
        XCTAssertEqual(CategoryIconLibrary.assetNames.count, 180, "an icon in the table has no image")
    }

    func testNoIconIsListedTwice() {
        let names = CategoryIconLibrary.allIcons.map(\.asset)
        XCTAssertEqual(Set(names).count, names.count)
    }

    func testOriginalIconsKeepTheirNames() {
        let names = Set(CategoryIconLibrary.assetNames)
        for asset in originalAssets {
            XCTAssertTrue(names.contains(asset), "\(asset) was renamed or removed")
        }
    }

    func testEveryBuiltInDefaultIconIsOffered() {
        let names = Set(CategoryIconLibrary.assetNames)
        for builtIn in BuiltInCategory.allCases {
            XCTAssertTrue(names.contains(builtIn.defaultIconName), "\(builtIn) default icon not offered")
        }
    }

    func testReservedNamesAreAllUsed() {
        let names = Set(CategoryIconLibrary.assetNames)
        for asset in reservedAssets {
            XCTAssertTrue(names.contains(asset), "reserved name \(asset) has no icon")
        }
    }

    func testSixteenGroupsEachWithATitle() {
        XCTAssertEqual(CategoryIconLibrary.groups.count, 16)
        for group in CategoryIconLibrary.groups {
            XCTAssertFalse(group.icons.isEmpty, "\(group.id) is empty")
            XCTAssertNotEqual(group.title, "icons.group.\(group.id)", "\(group.id) has no localized title")
        }
    }

    func testEveryIconHasEnglishAndPortugueseSearchWords() {
        for icon in CategoryIconLibrary.allIcons {
            XCTAssertGreaterThanOrEqual(icon.keywords.split(separator: " ").count, 2, icon.asset)
        }
    }

    func testIconNameIsTheFirstSearchWord() {
        XCTAssertEqual(CategoryIconLibrary.name(of: "lucide_iconCoffee"), "coffee")
        XCTAssertNil(CategoryIconLibrary.name(of: "lucide_iconNotThere"))
    }

    // MARK: - Search

    func testEmptySearchShowsEveryGroup() {
        XCTAssertEqual(CategoryIconLibrary.search(""), CategoryIconLibrary.groups)
        XCTAssertEqual(CategoryIconLibrary.search("   "), CategoryIconLibrary.groups)
    }

    func testSearchMatchesTheStartOfAWord() {
        let found = assets(CategoryIconLibrary.search("car"))
        XCTAssertTrue(found.contains("lucide_iconCar"))
        XCTAssertTrue(found.contains("lucide_iconVegetables"), "carrot starts with car")
        XCTAssertFalse(found.contains("lucide_iconBeauty"), "a group title prefix must not pull in its group")
    }

    func testSearchDoesNotMatchTheMiddleOfAWord() {
        // "art" is inside "cart", "heart" and "smart", but only Art starts with it.
        let found = assets(CategoryIconLibrary.search("art"))
        XCTAssertTrue(found.contains("lucide_iconArt"))
        XCTAssertFalse(found.contains("lucide_iconGroceries"))
    }

    func testAWholeGroupTitleWordShowsTheWholeGroup() {
        let care = CategoryIconLibrary.groups.first { $0.id == "care" }!
        let found = CategoryIconLibrary.search(care.title.split(separator: " ").last.map(String.init)!)
        XCTAssertEqual(found.first { $0.id == "care" }?.icons.count, care.icons.count)
    }

    func testSearchIgnoresAccentsAndCase() {
        XCTAssertTrue(assets(CategoryIconLibrary.search("CAFE")).contains("lucide_iconCoffee"))
        XCTAssertTrue(assets(CategoryIconLibrary.search("café")).contains("lucide_iconCoffee"))
    }

    func testSearchFindsPortugueseWords() {
        XCTAssertTrue(assets(CategoryIconLibrary.search("cachorro")).contains("lucide_iconDog"))
    }

    func testEveryTypedWordMustMatch() {
        let found = assets(CategoryIconLibrary.search("credit card"))
        XCTAssertEqual(found, ["lucide_iconCreditCard"])
    }

    func testSearchWithNoMatchIsEmpty() {
        XCTAssertTrue(CategoryIconLibrary.search("zzqx").isEmpty)
    }

    // MARK: - Picker

    func testTagPickerOffersTheDefaultGlyphFirstOnlyWithoutSearch() {
        let all = IconPickerViewController.sections(search: "", offersDefaultGlyph: true)
        XCTAssertEqual(all.first?.items.first, .defaultGlyph)
        XCTAssertEqual(all.flatMap(\.items).count, 181)

        let searched = IconPickerViewController.sections(search: "car", offersDefaultGlyph: true)
        XCTAssertFalse(searched.flatMap(\.items).contains(.defaultGlyph))
    }

    func testCategoryPickerHasNoDefaultGlyph() {
        let all = IconPickerViewController.sections(search: "", offersDefaultGlyph: false)
        XCTAssertFalse(all.flatMap(\.items).contains(.defaultGlyph))
        XCTAssertEqual(all.map(\.id), CategoryIconLibrary.groups.map(\.id))
    }

    // MARK: - Drawing a stored value

    func testUnknownIconFallsBackToTheDollar() {
        XCTAssertFalse(CategoryIconImage.isDrawable("lucide_iconFromAFutureVersion"))
        XCTAssertFalse(CategoryIconImage.isDrawable(nil))
        XCTAssertFalse(CategoryIconImage.isDrawable(""))
        XCTAssertNotNil(CategoryIconImage.image("lucide_iconFromAFutureVersion"))
        XCTAssertNotNil(CategoryIconImage.image(nil))
    }

    func testKnownIconIsDrawnAsATemplate() {
        XCTAssertTrue(CategoryIconImage.isDrawable("lucide_iconCreditCard"))
        XCTAssertEqual(CategoryIconImage.image("lucide_iconPets")?.renderingMode, .alwaysTemplate)
    }
}
