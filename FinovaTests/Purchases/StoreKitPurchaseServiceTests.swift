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
        let tier = await tierNow()
        XCTAssertEqual(tier, .plus)
    }

    func testBuyingLifetimeGivesPlusWithNoEnd() async throws {
        try await session.buyProduct(identifier: PurchaseProducts.plusLifetime)
        let owned = await service.currentEntitlements()
        XCTAssertEqual(EntitlementPolicy.tier(from: owned, now: Date()), CachedTier(tier: .plus, expiresAt: nil))
    }

    func testBuyingFamilyOwnsAGroup() async throws {
        try await session.buyProduct(identifier: PurchaseProducts.familyMonthly)
        let tier = await tierNow()
        XCTAssertEqual(tier, .familyOwner)
    }

    func testRefundTakesPlusAway() async throws {
        let transaction = try await session.buyProduct(identifier: PurchaseProducts.plusMonthly)
        try session.refundTransaction(identifier: UInt(transaction.id))
        let tier = await tierNow()
        XCTAssertEqual(tier, .free)
    }

    func testExpiredSubscriptionIsFree() async throws {
        try await session.buyProduct(identifier: PurchaseProducts.plusMonthly)
        try session.expireSubscription(productIdentifier: PurchaseProducts.plusMonthly)
        let tier = await tierNow()
        XCTAssertEqual(tier, .free)
    }
}
