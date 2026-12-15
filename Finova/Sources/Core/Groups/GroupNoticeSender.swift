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
}

final class NoGroupNoticeSender: GroupNoticeSending {
    func send(groupId: String, notices: [GroupActivityNotice], rows: Set<SyncRowKey>, noticeKey: Data, tokens: [String]) {}
    func registerOwner(groupId: String, noticeKey: Data) {}
    func deleteOwner(groupId: String) {}
    func retryPendingDeletes() {}
}

/// Group ids whose relay entry still has to go (the owner secret stays in the keychain until then).
struct GroupNoticePendingDeletes {
    static let key = "groups.notice.pendingDeletes"
    let defaults: UserDefaults

    var ids: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    func add(_ groupId: String) {
        guard !ids.contains(groupId) else { return }
        defaults.set(ids + [groupId], forKey: Self.key)
    }

    func remove(_ groupId: String) {
        defaults.set(ids.filter { $0 != groupId }, forKey: Self.key)
    }

    /// Tries per group before giving up (each app open and group run is one try). A lasting
    /// refusal (a 403 owner secret mismatch, a missing function) must not call forever.
    static let maxAttempts = 30

    /// Only the server's 200 ends it (it also answers 200 when the group is already gone). A 404
    /// means a wrong address or a function not deployed, never "gone".
    static func isFinished(status: Int) -> Bool { status == 200 }

    /// Counts one try; false when the group used up its tries (then it leaves the list).
    func countAttempt(_ groupId: String) -> Bool {
        let key = "\(Self.key).tries.\(groupId)"
        let tries = defaults.integer(forKey: key) + 1
        defaults.set(tries, forKey: key)
        return tries <= Self.maxAttempts
    }

    func clearAttempts(_ groupId: String) {
        defaults.removeObject(forKey: "\(Self.key).tries.\(groupId)")
    }
}

enum GroupNoticeOutgoing {
    /// The run as the other phones will see it: each sent row with its state now, and before it the
    /// same row without the fields this run sent (empty = a new row). The maker is this login, and
    /// `account` is empty so the notifier does not skip "my own" changes.
    static func run(groupId: String, sent: [SyncChange], me: String,
                    row: (SyncRowKey) -> SyncRowState?) -> GroupRunChanges {
        var keys = Set<SyncRowKey>()
        var fields: [SyncRowKey: Set<String>] = [:]
        for change in sent {
            let key = SyncRowKey(table: change.table, id: change.id)
            keys.insert(key)
            fields[key, default: []].formUnion(change.values.keys)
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
            GroupNoticeContent(g: groupId, id: makeId(), b: notice.body, d: notice.details,
                               r: index == 0 ? rowKeys : [])
        }
    }
}

final class GroupNoticeSender: GroupNoticeSending {
    static let shared = GroupNoticeSender()

    private let queue = DispatchQueue(label: "nituva.group-notices", qos: .utility)
    private let session: URLSession
    private let defaults: UserDefaults
    private let ownerSecrets: OwnerSecrets
    /// The HTTPS call (tests replace it): name, data, done(ok, HTTP status; 0 = no answer).
    private let transport: ((String, [String: Any], @escaping (Bool, Int) -> Void) -> Void)?

    init(session: URLSession = .shared, defaults: UserDefaults = .standard,
         ownerSecrets: OwnerSecrets = OwnerSecretStore(),
         transport: ((String, [String: Any], @escaping (Bool, Int) -> Void) -> Void)? = nil) {
        self.session = session
        self.defaults = defaults
        self.ownerSecrets = ownerSecrets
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
            guard self.ownerSecrets.existing(groupId: groupId) != nil else { return }
            self.pending.add(groupId)
            self.tryDelete(groupId)
        }
    }

    func retryPendingDeletes() {
        queue.async {
            for groupId in self.pending.ids where !self.deleting.contains(groupId) { self.tryDelete(groupId) }
        }
    }

    private var pending: GroupNoticePendingDeletes { GroupNoticePendingDeletes(defaults: defaults) }
    /// Deletes in flight (touched on `queue` only).
    private var deleting = Set<String>()

    /// On `queue`.
    private func tryDelete(_ groupId: String) {
        guard let ownerSecret = ownerSecrets.existing(groupId: groupId) else {
            pending.remove(groupId)
            pending.clearAttempts(groupId)
            return
        }
        guard pending.countAttempt(groupId) else {
            // The secret stays: the entry holds only two hashes and a counter.
            Logger.publicNote("[Notices]", "deleteNoticeGroup gave up after \(GroupNoticePendingDeletes.maxAttempts) tries")
            pending.remove(groupId)
            pending.clearAttempts(groupId)
            return
        }
        deleting.insert(groupId)
        call("deleteNoticeGroup", ["groupId": groupId, "ownerSecret": ownerSecret]) { _, status in
            self.queue.async {
                self.deleting.remove(groupId)
                guard GroupNoticePendingDeletes.isFinished(status: status) else { return }
                self.pending.remove(groupId)
                self.pending.clearAttempts(groupId)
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
            for code in failed.keys.sorted() {
                text += " \(safe(code)) \((failed[code] as? Int) ?? 0)"
            }
        }
        if let dead = result["dead"] as? [Any], !dead.isEmpty { text += " gone \(dead.count)" }
        return text
    }

    /// Codes like "messaging/third-party-auth-error"; anything else is "other".
    static func safe(_ code: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789/_-")
        guard (1...64).contains(code.count), code.unicodeScalars.allSatisfy(allowed.contains) else { return "other" }
        return code
    }
}
