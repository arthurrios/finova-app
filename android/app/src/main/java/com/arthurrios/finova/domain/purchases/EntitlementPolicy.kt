package com.arthurrios.finova.domain.purchases

import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId

/**
 * Subscriptions (2.0): the rules for what each tier may do, kept pure (no Play Billing, no
 * Firebase) so the tests can pin every gate down. [com.arthurrios.finova.data.purchases.Entitlements]
 * feeds it the live inputs. Mirrors iOS `EntitlementPolicy.swift`. See docs/subscription-plan.md.
 */
enum class PlanTier(private val rank: Int) {
    FREE(0),
    PLUS(1),
    /** Family through someone else (iOS Family Sharing; never on Play). Plus features, never owns a group. */
    FAMILY_MEMBER(2),
    /** Bought Family on this account: the only tier that owns a group. */
    FAMILY_OWNER(3);

    val hasPlusFeatures: Boolean get() = this != FREE

    companion object {
        fun best(a: PlanTier, b: PlanTier): PlanTier = if (a.rank >= b.rank) a else b
    }
}

/** Things a paywall can stand in front of. [source] is the analytics source. */
enum class PaidFeature(val source: String) {
    EXTRA_WALLET("wallet"),
    PDF_IMPORT("pdf"),
    CUSTOM_CATEGORY("categories"),
    ALL_CURRENCY_BUDGETS("budgets"),
    CLOUD_SYNC("sync"),
    FAMILY_GROUP("family"),
    NO_ADS("ads"),
    SETTINGS("settings"),
}

/**
 * What Free may make of the Plus features. All 0: extra wallets, own categories and PDF import are
 * Plus only (Arthur, 2026-12-15); Free stays like 1.7, with ads. Nothing changes these at run time
 * (the old `free_*` Remote Config keys are not read). Data made while on Plus stays usable.
 */
data class FreeLimits(
    val extraWallets: Int = 0,
    val customCategories: Int = 0,
    val pdfImportsPerMonth: Int = 0,
)

/** One Play purchase, as the gateway read it. */
data class StorePurchase(
    val products: List<String>,
    /** PURCHASED (not PENDING). Only these give access (Play guide). */
    val purchased: Boolean,
    val acknowledged: Boolean,
    val token: String,
    val originalJson: String = "",
    val signature: String = "",
)

/** The last tier the store gave. [expiresAtMillis] null = no end (lifetime). */
data class CachedTier(val tier: PlanTier, val expiresAtMillis: Long?)

/**
 * THE code switch for Family on Android. On since 2026-12-26 (Arthur): Android groups live in Google
 * Drive, a Family gift owns a group, and the paywall has a Family choice. Selling it also needs Remote
 * Config `family_offer_enabled` (shared with iOS). Off: no Family on the paywall whatever Remote
 * Config says, and a Family gift gives Plus.
 */
object AndroidPlans {
    const val FAMILY_OFFERED = true
}

object PlayProducts {
    const val PLUS = "nituva_plus"
    const val PLUS_LIFETIME = "nituva_plus_lifetime"
    const val FAMILY = "nituva_family"
    const val BASE_MONTHLY = "monthly"
    const val BASE_YEARLY = "yearly"

    const val PRIVACY_URL = "https://nituva.com/privacy"
    const val TERMS_URL = "https://play.google.com/about/play-terms/"
    /** Play's page of the subscription [tier] comes from. */
    fun manageUrl(packageName: String, tier: PlanTier? = PlanTier.PLUS) =
        "https://play.google.com/store/account/subscriptions?sku=${if (tier == PlanTier.FAMILY_OWNER) FAMILY else PLUS}&package=$packageName"
}

object EntitlementPolicy {
    const val CACHE_GRACE_DAYS = 3
    private const val DAY = 24L * 60 * 60 * 1000

    /** Play gives no end date to the app: a subscription seen now is trusted this long offline. */
    const val PLAY_SUBSCRIPTION_HORIZON_DAYS = 3

    // ---- Store → tier ----------------------------------------------------------------------------

    fun tier(forProduct: String): PlanTier? = when (forProduct) {
        PlayProducts.FAMILY -> PlanTier.FAMILY_OWNER // Play never shares: whoever has it bought it.
        PlayProducts.PLUS, PlayProducts.PLUS_LIFETIME -> PlanTier.PLUS
        else -> null
    }

    /** The best tier the purchases give. [verified] says if a purchase's signature checks out. */
    fun tier(purchases: List<StorePurchase>, nowMillis: Long, verified: (StorePurchase) -> Boolean = { true }): CachedTier {
        var best = PlanTier.FREE
        var forever = false
        for (purchase in purchases) {
            if (!purchase.purchased || !verified(purchase)) continue
            for (product in purchase.products) {
                val tier = tier(product) ?: continue
                best = PlanTier.best(best, tier)
                if (product == PlayProducts.PLUS_LIFETIME) forever = true
            }
        }
        if (best == PlanTier.FREE) return CachedTier(PlanTier.FREE, null)
        return CachedTier(best, if (forever) null else nowMillis + PLAY_SUBSCRIPTION_HORIZON_DAYS * DAY)
    }

    /** Purchases to acknowledge now (Google refunds any left unacknowledged for 3 days). */
    fun toAcknowledge(purchases: List<StorePurchase>, verified: (StorePurchase) -> Boolean = { true }): List<String> =
        purchases.filter { it.purchased && !it.acknowledged && verified(it) && it.products.any { p -> tier(p) != null } }.map { it.token }

    /**
     * The purchase token that buying [productId] must replace, or null for a plain purchase. Family
     * takes the place of a Plus SUBSCRIPTION, so nobody pays for two plans. Lifetime Plus is a one-time
     * product: nothing to replace, it stays and counts again when Family ends. A gift or a Founder
     * has no Play purchase, so there is nothing to replace either.
     */
    fun tokenToReplace(productId: String, purchases: List<StorePurchase>): String? =
        if (productId != PlayProducts.FAMILY) null
        else purchases.firstOrNull { it.purchased && PlayProducts.PLUS in it.products }?.token

    /** The tier when the store has not answered yet: the fresh cache, else FREE. null = nothing known. */
    fun effectiveTier(store: PlanTier?, cache: CachedTier?, nowMillis: Long): PlanTier? {
        if (store != null) return store
        if (cache == null) return null
        if (cache.tier == PlanTier.FREE) return PlanTier.FREE
        val end = cache.expiresAtMillis ?: return cache.tier
        return if (nowMillis < end + CACHE_GRACE_DAYS * DAY) cache.tier else PlanTier.FREE
    }

    // ---- Gates -----------------------------------------------------------------------------------

    data class State(
        /** null = not known yet. */
        val tier: PlanTier? = null,
        val isFounder: Boolean = false,
        /** Remote Config `paywall_enabled`. false = everybody has Plus (purchases broke after release). */
        val paywallEnabled: Boolean = true,
        /** The "plus until" date another device of this login wrote into the sync space (Decision 7). */
        val syncSpacePlusUntilMillis: Long? = null,
        val limits: FreeLimits = FreeLimits(),
        val nowMillis: Long = System.currentTimeMillis(),
        /** true = [tier] comes from the gift list (the gift is higher than what the store gives). */
        val planFromGift: Boolean = false,
    )

    /** Plus features on this device. Unknown counts as yes: never block or show ads before we know. */
    fun hasPlus(s: State): Boolean {
        if (!s.paywallEnabled || s.isFounder) return true
        return s.tier?.hasPlusFeatures ?: true
    }

    fun hidesAds(s: State): Boolean = hasPlus(s)

    /** Ongoing sync. Also on while another device's "plus until" record is valid. Restore is never gated. */
    fun canSync(s: State): Boolean = hasPlus(s) || (s.syncSpacePlusUntilMillis?.let { s.nowMillis < it } ?: false)

    /** Only the buyer of Family or a Family gift (not Founders, not the kill switch). */
    fun canOwnGroup(s: State): Boolean = s.tier == PlanTier.FAMILY_OWNER

    fun canCreateWallet(s: State, existing: Int): Boolean = hasPlus(s) || existing < s.limits.extraWallets
    fun canCreateCategory(s: State, existing: Int): Boolean = hasPlus(s) || existing < s.limits.customCategories
    fun canStartPdfImport(s: State, importsThisMonth: Int): Boolean = hasPlus(s) || importsThisMonth < s.limits.pdfImportsPerMonth
    fun canUseAllCurrencyBudgets(s: State): Boolean = hasPlus(s)

    /**
     * The "plus until" date to write into the sync space. Play subscriptions write their trust horizon;
     * lifetime and Founders write "no end" ([com.arthurrios.finova.domain.sync.SyncPlusRecord.NO_END]).
     */
    @Suppress("UNUSED_PARAMETER")
    fun syncSpacePlusUntilToWrite(tier: PlanTier?, storeExpiryMillis: Long?, isFounder: Boolean, nowMillis: Long): Long? {
        val noEnd = com.arthurrios.finova.domain.sync.SyncPlusRecord.NO_END
        if (tier != null && tier.hasPlusFeatures) return storeExpiryMillis ?: noEnd
        return if (isFounder) noEnd else null
    }

    // ---- Gift list (docs/gift-list.md) -----------------------------------------------------------

    /** Days a gift read from Firestore is still trusted with no new answer (offline). */
    const val GIFT_OFFLINE_DAYS = 14

    /** The tier a remembered gift gives now, or null (none, ended, or not checked for too long). */
    fun giftTier(tier: PlanTier?, untilMillis: Long?, checkedAtMillis: Long, nowMillis: Long): PlanTier? {
        tier ?: return null
        if (untilMillis != null && nowMillis >= untilMillis) return null
        if (nowMillis >= checkedAtMillis + GIFT_OFFLINE_DAYS * DAY) return null
        return tier
    }

    /** The store tier and the gift together: the higher one wins. second = the gift is higher. */
    fun combine(store: PlanTier?, gift: PlanTier?): Pair<PlanTier?, Boolean> {
        gift ?: return store to false
        store ?: return gift to true
        val best = PlanTier.best(store, gift)
        return if (best == gift && gift != store) gift to true else store to false
    }

    // ---- Founders (plan section 4c) --------------------------------------------------------------

    private val SAO_PAULO: ZoneId = ZoneId.of("America/Sao_Paulo")

    /** Surely before 2.0: an account made before it is a Founder whatever Remote Config says, offline too. */
    val KNOWN_FOUNDER_MILLIS: Long = LocalDate.of(2026, 12, 12).atStartOfDay(SAO_PAULO).toInstant().toEpochMilli()

    /** Used when Remote Config `founder_cutoff` has never been fetched. Set the real date on launch day. */
    val FALLBACK_CUTOFF_MILLIS: Long = LocalDate.of(2027, 1, 15).atStartOfDay(SAO_PAULO).toInstant().toEpochMilli()

    data class FounderDecision(val isFounder: Boolean, val permanent: Boolean)

    fun founder(accountCreatedMillis: Long?, uid: String?, founderUids: String, remoteCutoffMillis: Long?): FounderDecision {
        if (!uid.isNullOrEmpty() && founderUids.split(',').any { it.trim() == uid }) return FounderDecision(true, true)
        val created = accountCreatedMillis ?: return FounderDecision(false, false)
        if (created < KNOWN_FOUNDER_MILLIS) return FounderDecision(true, true)
        if (remoteCutoffMillis != null && created < remoteCutoffMillis) return FounderDecision(true, true)
        // Remote Config never answered: the fallback counts for this launch only.
        if (remoteCutoffMillis == null && created < FALLBACK_CUTOFF_MILLIS) return FounderDecision(true, false)
        return FounderDecision(false, false)
    }

    /** "2027-01-15" or a full ISO 8601 instant → millis. null for anything else. */
    fun parseCutoff(text: String): Long? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null
        runCatching { return java.time.Instant.parse(trimmed).toEpochMilli() }
        runCatching { return LocalDate.parse(trimmed).atStartOfDay(SAO_PAULO).toInstant().toEpochMilli() }
        return null
    }

    fun monthKey(nowMillis: Long, zone: ZoneId = ZoneId.systemDefault()): String =
        YearMonth.from(java.time.Instant.ofEpochMilli(nowMillis).atZone(zone)).toString()
}
