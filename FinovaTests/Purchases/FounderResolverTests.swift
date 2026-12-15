//
//  FounderResolverTests.swift
//  FinovaTests
//
//  A migrated 1.7 user must resolve to a Founder (Plus), also when Firebase gives the creation
//  date late and when the saved Keychain entry is gone.
//

import XCTest
@testable import Finova

final class FounderResolverTests: XCTestCase {
    private final class MemoryStore: FounderStore {
        var values: [String: String] = [:]
        func string(_ key: String) -> String? { values[key] }
        func set(_ value: String?, for key: String) { values[key] = value }
    }

    private let uid = "user-17"
    /// Made with 1.7, before 2.0.
    private let created17 = EntitlementPolicy.knownFounderDate.addingTimeInterval(-90 * 24 * 60 * 60)
    private let afterCutoff = EntitlementPolicy.fallbackFounderCutoff.addingTimeInterval(24 * 60 * 60)

    private var keychain: MemoryStore!
    private var defaults: MemoryStore!
    private var resolver: FounderResolver { FounderResolver(stores: [keychain, defaults]) }

    override func setUp() {
        super.setUp()
        keychain = MemoryStore()
        defaults = MemoryStore()
    }

    func testMigrated17UserIsFounderAndIsStoredInBothPlaces() {
        let result = resolver.resolve(.init(uid: uid, firebaseCreated: created17))
        XCTAssertEqual(result, .init(isFounder: true, needsAccountReload: false))
        XCTAssertEqual(keychain.values[FounderResolver.uidsKey], uid)
        XCTAssertEqual(defaults.values[FounderResolver.uidsKey], uid)
    }

    func testCreationDateArrivesLateOnAFirstLaunchFromA17Install() {
        // First 2.0 launch: Firebase has the user but not its creation date yet.
        let early = resolver.resolve(.init(uid: uid, firebaseCreated: nil, installDate: created17))
        XCTAssertTrue(early.isFounder, "a 1.7 install must not show Free while the date loads")
        XCTAssertTrue(early.needsAccountReload)
        XCTAssertNil(keychain.values[FounderResolver.uidsKey], "the install date alone is never stored")

        // The date arrives.
        let late = resolver.resolve(.init(uid: uid, firebaseCreated: created17, installDate: created17))
        XCTAssertEqual(late, .init(isFounder: true, needsAccountReload: false))
        XCTAssertEqual(keychain.values[FounderResolver.uidsKey], uid)
    }

    func testCreationDateMissingOnALaterLaunchUsesTheRememberedDate() {
        // Made just before the fallback cutoff, with no Remote Config cutoff: Founder for each launch
        // only, so the uid is not stored. The nituva.test@gmail.com case.
        let lateFounder = EntitlementPolicy.knownFounderDate.addingTimeInterval(24 * 60 * 60)
        XCTAssertTrue(resolver.resolve(.init(uid: uid, firebaseCreated: lateFounder)).isFounder)
        XCTAssertNil(keychain.values[FounderResolver.uidsKey])

        // Next launch: Firebase has no date and the install is new.
        let result = resolver.resolve(.init(uid: uid, firebaseCreated: nil, installDate: afterCutoff))
        XCTAssertTrue(result.isFounder, "the remembered creation date must still count")
        XCTAssertFalse(result.needsAccountReload)
    }

    func testKeychainEntryMissingIsRepairedFromTheSecondCopy() {
        _ = resolver.resolve(.init(uid: uid, firebaseCreated: created17))
        keychain.values = [:]

        // No date at all and a new install: only the second copy knows.
        let result = resolver.resolve(.init(uid: uid, firebaseCreated: nil, installDate: afterCutoff))
        XCTAssertTrue(result.isFounder)
        XCTAssertEqual(keychain.values[FounderResolver.uidsKey], uid, "the lost Keychain copy is written back")
    }

    func testSettingsCopyMissingIsRepairedFromTheKeychain() {
        _ = resolver.resolve(.init(uid: uid, firebaseCreated: created17))
        defaults.values = [:]
        XCTAssertTrue(resolver.resolve(.init(uid: uid, firebaseCreated: nil)).isFounder)
        XCTAssertEqual(defaults.values[FounderResolver.uidsKey], uid)
    }

    func testAppleIDFounderSurvivesALostKeychain() {
        _ = resolver.resolve(.init(uid: nil, originalPurchaseDate: created17))
        keychain.values = [:]
        XCTAssertTrue(resolver.resolve(.init(uid: nil)).isFounder)
        XCTAssertEqual(keychain.values[FounderResolver.appleIDKey], "1")
    }

    func testNewUserIsNotAFounder() {
        let result = resolver.resolve(.init(uid: uid, firebaseCreated: afterCutoff, installDate: afterCutoff))
        XCTAssertEqual(result, .init(isFounder: false, needsAccountReload: false))
        XCTAssertNil(keychain.values[FounderResolver.uidsKey])
    }

    func testNewUserWithNoDateYetIsNotAFounderButAsksForTheDate() {
        let result = resolver.resolve(.init(uid: uid, firebaseCreated: nil, installDate: afterCutoff))
        XCTAssertEqual(result, .init(isFounder: false, needsAccountReload: true))
    }

    func testAnotherAccountOnTheSamePhoneDoesNotTakeTheFlag() {
        _ = resolver.resolve(.init(uid: uid, firebaseCreated: created17))
        let other = resolver.resolve(.init(uid: "new-user", firebaseCreated: afterCutoff))
        XCTAssertFalse(other.isFounder)
    }
}
