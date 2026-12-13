package com.arthurrios.finova.purchases

import com.arthurrios.finova.data.purchases.PlayBillingGateway
import com.arthurrios.finova.domain.purchases.CachedTier
import com.arthurrios.finova.domain.purchases.EntitlementPolicy
import com.arthurrios.finova.domain.purchases.EntitlementPolicy.FounderDecision
import com.arthurrios.finova.domain.purchases.FreeLimits
import com.arthurrios.finova.domain.purchases.PlanTier
import com.arthurrios.finova.domain.purchases.PlayProducts
import com.arthurrios.finova.domain.purchases.StorePurchase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Subscriptions (2.0): every gate, the store → tier mapping, the cache and the Founder rule. Mirrors iOS EntitlementPolicyTests. */
class EntitlementPolicyTest {
    private val now = 1_800_000_000_000L
    private val day = 24L * 60 * 60 * 1000

    private fun state(tier: PlanTier?, founder: Boolean = false, paywall: Boolean = true, syncUntil: Long? = null) =
        EntitlementPolicy.State(tier, founder, paywall, syncUntil, FreeLimits(), now)

    private fun bought(vararg products: String, purchased: Boolean = true, acknowledged: Boolean = true, token: String = "t") =
        StorePurchase(products.toList(), purchased, acknowledged, token)

    // ---- Store → tier

    @Test fun nothingBoughtIsFree() = assertEquals(CachedTier(PlanTier.FREE, null), EntitlementPolicy.tier(emptyList(), now))

    @Test fun plusSubscriptionIsTrustedForTheHorizon() =
        assertEquals(CachedTier(PlanTier.PLUS, now + 3 * day), EntitlementPolicy.tier(listOf(bought(PlayProducts.PLUS)), now))

    @Test fun lifetimeHasNoEnd() =
        assertEquals(CachedTier(PlanTier.PLUS, null), EntitlementPolicy.tier(listOf(bought(PlayProducts.PLUS_LIFETIME)), now))

    @Test fun familyOwnsAGroup() =
        assertEquals(PlanTier.FAMILY_OWNER, EntitlementPolicy.tier(listOf(bought(PlayProducts.FAMILY), bought(PlayProducts.PLUS)), now).tier)

    @Test fun pendingUnknownAndBadSignatureGiveNothing() {
        val list = listOf(bought(PlayProducts.PLUS, purchased = false), bought("other"), bought(PlayProducts.FAMILY, token = "bad"))
        assertEquals(PlanTier.FREE, EntitlementPolicy.tier(list, now) { it.token != "bad" }.tier)
    }

    @Test fun acknowledgesOnlyNewPurchasedOwnProducts() {
        val list = listOf(
            bought(PlayProducts.PLUS, acknowledged = false, token = "a"),
            bought(PlayProducts.PLUS, acknowledged = true, token = "b"),
            bought(PlayProducts.PLUS, purchased = false, acknowledged = false, token = "c"),
            bought("other", acknowledged = false, token = "d"),
        )
        assertEquals(listOf("a"), EntitlementPolicy.toAcknowledge(list))
    }

    // ---- Cache

    @Test fun cacheIsTrustedUntilExpiryPlusGrace() {
        val cache = CachedTier(PlanTier.PLUS, now)
        assertEquals(PlanTier.PLUS, EntitlementPolicy.effectiveTier(null, cache, now + 3 * day - 1))
        assertEquals(PlanTier.FREE, EntitlementPolicy.effectiveTier(null, cache, now + 3 * day))
        assertEquals(PlanTier.FREE, EntitlementPolicy.effectiveTier(PlanTier.FREE, CachedTier(PlanTier.PLUS, null), now))
        assertNull(EntitlementPolicy.effectiveTier(null, null, now))
    }

    // ---- Gates

    @Test fun freeLimits() {
        val s = state(PlanTier.FREE)
        assertTrue(EntitlementPolicy.canCreateWallet(s, 0)); assertFalse(EntitlementPolicy.canCreateWallet(s, 1))
        assertTrue(EntitlementPolicy.canCreateCategory(s, 4)); assertFalse(EntitlementPolicy.canCreateCategory(s, 5))
        assertTrue(EntitlementPolicy.canStartPdfImport(s, 0)); assertFalse(EntitlementPolicy.canStartPdfImport(s, 1))
        assertFalse(EntitlementPolicy.canUseAllCurrencyBudgets(s))
        assertFalse(EntitlementPolicy.canSync(s))
        assertFalse(EntitlementPolicy.hidesAds(s))
        assertFalse(EntitlementPolicy.canOwnGroup(s))
    }

    @Test fun paidTiersOpenEverythingOnlyOwnerOwns() {
        for (tier in listOf(PlanTier.PLUS, PlanTier.FAMILY_MEMBER, PlanTier.FAMILY_OWNER)) {
            val s = state(tier)
            assertTrue(EntitlementPolicy.canCreateWallet(s, 50))
            assertTrue(EntitlementPolicy.canCreateCategory(s, 99))
            assertTrue(EntitlementPolicy.canStartPdfImport(s, 40))
            assertTrue(EntitlementPolicy.canUseAllCurrencyBudgets(s))
            assertTrue(EntitlementPolicy.canSync(s))
            assertTrue(EntitlementPolicy.hidesAds(s))
            assertEquals(tier == PlanTier.FAMILY_OWNER, EntitlementPolicy.canOwnGroup(s))
        }
    }

    @Test fun founderHasPlusNotFamily() {
        val s = state(PlanTier.FREE, founder = true)
        assertTrue(EntitlementPolicy.hasPlus(s)); assertTrue(EntitlementPolicy.canSync(s)); assertFalse(EntitlementPolicy.canOwnGroup(s))
    }

    @Test fun unknownHidesAdsBlocksNothing() {
        val s = state(null)
        assertTrue(EntitlementPolicy.hidesAds(s)); assertTrue(EntitlementPolicy.canCreateWallet(s, 9)); assertFalse(EntitlementPolicy.canOwnGroup(s))
    }

    @Test fun killSwitchGivesPlusToAll() = assertTrue(EntitlementPolicy.hasPlus(state(PlanTier.FREE, paywall = false)))

    @Test fun syncSpaceRecordOpensSyncOnlyWhileValid() {
        assertTrue(EntitlementPolicy.canSync(state(PlanTier.FREE, syncUntil = now + 1)))
        assertFalse(EntitlementPolicy.canSync(state(PlanTier.FREE, syncUntil = now)))
        assertFalse(EntitlementPolicy.hidesAds(state(PlanTier.FREE, syncUntil = now + day)))
    }

    @Test fun syncSpaceDateToWrite() {
        assertEquals(now + 10, EntitlementPolicy.syncSpacePlusUntilToWrite(PlanTier.PLUS, now + 10, false, now))
        assertEquals("Founder: no end", com.arthurrios.finova.domain.sync.SyncPlusRecord.NO_END, EntitlementPolicy.syncSpacePlusUntilToWrite(PlanTier.FREE, null, true, now))
        assertEquals("lifetime: no end", com.arthurrios.finova.domain.sync.SyncPlusRecord.NO_END, EntitlementPolicy.syncSpacePlusUntilToWrite(PlanTier.PLUS, null, false, now))
        assertNull(EntitlementPolicy.syncSpacePlusUntilToWrite(PlanTier.FREE, null, false, now))
        assertNull(EntitlementPolicy.syncSpacePlusUntilToWrite(null, null, false, now))
    }

    // ---- Founders

    private val before = EntitlementPolicy.KNOWN_FOUNDER_MILLIS - 60_000
    private val between = EntitlementPolicy.KNOWN_FOUNDER_MILLIS + 10 * day
    private val after = EntitlementPolicy.FALLBACK_CUTOFF_MILLIS + 60_000

    @Test fun oldAccountIsFounderForGoodOffline() =
        assertEquals(FounderDecision(true, true), EntitlementPolicy.founder(before, "u1", "", null))

    @Test fun remoteCutoffDecides() {
        val cutoff = between + 60_000
        assertEquals(FounderDecision(true, true), EntitlementPolicy.founder(between, "u1", "", cutoff))
        assertEquals(FounderDecision(false, false), EntitlementPolicy.founder(cutoff, "u1", "", cutoff))
    }

    @Test fun fallbackCutoffIsNeverStored() {
        assertEquals(FounderDecision(true, false), EntitlementPolicy.founder(between, "u1", "", null))
        assertFalse(EntitlementPolicy.founder(after, "u1", "", null).isFounder)
    }

    @Test fun manualList() {
        assertTrue(EntitlementPolicy.founder(after, "u2", "u1, u2", null).permanent)
        assertFalse(EntitlementPolicy.founder(null, "u3", "u1", null).isFounder)
    }

    @Test fun parseCutoff() {
        assertNotNull(EntitlementPolicy.parseCutoff("2027-01-15"))
        assertNotNull(EntitlementPolicy.parseCutoff("2027-01-15T03:00:00Z"))
        assertNull(EntitlementPolicy.parseCutoff(""))
        assertNull(EntitlementPolicy.parseCutoff("soon"))
    }

    @Test fun trialPeriods() {
        assertEquals(7, PlayBillingGateway.days("P7D"))
        assertEquals(7, PlayBillingGateway.days("P1W"))
        assertEquals(30, PlayBillingGateway.days("P1M"))
        assertNull(PlayBillingGateway.days("bad"))
    }
}
