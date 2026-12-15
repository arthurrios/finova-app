package com.arthurrios.finova.purchases

import com.arthurrios.finova.data.purchases.BillingGateway
import com.arthurrios.finova.data.purchases.Entitlements
import com.arthurrios.finova.data.purchases.KeyValueStore
import com.arthurrios.finova.domain.purchases.EntitlementPolicy
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.domain.purchases.PlanTier
import com.arthurrios.finova.domain.purchases.PlayProducts
import com.arthurrios.finova.domain.purchases.StorePurchase
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Subscriptions (2.0): [Entitlements] with a fake Play gateway and an in-memory store. No real purchases. */
class EntitlementsTest {
    private class FakeGateway(var purchases: List<StorePurchase>? = emptyList()) : BillingGateway {
        val acknowledged = mutableListOf<String>()
        override suspend fun queryPurchases() = purchases
        override suspend fun acknowledge(token: String): Boolean { acknowledged += token; return true }
    }

    private class MapStore : KeyValueStore {
        val map = mutableMapOf<String, Any>()
        override fun getString(key: String) = map[key] as String?
        override fun putString(key: String, value: String) { map[key] = value }
        override fun getInt(key: String, default: Int) = map[key] as Int? ?: default
        override fun putInt(key: String, value: Int) { map[key] = value }
        override fun getLong(key: String) = map[key] as Long?
        override fun putLong(key: String, value: Long) { map[key] = value }
        override fun remove(key: String) { map.remove(key) }
    }

    private val day = 24L * 60 * 60 * 1000
    private var now = EntitlementPolicy.FALLBACK_CUTOFF_MILLIS + 100 * day
    private val newAccount = EntitlementPolicy.FALLBACK_CUTOFF_MILLIS + day

    private fun make(gateway: BillingGateway = FakeGateway(), store: KeyValueStore = MapStore(), created: Long? = newAccount, uid: String? = "u1") =
        Entitlements(gateway, store, { uid }, { created }, clock = { now })

    @Test fun unknownUntilTheStoreAnswersThenFree() = runBlocking {
        val e = make()
        assertNull(e.tier)
        assertTrue(e.hidesAds) // never an ad before we know
        e.refreshStore()
        assertEquals(PlanTier.FREE, e.tier)
        assertFalse(e.hidesAds)
        assertFalse(e.canSync)
    }

    @Test fun purchaseGivesPlusAndIsAcknowledged() = runBlocking {
        val gateway = FakeGateway(listOf(StorePurchase(listOf(PlayProducts.PLUS), purchased = true, acknowledged = false, token = "tok")))
        val e = make(gateway)
        e.refreshStore()
        assertEquals(PlanTier.PLUS, e.tier)
        assertTrue(e.canSync)
        assertEquals(listOf("tok"), gateway.acknowledged)
    }

    @Test fun cacheSurvivesARestartWhilePlayIsAway() = runBlocking {
        val store = MapStore()
        make(FakeGateway(listOf(StorePurchase(listOf(PlayProducts.PLUS), true, true, "t"))), store).refreshStore()
        val offline = make(FakeGateway(null), store)
        offline.refreshStore() // Play not reachable: keeps the cache
        assertEquals(PlanTier.PLUS, offline.tier)
        now += 7 * day // horizon (3) + grace (3) passed
        assertEquals(PlanTier.FREE, make(FakeGateway(null), store).tier)
    }

    @Test fun freeLimitsAndPaywallRequest() {
        val e = make()
        runBlocking { e.refreshStore() }
        assertFalse(e.canCreateWallet(0))
        assertFalse(e.canCreateCategory(0))
        assertFalse(e.canStartPdfImport())
        assertFalse(e.requirePlus(PaidFeature.EXTRA_WALLET, e.canCreateWallet(0)))
        assertEquals(PaidFeature.EXTRA_WALLET, e.paywallRequest.value)
        e.paywallClosed()
        assertNull(e.paywallRequest.value)
    }

    @Test fun aRemoteFreeCountStillWorksAndPdfImportCountsPerMonth() {
        // The knob stays: Remote Config may open a small free count later. Nothing sets it today.
        val e = make()
        runBlocking { e.refreshStore() }
        assertFalse(e.canStartPdfImport())
        e.applyRemote(Entitlements.Remote(freePdfImportsPerMonth = 1, freeExtraWallets = 1))
        assertTrue(e.canCreateWallet(0)); assertFalse(e.canCreateWallet(1))
        assertTrue(e.canStartPdfImport())
        e.recordPdfImport()
        assertFalse(e.canStartPdfImport())
        now += 40 * day
        assertTrue(e.canStartPdfImport())
    }

    @Test fun founderIsStoredForGood() {
        val store = MapStore()
        val old = make(store = store, created = EntitlementPolicy.KNOWN_FOUNDER_MILLIS - day)
        assertTrue(old.isFounder)
        assertTrue(old.hasPlus)
        // Same login later, even if the account date were unreadable: still a Founder.
        assertTrue(make(store = store, created = null).isFounder)
        // Another login on the same phone is not.
        assertFalse(make(store = store, created = null, uid = "u2").isFounder)
    }

    // ---- Migrated 1.7 Founders (coordinator 2026-12-15: a Founder resolved to Free) ----

    private val install17 = EntitlementPolicy.KNOWN_FOUNDER_MILLIS - 90 * day

    @Test fun creationDateArrivesLateOnAFirstLaunchFromA17Install() {
        val store = MapStore()
        var created: Long? = null
        val reloads = mutableListOf<() -> Unit>()
        val e = Entitlements(FakeGateway(), store, { "u1" }, { created }, clock = { now },
            installMillis = { install17 }, reloadAccount = { reloads += it })
        assertTrue("a 1.7 install must not show Free while the date loads", e.isFounder)
        assertEquals("asks Firebase for the date once", 1, reloads.size)
        assertNull("the install date alone is never stored", store.getString("founder.uids"))
        created = install17
        reloads.single().invoke()
        assertTrue(e.isFounder)
        assertEquals("u1", store.getString("founder.uids"))
    }

    @Test fun creationDateMissingOnALaterLaunchUsesTheRememberedDate() {
        // Made after the known date, no Remote Config cutoff: Founder for each launch only, not stored.
        val store = MapStore()
        val lateFounder = EntitlementPolicy.KNOWN_FOUNDER_MILLIS + day
        now = lateFounder + day
        assertTrue(make(store = store, created = lateFounder).isFounder)
        assertNull(store.getString("founder.uids"))
        // Next launch: Firebase has no date yet.
        assertTrue(make(store = store, created = null).isFounder)
    }

    @Test fun storedFounderEntryMissingStillResolvesFromTheAccountDate() {
        val store = MapStore()
        make(store = store, created = install17)
        store.remove("founder.uids")
        assertTrue(make(store = store, created = install17).isFounder)
        assertEquals("u1", store.getString("founder.uids"))
    }

    @Test fun newUserWithNoDateYetIsNotAFounder() {
        val e = Entitlements(FakeGateway(), MapStore(), { "u1" }, { null }, clock = { now },
            installMillis = { newAccount })
        assertFalse(e.isFounder)
    }

    @Test fun remoteCutoffAndKillSwitch() {
        val e = make()
        runBlocking { e.refreshStore() }
        assertFalse(e.isFounder)
        e.applyRemote(Entitlements.Remote(founderCutoff = "2027-12-31"))
        assertTrue(e.isFounder)
        val f = make()
        runBlocking { f.refreshStore() }
        f.applyRemote(Entitlements.Remote(paywallEnabled = false))
        assertTrue(f.hasPlus)
        assertFalse(f.canOwnGroup)
    }

    @Test fun syncSpaceRecordFromTheOtherPlatform() {
        val e = make()
        runBlocking { e.refreshStore() }
        assertNull(e.syncSpacePlusUntilToWrite)
        e.applySyncSpacePlusUntil(now + day)
        assertTrue(e.canSync)
        assertFalse(e.hidesAds)
        e.applySyncSpacePlusUntil(null)
        assertFalse(e.canSync)
    }
}
