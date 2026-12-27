package com.arthurrios.finova.data.purchases

import com.arthurrios.finova.domain.purchases.CachedTier
import com.arthurrios.finova.domain.purchases.EntitlementPolicy
import com.arthurrios.finova.domain.purchases.FreeLimits
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.domain.purchases.PlanTier
import com.arthurrios.finova.domain.purchases.StorePurchase
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * Subscriptions (2.0): the ONE place every screen asks "may the user do this?". Joins Play Billing,
 * the gift list, the Founder rule, Remote Config and the sync-space "plus until" date, and hands them to
 * [EntitlementPolicy]. Mirrors iOS `Entitlements.swift`.
 *
 * Gates: [hasPlus], [hidesAds], [canSync], [canOwnGroup], [canUseAllCurrencyBudgets],
 * [canCreateWallet], [canCreateCategory], [canStartPdfImport]. To gate and show the paywall in one
 * step: [requirePlus]. The app root shows the paywall when [paywallRequest] is set.
 */
class Entitlements(
    private val gateway: BillingGateway,
    private val store: KeyValueStore,
    private val currentUid: () -> String?,
    /** Firebase `metadata.creationTimestamp` of the signed-in account (cached by Firebase, works offline). */
    private val accountCreatedMillis: () -> Long?,
    /** Play Console license key (base64). Blank = no signature check (debug builds, tests). */
    private val licenseKey: String = "",
    private val clock: () -> Long = System::currentTimeMillis,
    private val log: (String) -> Unit = {},
    /** When the app was first installed (`firstInstallTime`). Used only while no creation date is known. */
    private val installMillis: () -> Long? = { null },
    /** Asks Firebase for the account again (to get its creation date), then calls back. */
    private val reloadAccount: (onDone: () -> Unit) -> Unit = {},
    /** [AndroidPlans.FAMILY_OFFERED]; a parameter only so tests can turn it off. */
    private val familyOffered: Boolean = com.arthurrios.finova.domain.purchases.AndroidPlans.FAMILY_OFFERED,
    /** Reads the signed-in person's gift doc ([GiftList.fetch]). null = nobody signed in to ask for. */
    private val fetchGift: suspend () -> GiftFetchResult? = { null },
) {
    /** The uid already reloaded once for a missing creation date. Set before the first state. */
    private var reloadedForFounder: String? = null

    /** Values Remote Config sends. A field left null keeps the in-app default. */
    data class Remote(
        val paywallEnabled: Boolean? = null,
        val founderCutoff: String? = null,
        val founderUids: String? = null,
        val familyOfferEnabled: Boolean? = null,
    )

    private var storeTier: CachedTier? = null
    private var cache: CachedTier? = store.getString(KEY_CACHE)?.let(::decodeCache)
    private var remote = Remote()

    private val _state = MutableStateFlow(computeState())
    val state: StateFlow<EntitlementPolicy.State> = _state.asStateFlow()

    private val _paywallRequest = MutableStateFlow<PaidFeature?>(null)
    /** The paywall the app root should show now, or null. */
    val paywallRequest: StateFlow<PaidFeature?> = _paywallRequest.asStateFlow()

    // ---- Gates -----------------------------------------------------------------------------------

    private fun now() = _state.value.copy(nowMillis = clock())

    val tier: PlanTier? get() = _state.value.tier
    val isFounder: Boolean get() = _state.value.isFounder
    /** The plan comes from the gift list (shown as "Gift" in Settings). */
    val planFromGift: Boolean get() = _state.value.planFromGift
    val hasPlus: Boolean get() = EntitlementPolicy.hasPlus(now())
    val hidesAds: Boolean get() = EntitlementPolicy.hidesAds(now())
    /** The sync hook: ongoing cloud sync may run. Restoring an old cloud copy is never gated. */
    val canSync: Boolean get() = EntitlementPolicy.canSync(now())
    /** The family hook: this account bought Family (or has it as a gift) and may own a group. */
    val canOwnGroup: Boolean get() = EntitlementPolicy.canOwnGroup(now())
    val canUseAllCurrencyBudgets: Boolean get() = EntitlementPolicy.canUseAllCurrencyBudgets(now())
    val freeLimits: FreeLimits get() = _state.value.limits
    /** Family on the paywall. Needs the code switch ([AndroidPlans.FAMILY_OFFERED]) AND Remote Config `family_offer_enabled`. */
    val showsFamilyOffer: Boolean get() = familyOffered && (remote.familyOfferEnabled ?: false)

    fun canCreateWallet(existing: Int) = EntitlementPolicy.canCreateWallet(now(), existing)
    fun canCreateCategory(existing: Int) = EntitlementPolicy.canCreateCategory(now(), existing)
    fun canStartPdfImport() = EntitlementPolicy.canStartPdfImport(now(), pdfImportsThisMonth)

    /** Asks the app root for the paywall when [allowed] is false. Returns true when the caller may go on. */
    fun requirePlus(feature: PaidFeature, allowed: Boolean = hasPlus): Boolean {
        if (allowed) return true
        showPaywall(feature)
        return false
    }

    /**
     * Asks the app root for the paywall. false = not shown: Family is not on sale now
     * ([showsFamilyOffer]), and buying Plus would not let anyone own a group. The caller must then
     * tell the user, so a button is never dead.
     */
    fun showPaywall(feature: PaidFeature): Boolean {
        if (feature == PaidFeature.FAMILY_GROUP && !showsFamilyOffer) return false
        log("paywall_shown source=${feature.source}")
        _paywallRequest.value = feature
        return true
    }

    fun paywallClosed() { _paywallRequest.value = null }

    // ---- PDF import count (free: N per calendar month, per login) ---------------------------------

    val pdfImportsThisMonth: Int get() = store.getInt(pdfKey(), 0)

    /** Call once an import was applied (not on undo; undo never gives the import back). */
    fun recordPdfImport() = store.putInt(pdfKey(), pdfImportsThisMonth + 1)

    private fun pdfKey() = "pdfImports.${currentUid() ?: "none"}.${EntitlementPolicy.monthKey(clock())}"

    // ---- Sync space "plus until" (Decision 7) ----------------------------------------------------

    /** What this device should write into the login's sync space. null = nothing to write. */
    val syncSpacePlusUntilToWrite: Long?
        get() {
            val s = _state.value
            // The store tier only: a gift is never written, so removing it reaches every device.
            val paid = EntitlementPolicy.effectiveTier(storeTier?.tier, cache, clock())
            return EntitlementPolicy.syncSpacePlusUntilToWrite(
                tier = if (s.paywallEnabled) paid else null,
                storeExpiryMillis = (storeTier ?: cache)?.expiresAtMillis,
                isFounder = s.isFounder,
                nowMillis = clock(),
            )
        }

    /** The sync engine calls this with the latest valid "plus until" read from the sync space, or null. */
    fun applySyncSpacePlusUntil(millis: Long?) {
        val key = "syncSpaceUntil.${currentUid() ?: "none"}"
        if (millis == null) store.remove(key) else store.putLong(key, millis)
        publish()
    }

    // ---- Store -----------------------------------------------------------------------------------

    /** Reads the purchases, acknowledges new ones, updates the tier. Call at start and in onResume. */
    suspend fun refreshStore() {
        val purchases = gateway.queryPurchases() ?: return // no answer: keep the cache
        val verified: (StorePurchase) -> Boolean = { PurchaseSignature.verify(licenseKey, it.originalJson, it.signature) }
        for (token in EntitlementPolicy.toAcknowledge(purchases, verified)) gateway.acknowledge(token)
        val tier = EntitlementPolicy.tier(purchases, clock(), verified)
        storeTier = tier
        cache = tier
        store.putString(KEY_CACHE, encodeCache(tier))
        publish()
    }

    // ---- Gift list (docs/gift-list.md) -----------------------------------------------------------

    private fun storedGift(uid: String?): Gift? = uid?.let { store.getString(KEY_GIFT_PREFIX + it) }?.let(GiftList::decode)

    /**
     * Reads the gift doc again. Call at start, after sign-in and in onResume. A missing doc removes
     * the gift at once; no answer keeps the remembered one ([EntitlementPolicy.GIFT_OFFLINE_DAYS]).
     */
    suspend fun refreshGift() {
        val uid = currentUid() ?: return
        val result = fetchGift() ?: return
        if (currentUid() != uid) return // the login changed while the request ran
        when (result) {
            is GiftFetchResult.Found -> store.putString(KEY_GIFT_PREFIX + uid, GiftList.encode(result.gift))
            GiftFetchResult.None -> store.remove(KEY_GIFT_PREFIX + uid)
            GiftFetchResult.Failed -> return
        }
        publish()
    }

    // ---- Remote Config + Founders ----------------------------------------------------------------

    fun applyRemote(values: Remote) {
        remote = values
        publish()
    }

    /** Call after sign-in / sign-out, so the Founder flag and the sync record follow the account. */
    fun accountChanged() = publish()

    private fun founderNow(): Boolean {
        val uid = currentUid() ?: return false
        val stored = store.getString(KEY_FOUNDERS).orEmpty().split(',').filter { it.isNotEmpty() }.toMutableSet()
        if (uid in stored) return true
        // Firebase can give the user before its creation date: remember the date once seen.
        val createdKey = KEY_CREATED_PREFIX + uid
        val fresh = accountCreatedMillis()
        if (fresh != null && store.getLong(createdKey) != fresh) store.putLong(createdKey, fresh)
        val created = fresh ?: store.getLong(createdKey)
        val cutoff = remote.founderCutoff?.let(EntitlementPolicy::parseCutoff)
        var decision = EntitlementPolicy.founder(created, uid, remote.founderUids.orEmpty(), cutoff)
        if (created == null) {
            // An install from before 2.0 counts for this launch only (never stored) while the date loads.
            val install = installMillis()
            if (!decision.isFounder && install != null && EntitlementPolicy.founder(install, null, "", cutoff).isFounder) {
                decision = EntitlementPolicy.FounderDecision(isFounder = true, permanent = false)
            }
            if (reloadedForFounder != uid) {
                reloadedForFounder = uid
                reloadAccount { publish() }
            }
        }
        if (decision.permanent) {
            stored += uid
            store.putString(KEY_FOUNDERS, stored.sorted().joinToString(","))
        }
        return decision.isFounder
    }

    private fun computeState(): EntitlementPolicy.State {
        val r = remote
        val uid = currentUid()
        val now = clock()
        val gift = storedGift(uid)
        val giftTier = gift?.let { EntitlementPolicy.giftTier(it.tier, it.untilMillis, it.checkedAtMillis, now) }
        val (tier, fromGift) = EntitlementPolicy.combine(EntitlementPolicy.effectiveTier(storeTier?.tier, cache, now), giftTier)
        return EntitlementPolicy.State(
            tier = tier,
            planFromGift = fromGift,
            isFounder = founderNow(),
            paywallEnabled = r.paywallEnabled ?: true,
            syncSpacePlusUntilMillis = store.getLong("syncSpaceUntil.${uid ?: "none"}"),
            limits = FreeLimits(),
            nowMillis = clock(),
        )
    }

    private fun publish() = _state.update { computeState() }

    private fun encodeCache(c: CachedTier) = "${c.tier.name}|${c.expiresAtMillis ?: ""}"

    private fun decodeCache(text: String): CachedTier? {
        val parts = text.split('|')
        val tier = runCatching { PlanTier.valueOf(parts[0]) }.getOrNull() ?: return null
        return CachedTier(tier, parts.getOrNull(1)?.toLongOrNull())
    }

    companion object {
        const val TAG = "Entitlements"
        private const val KEY_CACHE = "tier.cache"
        private const val KEY_FOUNDERS = "founder.uids"
        private const val KEY_CREATED_PREFIX = "founder.created."
        private const val KEY_GIFT_PREFIX = "gift."

        // Remote Config keys (same names on iOS).
        const val KEY_PAYWALL_ENABLED = "paywall_enabled"
        const val KEY_FOUNDER_CUTOFF = "founder_cutoff"
        const val KEY_FOUNDER_UIDS = "founder_uids"
        const val KEY_FAMILY_OFFER = "family_offer_enabled"
    }
}

/** Small key-value store, so [Entitlements] runs in JVM tests. The app uses app-private prefs. */
interface KeyValueStore {
    fun getString(key: String): String?
    fun putString(key: String, value: String)
    fun getInt(key: String, default: Int): Int
    fun putInt(key: String, value: Int)
    fun getLong(key: String): Long?
    fun putLong(key: String, value: Long)
    fun remove(key: String)
}

class SharedPrefsStore(private val prefs: android.content.SharedPreferences) : KeyValueStore {
    override fun getString(key: String) = prefs.getString(key, null)
    override fun putString(key: String, value: String) = prefs.edit().putString(key, value).apply()
    override fun getInt(key: String, default: Int) = prefs.getInt(key, default)
    override fun putInt(key: String, value: Int) = prefs.edit().putInt(key, value).apply()
    override fun getLong(key: String) = if (prefs.contains(key)) prefs.getLong(key, 0) else null
    override fun putLong(key: String, value: Long) = prefs.edit().putLong(key, value).apply()
    override fun remove(key: String) = prefs.edit().remove(key).apply()
}

/** Checks a Play purchase signature with the app's public key. Weak (the key is in the app), stops casual fakes. */
object PurchaseSignature {
    fun verify(base64Key: String, json: String, signature: String): Boolean {
        if (base64Key.isBlank()) return true
        if (json.isEmpty() || signature.isEmpty()) return false
        return runCatching {
            val decoder = java.util.Base64.getDecoder()
            val key = java.security.KeyFactory.getInstance("RSA")
                .generatePublic(java.security.spec.X509EncodedKeySpec(decoder.decode(base64Key)))
            val verifier = java.security.Signature.getInstance("SHA1withRSA")
            verifier.initVerify(key)
            verifier.update(json.toByteArray())
            verifier.verify(decoder.decode(signature))
        }.getOrDefault(false)
    }
}
