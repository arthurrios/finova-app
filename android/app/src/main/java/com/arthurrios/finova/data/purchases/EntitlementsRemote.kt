package com.arthurrios.finova.data.purchases

import com.google.firebase.remoteconfig.FirebaseRemoteConfig

/**
 * Subscriptions (2.0): reads the Remote Config keys for [Entitlements]. Only values Remote Config
 * really sent count (source REMOTE); anything else keeps the in-app default. Same keys as iOS.
 */
object EntitlementsRemote {
    fun read(config: FirebaseRemoteConfig): Entitlements.Remote {
        fun remote(key: String) = config.getValue(key).takeIf { it.source == FirebaseRemoteConfig.VALUE_SOURCE_REMOTE }
        return Entitlements.Remote(
            paywallEnabled = remote(Entitlements.KEY_PAYWALL_ENABLED)?.let { runCatching { it.asBoolean() }.getOrNull() },
            founderCutoff = remote(Entitlements.KEY_FOUNDER_CUTOFF)?.asString(),
            founderUids = remote(Entitlements.KEY_FOUNDER_UIDS)?.asString(),
            familyOfferEnabled = remote(Entitlements.KEY_FAMILY_OFFER)?.let { runCatching { it.asBoolean() }.getOrNull() },
            freeExtraWallets = remote(Entitlements.KEY_FREE_WALLETS)?.let { runCatching { it.asLong().toInt() }.getOrNull() },
            freeCustomCategories = remote(Entitlements.KEY_FREE_CATEGORIES)?.let { runCatching { it.asLong().toInt() }.getOrNull() },
            freePdfImportsPerMonth = remote(Entitlements.KEY_FREE_PDF_IMPORTS)?.let { runCatching { it.asLong().toInt() }.getOrNull() },
        )
    }
}
