//
//  EntitlementPolicyTests.swift
//  FinovaTests
//
//  Subscriptions (2.0): every gate, the store → tier mapping, the cache, and the Founder rule.
//  Mirrors EntitlementPolicyTest.kt on Android. See docs/subscription-plan.md.
//

import XCTest
@testable import Finova

final class EntitlementPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private func state(_ tier: PlanTier?, founder: Bool = false, paywall: Bool = true, syncUntil: Date? = nil) -> EntitlementPolicy.State {
        EntitlementPolicy.State(tier: tier, isFounder: founder, paywallEnabled: paywall, syncSpacePlusUntil: syncUntil, now: now)
    }

    // MARK: Store → tier

    func testNoEntitlementsIsFree() {
        XCTAssertEqual(EntitlementPolicy.tier(from: [], now: now), CachedTier(tier: .free, expiresAt: nil))
    }

    func testPlusSubscriptionGivesPlusUntilItsEnd() {
        let end = now.addingTimeInterval(30 * day)
        let tier = EntitlementPolicy.tier(from: [OwnedEntitlement(productID: PurchaseProducts.plusMonthly, expiresAt: end)], now: now)
        XCTAssertEqual(tier, CachedTier(tier: .plus, expiresAt: end))
    }

    func testLifetimeHasNoEnd() {
        let tier = EntitlementPolicy.tier(from: [OwnedEntitlement(productID: PurchaseProducts.plusLifetime)], now: now)
        XCTAssertEqual(tier, CachedTier(tier: .plus, expiresAt: nil))
    }

    func testFamilyBoughtOwnsFamilySharedIsMember() {
        let end = now.addingTimeInterval(day)
        let bought = OwnedEntitlement(productID: PurchaseProducts.familyYearly, ownership: .purchased, expiresAt: end)
        let shared = OwnedEntitlement(productID: PurchaseProducts.familyYearly, ownership: .familyShared, expiresAt: end)
        XCTAssertEqual(EntitlementPolicy.tier(from: [bought], now: now).tier, .familyOwner)
        XCTAssertEqual(EntitlementPolicy.tier(from: [shared], now: now).tier, .familyMember)
    }

    func testFamilySharedPlusIsNotAProduct() {
        // Plus is never Family Sharing ON (Decision 9), but a shared Plus still only gives Plus.
        let shared = OwnedEntitlement(productID: PurchaseProducts.plusYearly, ownership: .familyShared, expiresAt: now.addingTimeInterval(day))
        XCTAssertEqual(EntitlementPolicy.tier(from: [shared], now: now).tier, .plus)
    }

    func testRevokedAndExpiredAndUnknownAreIgnored() {
        let items = [
            OwnedEntitlement(productID: PurchaseProducts.plusYearly, expiresAt: now.addingTimeInterval(day), revoked: true),
            OwnedEntitlement(productID: PurchaseProducts.familyMonthly, expiresAt: now.addingTimeInterval(-1)),
            OwnedEntitlement(productID: "com.example.other", expiresAt: now.addingTimeInterval(day)),
        ]
        XCTAssertEqual(EntitlementPolicy.tier(from: items, now: now).tier, .free)
    }

    func testBestTierWinsAndLifetimeKeepsNoEnd() {
        let items = [
            OwnedEntitlement(productID: PurchaseProducts.plusLifetime),
            OwnedEntitlement(productID: PurchaseProducts.familyYearly, expiresAt: now.addingTimeInterval(day)),
        ]
        XCTAssertEqual(EntitlementPolicy.tier(from: items, now: now), CachedTier(tier: .familyOwner, expiresAt: nil))
    }

    // MARK: Cache

    func testStoreAnswerWinsOverCache() {
        let cache = CachedTier(tier: .plus, expiresAt: nil)
        XCTAssertEqual(EntitlementPolicy.effectiveTier(store: .free, cache: cache, now: now), .free)
    }

    func testCacheTrustedUntilExpiryPlusGrace() {
        let cache = CachedTier(tier: .plus, expiresAt: now)
        XCTAssertEqual(EntitlementPolicy.effectiveTier(store: nil, cache: cache, now: now.addingTimeInterval(3 * day - 1)), .plus)
        XCTAssertEqual(EntitlementPolicy.effectiveTier(store: nil, cache: cache, now: now.addingTimeInterval(3 * day)), .free)
    }

    func testNoCacheNoStoreIsUnknown() {
        XCTAssertNil(EntitlementPolicy.effectiveTier(store: nil, cache: nil, now: now))
    }

    // MARK: Gates

    func testFreeLimits() {
        let free = state(.free)
        XCTAssertTrue(EntitlementPolicy.canCreateWallet(free, existing: 0))
        XCTAssertFalse(EntitlementPolicy.canCreateWallet(free, existing: 1))
        XCTAssertTrue(EntitlementPolicy.canCreateCategory(free, existing: 4))
        XCTAssertFalse(EntitlementPolicy.canCreateCategory(free, existing: 5))
        XCTAssertTrue(EntitlementPolicy.canStartPDFImport(free, importsThisMonth: 0))
        XCTAssertFalse(EntitlementPolicy.canStartPDFImport(free, importsThisMonth: 1))
        XCTAssertFalse(EntitlementPolicy.canUseAllCurrencyBudgets(free))
        XCTAssertFalse(EntitlementPolicy.canSync(free))
        XCTAssertFalse(EntitlementPolicy.hidesAds(free))
        XCTAssertFalse(EntitlementPolicy.canOwnGroup(free))
    }

    func testRemoteLimitsApply() {
        var free = state(.free)
        free.limits = FreeLimits(extraWallets: 2, customCategories: 0, pdfImportsPerMonth: 3)
        XCTAssertTrue(EntitlementPolicy.canCreateWallet(free, existing: 1))
        XCTAssertFalse(EntitlementPolicy.canCreateCategory(free, existing: 0))
        XCTAssertTrue(EntitlementPolicy.canStartPDFImport(free, importsThisMonth: 2))
    }

    func testEveryPaidTierOpensEverythingButOnlyOwnerOwnsAGroup() {
        for tier in [PlanTier.plus, .familyMember, .familyOwner] {
            let s = state(tier)
            XCTAssertTrue(EntitlementPolicy.canCreateWallet(s, existing: 50), "\(tier)")
            XCTAssertTrue(EntitlementPolicy.canCreateCategory(s, existing: 99), "\(tier)")
            XCTAssertTrue(EntitlementPolicy.canStartPDFImport(s, importsThisMonth: 40), "\(tier)")
            XCTAssertTrue(EntitlementPolicy.canUseAllCurrencyBudgets(s), "\(tier)")
            XCTAssertTrue(EntitlementPolicy.canSync(s), "\(tier)")
            XCTAssertTrue(EntitlementPolicy.hidesAds(s), "\(tier)")
            XCTAssertEqual(EntitlementPolicy.canOwnGroup(s), tier == .familyOwner, "\(tier)")
        }
    }

    func testFounderHasPlusButNotFamily() {
        let s = state(.free, founder: true)
        XCTAssertTrue(EntitlementPolicy.hasPlus(s))
        XCTAssertTrue(EntitlementPolicy.canSync(s))
        XCTAssertTrue(EntitlementPolicy.hidesAds(s))
        XCTAssertFalse(EntitlementPolicy.canOwnGroup(s))
    }

    func testUnknownTierHidesAdsAndBlocksNothing() {
        let s = state(nil)
        XCTAssertTrue(EntitlementPolicy.hidesAds(s))
        XCTAssertTrue(EntitlementPolicy.canCreateWallet(s, existing: 9))
        XCTAssertFalse(EntitlementPolicy.canOwnGroup(s))
    }

    func testKillSwitchGivesPlusToEveryone() {
        let s = state(.free, paywall: false)
        XCTAssertTrue(EntitlementPolicy.hasPlus(s))
        XCTAssertTrue(EntitlementPolicy.canSync(s))
        XCTAssertFalse(EntitlementPolicy.canOwnGroup(s))
    }

    // MARK: Sync space record (Decision 7)

    func testSyncSpaceRecordUnlocksSyncOnlyWhileValid() {
        XCTAssertTrue(EntitlementPolicy.canSync(state(.free, syncUntil: now.addingTimeInterval(1))))
        XCTAssertFalse(EntitlementPolicy.canSync(state(.free, syncUntil: now)))
        // The record opens sync only, not the other Plus features.
        let s = state(.free, syncUntil: now.addingTimeInterval(day))
        XCTAssertFalse(EntitlementPolicy.hidesAds(s))
        XCTAssertFalse(EntitlementPolicy.canCreateWallet(s, existing: 1))
    }

    func testSyncSpaceDateToWrite() {
        let end = now.addingTimeInterval(10 * day)
        XCTAssertEqual(EntitlementPolicy.syncSpacePlusUntilToWrite(tier: .plus, storeExpiry: end, isFounder: false, now: now), end)
        XCTAssertEqual(EntitlementPolicy.syncSpacePlusUntilToWrite(tier: .plus, storeExpiry: nil, isFounder: false, now: now),
                       SyncPlusRecord.noEnd, "lifetime: no end")
        XCTAssertEqual(EntitlementPolicy.syncSpacePlusUntilToWrite(tier: .free, storeExpiry: nil, isFounder: true, now: now),
                       SyncPlusRecord.noEnd, "Founder: no end")
        XCTAssertNil(EntitlementPolicy.syncSpacePlusUntilToWrite(tier: .free, storeExpiry: nil, isFounder: false, now: now))
        XCTAssertNil(EntitlementPolicy.syncSpacePlusUntilToWrite(tier: nil, storeExpiry: nil, isFounder: false, now: now))
    }

    // MARK: Founders

    private let before = EntitlementPolicy.knownFounderDate.addingTimeInterval(-60)
    private let between = EntitlementPolicy.knownFounderDate.addingTimeInterval(10 * 24 * 60 * 60)
    private let after = EntitlementPolicy.fallbackFounderCutoff.addingTimeInterval(60)

    func testOldAccountIsFounderForGoodEvenOffline() {
        let d = EntitlementPolicy.founder(.init(accountCreated: before, uid: "u1", remoteCutoff: nil))
        XCTAssertEqual(d, .init(isFounder: true, permanent: true))
    }

    func testRemoteCutoffDecides() {
        let cutoff = between.addingTimeInterval(60)
        XCTAssertEqual(EntitlementPolicy.founder(.init(accountCreated: between, uid: "u1", remoteCutoff: cutoff)),
                       .init(isFounder: true, permanent: true))
        XCTAssertEqual(EntitlementPolicy.founder(.init(accountCreated: cutoff, uid: "u1", remoteCutoff: cutoff)),
                       .init(isFounder: false, permanent: false))
    }

    func testFallbackCutoffIsNeverStored() {
        XCTAssertEqual(EntitlementPolicy.founder(.init(accountCreated: between, uid: "u1", remoteCutoff: nil)),
                       .init(isFounder: true, permanent: false))
        XCTAssertEqual(EntitlementPolicy.founder(.init(accountCreated: after, uid: "u1", remoteCutoff: nil)).isFounder, false)
    }

    func testManualListAndAppleDate() {
        XCTAssertTrue(EntitlementPolicy.founder(.init(accountCreated: after, uid: "u2", founderUids: "u1, u2", remoteCutoff: nil)).permanent)
        XCTAssertTrue(EntitlementPolicy.founder(.init(originalPurchaseDate: before, remoteCutoff: nil)).isFounder)
        XCTAssertFalse(EntitlementPolicy.founder(.init(accountCreated: nil, uid: "u3", founderUids: "u1", remoteCutoff: nil)).isFounder)
    }

    func testParseCutoff() {
        XCTAssertNotNil(EntitlementPolicy.parseCutoff("2027-01-15"))
        XCTAssertNotNil(EntitlementPolicy.parseCutoff("2027-01-15T03:00:00Z"))
        XCTAssertNil(EntitlementPolicy.parseCutoff(""))
        XCTAssertNil(EntitlementPolicy.parseCutoff("soon"))
    }

    func testMonthKey() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(EntitlementPolicy.monthKey(Date(timeIntervalSince1970: 0), calendar: calendar), "1970-01")
    }

    func testProductSetsMatchTheStoreKitFile() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Nituva", withExtension: "storekit"))
        let text = try String(contentsOf: url, encoding: .utf8)
        for id in PurchaseProducts.all { XCTAssertTrue(text.contains("\"\(id)\""), id) }
    }
}
