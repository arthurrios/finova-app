//
//  StoreKitPurchaseService.swift
//  Finova
//
//  Subscriptions (2.0): StoreKit 2. Loads products, buys, restores, and turns verified
//  transactions into `OwnedEntitlement`s for `EntitlementPolicy`. Nothing here decides a gate.
//

import Foundation
import StoreKit

enum PurchaseOutcome: Equatable {
    case purchased
    /// Ask to Buy or a payment that needs more steps: the tier changes later through `updates`.
    case pending
    case cancelled
}

final class StoreKitPurchaseService {
    private var updatesTask: Task<Void, Never>?

    /// Called on the main queue whenever a transaction arrives outside a purchase in this app
    /// (renewal, refund, Ask to Buy approval, Family Sharing change, another device).
    var onTransactionsChanged: (() -> Void)?

    deinit { updatesTask?.cancel() }

    func startListening() {
        guard updatesTask == nil else { return }
        updatesTask = Task.detached { [weak self] in
            for await result in StoreKit.Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await MainActor.run { self?.onTransactionsChanged?() }
            }
        }
    }

    func loadProducts(ids: [String] = PurchaseProducts.all) async throws -> [Product] {
        try await Product.products(for: ids)
    }

    /// Every verified entitlement the App Store gives this Apple ID now. Unverified ones are skipped.
    func currentEntitlements() async -> [OwnedEntitlement] {
        var owned: [OwnedEntitlement] = []
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            owned.append(Self.entitlement(from: transaction))
        }
        return owned
    }

    func purchase(_ product: Product) async throws -> PurchaseOutcome {
        switch try await product.purchase() {
        case .success(let verification):
            guard case .verified(let transaction) = verification else {
                throw PurchaseError.unverified
            }
            await transaction.finish()
            return .purchased
        case .pending:
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .cancelled
        }
    }

    /// "Restore purchases": asks the App Store for this Apple ID's purchases (may ask to sign in).
    func restore() async throws {
        try await AppStore.sync()
    }

    /// The date this Apple ID first got the app, from the App Store only. Sandbox, TestFlight and
    /// Xcode always say 2013 (plan 4c), so they give nil here.
    func productionOriginalPurchaseDate() async -> Date? {
        guard let result = try? await AppTransaction.shared,
              case .verified(let app) = result,
              app.environment == .production
        else { return nil }
        return app.originalPurchaseDate
    }

    static func entitlement(from transaction: StoreKit.Transaction) -> OwnedEntitlement {
        OwnedEntitlement(
            productID: transaction.productID,
            ownership: transaction.ownershipType == .familyShared ? .familyShared : .purchased,
            expiresAt: transaction.expirationDate,
            revoked: transaction.revocationDate != nil)
    }
}

enum PurchaseError: Error {
    case unverified
}
