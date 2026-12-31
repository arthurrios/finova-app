//
//  GroupDriveKeys.swift
//  Finova
//
//  The group key of a family group on Google Drive (docs/family-groups-plan.md section 1, pick 1 A):
//  every change file in the group's folder is sealed with it (AES-GCM), so the folder is not plain
//  money data in "Shared with me". The key travels only inside the invite link (the part after `#`,
//  which a browser never sends to a server) and in this phone's keychain.
//
//  - Epochs: the owner makes a new key when a member is removed. The new key goes into a `key` file
//    in the folder, sealed with the old key (`next`), so members who still have folder access read it.
//    The removed member lost folder access, so can not read the file. The same file also holds every
//    older key sealed with the new one (`history`): a member who joins later with the newest key reads
//    the old change files.
//  - Each sealed file names its epoch and is bound to the group id (authenticated data), so a file
//    of one group can not be moved into another group's folder.
//  - The wake-up relay's join proof is derived from the key: `joinSecret = HMAC(key, "wake-join")`
//    (docs/group-wakeup-relay-plan.md section 3 step 0). The server sees only the secret's hash at
//    create and the secret at join, never the key.
//

import CryptoKit
import Foundation
import Security

/// Every key of one group, by epoch. `current` is the one new files use.
struct GroupKeyChain: Codable, Equatable {
    var keys: [Int: Data]
    var current: Int

    init(key: Data, epoch: Int = 0) {
        keys = [epoch: key]
        current = epoch
    }

    var currentKey: Data? { keys[current] }

    mutating func add(_ key: Data, epoch: Int) {
        keys[epoch] = key
        current = max(current, epoch)
    }
}

enum GroupDriveCryptoError: Error, Equatable {
    case notSealed
    case missingKey(epoch: Int)
    case badKeyFile
}

enum GroupDriveCrypto {
    static let magic = Data("NVG1".utf8)

    static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private static func context(groupId: String, epoch: Int, purpose: String) -> Data {
        Data("nituva-group|\(groupId)|\(epoch)|\(purpose)".utf8)
    }

    /// `NVG1` + epoch (4 bytes, big end first) + AES-GCM nonce, text and tag.
    static func seal(_ plain: Data, key: Data, epoch: Int, groupId: String, purpose: String = "changes") throws -> Data {
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key),
                                   authenticating: context(groupId: groupId, epoch: epoch, purpose: purpose))
        guard let combined = box.combined else { throw GroupDriveCryptoError.notSealed }
        var out = magic
        withUnsafeBytes(of: UInt32(epoch).bigEndian) { out.append(contentsOf: $0) }
        out.append(combined)
        return out
    }

    /// The epoch a sealed file was made with, nil when it is not a sealed file.
    static func epoch(of sealed: Data) -> Int? {
        guard sealed.count > magic.count + 4, sealed.prefix(magic.count) == magic else { return nil }
        let bytes = sealed.dropFirst(magic.count).prefix(4)
        return Int(bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    }

    static func open(_ sealed: Data, keys: [Int: Data], groupId: String, purpose: String = "changes") throws -> Data {
        guard let epoch = epoch(of: sealed) else { throw GroupDriveCryptoError.notSealed }
        guard let key = keys[epoch] else { throw GroupDriveCryptoError.missingKey(epoch: epoch) }
        let box = try AES.GCM.SealedBox(combined: sealed.dropFirst(magic.count + 4))
        return try AES.GCM.open(box, using: SymmetricKey(data: key),
                                authenticating: context(groupId: groupId, epoch: epoch, purpose: purpose))
    }

    // MARK: - Wake-up relay join proof

    /// `HMAC-SHA256(key, "wake-join")`, lowercase hex. The relay's `joinRelayGroup` takes it.
    static func joinSecret(groupKey: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("wake-join".utf8), using: SymmetricKey(data: groupKey))
        return Data(mac).hex
    }

    /// `SHA-256(joinSecret)`, lowercase hex. The relay's `createRelayGroup` stores it.
    static func joinHash(secret: String) -> String {
        Data(SHA256.hash(data: Data(secret.utf8))).hex
    }

    // MARK: - Key files

    /// The body of the `key` file of `epoch`: the new key sealed with the previous one, and every
    /// older key sealed with the new one.
    static func keyFile(chain: GroupKeyChain, epoch: Int, groupId: String) throws -> Data {
        guard let key = chain.keys[epoch], let previous = chain.keys[epoch - 1] else {
            throw GroupDriveCryptoError.missingKey(epoch: epoch - 1)
        }
        let older = chain.keys.filter { $0.key < epoch }.map { (String($0.key), $0.value.base64EncodedString()) }
        let history = try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: older))
        let body = KeyFileBody(
            e: epoch,
            next: try seal(key, key: previous, epoch: epoch - 1, groupId: groupId, purpose: "next-key").base64EncodedString(),
            history: try seal(history, key: key, epoch: epoch, groupId: groupId, purpose: "history").base64EncodedString())
        return try JSONEncoder().encode(body)
    }

    struct KeyFileBody: Codable {
        let e: Int
        let next: String
        let history: String
    }

    /// Adds what the key files tell, given the keys already known. Files are read in epoch order,
    /// again until nothing new comes. Returns true when the chain changed.
    @discardableResult
    static func absorb(_ files: [KeyFileBody], into chain: inout GroupKeyChain, groupId: String) -> Bool {
        var changed = false
        var progress = true
        while progress {
            progress = false
            for file in files.sorted(by: { $0.e < $1.e }) {
                if chain.keys[file.e] == nil, chain.keys[file.e - 1] != nil,
                   let sealed = Data(base64Encoded: file.next),
                   let key = try? open(sealed, keys: chain.keys, groupId: groupId, purpose: "next-key") {
                    chain.add(key, epoch: file.e)
                    progress = true
                    changed = true
                }
                if chain.keys[file.e] != nil, (0..<file.e).contains(where: { chain.keys[$0] == nil }),
                   let sealed = Data(base64Encoded: file.history),
                   let json = try? open(sealed, keys: chain.keys, groupId: groupId, purpose: "history"),
                   let older = try? JSONDecoder().decode([String: String].self, from: json) {
                    for (epoch, text) in older {
                        guard let e = Int(epoch), chain.keys[e] == nil, let key = Data(base64Encoded: text) else { continue }
                        chain.keys[e] = key
                        progress = true
                        changed = true
                    }
                }
            }
        }
        return changed
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// URL-safe base64 with no padding (invite links).
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: String) {
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while plain.count % 4 != 0 { plain += "=" }
        self.init(base64Encoded: plain)
    }
}

// MARK: - Where the keys are kept

protocol GroupKeyStore: AnyObject {
    func load(groupId: String) -> GroupKeyChain?
    func save(_ chain: GroupKeyChain, groupId: String)
    func remove(groupId: String)
}

/// Tests and the demo.
final class MemoryGroupKeyStore: GroupKeyStore {
    private var chains: [String: GroupKeyChain] = [:]
    private let lock = NSLock()
    func load(groupId: String) -> GroupKeyChain? { lock.withLock { chains[groupId] } }
    func save(_ chain: GroupKeyChain, groupId: String) { lock.withLock { chains[groupId] = chain } }
    func remove(groupId: String) { lock.withLock { chains[groupId] = nil } }
}

/// The app: one keychain item per group, synced by iCloud Keychain when the user has it on, so a
/// second iPhone of the same person reads the group without the invite link. Readable after the
/// first unlock (background sync).
final class KeychainGroupKeyStore: GroupKeyStore {
    static let shared = KeychainGroupKeyStore()
    private let service = "com.arthurrios.finova.groupkeys"

    private func query(_ groupId: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: groupId,
         kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
    }

    func load(groupId: String) -> GroupKeyChain? {
        var request = query(groupId)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(GroupKeyChain.self, from: data)
    }

    func save(_ chain: GroupKeyChain, groupId: String) {
        guard let data = try? JSONEncoder().encode(chain) else { return }
        let base = query(groupId)
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(base as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let status = SecItemAdd(add as CFDictionary, nil)
            if status != errSecSuccess { logError("[Groups] Group key not saved: \(status)") }
        }
    }

    func remove(groupId: String) {
        SecItemDelete(query(groupId) as CFDictionary)
    }
}

// MARK: - Invite link

/// A Drive group invite: `https://nituva.com/join#d1.<payload>`. Everything is in the part after
/// `#`, so no web server ever sees the key. The app also opens `nituva://join#d1.<payload>`.
struct DriveGroupInvite: Equatable {
    let groupId: String
    let folderId: String
    /// The folder owner's Google permission id (checked against Google on join).
    let ownerCloudId: String
    let epoch: Int
    let key: Data
    let groupName: String
    let ownerName: String

    static let prefix = "d1."
    /// A group made of slot files (`DriveSlotPlace`). Another prefix, so an app version that does not
    /// know slots refuses the link instead of asking Google for a folder that does not exist.
    static let slotPrefix = "d2."

    private struct Payload: Codable {
        let g: String, f: String, o: String, e: Int, k: String, n: String, on: String
    }

    var fragment: String {
        let payload = Payload(g: groupId, f: folderId, o: ownerCloudId, e: epoch, k: key.base64URL, n: groupName, on: ownerName)
        let json = (try? JSONEncoder().encode(payload)) ?? Data()
        return (DriveSlotPlace(text: folderId) == nil ? Self.prefix : Self.slotPrefix) + json.base64URL
    }

    /// Shared as https so chat apps show it as a link (a `nituva://` link is plain text there,
    /// Arthur 2026-12-14). Until nituva.com serves /join and the AASA file, the Nituva Sync app takes
    /// the link pasted into its SYNC panel.
    var url: URL { URL(string: "https://nituva.com/join#\(fragment)")! }

    init(groupId: String, folderId: String, ownerCloudId: String, epoch: Int, key: Data,
         groupName: String, ownerName: String) {
        self.groupId = groupId
        self.folderId = folderId
        self.ownerCloudId = ownerCloudId
        self.epoch = epoch
        self.key = key
        self.groupName = groupName
        self.ownerName = ownerName
    }

    /// Nil when the link is not a Drive group invite.
    init?(url: URL) {
        guard let fragment = url.fragment,
              let prefix = [Self.prefix, Self.slotPrefix].first(where: fragment.hasPrefix),
              url.scheme == "nituva" || url.host?.hasSuffix("nituva.com") == true,
              let json = Data(base64URL: String(fragment.dropFirst(prefix.count))),
              let payload = try? JSONDecoder().decode(Payload.self, from: json),
              let key = Data(base64URL: payload.k), key.count == 32,
              !payload.g.isEmpty, !payload.f.isEmpty, !payload.o.isEmpty,
              (prefix == Self.slotPrefix) == (DriveSlotPlace(text: payload.f) != nil) else { return nil }
        self.init(groupId: payload.g, folderId: payload.f, ownerCloudId: payload.o, epoch: payload.e, key: key,
                  groupName: payload.n, ownerName: payload.on)
    }
}
