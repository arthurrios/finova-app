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

    /// The local test store can answer late in a long run (seen in a full run on the tester build:
    /// products came back empty and every buy stayed "free"). So each test starts a fresh
    /// session, waits until the products load (a second fresh session if they do not), and waits
    /// until no old purchase is left before it starts.
    override func setUp() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Nituva", withExtension: "storekit"))
        for attempt in 1...2 {
            // Close the old session first: two live sessions on one file can disturb each other.
            session?.clearTransactions()
            session = nil
            session = try SKTestSession(contentsOf: url)
            session.resetToDefaultState()
            session.clearTransactions()
            session.disableDialogs = true
            session.askToBuyEnabled = false
            if try await productsLoad(within: 15) { break }
            XCTAssertLessThan(attempt, 2, "the local test store gave no products in 30 s")
        }
        endAllPurchases()
        try await waitUntilNothingOwned(within: 15)
    }

    override func tearDown() async throws {
        endAllPurchases()
        session = nil
    }

    /// clearTransactions() alone can leave a live subscription owned for a while (seen in the full
    /// run). So every purchase is ended on purpose first: subscriptions expire, lifetime is refunded.
    private func endAllPurchases() {
        guard let session else { return }
        for transaction in session.allTransactions() {
            if transaction.productIdentifier == PurchaseProducts.plusLifetime {
                try? session.refundTransaction(identifier: transaction.identifier)
            } else {
                try? session.expireSubscription(productIdentifier: transaction.productIdentifier)
            }
        }
        session.clearTransactions()
    }

    private func productsLoad(within seconds: Int) async throws -> Bool {
        for _ in 0..<(seconds * 4) {
            if let products = try? await service.loadProducts(), products.count == PurchaseProducts.all.count { return true }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    private func waitUntilNothingOwned(within seconds: Int) async throws {
        for _ in 0..<(seconds * 4) {
            if await service.currentEntitlements().isEmpty { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTFail("an old purchase is still owned after \(seconds) s: the test store did not clear it")
    }

    private func tierNow() async -> PlanTier {
        EntitlementPolicy.tier(from: await service.currentEntitlements(), now: Date()).tier
    }

    /// Like ownedAfterBuy, for a refund or an expiry: ask again for up to 15 s until the tier is Free.
    private func tierAfterLoss() async throws -> PlanTier {
        for _ in 0..<60 {
            let tier = await tierNow()
            if tier == .free { return tier }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        return await tierNow()
    }

    /// A new buy can take a moment to show in currentEntitlements. Ask again for up to 15 s.
    private func ownedAfterBuy() async throws -> [OwnedEntitlement] {
        for _ in 0..<60 {
            let owned = await service.currentEntitlements()
            if !owned.isEmpty { return owned }
            try await Task.sleep(nanoseconds: 250_000_000)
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
