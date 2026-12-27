package com.arthurrios.finova.data.purchases

import android.app.Activity
import android.content.Context
import android.util.Log
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import com.arthurrios.finova.domain.purchases.PlayProducts
import com.arthurrios.finova.domain.purchases.StorePurchase
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/** What [Entitlements] needs from the store. The app uses [PlayBillingGateway]; tests use a fake. */
interface BillingGateway {
    /** Every owned purchase (subscriptions and one-time), or null when Play could not be asked. */
    suspend fun queryPurchases(): List<StorePurchase>?
    suspend fun acknowledge(token: String): Boolean
}

/** One choice on the paywall: a base plan (with its trial offer when the user may still get one) or the lifetime product. */
data class PaywallOption(
    val productId: String,
    val basePlanId: String?,
    /** The billed price, as Play formats it ("R$ 79,90"). */
    val price: String,
    /** "P1Y", "P1M", or null for the one-time product. */
    val period: String?,
    val trialDays: Int?,
    /** Null only for the debug screenshot screen's sample options, which never reach Play. */
    internal val details: ProductDetails?,
    internal val offerToken: String?,
)

/**
 * Subscriptions (2.0): Google Play Billing. Products: subscription `nituva_plus` (base plans
 * `monthly`, `yearly` + free-trial offer), subscription `nituva_family` (same base plans), one-time
 * `nituva_plus_lifetime`. Per Google's guide: query purchases when connected and
 * in onResume, grant access only for PURCHASED, acknowledge within 3 days.
 */
class PlayBillingGateway(context: Context) : BillingGateway {
    /** Called when a purchase flow ends with new purchases (or an error). */
    var onPurchasesUpdated: (BillingResult) -> Unit = {}

    private val client: BillingClient = BillingClient.newBuilder(context.applicationContext)
        .setListener { result, _ -> onPurchasesUpdated(result) }
        .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
        .enableAutoServiceReconnection()
        .build()

    private suspend fun connected(): Boolean {
        if (client.isReady) return true
        return suspendCancellableCoroutine { cont ->
            client.startConnection(object : BillingClientStateListener {
                override fun onBillingSetupFinished(result: BillingResult) {
                    if (cont.isActive) cont.resume(result.responseCode == BillingClient.BillingResponseCode.OK)
                }
                override fun onBillingServiceDisconnected() {
                    if (cont.isActive) cont.resume(false)
                }
            })
        }
    }

    override suspend fun queryPurchases(): List<StorePurchase>? {
        if (!connected()) return null
        val subs = query(BillingClient.ProductType.SUBS) ?: return null
        val inApp = query(BillingClient.ProductType.INAPP) ?: return null
        return (subs + inApp).map {
            StorePurchase(
                products = it.products,
                purchased = it.purchaseState == Purchase.PurchaseState.PURCHASED,
                acknowledged = it.isAcknowledged,
                token = it.purchaseToken,
                originalJson = it.originalJson,
                signature = it.signature,
            )
        }
    }

    private suspend fun query(type: String): List<Purchase>? = suspendCancellableCoroutine { cont ->
        client.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(type).build()) { result, purchases ->
            if (!cont.isActive) return@queryPurchasesAsync
            cont.resume(if (result.responseCode == BillingClient.BillingResponseCode.OK) purchases else null)
        }
    }

    override suspend fun acknowledge(token: String): Boolean {
        if (!connected()) return false
        return suspendCancellableCoroutine { cont ->
            client.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(token).build()) { result ->
                if (cont.isActive) cont.resume(result.responseCode == BillingClient.BillingResponseCode.OK)
            }
        }
    }

    /**
     * The paywall choices: Plus yearly, Plus monthly and lifetime, or Family yearly and monthly when
     * [family]. [trial] false leaves the free-trial offers out (a Plus subscriber moving to Family:
     * one trial per person, as on iOS).
     */
    suspend fun options(family: Boolean, trial: Boolean = true): List<PaywallOption> {
        if (!connected()) return emptyList()
        val wanted = if (family) PlayProducts.FAMILY else PlayProducts.PLUS
        val subs = details(listOf(wanted), BillingClient.ProductType.SUBS)
        val inApp = if (family) emptyList() else details(listOf(PlayProducts.PLUS_LIFETIME), BillingClient.ProductType.INAPP)
        val out = mutableListOf<PaywallOption>()
        subs.filter { it.productId == wanted }.forEach { product ->
            for (basePlan in listOf(PlayProducts.BASE_YEARLY, PlayProducts.BASE_MONTHLY)) {
                val offers = product.subscriptionOfferDetails.orEmpty().filter { it.basePlanId == basePlan }
                // Play only lists offers this user may still get, so a trial offer here is a real trial.
                val trialOffer = if (!trial) null else offers.firstOrNull { o -> o.offerId != null && o.pricingPhases.pricingPhaseList.firstOrNull()?.priceAmountMicros == 0L }
                val chosen = trialOffer ?: offers.firstOrNull { it.offerId == null } ?: continue
                val phases = chosen.pricingPhases.pricingPhaseList
                val paid = phases.last()
                out += PaywallOption(
                    productId = product.productId,
                    basePlanId = basePlan,
                    price = paid.formattedPrice,
                    period = paid.billingPeriod,
                    trialDays = trialOffer?.let { days(phases.first().billingPeriod) },
                    details = product,
                    offerToken = chosen.offerToken,
                )
            }
        }
        inApp.forEach { product ->
            val price = product.oneTimePurchaseOfferDetails?.formattedPrice ?: return@forEach
            out += PaywallOption(product.productId, null, price, null, null, product, null)
        }
        return out
    }

    private suspend fun details(ids: List<String>, type: String): List<ProductDetails> = suspendCancellableCoroutine { cont ->
        val params = QueryProductDetailsParams.newBuilder()
            .setProductList(ids.map { QueryProductDetailsParams.Product.newBuilder().setProductId(it).setProductType(type).build() })
            .build()
        client.queryProductDetailsAsync(params) { result, found ->
            if (!cont.isActive) return@queryProductDetailsAsync
            if (result.responseCode != BillingClient.BillingResponseCode.OK) Log.w(TAG, "Product details: ${result.debugMessage}")
            cont.resume(found.productDetailsList)
        }
    }

    /**
     * Opens Google Play's purchase sheet. The result comes through [onPurchasesUpdated].
     * [replacesToken]: the Plus subscription this one takes the place of
     * ([com.arthurrios.finova.domain.purchases.EntitlementPolicy.tokenToReplace]).
     */
    fun launch(activity: Activity, option: PaywallOption, replacesToken: String? = null): BillingResult {
        val details = option.details ?: return BillingResult.newBuilder()
            .setResponseCode(BillingClient.BillingResponseCode.ITEM_UNAVAILABLE).build()
        val params = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(details)
        option.offerToken?.let(params::setOfferToken)
        val flow = BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(params.build()))
        replacesToken?.let {
            flow.setSubscriptionUpdateParams(
                BillingFlowParams.SubscriptionUpdateParams.newBuilder()
                    .setOldPurchaseToken(it)
                    .setSubscriptionReplacementMode(REPLACEMENT_MODE)
                    .build(),
            )
        }
        return client.launchBillingFlow(activity, flow.build())
    }

    companion object {
        private const val TAG = "PlayBilling"

        /**
         * Plus → Family: Plus ends now, the price on the card is charged now, and the unused Plus time
         * is added to Family (developer.android.com/google/play/billing/subscriptions, read
         * 2026-12-26). Google suggests CHARGE_PRORATED_PRICE for a higher tier, but allows it only
         * when the price per unit of time goes up. A [Purchase] does not say if the old plan is monthly
         * or yearly, and Plus monthly → Family yearly costs almost the same per month, so that mode can
         * fail in some countries. CHARGE_FULL_PRICE has no such limit.
         */
        const val REPLACEMENT_MODE = BillingFlowParams.SubscriptionUpdateParams.ReplacementMode.CHARGE_FULL_PRICE

        /** "P7D", "P1W", "P1M" → days (a month counts 30). */
        fun days(isoPeriod: String): Int? {
            val match = Regex("P(?:(\\d+)Y)?(?:(\\d+)M)?(?:(\\d+)W)?(?:(\\d+)D)?").matchEntire(isoPeriod) ?: return null
            val (y, m, w, d) = match.destructured
            val total = (y.toIntOrNull() ?: 0) * 365 + (m.toIntOrNull() ?: 0) * 30 + (w.toIntOrNull() ?: 0) * 7 + (d.toIntOrNull() ?: 0)
            return total.takeIf { it > 0 }
        }
    }
}
