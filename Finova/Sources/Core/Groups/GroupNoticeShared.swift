//
//  GroupNoticeShared.swift
//  Finova
//
//  What the app and its Notification Service Extension (NituvaNotices) share, through the build's
//  own App Group (`NituvaAppGroup` in Info.plist; the Demo build has none, and then nothing here does
//  anything):
//  - Keychain, access group = the App Group: each family group's notice key, so the extension can
//    open the encrypted boxes. Written by the app after each group run, read by the extension. This
//    phone only (not synchronizable), readable after the first unlock.
//  - A small file, `group-notices.json`: the notices the extension already showed (notice id, row
//    keys, time). The app skips its own local notice for those rows, so nothing shows twice.
//  No amounts, names or titles are stored by this file: only ids and row keys.
//
//  Shared by the app and the extension: Foundation and Security only.
//

import Foundation
import Security

enum GroupNoticeShared {
    static let infoKey = "NituvaAppGroup"
    private static let keyService = "com.arthurrios.finova.noticekeys"
    /// Shown notices older than this are forgotten (a pull comes long before).
    static let shownMemory: TimeInterval = 3 * 24 * 3600
    static let shownLimit = 300

    /// This build's App Group, or nil (Demo, tests without it).
    static var appGroup: String? {
        (Bundle.main.object(forInfoDictionaryKey: infoKey) as? String).flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
    }

    // MARK: - Keys (keychain)

    private static func baseQuery(groupId: String?) -> [String: Any]? {
        guard let appGroup else { return nil }
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keyService,
                                    kSecAttrAccessGroup as String: appGroup]
        if let groupId { query[kSecAttrAccount as String] = groupId }
        return query
    }

    /// Saves or replaces one group's key. False without the App Group or on a keychain error.
    @discardableResult
    static func saveKey(_ key: Data, groupId: String) -> Bool {
        guard var query = baseQuery(groupId: groupId) else { return false }
        if self.key(groupId: groupId) == key { return true }
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = key
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess { NSLog("[Notices] key not shared: %d", status) }
        return status == errSecSuccess
    }

    static func key(groupId: String) -> Data? {
        guard var query = baseQuery(groupId: groupId) else { return nil }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    /// Every group's key on this phone (the extension tries each: the box hides its group).
    static func allKeys() -> [String: Data] {
        guard var query = baseQuery(groupId: nil) else { return [:] }
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return [:] }
        var keys: [String: Data] = [:]
        for item in list {
            if let groupId = item[kSecAttrAccount as String] as? String, let data = item[kSecValueData as String] as? Data {
                keys[groupId] = data
            }
        }
        return keys
    }

    static func removeKey(groupId: String) {
        guard let query = baseQuery(groupId: groupId) else { return }
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Shown notices (file)

    struct Shown: Codable, Equatable {
        let id: String
        let rows: [String]
        let at: Date
    }

    static var defaultFile: URL? {
        appGroup.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?
            .appendingPathComponent("group-notices.json")
    }

    static func shown(file: URL?, now: Date = Date()) -> [Shown] {
        guard let file, let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([Shown].self, from: data) else { return [] }
        return list.filter { now.timeIntervalSince($0.at) < shownMemory }
    }

    /// The extension showed a notice for these rows.
    static func recordShown(id: String, rows: [String], file: URL?, now: Date = Date()) {
        guard let file else { return }
        var list = shown(file: file, now: now).filter { $0.id != id }
        list.append(Shown(id: id, rows: rows, at: now))
        if list.count > shownLimit { list.removeFirst(list.count - shownLimit) }
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: file, options: .atomic) }
    }

    /// The app's own local notice (`localRows`, one maker's rows) tells the same change as a box
    /// that just arrived (`boxRows`): any shared row. It used to need ALL its rows in the box, so a
    /// pull that held two of the maker's pushes kept both alerts, one in each phone's language
    /// (Arthur 2026-12-18 08:18: "editou a recorrência" and "edited the repeating").
    static func localNoticeIsCovered(localRows: [String], boxRows: Set<String>) -> Bool {
        !localRows.isEmpty && !boxRows.isDisjoint(with: localRows)
    }

    /// Row keys ("table|id") a shown notice already covered.
    static func shownRows(file: URL?, now: Date = Date()) -> Set<String> {
        Set(shown(file: file, now: now).flatMap(\.rows))
    }
}
