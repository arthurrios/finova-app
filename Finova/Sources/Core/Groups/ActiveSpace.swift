//
//  ActiveSpace.swift
//  Finova
//
//  The space the app shows and writes to (family groups step 6a): the user's personal space, or
//  one family group. One per signed-in login, kept in UserDefaults.
//
//  Every screen reads the ACTIVE space through `LedgerScope.active`; every write in a group space
//  is tagged with the group (`shared_group_id`, `created_by_uid`) and asks `GroupRules` first
//  (`GroupWriteGate`). Personal data and group data never mix on screen or in writes.
//
//  A group that is gone (deleted, left, this login removed) falls back to personal, so the app
//  never shows an empty space nobody can leave.
//

import Foundation

extension Notification.Name {
    /// The active space changed (the user switched, or the group went away). Screens reload.
    static let activeSpaceChanged = Notification.Name("activeSpaceChanged")
}

final class ActiveSpace {
    /// Replaced by tests with one on a test database and a private defaults suite.
    static var shared = ActiveSpace()

    private let db: () -> DBHelper
    private let defaults: UserDefaults
    private let account: () -> String?
    private let lock = NSLock()
    /// Resolved space per login, so reads do not hit the database every time. Cleared on every
    /// switch and every group change.
    private var resolved: [String: SyncSpace] = [:]
    private var observer: NSObjectProtocol?
    /// While > 0, `current` is personal whatever was picked (`performInPersonalSpace`).
    private var personalPins = 0
    /// The group space's first full pull is done on this device (group id, login).
    let isHydrated: (String, String) -> Bool

    private static let keyPrefix = "activeSpace_"

    init(db: @escaping @autoclosure () -> DBHelper = DBHelper.shared,
         defaults: UserDefaults = .standard,
         account: @escaping () -> String? = { UIDUserDefaultsManager.shared.currentUserUID },
         isHydrated: ((String, String) -> Bool)? = nil) {
        self.db = db
        self.defaults = defaults
        self.account = account
        self.isHydrated = isHydrated ?? { groupId, uid in
            GroupSyncController.shared.isHydrated(groupId: groupId, account: uid)
        }
        observer = NotificationCenter.default.addObserver(
            forName: .familyGroupsChanged, object: nil, queue: nil
        ) { [weak self] _ in self?.groupsChanged() }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - Read

    /// The signed-in login.
    var currentAccount: String? { account() }

    /// The database the space is checked against.
    var database: DBHelper { db() }

    /// The space of the signed-in login. Personal when signed out, never set, the group is gone,
    /// or inside `performInPersonalSpace`.
    var current: SyncSpace {
        guard let uid = account() else { return .personal }
        lock.lock()
        let pinned = personalPins > 0
        lock.unlock()
        if pinned { return .personal }
        return space(for: uid)
    }

    /// The group picked for this login, even while a personal pin is on. Nil for personal.
    var pickedGroupId: String? {
        guard let uid = account() else { return nil }
        return space(for: uid).groupId
    }

    /// The group `uid` picked last, also when this phone no longer holds it. Nil for personal.
    func savedGroupId(for uid: String) -> String? { defaults.string(forKey: Self.keyPrefix + uid) }

    /// Runs `work` with the personal space active, whatever the user picked: one-time launch
    /// migrations and repairs that were written for the personal ledger. Posts nothing.
    func performInPersonalSpace<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock(); personalPins += 1; lock.unlock()
        TransactionRepository.invalidateCache()
        defer {
            lock.lock(); personalPins -= 1; lock.unlock()
            TransactionRepository.invalidateCache()
        }
        return try work()
    }

    func space(for uid: String) -> SyncSpace {
        lock.lock()
        if let cached = resolved[uid] { lock.unlock(); return cached }
        lock.unlock()
        var space = SyncSpace.personal
        if let groupId = defaults.string(forKey: Self.keyPrefix + uid), isActiveMember(uid, of: groupId) {
            space = .group(groupId)
        }
        lock.lock()
        resolved[uid] = space
        lock.unlock()
        return space
    }

    /// The group id of the active space, nil for personal.
    var groupId: String? { current.groupId }

    var isGroup: Bool { groupId != nil }

    /// The active group with its members, nil in the personal space.
    var currentGroup: FamilyGroup? {
        guard let groupId else { return nil }
        return GroupSpaceStore.load(groupId: groupId, db: db())
    }

    /// The balance can be adjusted: always in the personal space; in a group only by its owner,
    /// once the group is downloaded.
    var canAdjustBalance: Bool {
        guard let groupId else { return true }
        guard let uid = account(), let group = currentGroup else { return false }
        return group.isOwner(uid) && isHydrated(groupId, uid)
    }

    /// The scope every read uses.
    var ledgerScope: LedgerScope { LedgerScope(groupId: groupId, localUid: account()) }

    // MARK: - Write

    /// Switches the signed-in login to `space`. A group this login is not an active member of is
    /// refused (stays where it was). Posts `.activeSpaceChanged` and the data notifications.
    @discardableResult
    func switchTo(_ space: SyncSpace) -> Bool {
        guard let uid = account() else { return false }
        if let groupId = space.groupId {
            guard isActiveMember(uid, of: groupId) else { return false }
            defaults.set(groupId, forKey: Self.keyPrefix + uid)
        } else {
            defaults.removeObject(forKey: Self.keyPrefix + uid)
        }
        lock.lock()
        let old = resolved[uid]
        resolved[uid] = nil
        lock.unlock()
        if old != space { postChanged() }
        return true
    }

    // MARK: - Helpers

    private func isActiveMember(_ uid: String, of groupId: String) -> Bool {
        let rows = db().queryRows("""
            SELECT 1 AS ok FROM FamilyGroups g
              JOIN FamilyGroupMembers m ON m.shared_group_id = g.uuid
             WHERE g.uuid = ? AND g.is_deleted = 0
               AND m.uid = ? AND m.is_deleted = 0 AND m.is_removed = 0
             LIMIT 1;
            """, [groupId, uid])
        return !rows.isEmpty
    }

    /// A group was added, changed or removed: resolve again, and tell the screens if this login's
    /// space fell back to personal.
    private func groupsChanged() {
        let uid = account()
        lock.lock()
        let old = uid.flatMap { resolved[$0] }
        resolved.removeAll()
        lock.unlock()
        guard let uid, let old, old != .personal else { return }
        if space(for: uid) != old { postChanged() }
    }

    private func postChanged() {
        TransactionRepository.invalidateCache()
        let post = {
            let center = NotificationCenter.default
            center.post(name: .activeSpaceChanged, object: nil)
            center.post(name: .transactionDataChanged, object: nil)
            center.post(name: .budgetDataChanged, object: nil)
            center.post(name: .allocationDataChanged, object: nil)
            center.post(name: .creditCardDataChanged, object: nil)
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}

extension LedgerScope {
    /// The active space of the signed-in login (`ActiveSpace`). What every screen reads.
    static var active: LedgerScope { ActiveSpace.shared.ledgerScope }

    /// The one place the space filter is written. `alias` is the table alias, if any.
    /// Personal = untagged AND this login's rows. Group = the group's rows, every member's.
    func sqlFilter(alias: String? = nil) -> (sql: String, bindings: [String]) {
        let p = alias.map { "\($0)." } ?? ""
        if let groupId {
            return ("\(p)shared_group_id = ?", [groupId])
        }
        if let localUid {
            return ("\(p)shared_group_id IS NULL AND \(p)user_id = ?", [localUid])
        }
        return ("\(p)shared_group_id IS NULL", [])
    }

    /// Cache key of the scope (repositories with a static cache).
    var cacheKey: String { "\(groupId ?? "-")|\(localUid ?? "-")" }
}
