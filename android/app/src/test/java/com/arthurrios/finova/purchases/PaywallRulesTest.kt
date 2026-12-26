package com.arthurrios.finova.purchases

import com.android.billingclient.api.BillingFlowParams.SubscriptionUpdateParams.ReplacementMode
import com.arthurrios.finova.data.purchases.PlayBillingGateway
import com.arthurrios.finova.domain.purchases.EntitlementPolicy
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.domain.purchases.PaywallPlan
import com.arthurrios.finova.domain.purchases.PaywallRules
import com.arthurrios.finova.domain.purchases.PlanTier
import com.arthurrios.finova.domain.purchases.PlayProducts
import com.arthurrios.finova.domain.purchases.StorePurchase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Family choice on the paywall, one case per kind of buyer. */
class PaywallRulesTest {
    private fun owned(product: String, token: String = product, purchased: Boolean = true) =
        StorePurchase(listOf(product), purchased = purchased, acknowledged = true, token = token)

    @Test fun opensOnFamilyOnlyFromCreateGroupWhileOnSale() {
        assertEquals(PaywallPlan.FAMILY, PaywallRules.startPlan(PaidFeature.FAMILY_GROUP, familyOffer = true))
        assertEquals(PaywallPlan.PLUS, PaywallRules.startPlan(PaidFeature.FAMILY_GROUP, familyOffer = false))
        assertEquals(PaywallPlan.PLUS, PaywallRules.startPlan(PaidFeature.SETTINGS, familyOffer = true))
    }

    @Test fun freeUserSeesPricesOnBothPages() {
        for (plan in PaywallPlan.entries) assertFalse(PaywallRules.alreadyHas(plan, PlanTier.FREE, isFounder = false))
        assertNull(EntitlementPolicy.tokenToReplace(PlayProducts.FAMILY, emptyList()))
    }

    @Test fun plusSubscriberCanBuyFamilyAndPlusIsReplaced() {
        assertTrue(PaywallRules.alreadyHas(PaywallPlan.PLUS, PlanTier.PLUS, isFounder = false))
        assertFalse(PaywallRules.alreadyHas(PaywallPlan.FAMILY, PlanTier.PLUS, isFounder = false))
        assertEquals("tok", EntitlementPolicy.tokenToReplace(PlayProducts.FAMILY, listOf(owned(PlayProducts.PLUS, "tok"))))
        // The one mode with no "price must go up" limit; see PlayBillingGateway.REPLACEMENT_MODE.
        assertEquals(ReplacementMode.CHARGE_FULL_PRICE, PlayBillingGateway.REPLACEMENT_MODE)
    }

    @Test fun lifetimeOwnerBuysFamilyBesideIt() {
        assertFalse(PaywallRules.alreadyHas(PaywallPlan.FAMILY, PlanTier.PLUS, isFounder = false))
        assertNull(EntitlementPolicy.tokenToReplace(PlayProducts.FAMILY, listOf(owned(PlayProducts.PLUS_LIFETIME))))
        // Lifetime AND an old subscription: only the subscription goes.
        assertEquals("sub", EntitlementPolicy.tokenToReplace(
            PlayProducts.FAMILY, listOf(owned(PlayProducts.PLUS_LIFETIME), owned(PlayProducts.PLUS, "sub"))))
    }

    @Test fun founderHasPlusAndCanBuyFamily() {
        assertTrue(PaywallRules.alreadyHas(PaywallPlan.PLUS, PlanTier.FREE, isFounder = true))
        assertFalse(PaywallRules.alreadyHas(PaywallPlan.FAMILY, PlanTier.FREE, isFounder = true))
    }

    @Test fun familyOwnerHasBoth() {
        for (plan in PaywallPlan.entries) assertTrue(PaywallRules.alreadyHas(plan, PlanTier.FAMILY_OWNER, isFounder = false))
    }

    @Test fun nothingElseIsReplaced() {
        assertNull("not paid yet", EntitlementPolicy.tokenToReplace(PlayProducts.FAMILY, listOf(owned(PlayProducts.PLUS, purchased = false))))
        assertNull(EntitlementPolicy.tokenToReplace(PlayProducts.PLUS, listOf(owned(PlayProducts.PLUS))))
        assertNull(EntitlementPolicy.tokenToReplace(PlayProducts.PLUS_LIFETIME, listOf(owned(PlayProducts.PLUS))))
    }

    @Test fun closesOnlyWhenTheBoughtPlanArrives() {
        // Family page: a Plus owner is not "done" until Family is there.
        assertFalse(PaywallRules.bought(PaywallPlan.FAMILY, PlanTier.PLUS, PlanTier.PLUS))
        assertFalse(PaywallRules.bought(PaywallPlan.FAMILY, PlanTier.FREE, PlanTier.PLUS))
        for (start in listOf(PlanTier.FREE, PlanTier.PLUS)) assertTrue(PaywallRules.bought(PaywallPlan.FAMILY, start, PlanTier.FAMILY_OWNER))
        assertTrue(PaywallRules.bought(PaywallPlan.PLUS, PlanTier.FREE, PlanTier.PLUS))
        // The store's first answer is not a purchase.
        assertFalse(PaywallRules.bought(PaywallPlan.PLUS, null, PlanTier.PLUS))
    }

    @Test fun manageOpensTheRightSubscription() {
        assertTrue(PlayProducts.manageUrl("p", PlanTier.FAMILY_OWNER).contains("sku=nituva_family&"))
        assertTrue(PlayProducts.manageUrl("p", PlanTier.PLUS).contains("sku=nituva_plus&"))
    }
}
