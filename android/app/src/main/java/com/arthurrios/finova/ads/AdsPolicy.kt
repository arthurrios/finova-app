package com.arthurrios.finova.ads

/** Where an ad may sit. There are only two, and each screen shows at most one ad. */
enum class AdPlacement { DASHBOARD, SETTINGS }

/**
 * Whether ads are on when Remote Config has not said otherwise (first launch, offline, a failed
 * fetch). Arthur chose ON (2026-11-27); `ads_enabled = false` in Remote Config is the off switch.
 * Change this one line to make ads opt-in instead.
 */
const val ADS_ENABLED_BY_DEFAULT = true

/** The Remote Config values that steer ads (1.7.0), with the in-app defaults. */
data class AdsRemoteValues(
    val enabled: Boolean = ADS_ENABLED_BY_DEFAULT,
    val dashboardEnabled: Boolean = true,
    val settingsEnabled: Boolean = true,
    val graceDays: Long = 3,
    val refreshSeconds: Long = 60,
    /** Firebase Auth UIDs that never see ads, comma-separated (Arthur's own account, testers). */
    val disabledUids: String = "",
) {
    companion object {
        const val KEY_ENABLED = "ads_enabled"
        const val KEY_DASHBOARD = "ads_dashboard_enabled"
        const val KEY_SETTINGS = "ads_settings_enabled"
        const val KEY_GRACE_DAYS = "ads_grace_days"
        const val KEY_REFRESH_SECONDS = "ads_refresh_seconds"
        const val KEY_DISABLED_UIDS = "ads_disabled_uids"

        val DEFAULTS = AdsRemoteValues()

        /** The in-app defaults handed to Remote Config, keyed by its parameter names. */
        fun defaultsMap(): Map<String, Any> = mapOf(
            KEY_ENABLED to DEFAULTS.enabled,
            KEY_DASHBOARD to DEFAULTS.dashboardEnabled,
            KEY_SETTINGS to DEFAULTS.settingsEnabled,
            KEY_GRACE_DAYS to DEFAULTS.graceDays,
            KEY_REFRESH_SECONDS to DEFAULTS.refreshSeconds,
            KEY_DISABLED_UIDS to DEFAULTS.disabledUids,
        )
    }
}

/** The rules for when an ad may show. Pure, so the tests can pin them down. */
object AdsPolicy {
    /** The dashboard ad sits after this many transaction rows, and only if the month has that many. */
    const val DASHBOARD_ROWS_BEFORE_AD = 3

    private const val DAY_MILLIS = 24L * 60 * 60 * 1000

    /**
     * Whether ads may start at all. [forced] is the debug-only "force ads" switch; it skips Remote
     * Config and the grace period, never the user's consent.
     */
    fun adsAllowed(remote: AdsRemoteValues, forced: Boolean, firstLaunchMillis: Long, nowMillis: Long): Boolean {
        if (forced) return true
        if (!remote.enabled) return false
        val grace = remote.graceDays.coerceAtLeast(0) * DAY_MILLIS
        return nowMillis - firstLaunchMillis >= grace
    }

    fun placementAllowed(placement: AdPlacement, remote: AdsRemoteValues, forced: Boolean): Boolean {
        if (forced) return true
        return when (placement) {
            AdPlacement.DASHBOARD -> remote.dashboardEnabled
            AdPlacement.SETTINGS -> remote.settingsEnabled
        }
    }

    /**
     * True when [uid] is on the ad-free list: no ads, no SDK, no consent form. Wins over everything,
     * the debug "force ads" switch included. No signed-in user is never ad-free.
     */
    fun isAdFree(uid: String?, disabledUids: String): Boolean {
        if (uid.isNullOrBlank()) return false
        return disabledUids.split(',').any { it.trim() == uid }
    }

    /** The index of the transaction row the dashboard ad goes under, or null for no ad. */
    fun dashboardAdAfterRow(rowCount: Int): Int? =
        if (rowCount >= DASHBOARD_ROWS_BEFORE_AD) DASHBOARD_ROWS_BEFORE_AD - 1 else null

    /** A loaded ad is reused until it is this old; only then does a new screen visit load another. */
    fun needsReload(loadedAtMillis: Long?, nowMillis: Long, refreshSeconds: Long): Boolean =
        loadedAtMillis == null || nowMillis - loadedAtMillis >= refreshSeconds.coerceAtLeast(0) * 1000
}
