//
//  GroupNoticeSender.swift
//  Finova
//
//  The maker's side of end-to-end encrypted group notices ("bank style", functions/notice.js).
//  After this phone sends changes to a family group, it writes the notice text itself (the same
//  sentences the other phones would write), seals it in a `GroupNoticeBox`, and asks our function
//  to alert the OTHER members' phones. Their Notification Service Extension opens the box.
//
//  - Never this login's phones: only the other members' push addresses go in the call.
//  - No sign-in token: App Check proves the call comes from this app; our server sees no uid.
//  - Owner's phone: puts the group on the relay once (join proof hash + owner proof hash). The owner
//    secret is random and stays in this login's iCloud Keychain.
//  - Fire and forget on its own queue: a failure only means the others get the notice at their next
//    pull (their own local notice), as before.
//

import CryptoKit
import FirebaseAppCheck
import FirebaseCore
import Foundation
import UIKit

protocol GroupNoticeSending: AnyObject {
    /// This login sent `rows` to the group; `notices` are the sentences about them.
    func send(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>, noticeKey: Data, tokens: [String])
    /// Owner's phone: the group's relay entry for this key (sent once per key; a new key replaces
    /// the old join proof).
    func registerOwner(groupId: String, noticeKey: Data)
    /// Owner's phone: the group was deleted, so its relay entry goes. Kept as pending until the
    /// server says it is gone (`retryPendingDeletes`).
    func deleteOwner(groupId: String)
    /// Tries the pending relay deletes again (app open, group runs).
    func retryPendingDeletes()
    /// A View only member's phone: its own push address, sealed, to the owner's phones (a quiet
    /// push). The owner's phone writes it in the group (`GroupNoticeData.acceptAddress`).
    func sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: Data, tokens: [String])
    /// The same, for the parts of their photo (`GroupPhotoRelay`).
    func sendPhoto(groupId: String, parts: [GroupNoticePhotoPart], noticeKey: Data, tokens: [String])
}

extension GroupNoticeSending {
    func sendPhoto(groupId: String, parts: [GroupNoticePhotoPart], noticeKey: Data, tokens: [String]) {}
    func sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: Data, tokens: [String]) {}
}

final class NoGroupNoticeSender: GroupNoticeSending {
    func send(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>, noticeKey: Data, tokens: [String]) {}
    func registerOwner(groupId: String, noticeKey: Data) {}
    func deleteOwner(groupId: String) {}
    func retryPendingDeletes() {}
}

/// One deleted group whose relay entry still has to go: the owner secret it needs and the tries so far.
struct GroupNoticePendingDelete: Codable, Equatable {
    var secret: String
    var tries: Int
}

/// Where pending relay deletes wait. The app: this login's iCloud Keychain (`KeychainPendingDeletes`),
/// so they survive sign-out, account delete and reinstall, and the login's other phones help.
protocol GroupNoticePendingStore: AnyObject {
    func all() -> [String: GroupNoticePendingDelete]
    func save(_ entry: GroupNoticePendingDelete, groupId: String)
    func remove(groupId: String)
}

enum GroupNoticePendingDeletes {
    /// Server answers per group before giving up (no answer, offline, does not count). A lasting
    /// refusal (a 403 owner secret mismatch, a missing function) must not call forever.
    static let maxAttempts = 30

    /// Only the server's 200 ends it (it also answers 200 when the group is already gone). A 404
    /// means a wrong address or a function not deployed, never "gone".
    static func isFinished(status: Int) -> Bool { status == 200 }
}

final class KeychainPendingDeletes: GroupNoticePendingStore {
    private let service = "com.arthurrios.finova.noticepending"

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
    }

    func all() -> [String: GroupNoticePendingDelete] {
        var query = base
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return [:] }
        var found: [String: GroupNoticePendingDelete] = [:]
        for item in list {
            guard let groupId = item[kSecAttrAccount as String] as? String, let data = item[kSecValueData as String] as? Data,
                  let entry = try? JSONDecoder().decode(GroupNoticePendingDelete.self, from: data) else { continue }
            found[groupId] = entry
        }
        return found
    }

    func save(_ entry: GroupNoticePendingDelete, groupId: String) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        var query = base
        query[kSecAttrAccount as String] = groupId
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(query as CFDictionary, nil)
        }
    }

    func remove(groupId: String) {
        var query = base
        query[kSecAttrAccount as String] = groupId
        SecItemDelete(query as CFDictionary)
    }
}

enum GroupNoticeOutgoing {
    /// The run as the other phones will see it: each sent row with its state now, and before it the
    /// same row without the fields this run sent (empty = a new row). The maker is this login, and
    /// `account` is empty so the notifier does not skip "my own" changes.
    ///   - newFields: per row, the fields that were new to the cloud ("*" = the whole row). A push
    ///     carries the whole row (`DatabaseSyncStore.dirtyChanges`), so without them every edit
    ///     looked like a new row and a delete like nothing (Arthur 2026-12-16). Rows not in it fall
    ///     back to the sent fields.
    static func run(groupId: String, sent: [SyncChange], me: String, newFields: [SyncRowKey: Set<String>] = [:],
                    row: (SyncRowKey) -> SyncRowState?) -> GroupRunChanges {
        var keys = Set<SyncRowKey>()
        var fields: [SyncRowKey: Set<String>] = [:]
        for change in sent {
            let key = SyncRowKey(table: change.table, id: change.id)
            keys.insert(key)
            if let new = newFields[key], !new.isEmpty, !new.contains(SyncFieldClocks.allFieldsMarker) {
                fields[key, default: []].formUnion(new)
            } else {
                fields[key, default: []].formUnion(change.values.keys)
            }
        }
        var run = GroupRunChanges(groupId: groupId, account: "", changed: keys,
                                  makers: Dictionary(uniqueKeysWithValues: keys.map { ($0, me) }), wasFirstPull: false)
        for key in keys {
            guard let after = row(key) else { continue }
            run.after[key] = after
            var before = after
            for field in fields[key] ?? [] {
                before.values.removeValue(forKey: field)
                before.clocks.removeValue(forKey: field)
            }
            let previous: SyncRowState? = before.values.isEmpty ? nil : before
            run.before[key] = .some(previous)
        }
        return run
    }

    /// One box content per notice. The row keys ride on the first one: the receiving app skips its
    /// own notice for them.
    static func contents(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>,
                         makeId: () -> String = { UUID().uuidString }) -> [GroupNoticeContent] {
        let rowKeys = rows.map { "\($0.table)|\($0.id)" }.sorted()
        return notices.enumerated().map { index, notice in
            notice.content(id: makeId(), rows: index == 0 ? rowKeys : [])
        }
    }
}

/// Keeps the app running until a "tell the other phones" call ends. Without it iOS paused the app
/// right after the sync run (the user locks the phone after a save), and the alert waited in the
/// paused app until the next time it opened (Arthur 2026-12-16: "added" came late).
enum SendHold {
    /// Takes the background time now; call the result once when the work ends. Tests swap it.
    static var take: (_ name: String) -> () -> Void = { name in
        let lock = NSLock()
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            let current = lock.withLock { () -> UIBackgroundTaskIdentifier in
                defer { id = .invalid }
                return id
            }
            if current != .invalid { UIApplication.shared.endBackgroundTask(current) }
        }
        // beginBackgroundTask may be called from any thread. Out of time (about 30 s): let go.
        let begun = UIApplication.shared.beginBackgroundTask(withName: name) { end() }
        lock.withLock { id = begun }
        return { end() }
    }
}

final class GroupNoticeSender: GroupNoticeSending {
    static let shared = GroupNoticeSender()

    private let queue = DispatchQueue(label: "nituva.group-notices", qos: .utility)
    private let session: URLSession
    private let defaults: UserDefaults
    private let ownerSecrets: OwnerSecrets
    private let pending: GroupNoticePendingStore
    /// The HTTPS call (tests replace it): name, data, done(ok, HTTP status; 0 = no answer).
    private let transport: ((String, [String: Any], @escaping (Bool, Int) -> Void) -> Void)?

    init(session: URLSession = .shared, defaults: UserDefaults = .standard,
         ownerSecrets: OwnerSecrets = OwnerSecretStore(),
         pending: GroupNoticePendingStore = KeychainPendingDeletes(),
         transport: ((String, [String: Any], @escaping (Bool, Int) -> Void) -> Void)? = nil) {
        self.session = session
        self.defaults = defaults
        self.ownerSecrets = ownerSecrets
        self.pending = pending
        self.transport = transport
    }

    func send(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>, noticeKey: Data, tokens: [String]) {
        guard !notices.isEmpty, !tokens.isEmpty else { return }
        let joinSecret = GroupNoticeBox.joinSecret(noticeKey: noticeKey)
        for content in GroupNoticeOutgoing.contents(groupId: groupId, notices: notices, rows: rows) {
            guard let box = try? GroupNoticeBox.seal(content, noticeKey: noticeKey) else {
                logWarning("[Notices] Box not sealed")
                continue
            }
            call("groupNotice", ["groupId": groupId, "joinSecret": joinSecret, "box": box,
                                 "tokens": Array(tokens.prefix(40))]) { _, _ in }
        }
    }

    func sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: Data, tokens: [String]) {
        guard !tokens.isEmpty, let box = try? GroupNoticeData.addressBox(groupId: groupId, address: address,
                                                                        noticeKey: noticeKey) else { return }
        call("groupNotice", ["groupId": groupId, "joinSecret": GroupNoticeBox.joinSecret(noticeKey: noticeKey),
                             "box": box, "tokens": Array(tokens.prefix(40)), "kind": "address"]) { _, _ in }
    }

    func sendPhoto(groupId: String, parts: [GroupNoticePhotoPart], noticeKey: Data, tokens: [String]) {
        guard !tokens.isEmpty else { return }
        for part in parts {
            guard let box = try? GroupPhotoRelay.box(groupId: groupId, part: part, noticeKey: noticeKey) else { return }
            call("groupNotice", ["groupId": groupId, "joinSecret": GroupNoticeBox.joinSecret(noticeKey: noticeKey),
                                 "box": box, "tokens": Array(tokens.prefix(40)), "kind": "address"]) { _, _ in }
        }
    }

    func registerOwner(groupId: String, noticeKey: Data) {
        queue.async {
            let joinHash = GroupNoticeBox.sha256Hex(GroupNoticeBox.joinSecret(noticeKey: noticeKey))
            let stampKey = "groups.notice.registered.\(groupId)"
            guard self.defaults.string(forKey: stampKey) != joinHash,
                  let ownerSecret = self.ownerSecrets.secret(groupId: groupId) else { return }
            self.call("registerNoticeGroup", ["groupId": groupId, "joinHash": joinHash,
                                              "ownerHash": GroupNoticeBox.sha256Hex(ownerSecret)]) { ok, _ in
                if ok { self.defaults.set(joinHash, forKey: stampKey) }
            }
        }
    }

    func deleteOwner(groupId: String) {
        queue.async {
            guard let secret = self.ownerSecrets.existing(groupId: groupId) else { return }
            if self.pending.all()[groupId] == nil {
                self.pending.save(GroupNoticePendingDelete(secret: secret, tries: 0), groupId: groupId)
            }
            self.tryDelete(groupId)
        }
    }

    /// Needs no sign-in and no group (App Check only): runs at app launch too.
    func retryPendingDeletes() {
        queue.async {
            for groupId in self.pending.all().keys.sorted() where !self.deleting.contains(groupId) { self.tryDelete(groupId) }
        }
    }

    /// Deletes in flight (touched on `queue` only).
    private var deleting = Set<String>()

    /// On `queue`.
    private func tryDelete(_ groupId: String) {
        guard let entry = pending.all()[groupId] else { return }
        deleting.insert(groupId)
        call("deleteNoticeGroup", ["groupId": groupId, "ownerSecret": entry.secret]) { _, status in
            self.queue.async {
                self.deleting.remove(groupId)
                guard GroupNoticePendingDeletes.isFinished(status: status) else {
                    // Offline (no answer) does not use up a try; a refusal does.
                    guard status != 0, var counted = self.pending.all()[groupId] else { return }
                    counted.tries += 1
                    if counted.tries >= GroupNoticePendingDeletes.maxAttempts {
                        // The owner secret stays in its own item: the relay entry holds only two hashes and a counter.
                        Logger.publicNote("[Notices]", "deleteNoticeGroup gave up after \(counted.tries) refusals")
                        self.pending.remove(groupId: groupId)
                    } else {
                        self.pending.save(counted, groupId: groupId)
                    }
                    return
                }
                self.pending.remove(groupId: groupId)
                self.defaults.removeObject(forKey: "groups.notice.registered.\(groupId)")
                self.ownerSecrets.remove(groupId: groupId)
            }
        }
    }

    /// Tests: waits for the work queued so far.
    func waitForQueue() { queue.sync {} }

    // MARK: - Calls

    private func endpoint(_ name: String) -> URL? {
        guard let project = FirebaseApp.app()?.options.projectID else { return nil }
        return URL(string: "https://\(GroupWakeRelay.region)-\(project).cloudfunctions.net/\(name)")
    }

    /// A callable function over HTTPS with the App Check token and NO sign-in token.
    /// `done(ok, HTTP status)`: status 0 when there was no answer.
    private func call(_ name: String, _ data: [String: Any], done: @escaping (Bool, Int) -> Void) {
        // Taken before anything async: the sync run that called us lets go right after.
        let release = SendHold.take("Nituva group alert")
        let done: (Bool, Int) -> Void = { ok, status in
            done(ok, status)
            release()
        }
        if let transport { return transport(name, data, done) }
        queue.async {
            guard FirebaseApp.app() != nil, let url = self.endpoint(name) else { done(false, 0); return }
            AppCheck.appCheck().token(forcingRefresh: false) { token, error in
                guard let token, error == nil else {
                    Logger.publicNote("[Notices]", "\(name) no App Check token \((error as NSError?)?.code ?? 0)")
                    done(false, 0)
                    return
                }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 20
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue(token.token, forHTTPHeaderField: "X-Firebase-AppCheck")
                request.httpBody = try? JSONSerialization.data(withJSONObject: ["data": data])
                self.session.dataTask(with: request) { body, response, error in
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    Logger.publicNote("[Notices]", GroupNoticeReport.line(call: name, status: code, body: body))
                    done(error == nil && code == 200, error == nil ? code : 0)
                }.resume()
            }
        }
    }
}

/// The owner's random secret per group, in this login's iCloud Keychain (its other phones get it).
protocol OwnerSecrets {
    func secret(groupId: String) -> String?
    func existing(groupId: String) -> String?
    func remove(groupId: String)
}

final class OwnerSecretStore: OwnerSecrets {
    private let service = "com.arthurrios.finova.noticeowner"

    /// The secret (64 hex), made on first use.
    func secret(groupId: String) -> String? {
        if let saved = load(groupId) { return saved }
        let made = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: service, kSecAttrAccount as String: groupId,
                                  kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
                                  kSecValueData as String: Data(made.utf8)]
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem { return load(groupId) }
        return status == errSecSuccess ? made : nil
    }

    func remove(groupId: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: groupId,
                                    kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
        SecItemDelete(query as CFDictionary)
    }

    /// The secret if this login made one (a group never put on the relay has none).
    func existing(groupId: String) -> String? { load(groupId) }

    private func load(_ groupId: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: groupId,
                                    kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// App Attest on a real phone. The debug provider on the simulator and in the Nituva Sync test app
/// (it uses the main app's Firebase plist, so App Attest from its bundle id would be refused); its
/// token is added in the Firebase console by hand (the test panel copies it).
final class NituvaAppCheckFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        #if targetEnvironment(simulator) || SYNCTEST
        return AppCheckDebugProvider(app: app)
        #else
        return AppAttestProvider(app: app)
        #endif
    }
}

/// The public log line of one notice call: the call name, the HTTP status (0 = no answer), and for
/// groupNotice how many phones Apple or Google accepted and each refusal code with its count.
/// Only names, numbers and codes of a short known shape: never a token, id or the box.
enum GroupNoticeReport {
    static func line(call: String, status: Int, body: Data?) -> String {
        var text = "\(safe(call)) answered \(status)"
        guard let body,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let result = json["result"] as? [String: Any] else { return text }
        if let sent = result["sent"] as? Int { text += " delivered \(sent)" }
        if let failed = result["failed"] as? [String: Any] {
            // Named after the safe form, so codes that become "other" add up and sort as "other".
            var counts: [String: Int] = [:]
            for (code, count) in failed { counts[safe(code), default: 0] += (count as? Int) ?? 0 }
            for code in counts.keys.sorted() { text += " \(code) \(counts[code] ?? 0)" }
        }
        if let dead = result["dead"] as? [Any], !dead.isEmpty { text += " gone \(dead.count)" }
        return text
    }

    /// Codes like "messaging/third-party-auth-error" and call names like "groupNotice"; anything
    /// else (a push token has ":" and is long) is "other".
    static func safe(_ code: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/_-")
        guard (1...64).contains(code.count), code.unicodeScalars.allSatisfy(allowed.contains) else { return "other" }
        return code
    }
}
