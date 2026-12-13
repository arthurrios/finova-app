//
//  PurchaseProducts.swift
//  Finova
//
//  Subscriptions (2.0): the App Store product ids, in one place. They must match App Store Connect
//  and FinovaTests/Nituva.storekit exactly. One subscription group "Nituva Plus": Family = level 1,
//  Plus = level 2. Lifetime is a non-consumable. Family Sharing: ON for Family only (plan 2b).
//

import Foundation

enum PurchaseProducts {
    static let plusMonthly = "com.arthurrios.FinanceApp.plus.monthly"
    static let plusYearly = "com.arthurrios.FinanceApp.plus.yearly"
    static let plusLifetime = "com.arthurrios.FinanceApp.plus.lifetime"
    static let familyMonthly = "com.arthurrios.FinanceApp.family.monthly"
    static let familyYearly = "com.arthurrios.FinanceApp.family.yearly"

    static let plus: Set<String> = [plusMonthly, plusYearly, plusLifetime]
    static let family: Set<String> = [familyMonthly, familyYearly]
    static let all: [String] = [plusYearly, plusMonthly, plusLifetime, familyYearly, familyMonthly]

    /// Shown under the buy button and in Settings. Terms = Apple's standard EULA.
    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacyURL = URL(string: "https://finova-privacy-policy.vercel.app/")!
    static let manageURL = URL(string: "https://apps.apple.com/account/subscriptions")!
}
