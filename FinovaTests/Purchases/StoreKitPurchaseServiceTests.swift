//
//  StoreKitPurchaseServiceTests.swift
//  FinovaTests
//
//  Subscriptions (2.0): StoreKit 2 against the local Nituva.storekit file (StoreKitTest). No real
//  purchases, no App Store. Checks that what the store says maps to the right tier.
//

import StoreKit
import StoreKitTest
import XCTest
@testable import Finova

final class StoreKitPurchaseServiceTests: XCTestCase {
    private var session: SKTestSession!
    private let service = StoreKitPurchaseService()

    override func setUpWithError() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Nituva", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.askToBuyEnabled = false
    }

    override func tearDown() {
        session?.clearTransactions()
        session = nil
    }

    private func tierNow() async -> PlanTier {
        EntitlementPolicy.tier(from: await service.currentEntitlements(), now: Date()).tier
    }

    /// Like ownedAfterBuy, for a refund or an expiry: ask again for up to 5 s until the tier is Free.
    private func tierAfterLoss() async throws -> PlanTier {
        for _ in 0..<50 {
            let tier = await tierNow()
            if tier == .free { return tier }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return await tierNow()
    }

    /// The local test store can take a moment after clearTransactions() before a new buy shows in
    /// currentEntitlements. Ask again for up to 5 s before failing.
    private func ownedAfterBuy() async throws -> [OwnedEntitlement] {
        for _ in 0..<50 {
            let owned = await service.currentEntitlements()
            if !owned.isEmpty { return owned }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return await service.currentEntitlements()
    }

    func testAllProductsLoad() async throws {
        let products = try await service.loadProducts()
        XCTAssertEqual(Set(products.map(\.id)), Set(PurchaseProducts.all))
    }

    func testNothingBoughtIsFree() async {
        let tier = await tierNow()
        XCTAssertEqual(tier, .free)
    }

    func testBuyingPlusYearlyGivesPlus() async throws {
        try await session.buyProduct(identifier: PurchaseProducts.plusYearly)
        let tier = EntitlementPolicy.tier(from: try await ownedAfterBuy(), now: Date()).tier
        XCTAssertEqual(tier, .plus)
    }

    func testBuyingLifetimeGivesPlusWithNoEnd() async throws {
        try await session.buyProduct(identifier: PurchaseProducts.plusLifetime)
        let owned = try await ownedAfterBuy()
        XCTAssertEqual(EntitlementPolicy.tier(from: owned, now: Date()), CachedTier(tier: .plus, expiresAt: nil))
    }

    func testBuyingFamilyOwnsAGroup() async throws {
        try await session.buyProduct(identifier: PurchaseProducts.familyMonthly)
        let tier = EntitlementPolicy.tier(from: try await ownedAfterBuy(), now: Date()).tier
        XCTAssertEqual(tier, .familyOwner)
    }

    func testRefundTakesPlusAway() async throws {
        let transaction = try await session.buyProduct(identifier: PurchaseProducts.plusMonthly)
        let bought = try await ownedAfterBuy()
        XCTAssertFalse(bought.isEmpty)
        try session.refundTransaction(identifier: UInt(transaction.id))
        let tier = try await tierAfterLoss()
        XCTAssertEqual(tier, .free)
    }

    func testExpiredSubscriptionIsFree() async throws {
        let transaction = try await session.buyProduct(identifier: PurchaseProducts.plusMonthly)
        let bought = try await ownedAfterBuy()
        XCTAssertFalse(bought.isEmpty)
        // The user cancelled: with auto-renew on, the test store can renew it right after expiry.
        try session.disableAutoRenewForTransaction(identifier: UInt(transaction.id))
        try session.expireSubscription(productIdentifier: PurchaseProducts.plusMonthly)
        let tier = try await tierAfterLoss()
        XCTAssertEqual(tier, .free)
    }
}
