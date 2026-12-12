package com.arthurrios.finova.ads

import android.app.Activity
import android.content.Context
import android.os.Bundle
import android.util.Log
import com.arthurrios.finova.BuildConfig
import com.google.ads.mediation.admob.AdMobAdapter
import com.google.android.gms.ads.AdListener
import com.google.android.gms.ads.AdLoader
import com.google.android.gms.ads.AdRequest
import com.google.android.gms.ads.LoadAdError
import com.google.android.gms.ads.MobileAds
import com.google.android.gms.ads.nativead.NativeAd
import com.google.android.gms.ads.nativead.NativeAdOptions
import com.google.android.ump.ConsentInformation
import com.google.android.ump.ConsentRequestParameters
import com.google.android.ump.UserMessagingPlatform
import com.google.firebase.FirebaseApp
import com.google.firebase.remoteconfig.FirebaseRemoteConfig
import com.google.firebase.remoteconfig.remoteConfigSettings
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Ads (1.7.0): Remote Config switch → Google UMP consent → Mobile Ads SDK → one native ad per
 * placement. When anything says no (switch off, grace period, no consent, no fill, an error) no ad
 * is ever published, and the screens draw exactly what they drew before ads existed.
 */
class AdsController(
    private val context: Context,
    /** Nituva Plus / Family / Founder, or the tier is not known yet (2.0). Read each time. */
    private val hidesAds: () -> Boolean = { false },
    /** The signed-in Firebase Auth UID, or null. Read each time, so a different sign-in counts. */
    private val currentUid: () -> String? = { null },
) {
    /** Debug builds only (`--ez finova.debug.forceAds true`): skip Remote Config and the grace period. */
    var forced: Boolean = false

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var started = false
    private var sdkStarting = false
    private var remote = AdsRemoteValues.DEFAULTS

    private val _ready = MutableStateFlow(false)
    /** True once the SDK runs and ads may be requested. */
    val ready: StateFlow<Boolean> = _ready.asStateFlow()

    private val _privacyOptionsRequired = MutableStateFlow(false)
    /** UMP asks for a "Privacy choices" entry point (EEA/UK users). Settings shows its row then. */
    val privacyOptionsRequired: StateFlow<Boolean> = _privacyOptionsRequired.asStateFlow()

    private val ads = AdPlacement.entries.associateWith { MutableStateFlow<NativeAd?>(null) }
    private val loadedAt = mutableMapOf<AdPlacement, Long>()
    private val loading = mutableSetOf<AdPlacement>()

    fun ad(placement: AdPlacement): StateFlow<NativeAd?> = ads.getValue(placement)

    /** Plus / Founder (or tier unknown), or the user is on the Remote Config ad-free list (`ads_disabled_uids`). */
    fun isAdFree(): Boolean = hidesAds() || AdsPolicy.isAdFree(currentUid(), remote.disabledUids)

    /** Called once from the activity. Safe to call again; only the first call does anything. */
    fun start(activity: Activity) {
        if (started) return
        started = true
        fetchRemote {
            if (isAdFree()) {
                Log.i(TAG, "Ads off: this account is on the ad-free list")
                // Not "started": if another account signs in later, its first dashboard visit
                // starts ads without a cold start.
                started = false
                return@fetchRemote
            }
            if (!AdsPolicy.adsAllowed(remote, forced, firstLaunchMillis(), System.currentTimeMillis())) {
                Log.i(TAG, "Ads off (remote=${remote.enabled}, forced=$forced)")
                return@fetchRemote
            }
            gatherConsent(activity)
        }
    }

    /** Asks for a native ad for [placement] if none is loaded or the loaded one is old. */
    fun request(placement: AdPlacement) {
        if (!_ready.value || placement in loading || isAdFree()) return
        if (!AdsPolicy.placementAllowed(placement, remote, forced)) return
        val now = System.currentTimeMillis()
        if (!AdsPolicy.needsReload(loadedAt[placement], now, remote.refreshSeconds)) return
        loading += placement
        val unit = when (placement) {
            AdPlacement.DASHBOARD -> BuildConfig.AD_UNIT_NATIVE_DASHBOARD
            AdPlacement.SETTINGS -> BuildConfig.AD_UNIT_NATIVE_SETTINGS
        }
        AdLoader.Builder(context, unit)
            .forNativeAd { nativeAd ->
                loading -= placement
                loadedAt[placement] = System.currentTimeMillis()
                val old = ads.getValue(placement).value
                ads.getValue(placement).value = nativeAd
                old?.destroy()
            }
            .withAdListener(object : AdListener() {
                override fun onAdFailedToLoad(error: LoadAdError) {
                    // No fill or an error: the slot simply stays out of the screen.
                    loading -= placement
                    Log.i(TAG, "No ad for $placement: ${error.code} ${error.message}")
                }
            })
            .withNativeAdOptions(
                NativeAdOptions.Builder()
                    .setAdChoicesPlacement(NativeAdOptions.ADCHOICES_TOP_RIGHT)
                    .setRequestMultipleImages(false)
                    .build(),
            )
            .build()
            .loadAd(nonPersonalizedRequest())
    }

    /**
     * Every ad request asks Google for NON-personalized ads ("npa" = 1), on every Android phone
     * (Arthur, 2026-12-10). It matches iOS without tracking permission. For US state privacy
     * laws, [startSdk] also turns on Google's restricted data processing ("gad_rdp").
     */
    private fun nonPersonalizedRequest(): AdRequest =
        AdRequest.Builder()
            .addNetworkExtrasBundle(AdMobAdapter::class.java, Bundle().apply { putString("npa", "1") })
            .build()

    /** Opens the UMP privacy options form (the Settings "Privacy choices" row). */
    fun showPrivacyOptions(activity: Activity) {
        UserMessagingPlatform.showPrivacyOptionsForm(activity) { error ->
            if (error != null) Log.w(TAG, "Privacy options form: ${error.message}")
        }
    }

    private fun fetchRemote(then: () -> Unit) {
        // A build without google-services.json has no Firebase: the in-app defaults decide.
        if (FirebaseApp.getApps(context).isEmpty()) {
            then()
            return
        }
        val config = runCatching { FirebaseRemoteConfig.getInstance() }.getOrNull()
        if (config == null) {
            then()
            return
        }
        config.setConfigSettingsAsync(remoteConfigSettings { minimumFetchIntervalInSeconds = 3600 })
        config.setDefaultsAsync(AdsRemoteValues.defaultsMap())
        config.fetchAndActivate().addOnCompleteListener {
            remote = AdsRemoteValues(
                enabled = config.getBoolean(AdsRemoteValues.KEY_ENABLED),
                dashboardEnabled = config.getBoolean(AdsRemoteValues.KEY_DASHBOARD),
                settingsEnabled = config.getBoolean(AdsRemoteValues.KEY_SETTINGS),
                graceDays = config.getLong(AdsRemoteValues.KEY_GRACE_DAYS),
                refreshSeconds = config.getLong(AdsRemoteValues.KEY_REFRESH_SECONDS),
                disabledUids = config.getString(AdsRemoteValues.KEY_DISABLED_UIDS),
            )
            then()
        }
    }

    private fun gatherConsent(activity: Activity) {
        val info = UserMessagingPlatform.getConsentInformation(activity)
        info.requestConsentInfoUpdate(
            activity,
            ConsentRequestParameters.Builder().build(),
            {
                UserMessagingPlatform.loadAndShowConsentFormIfRequired(activity) { formError ->
                    if (formError != null) Log.w(TAG, "Consent form: ${formError.message}")
                    _privacyOptionsRequired.value =
                        info.privacyOptionsRequirementStatus == ConsentInformation.PrivacyOptionsRequirementStatus.REQUIRED
                    if (info.canRequestAds()) startSdk()
                }
            },
            { error ->
                Log.w(TAG, "Consent info update: ${error.message}")
                if (info.canRequestAds()) startSdk()
            },
        )
        // Consent from an earlier launch: start now, without waiting for the update.
        if (info.canRequestAds()) startSdk()
    }

    private fun startSdk() {
        if (sdkStarting) return
        sdkStarting = true
        // Restricted data processing, read by the Mobile Ads SDK when it loads ads. Google's
        // documented US-state privacy signal (developers.google.com/admob/android/privacy/us-states).
        // It must be the app's DEFAULT shared preferences ("<package>_preferences").
        context.getSharedPreferences("${context.packageName}_preferences", Context.MODE_PRIVATE)
            .edit().putInt("gad_rdp", 1).apply()
        scope.launch {
            withContext(Dispatchers.IO) { MobileAds.initialize(context) {} }
            _ready.value = true
        }
    }

    /** The grace period counts from the first install of the app on this phone. */
    private fun firstLaunchMillis(): Long =
        runCatching { context.packageManager.getPackageInfo(context.packageName, 0).firstInstallTime }
            .getOrDefault(System.currentTimeMillis())

    private companion object {
        const val TAG = "FinovaAds"
    }
}
