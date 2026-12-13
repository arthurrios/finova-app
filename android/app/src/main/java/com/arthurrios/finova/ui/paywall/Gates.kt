package com.arthurrios.finova.ui.paywall

import android.content.Context
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.purchases.PaidFeature

/**
 * Subscriptions (2.0): the custom-category gate with the count read from the catalog (built-in
 * categories never count). Shows the paywall and returns false when the free number is used up.
 */
fun newCategoryAllowed(context: Context): Boolean {
    val own = CategoryCatalog.all.count { !it.isBuiltIn }
    val entitlements = context.appContainer.entitlements
    return entitlements.requirePlus(PaidFeature.CUSTOM_CATEGORY, entitlements.canCreateCategory(own))
}
