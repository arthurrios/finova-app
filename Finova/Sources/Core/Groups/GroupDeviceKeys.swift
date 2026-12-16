//
//  GroupDeviceKeys.swift
//  Finova
//
//  Signed push addresses for family group alerts (Arthur 2026-12-15, before the public 2.0).
//
//  Threat model: a MEMBER with a changed app. Every member holds the group's notice key, so the
//  key alone can not prove who sent an address. The group's owner phones and our notice relay are
//  trusted; the relay only carries sealed boxes.
//
//  What stops the member:
//  - Each phone has its own P-256 signing key per group and login. It never leaves the phone
//    (keychain, this device only, not synced).
//  - The public key is in the member's row (`device_keys`). Only a save the CLOUD stamped with
//    that member's identity, or the owner's, may change it, the same for `push_tokens`
//    (`GroupChangeGuard`, `GroupWire.addressFields`). A phone writes its key while it can write
//    (members join with write rights; View only comes later).
//  - A View only phone can not write: it signs its address and sends it through the relay. The
//    owner's phone writes it only when the signature matches the key already in the row.
//  - A phone with NO key in the row (a View only member's new phone, or one that was View only
//    before this build) is never trusted on first arrival: the owner's phone shows the member's
//    name and a 16-digit code, the member's phone shows its code, and the owner confirms only when
//    both match (`GroupNoticeData.confirmAddress`). The code is long because a member who sees the
//    real phone's code (same room, a screenshot) can make keys until one gives the same code: at
//    16 digits (~53 bits) that takes ~10^16 tries. A waiting phone expires after `maxAge`.
//

import CryptoKit
import Foundation
import Security

/// Where each phone's signing keys live.
protocol GroupDeviceKeyStore: AnyObject {
    /// This phone's key for one group and login, made on first ask. Nil when the store fails.
    func signingKey(groupId: String, account: String) -> P256.Signing.PrivateKey?
}

/// Tests and demo: keys in memory.
final class MemoryGroupDeviceKeys: GroupDeviceKeyStore {
    private var keys: [String: P256.Signing.PrivateKey] = [:]
    private let lock = NSLock()

    func signingKey(groupId: String, account: String) -> P256.Signing.PrivateKey? {
        lock.lock()
        defer { lock.unlock() }
        let id = "\(account)|\(groupId)"
        if let key = keys[id] { return key }
        let key = P256.Signing.PrivateKey()
        keys[id] = key
        return key
    }
}

/// The app: the keychain, this device only (never synced or in a backup to another phone).
final class KeychainGroupDeviceKeys: GroupDeviceKeyStore {
    static let shared = KeychainGroupDeviceKeys()
    private let service = "com.arthurrios.finova.groupdevicekey"
    private let lock = NSLock()

    func signingKey(groupId: String, account: String) -> P256.Signing.PrivateKey? {
        lock.lock()
        defer { lock.unlock() }
        let id = "\(account)|\(groupId)"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: id]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
           let key = try? P256.Signing.PrivateKey(rawRepresentation: data) {
            return key
        }
        let key = P256.Signing.PrivateKey()
        var add = query
        add[kSecValueData as String] = key.rawRepresentation
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
        return key
    }
}

enum GroupDeviceKeys {
    /// An address may be at most this old when the owner's phone checks it. A box sent again
    /// within it is accepted: it carries the real phone's own address, so that does no harm.
    static let maxAge: TimeInterval = 24 * 60 * 60

    static func publicKeyText(_ key: P256.Signing.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64EncodedString()
    }

    private static func message(groupId: String, address: GroupNoticeAddress, time: Int) -> Data {
        Data("nituva-address-v1|\(groupId)|\(address.u)|\(address.d)|\(address.t)|\(time)".utf8)
    }

    /// The address with this phone's public key, the time, and the signature.
    static func signed(_ address: GroupNoticeAddress, groupId: String, key: P256.Signing.PrivateKey,
                       now: Date = Date()) -> GroupNoticeAddress {
        var signed = address
        let time = Int(now.timeIntervalSince1970)
        signed.k = publicKeyText(key)
        signed.ts = time
        signed.s = (try? key.signature(for: message(groupId: groupId, address: address, time: time)))?
            .rawRepresentation.base64EncodedString()
        return signed
    }

    /// True when the address is signed by its own public key `k`, and is not too old or from the future.
    static func verify(_ address: GroupNoticeAddress, groupId: String, now: Date = Date()) -> Bool {
        guard let keyText = address.k, let keyData = Data(base64Encoded: keyText),
              let key = try? P256.Signing.PublicKey(rawRepresentation: keyData),
              let signatureText = address.s, let signatureData = Data(base64Encoded: signatureText),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signatureData),
              let time = address.ts else { return false }
        let age = now.timeIntervalSince1970 - TimeInterval(time)
        guard age <= maxAge, age >= -10 * 60 else { return false }
        return key.isValidSignature(signature, for: message(groupId: groupId, address: address, time: time))
    }

    static let codeDigits = 16

    /// The 16-digit code both phones show before the owner trusts a new phone ("1234 5678 9012 3456").
    static func confirmCode(groupId: String, uid: String, device: String, publicKey: String) -> String {
        let digest = SHA256.hash(data: Data("nituva-code-v2|\(groupId)|\(uid)|\(device)|\(publicKey)".utf8))
        // 64 bits mod 10^16: the bias is under 0.1 %, far too small to help a key search.
        let number = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 10_000_000_000_000_000
        let text = String(format: "%016llu", number)
        return stride(from: 0, to: codeDigits, by: 4).map { start -> String in
            let from = text.index(text.startIndex, offsetBy: start)
            return String(text[from..<text.index(from, offsetBy: 4)])
        }.joined(separator: " ")
    }
}
