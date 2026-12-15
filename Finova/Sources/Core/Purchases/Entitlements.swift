//
//  Entitlements.swift
//  Finova
//
//  Subscriptions (2.0): the ONE place every screen asks "may the user do this?". It joins the
//  App Store (StoreKit 2), the gift list, the Founder rule, Remote Config and the sync-space "plus until" date,
//  and hands them to `EntitlementPolicy`. See docs/subscription-plan.md.
//
//  Gates (call these, never read StoreKit directly):
//    hasPlus, hidesAds, canSync, canOwnGroup, canUseAllCurrencyBudgets,
//    canCreateWallet(existing:), canCreateCategory(existing:), canStartPDFImport()
//  To gate and show the paywall in one step: `requirePlus(_:allowed:from:)`.
//  Reads are safe from any thread; changes post `Entitlements.didChange` on the main queue.
//

import FirebaseAuth
import FirebaseCore
import FirebaseRemoteConfig
import StoreKit
import UIKit

final class Entitlements {
    static let shared = Entitlements()

    /// Posted on the main queue whenever the tier, the Founder flag or a remote value changes.
    static let didChange = Notification.Name("Entitlements.didChange")

    // MARK: Remote Config keys

    static let keyPaywallEnabled = "paywall_enabled"
    static let keyFounderCutoff = "founder_cutoff"
    static let keyFounderUids = "founder_uids"
    static let keyFamilyOffer = "family_offer_enabled"

    // MARK: State (guarded by `lock`)

    private let lock = NSLock()
    private var storeTier: CachedTier?
    private var cache: CachedTier?
    private var paywallEnabled = true
    private var familyOfferEnabled = false
    private var limits = FreeLimits()
    private var remoteCutoff: Date?
    private var founderUids = ""
    private var founder = false
    private var syncSpaceUntil: Date?
    /// The gift-list entry remembered for the current login (docs/gift-list.md).
    private var gift: Gift?

    private let service = StoreKitPurchaseService()
    private let keychain = EntitlementKeychain()
    /// The Founder flags live in the Keychain and, as a second copy, in the app's settings.
    private let founderResolver = FounderResolver(stores: [KeychainFounderStore(), DefaultsFounderStore()])
    private var reloadedForFounder: String?
    private var loggedUIDFallback = false
    private let defaults = UserDefaults.standard
    private var started = false
    private var authHandle: AuthStateDidChangeListenerHandle?
    private var originalPurchaseDate: Date?

    private init() {
        if let data = keychain.data(Self.cacheAccount) {
            cache = try? JSONDecoder().decode(CachedTier.self, from: data)
        }
    }

    // MARK: Start

    /// Call once at launch, after Firebase is configured. Listens for App Store changes at once, so
    /// no renewal or refund is missed, then loads the tier, Remote Config and the Founder flag.
    func start() {
        guard !started else { return }
        started = true
        service.onTransactionsChanged = { [weak self] in self?.refreshStore() }
        service.startListening()
        readActivatedRemoteValues()
        if FirebaseApp.app() != nil {
            authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, _ in
                self?.reloadAccountState()
                self?.refreshGift()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshGift() }
        reloadAccountState()
        refreshStore()
        fetchRemote()
        Task { [weak self] in
            guard let self else { return }
            let date = await self.service.productionOriginalPurchaseDate()
            await MainActor.run {
                self.originalPurchaseDate = date
                self.recomputeFounder()
            }
        }
    }

    // MARK: Gates

    var state: EntitlementPolicy.State {
        lock.lock(); defer { lock.unlock() }
        #if DEBUG
        let founder = founderForTests ?? self.founder
        #endif
        let now = Date()
        let paid = EntitlementPolicy.effectiveTier(store: storeTier?.tier, cache: cache, now: now)
        let plan = EntitlementPolicy.combine(store: paid, gift: EntitlementPolicy.giftTier(gift, now: now))
        return EntitlementPolicy.State(
            tier: plan.tier,
            isFounder: founder,
            paywallEnabled: paywallEnabled,
            syncSpacePlusUntil: syncSpaceUntil,
            planFromGift: plan.fromGift,
            limits: limits,
            now: now)
    }

    /// nil = not known yet.
    var tier: PlanTier? { state.tier }
    var isFounder: Bool { state.isFounder }
    /// The plan comes from the gift list (shown as "Gift" in Settings).
    var planFromGift: Bool { state.planFromGift }
    /// The gift list turns Google Drive family groups on for this person (`driveGroups: true`).
    var giftAllowsDriveGroups: Bool {
        lock.lock(); defer { lock.unlock() }
        return GiftList.allowsDriveGroups(gift, now: Date())
    }
    var hasPlus: Bool { EntitlementPolicy.hasPlus(state) }
    var hidesAds: Bool { EntitlementPolicy.hidesAds(state) }
    /// The sync hook: ongoing cloud sync may run. Restoring an old cloud copy is never gated.
    var canSync: Bool { EntitlementPolicy.canSync(state) }
    /// The family hook: this Apple ID bought Family and may create (own) a group.
    var canOwnGroup: Bool { EntitlementPolicy.canOwnGroup(state) }
    var canUseAllCurrencyBudgets: Bool { EntitlementPolicy.canUseAllCurrencyBudgets(state) }
    var freeLimits: FreeLimits { state.limits }
    /// The Family tab on the paywall. Off until family groups exist (Remote Config `family_offer_enabled`).
    var showsFamilyOffer: Bool {
        lock.lock(); defer { lock.unlock() }
        #if DEBUG
        if let familyOfferForTests { return familyOfferForTests }
        #endif
        return familyOfferEnabled
    }

    #if DEBUG
    /// Screenshot tests only: shows (or hides) the Family tab whatever Remote Config says.
    var familyOfferForTests: Bool?
    /// Screenshot tests only: shows the buyer's paywall even when this simulator's login is a Founder.
    var founderForTests: Bool?
    #endif

    func canCreateWallet(existing: Int) -> Bool { EntitlementPolicy.canCreateWallet(state, existing: existing) }
    func canCreateCategory(existing: Int) -> Bool { EntitlementPolicy.canCreateCategory(state, existing: existing) }
    func canStartPDFImport() -> Bool { EntitlementPolicy.canStartPDFImport(state, importsThisMonth: pdfImportsThisMonth) }

    /// Shows the paywall when `allowed` (default: `hasPlus`) is false. Returns true when the caller
    /// may go on. Never call it in the middle of a flow, only when the user taps the locked thing.
    @discardableResult
    func requirePlus(_ feature: PaidFeature, allowed: Bool? = nil, from viewController: UIViewController) -> Bool {
        if allowed ?? hasPlus { return true }
        PaywallViewController.present(for: feature, from: viewController)
        return false
    }

    /// The custom-category gate with the count read from the catalog (built-in ones never count).
    func requirePlusForNewCategory(from viewController: UIViewController) -> Bool {
        let own = CategoryCatalog.shared.allEntries.filter { !$0.isBuiltIn }.count
        return requirePlus(.customCategory, allowed: canCreateCategory(existing: own), from: viewController)
    }

    // MARK: PDF import count (free: N per calendar month, per login)

    var pdfImportsThisMonth: Int { defaults.integer(forKey: pdfKey()) }

    /// Call once an import was applied (not on undo; undo never gives the import back).
    func recordPDFImport() {
        defaults.set(pdfImportsThisMonth + 1, forKey: pdfKey())
    }

    private func pdfKey() -> String {
        "plus.pdfImports.\(currentUID() ?? "none").\(EntitlementPolicy.monthKey(Date()))"
    }

    // MARK: Sync space "plus until" (Decision 7)

    /// What this device should write into the login's sync space ("plus until <date>") so the
    /// login's other devices (Android included) may sync. nil = nothing to write.
    var syncSpacePlusUntilToWrite: Date? {
        let s = state
        lock.lock()
        let expiry = storeTier?.expiresAt ?? cache?.expiresAt
        // The store tier only: a gift is never written, so removing it reaches every device.
        let paid = EntitlementPolicy.effectiveTier(store: storeTier?.tier, cache: cache, now: Date())
        lock.unlock()
        return EntitlementPolicy.syncSpacePlusUntilToWrite(
            tier: s.paywallEnabled ? paid : nil, storeExpiry: expiry, isFounder: s.isFounder, now: Date())
    }

    /// The sync engine calls this with the latest valid "plus until" date read from the sync space
    /// (the latest over all devices), or nil when there is none.
    func applySyncSpacePlusUntil(_ date: Date?) {
        let key = "plus.syncSpaceUntil.\(currentUID() ?? "none")"
        defaults.set(date, forKey: key)
        update { $0.syncSpaceUntil = date }
    }

    // MARK: Store

    var paywallProducts: [Product] = []

    func loadProducts() async throws -> [Product] {
        let products = try await service.loadProducts()
        paywallProducts = products
        return products
    }

    func purchase(_ product: Product) async throws -> PurchaseOutcome {
        let outcome = try await service.purchase(product)
        logInfo("Purchase \(product.id): \(outcome)")
        await refreshStoreNow()
        return outcome
    }

    func restore() async throws {
        try await service.restore()
        logInfo("Purchases restored")
        await refreshStoreNow()
    }

    func refreshStore() {
        Task { [weak self] in await self?.refreshStoreNow() }
    }

    private func refreshStoreNow() async {
        let owned = await service.currentEntitlements()
        let tier = EntitlementPolicy.tier(from: owned, now: Date())
        if let data = try? JSONEncoder().encode(tier) { keychain.set(data, for: Self.cacheAccount) }
        update {
            $0.storeTier = tier
            $0.cache = tier
        }
    }

    // MARK: Remote Config

    private func fetchRemote() {
        guard FirebaseApp.app() != nil else { return }
        RemoteConfig.remoteConfig().fetchAndActivate { [weak self] _, error in
            if let error { logWarning("Remote Config (plus): \(error.localizedDescription)") }
            DispatchQueue.main.async { self?.readActivatedRemoteValues() }
        }
    }

    /// Reads the last activated values (kept on disk by Firebase, so this works offline after one
    /// fetch). A key Remote Config never sent keeps the in-app default.
    private func readActivatedRemoteValues() {
        guard FirebaseApp.app() != nil else { return }
        let config = RemoteConfig.remoteConfig()
        func remote(_ key: String) -> RemoteConfigValue? {
            let value = config.configValue(forKey: key)
            return value.source == .remote ? value : nil
        }
        update {
            $0.paywallEnabled = remote(Self.keyPaywallEnabled)?.boolValue ?? true
            $0.familyOfferEnabled = remote(Self.keyFamilyOffer)?.boolValue ?? false
            $0.founderUids = remote(Self.keyFounderUids)?.stringValue ?? ""
            $0.remoteCutoff = remote(Self.keyFounderCutoff).flatMap { EntitlementPolicy.parseCutoff($0.stringValue) }
        }
        recomputeFounder()
    }

    // MARK: Gift list (docs/gift-list.md)

    private func giftKey(_ uid: String) -> String { "plus.gift.\(uid)" }

    private func storedGift(uid: String?) -> Gift? {
        guard let uid, let data = defaults.data(forKey: giftKey(uid)) else { return nil }
        return try? JSONDecoder().decode(Gift.self, from: data)
    }

    /// Reads the signed-in person's gift doc. A missing doc removes the gift at once; no answer keeps
    /// the remembered one (trusted for `EntitlementPolicy.giftOfflineDays`).
    func refreshGift() {
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser else { return }
        let uid = user.uid
        guard let projectID = FirebaseApp.app()?.options.projectID else { return }
        let email = user.email
        let remembered = storedGift(uid: uid)
        user.getIDToken { [weak self] token, _ in
            guard let token else { return } // no token (offline): keep the remembered gift
            Task {
                let result = await GiftList.fetch(projectID: projectID, email: email, uid: uid, idToken: token,
                                                  remembered: remembered)
                await MainActor.run { self?.applyGift(result, uid: uid) }
            }
        }
    }

    private func applyGift(_ result: GiftFetchResult, uid: String) {
        // The login changed while the request ran: drop the answer.
        guard currentUID() == uid else { return }
        switch result {
        case .gift(let gift):
            if let data = try? JSONEncoder().encode(gift) { defaults.set(data, forKey: giftKey(uid)) }
            update { $0.gift = gift }
        case .none:
            defaults.removeObject(forKey: giftKey(uid))
            update { $0.gift = nil }
        case .failed:
            break
        }
    }

    // MARK: Founders

    private static let cacheAccount = "tier.cache"

    private func reloadAccountState() {
        let uid = currentUID()
        let key = "plus.syncSpaceUntil.\(uid ?? "none")"
        let until = defaults.object(forKey: key) as? Date
        let gift = storedGift(uid: uid)
        update {
            $0.syncSpaceUntil = until
            $0.gift = gift
        }
        recomputeFounder()
    }

    private func recomputeFounder() {
        let uid = currentUID()
        let created = FirebaseApp.app() != nil ? Auth.auth().currentUser?.metadata.creationDate : nil
        lock.lock()
        let cutoff = remoteCutoff, list = founderUids
        lock.unlock()
        let result = founderResolver.resolve(.init(
            uid: uid, firebaseCreated: created, founderUids: list, remoteCutoff: cutoff,
            originalPurchaseDate: originalPurchaseDate, installDate: Self.installDate()))
        update { $0.founder = result.isFounder }
        // Firebase gave the account but no creation date: fetch it once, then decide again.
        if result.needsAccountReload, let uid, reloadedForFounder != uid {
            reloadedForFounder = uid
            Auth.auth().currentUser?.reload { [weak self] _ in
                DispatchQueue.main.async { self?.recomputeFounder() }
            }
        }
    }

    // MARK: Helpers

    private struct Mutable {
        var storeTier: CachedTier?
        var cache: CachedTier?
        var paywallEnabled: Bool
        var familyOfferEnabled: Bool
        var limits: FreeLimits
        var remoteCutoff: Date?
        var founderUids: String
        var founder: Bool
        var syncSpaceUntil: Date?
        var gift: Gift?
    }

    /// Changes the state under the lock and posts `didChange` when anything moved.
    private func update(_ change: (inout Mutable) -> Void) {
        lock.lock()
        var m = Mutable(
            storeTier: storeTier, cache: cache, paywallEnabled: paywallEnabled, familyOfferEnabled: familyOfferEnabled,
            limits: limits, remoteCutoff: remoteCutoff, founderUids: founderUids, founder: founder,
            syncSpaceUntil: syncSpaceUntil, gift: gift)
        let before = (storeTier, cache, paywallEnabled, familyOfferEnabled, limits, remoteCutoff, founderUids, founder, syncSpaceUntil, gift)
        change(&m)
        storeTier = m.storeTier; cache = m.cache; paywallEnabled = m.paywallEnabled
        familyOfferEnabled = m.familyOfferEnabled; limits = m.limits; remoteCutoff = m.remoteCutoff
        founderUids = m.founderUids; founder = m.founder; syncSpaceUntil = m.syncSpaceUntil; gift = m.gift
        let changed = before.0 != storeTier || before.1 != cache || before.2 != paywallEnabled
            || before.3 != familyOfferEnabled || before.4 != limits || before.5 != remoteCutoff
            || before.6 != founderUids || before.7 != founder || before.8 != syncSpaceUntil || before.9 != gift
        lock.unlock()
        guard changed else { return }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    /// The Firebase user, or the uid the app saved at sign-in while Firebase has not loaded its user
    /// yet (for example a launch in the background before the first unlock).
    private func currentUID() -> String? {
        guard FirebaseApp.app() != nil else { return nil }
        if let uid = Auth.auth().currentUser?.uid { return uid }
        guard let saved = UIDUserDefaultsManager.shared.currentUserUID else { return nil }
        // Keep the login bug visible: once per launch, private text (only the code place is public).
        lock.lock()
        let first = !loggedUIDFallback
        loggedUIDFallback = true
        lock.unlock()
        if first { logWarning("[Plus] PLUS-UID-FALLBACK: Firebase has no current user; using the uid saved at sign-in") }
        return saved
    }

    /// The Documents folder is made at install, so its date is the first install on this phone.
    private static func installDate() -> Date? {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return documents.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.creationDate] as? Date }
    }
}
