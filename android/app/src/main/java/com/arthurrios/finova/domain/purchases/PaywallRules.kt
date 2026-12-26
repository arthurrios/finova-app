package com.arthurrios.finova.domain.purchases

/** The two pages of the paywall (iOS `PaywallViewController.Plan`). */
enum class PaywallPlan { PLUS, FAMILY }

/** What the paywall shows for each kind of buyer, kept pure for the tests. */
object PaywallRules {
    /** The page it opens on: Family from Create group, else Plus. */
    fun startPlan(feature: PaidFeature, familyOffer: Boolean): PaywallPlan =
        if (feature == PaidFeature.FAMILY_GROUP && familyOffer) PaywallPlan.FAMILY else PaywallPlan.PLUS

    /**
     * The user already has what [plan] sells, so it shows no prices. Plus, lifetime Plus and Founders
     * can still buy Family; a Family owner has both.
     */
    fun alreadyHas(plan: PaywallPlan, tier: PlanTier?, isFounder: Boolean): Boolean = when (plan) {
        PaywallPlan.FAMILY -> tier == PlanTier.FAMILY_OWNER
        PaywallPlan.PLUS -> isFounder || tier?.hasPlusFeatures == true
    }

    /**
     * A purchase went through, so the paywall closes. [start] is the first tier known while it was
     * open: Family closes only for a new Family owner, Plus only for someone who had no plan.
     */
    fun bought(plan: PaywallPlan, start: PlanTier?, now: PlanTier?): Boolean {
        if (start == null || now == null || now == start) return false
        return when (plan) {
            PaywallPlan.FAMILY -> now == PlanTier.FAMILY_OWNER
            PaywallPlan.PLUS -> !start.hasPlusFeatures && now.hasPlusFeatures
        }
    }
}
