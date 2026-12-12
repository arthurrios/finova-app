//
//  EntitlementKeychain.swift
//  Finova
//
//  Subscriptions (2.0): small Keychain store for the Founder flags and the cached tier. The
//  Keychain outlives a reinstall, so a Founder stays a Founder (plan 4c: never flips back).
//

import Foundation
import Security

struct EntitlementKeychain {
    let service: String

    init(service: String = "com.arthurrios.FinanceApp.entitlements") {
        self.service = service
    }

    func data(_ account: String) -> Data? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    func set(_ data: Data?, for account: String) {
        let query = base(account)
        guard let data else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func string(_ account: String) -> String? { data(account).flatMap { String(data: $0, encoding: .utf8) } }
    func set(_ string: String?, for account: String) { set(string?.data(using: .utf8), for: account) }

    private func base(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
