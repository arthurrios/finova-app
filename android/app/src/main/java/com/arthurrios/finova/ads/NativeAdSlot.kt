package com.arthurrios.finova.ads

import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.res.ResourcesCompat
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.ui.theme.FinovaColors
import com.google.android.gms.ads.nativead.NativeAd
import com.google.android.gms.ads.nativead.NativeAdView

/**
 * One native ad for [placement], drawn like a Finova list row with an "Ad" label. Draws nothing at
 * all (no gap, no divider) until an ad has loaded, and nothing when ads are off.
 */
@Composable
fun NativeAdSlot(placement: AdPlacement, modifier: Modifier = Modifier, dividerAbove: Boolean = false) {
    if (LocalInspectionMode.current) return
    val ads = LocalContext.current.appContainer.ads
    val ready by ads.ready.collectAsState()
    // One request per screen visit; the controller reuses a fresh ad instead of loading another.
    LaunchedEffect(ready, placement) { if (ready) ads.request(placement) }
    val ad by ads.ad(placement).collectAsState()
    // Subscriptions (2.0): redraw when the plan changes, so buying Plus takes the ad away at once.
    val plan by LocalContext.current.appContainer.entitlements.state.collectAsState()
    if (ads.isAdFree()) return
    val current = ad ?: return
    Column(modifier) {
        if (dividerAbove) HorizontalDivider(color = FinovaColors.Gray300)
        AndroidView(
            factory = { NativeAdRow(it).view },
            update = { (it.tag as NativeAdRow).bind(current) },
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

/**
 * The ad as a list row: icon, "Ad" pill + headline, one line of body, and the call-to-action.
 * Plain Android views, because the SDK tracks views and clicks through a [NativeAdView]. The
 * colors are fixed like the rest of Finova, so the ad looks the same in dark mode.
 */
private class NativeAdRow(context: Context) {
    /** NativeAdView is final, so the row holds one instead of being one. */
    val view = NativeAdView(context).also { it.tag = this }
    private val icon = ImageView(context)
    private val badge = TextView(context)
    private val headline = TextView(context)
    private val body = TextView(context)
    private val action = TextView(context)

    init {
        val bold = ResourcesCompat.getFont(context, R.font.lato_bold)
        val regular = ResourcesCompat.getFont(context, R.font.lato_regular)
        val magenta = FinovaColors.MainMagenta.toArgb()

        icon.apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = rounded(FinovaColors.Gray200.toArgb(), dp(8f))
            clipToOutline = true
        }
        badge.apply {
            text = context.getString(R.string.ads_badge)
            typeface = bold
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
            setTextColor(magenta)
            background = rounded(FinovaColors.LowMagenta.copy(alpha = 0.12f).toArgb(), dp(4f))
            setPadding(dp(5f), dp(1f), dp(5f), dp(1f))
        }
        headline.apply {
            typeface = bold
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTextColor(FinovaColors.Gray700.toArgb())
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        body.apply {
            typeface = regular
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(FinovaColors.Gray500.toArgb())
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        action.apply {
            typeface = bold
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(magenta)
            maxLines = 1
            background = GradientDrawable().apply {
                cornerRadius = dp(16f).toFloat()
                setStroke(dp(1f), magenta)
            }
            setPadding(dp(12f), dp(6f), dp(12f), dp(6f))
        }

        val titleLine = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(badge)
            addView(headline, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(6f) })
        }
        val texts = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            addView(titleLine)
            addView(body, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(2f) })
        }
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(67f)
            // Room on the right for the AdChoices icon the SDK draws in the top-right corner.
            setPadding(dp(20f), dp(12f), dp(28f), dp(12f))
            addView(icon, LinearLayout.LayoutParams(dp(36f), dp(36f)).apply { marginEnd = dp(12f) })
            addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(action, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { marginStart = dp(12f) })
        }
        view.addView(row, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        view.headlineView = headline
        view.bodyView = body
        view.iconView = icon
        view.callToActionView = action
    }

    fun bind(ad: NativeAd) {
        headline.text = ad.headline
        val bodyText = ad.body ?: ad.advertiser
        body.text = bodyText
        body.visibility = if (bodyText.isNullOrBlank()) View.GONE else View.VISIBLE
        val iconImage = ad.icon?.drawable
        icon.setImageDrawable(iconImage)
        icon.visibility = if (iconImage == null) View.GONE else View.VISIBLE
        action.text = ad.callToAction
        action.visibility = if (ad.callToAction.isNullOrBlank()) View.GONE else View.VISIBLE
        view.setNativeAd(ad)
    }

    private fun dp(value: Float): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, value, view.resources.displayMetrics).toInt()

    private fun rounded(color: Int, radius: Int) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = radius.toFloat()
    }
}
