//
//  FounderResolver.swift
//  Finova
//
//  Subscriptions (2.0): decides the Founder flag from what Firebase, the App Store and Remote
//  Config say, plus what this phone remembers. A 1.7 user must never resolve to Free by accident
//  (a Founder seen as Free loses Plus features). So the resolver:
//  - remembers each account's creation date the first time it sees it, and uses that when Firebase
//    has no date yet (Firebase can give the user before its metadata, or none at all);
//  - keeps every saved flag in two places (the Keychain and the app's settings), reads both, and
//    writes a missing copy back, so losing one copy changes nothing;
//  - while no creation date is known at all, uses the app's install date (a 1.7 install is older
//    than 2.0) for this launch only, and says the account must be reloaded to get the real date.
//

import Foundation

/// A place the Founder flags are kept. The phone uses the Keychain and UserDefaults; tests use memory.
protocol FounderStore: AnyObject {
    func string(_ key: String) -> String?
    func set(_ value: String?, for key: String)
}

final class KeychainFounderStore: FounderStore {
    private let keychain: EntitlementKeychain
    init(keychain: EntitlementKeychain = EntitlementKeychain()) { self.keychain = keychain }
    func string(_ key: String) -> String? { keychain.string(key) }
    func set(_ value: String?, for key: String) { keychain.set(value, for: key) }
}

final class DefaultsFounderStore: FounderStore {
    private let defaults: UserDefaults
    private let prefix = "plus.founderStore."
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func string(_ key: String) -> String? { defaults.string(forKey: prefix + key) }
    func set(_ value: String?, for key: String) { defaults.set(value, forKey: prefix + key) }
}

struct FounderResolver {
    struct Inputs {
        var uid: String?
        /// Firebase `metadata.creationDate`; nil when Firebase has not given it (yet).
        var firebaseCreated: Date?
        var founderUids = ""
        var remoteCutoff: Date?
        /// `AppTransaction.originalPurchaseDate`, Production only.
        var originalPurchaseDate: Date?
        /// When the app was first installed on this phone. Used only while no creation date is known.
        var installDate: Date?
    }

    struct Result: Equatable {
        var isFounder: Bool
        /// A signed-in account with no creation date anywhere: reload the account and ask again.
        var needsAccountReload: Bool
    }

    static let uidsKey = "founder.uids"
    static let appleIDKey = "founder.appleID"
    static func createdKey(_ uid: String) -> String { "founder.created.\(uid)" }

    /// First store is the main one (Keychain); the others are mirrors.
    let stores: [FounderStore]

    func resolve(_ i: Inputs) -> Result {
        var uids = Set(stores.flatMap { split($0.string(Self.uidsKey)) })
        var appleID = stores.contains { $0.string(Self.appleIDKey) == "1" }
        var needsReload = false

        // The Firebase account (and the manual list).
        var account = false
        if let uid = i.uid, !uid.isEmpty {
            let remembered = stores.lazy.compactMap { $0.string(Self.createdKey(uid)).flatMap(Double.init) }.first
                .map { Date(timeIntervalSince1970: $0) }
            if let created = i.firebaseCreated, created != remembered {
                writeAll(String(created.timeIntervalSince1970), Self.createdKey(uid))
            } else if remembered != nil {
                repair(Self.createdKey(uid))
            }
            let created = i.firebaseCreated ?? remembered
            if uids.contains(uid) {
                account = true
            } else {
                var decision = EntitlementPolicy.founder(.init(
                    accountCreated: created, uid: uid, founderUids: i.founderUids, remoteCutoff: i.remoteCutoff))
                if !decision.isFounder, created == nil, let install = i.installDate,
                   EntitlementPolicy.founder(.init(accountCreated: install, remoteCutoff: i.remoteCutoff)).isFounder {
                    // An install from before 2.0: a Founder for this launch, never stored.
                    decision = .init(isFounder: true, permanent: false)
                }
                account = decision.isFounder
                if decision.permanent { uids.insert(uid) }
                needsReload = created == nil
            }
            if account, uids.contains(uid) { writeAll(uids.sorted().joined(separator: ","), Self.uidsKey) }
        }

        // The Apple ID (App Store, Production only).
        if !appleID, let original = i.originalPurchaseDate {
            let decision = EntitlementPolicy.founder(.init(originalPurchaseDate: original, remoteCutoff: i.remoteCutoff))
            appleID = decision.isFounder
            if decision.permanent { writeAll("1", Self.appleIDKey) }
        } else if appleID {
            repair(Self.appleIDKey)
        }
        return Result(isFounder: account || appleID, needsAccountReload: needsReload)
    }

    private func split(_ text: String?) -> [String] {
        (text ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }
    }

    /// Writes the value to every store that does not have it already.
    private func writeAll(_ value: String, _ key: String) {
        for store in stores where store.string(key) != value { store.set(value, for: key) }
    }

    /// Copies a value one store still has to the stores that lost it.
    private func repair(_ key: String) {
        guard let value = stores.lazy.compactMap({ $0.string(key) }).first else { return }
        writeAll(value, key)
    }
}
