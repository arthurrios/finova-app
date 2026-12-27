package com.arthurrios.finova.debug

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import com.arthurrios.finova.data.purchases.PaywallOption
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.domain.purchases.PaywallPlan
import com.arthurrios.finova.domain.purchases.PlanTier
import com.arthurrios.finova.domain.purchases.PlayProducts
import com.arthurrios.finova.ui.paywall.FounderNoteDialog
import com.arthurrios.finova.ui.paywall.PaywallContent
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaTheme

/**
 * Debug builds only: draws the paywall or the Founder note with sample prices, with no login and
 * no Play, for screenshots. `adb shell am start -n com.arthurrios.finova/.debug.ScreenshotActivity
 * --es screen paywall|family|founder`. Prices are the plan's (Plus R$ 79,90/ano, R$ 9,90/mês, R$ 199,90
 * lifetime; Family R$ 119,90/ano, R$ 14,90/mês).
 */
class ScreenshotActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val screen = intent.getStringExtra("screen") ?: "paywall"
        val family = screen == "family"
        val options = if (family) listOf(
            PaywallOption(PlayProducts.FAMILY, PlayProducts.BASE_YEARLY, "R$ 119,90", "P1Y", 7, null, null),
            PaywallOption(PlayProducts.FAMILY, PlayProducts.BASE_MONTHLY, "R$ 14,90", "P1M", null, null, null),
        ) else listOf(
            PaywallOption(PlayProducts.PLUS, PlayProducts.BASE_YEARLY, "R$ 79,90", "P1Y", 7, null, null),
            PaywallOption(PlayProducts.PLUS, PlayProducts.BASE_MONTHLY, "R$ 9,90", "P1M", null, null, null),
            PaywallOption(PlayProducts.PLUS_LIFETIME, null, "R$ 199,90", null, null, null, null),
        )
        setContent {
            FinovaTheme(darkTheme = false) {
                Box(Modifier.fillMaxSize().background(FinovaColors.Gray100)) {
                    when (screen) {
                        "founder" -> FounderNoteDialog(onDismiss = {})
                        else -> PaywallContent(
                            feature = if (family) PaidFeature.FAMILY_GROUP else PaidFeature.EXTRA_WALLET,
                            page = if (family) PaywallPlan.FAMILY else PaywallPlan.PLUS,
                            familyOffer = family,
                            tier = PlanTier.FREE,
                            isFounder = false,
                            replacesPlus = false,
                            options = options,
                            selected = options.first(),
                            busy = false,
                            message = null,
                            onPage = {}, onSelect = {}, onBuy = {}, onRestore = {}, onManage = {}, onClose = {},
                        )
                    }
                }
            }
        }
    }
}
