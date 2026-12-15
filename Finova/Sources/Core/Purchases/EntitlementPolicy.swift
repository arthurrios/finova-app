//
//  EntitlementPolicy.swift
//  Finova
//
//  Subscriptions (2.0): the rules for what each tier may do, kept pure (no StoreKit, no Firebase)
//  so the tests can pin every gate down. `Entitlements` feeds it the live inputs.
//  Mirrors android/.../domain/purchases/EntitlementPolicy.kt. See docs/subscription-plan.md.
//

import Foundation

/// What the user has bought (or been given through Apple Family Sharing).
enum PlanTier: String, Codable, Comparable {
    case free
    case plus
    /// Family bought through Apple Family Sharing by someone else: Plus features, never owns a group.
    case familyMember
    /// Family bought on this Apple ID (`ownershipType == .purchased`): the only tier that owns a group.
    case familyOwner

    private var rank: Int {
        switch self {
        case .free: return 0
        case .plus: return 1
        case .familyMember: return 2
        case .familyOwner: return 3
        }
    }

    static func < (lhs: PlanTier, rhs: PlanTier) -> Bool { lhs.rank < rhs.rank }

    var hasPlusFeatures: Bool { self != .free }
}

/// Things a paywall can stand in front of. The raw value is the analytics `source`.
enum PaidFeature: String, CaseIterable {
    case extraWallet = "wallet"
    case pdfImport = "pdf"
    case customCategory = "categories"
    case allCurrencyBudgets = "budgets"
    case cloudSync = "sync"
    case familyGroup = "family"
    case noAds = "ads"
    /// The "Nituva Plus" row in Settings.
    case settings = "settings"
}

/// What Free may make of the Plus features. All 0: extra wallets, own categories and PDF import are
/// Plus only (Arthur, 2026-12-15); Free stays like 1.7, with ads. Nothing changes these at run time
/// (the old `free_*` Remote Config keys are not read). Data made while on Plus stays usable.
struct FreeLimits: Equatable {
    var extraWallets = 0
    var customCategories = 0
    var pdfImportsPerMonth = 0
}

/// One store entitlement, already verified. Built from a StoreKit `Transaction` (or a test double).
struct OwnedEntitlement: Equatable {
    enum Ownership { case purchased, familyShared }

    let productID: String
    let ownership: Ownership
    /// nil for the lifetime purchase.
    let expiresAt: Date?
    let revoked: Bool

    init(productID: String, ownership: Ownership = .purchased, expiresAt: Date? = nil, revoked: Bool = false) {
        self.productID = productID
        self.ownership = ownership
        self.expiresAt = expiresAt
        self.revoked = revoked
    }
}

/// The last tier the store gave, kept for launches where the store has not answered yet.
struct CachedTier: Codable, Equatable {
    let tier: PlanTier
    /// nil = no end (lifetime). Ignored for `.free`.
    let expiresAt: Date?
}

enum EntitlementPolicy {
    /// Days a cached paid tier is still trusted after its expiry date (offline, store slow).
    static let cacheGraceDays = 3

    // MARK: Store → tier

    /// The best tier the verified entitlements give, and until when (nil = no end).
    static func tier(from entitlements: [OwnedEntitlement], now: Date) -> CachedTier {
        var best: PlanTier = .free
        var ends: [Date] = []
        var forever = false
        for item in entitlements where !item.revoked {
            if let end = item.expiresAt, end <= now { continue }
            guard let tier = tier(forProduct: item.productID, ownership: item.ownership) else { continue }
            best = max(best, tier)
            if let end = item.expiresAt { ends.append(end) } else { forever = true }
        }
        guard best != .free else { return CachedTier(tier: .free, expiresAt: nil) }
        return CachedTier(tier: best, expiresAt: forever ? nil : ends.max())
    }

    static func tier(forProduct productID: String, ownership: OwnedEntitlement.Ownership) -> PlanTier? {
        if PurchaseProducts.family.contains(productID) {
            // Only the buyer owns a group; Apple Family Sharing copies give member access.
            return ownership == .purchased ? .familyOwner : .familyMember
        }
        if PurchaseProducts.plus.contains(productID) { return .plus }
        return nil
    }

    /// The tier to use when the store has not answered yet: the cache while it is fresh, else Free.
    /// nil = nothing known at all (first launch, no cache).
    static func effectiveTier(store: PlanTier?, cache: CachedTier?, now: Date) -> PlanTier? {
        if let store { return store }
        guard let cache else { return nil }
        guard cache.tier != .free else { return .free }
        guard let end = cache.expiresAt else { return cache.tier }
        let grace = TimeInterval(cacheGraceDays) * 24 * 60 * 60
        return now < end.addingTimeInterval(grace) ? cache.tier : .free
    }

    // MARK: Gates

    struct State: Equatable {
        /// nil = not known yet.
        var tier: PlanTier?
        var isFounder = false
        /// Remote Config `paywall_enabled`. false = everybody has Plus (purchases broke after release).
        var paywallEnabled = true
        /// The "plus until" date another device of this login wrote into the sync space (Decision 7).
        var syncSpacePlusUntil: Date?
        /// true = `tier` comes from the gift list (the gift is higher than what the store gives).
        var planFromGift = false
        var limits = FreeLimits()
        var now = Date()
    }

    /// Plus features on this device. Unknown counts as yes: never block or show ads before we know.
    static func hasPlus(_ s: State) -> Bool {
        guard s.paywallEnabled else { return true }
        if s.isFounder { return true }
        guard let tier = s.tier else { return true }
        return tier.hasPlusFeatures
    }

    /// No ads for anyone with Plus, a Founder, or while the tier is unknown.
    static func hidesAds(_ s: State) -> Bool { hasPlus(s) }

    /// Ongoing cloud sync. Also on when another device of this login has a valid "plus until"
    /// record in the sync space. Restoring an old cloud copy is never gated (plan 5f).
    static func canSync(_ s: State) -> Bool {
        if hasPlus(s) { return true }
        guard let until = s.syncSpacePlusUntil else { return false }
        return s.now < until
    }

    /// Only the buyer of Family (not Family Sharing copies, not Founders, not the kill switch).
    static func canOwnGroup(_ s: State) -> Bool { s.tier == .familyOwner }

    /// `existing` = the wallets the user has open now (the main account is not a wallet).
    static func canCreateWallet(_ s: State, existing: Int) -> Bool {
        hasPlus(s) || existing < s.limits.extraWallets
    }

    /// `existing` = user-made categories (the built-in ones are always free and never counted).
    static func canCreateCategory(_ s: State, existing: Int) -> Bool {
        hasPlus(s) || existing < s.limits.customCategories
    }

    /// `importsThisMonth` = PDF imports applied in the current calendar month on this account.
    static func canStartPDFImport(_ s: State, importsThisMonth: Int) -> Bool {
        hasPlus(s) || importsThisMonth < s.limits.pdfImportsPerMonth
    }

    static func canUseAllCurrencyBudgets(_ s: State) -> Bool { hasPlus(s) }

    /// The "plus until" date this device may write into the sync space for the other devices of
    /// the login, or nil when it has nothing to share. Paid tiers write their store end date;
    /// lifetime and Founders write "no end" (`SyncPlusRecord.noEnd`), so the record is written once,
    /// not on every sync.
    static func syncSpacePlusUntilToWrite(tier: PlanTier?, storeExpiry: Date?, isFounder: Bool, now: Date) -> Date? {
        if let tier, tier.hasPlusFeatures { return storeExpiry ?? SyncPlusRecord.noEnd }
        return isFounder ? SyncPlusRecord.noEnd : nil
    }

    // MARK: Gift list (docs/gift-list.md)

    /// Days a gift read from Firestore is still trusted with no new answer (offline).
    static let giftOfflineDays = 14

    /// The tier a remembered gift gives now, or nil (none, ended, or not checked for too long).
    static func giftTier(_ gift: Gift?, now: Date) -> PlanTier? {
        guard let gift else { return nil }
        if let until = gift.until, now >= until { return nil }
        let trusted = gift.checkedAt.addingTimeInterval(TimeInterval(giftOfflineDays) * 24 * 60 * 60)
        guard now < trusted else { return nil }
        return gift.tier
    }

    /// The store tier and the gift together: the higher one wins. `fromGift` = the gift is higher.
    static func combine(store: PlanTier?, gift: PlanTier?) -> (tier: PlanTier?, fromGift: Bool) {
        guard let gift else { return (store, false) }
        guard let store else { return (gift, true) }
        return gift > store ? (gift, true) : (store, false)
    }

    // MARK: Founders (plan section 4c)

    /// A date that is surely before 2.0: an account made before it is a Founder whatever Remote
    /// Config says, even offline on the very first launch.
    static let knownFounderDate = date(2026, 12, 12)
    /// Used when Remote Config `founder_cutoff` has never been fetched. Set the real 2.0 release
    /// date in Remote Config on launch day.
    static let fallbackFounderCutoff = date(2027, 1, 15)

    struct FounderInputs {
        var accountCreated: Date?
        /// `AppTransaction.originalPurchaseDate`, Production only (sandbox and TestFlight say 2013).
        var originalPurchaseDate: Date?
        var uid: String?
        var founderUids = ""
        /// Remote Config `founder_cutoff`, nil when Remote Config has never answered.
        var remoteCutoff: Date?
    }

    struct FounderDecision: Equatable {
        var isFounder: Bool
        /// true = safe to store for good (never flips back). false = only for this launch.
        var permanent: Bool
    }

    static func founder(_ i: FounderInputs) -> FounderDecision {
        if let uid = i.uid, !uid.isEmpty,
           i.founderUids.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == uid }) {
            return FounderDecision(isFounder: true, permanent: true)
        }
        for date in [i.accountCreated, i.originalPurchaseDate].compactMap({ $0 }) {
            if date < knownFounderDate { return FounderDecision(isFounder: true, permanent: true) }
            if let cutoff = i.remoteCutoff, date < cutoff { return FounderDecision(isFounder: true, permanent: true) }
            // Remote Config never answered: the fallback cutoff applies for this launch only, so a new
            // user who was offline at the start is not made a Founder for good.
            if i.remoteCutoff == nil, date < fallbackFounderCutoff { return FounderDecision(isFounder: true, permanent: false) }
        }
        return FounderDecision(isFounder: false, permanent: false)
    }

    /// "2027-01-15" (or a full ISO 8601 date-time) → Date. nil for anything else.
    static func parseCutoff(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let full = ISO8601DateFormatter()
        if let value = full.date(from: trimmed) { return value }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        return day.date(from: trimmed)
    }

    /// Month key for the free PDF import count, in the user's calendar.
    static func monthKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    private static func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var parts = DateComponents()
        parts.year = y; parts.month = m; parts.day = d
        parts.timeZone = TimeZone(identifier: "America/Sao_Paulo")
        return Calendar(identifier: .gregorian).date(from: parts)!
    }
}
