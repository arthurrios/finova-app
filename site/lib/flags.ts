/**
 * SYNC_LIVE: ON since 2026-12-11 (Arthur: the sync feature is done). Build with NEXT_PUBLIC_SYNC_LIVE=0 to go back.
 * Off: the site reads exactly as before sync was announced ("em breve" / "coming soon", "no other copy").
 * On: sync is a 2.0 feature with Nituva Plus, with the first-sync screen and the cloud row on /your-data.
 * The privacy policy (lib/privacy.ts) describes sync, groups and purchases on its own (2.0 version, 2026-12-13).
 */
export const SYNC_LIVE = process.env.NEXT_PUBLIC_SYNC_LIVE !== '0';

/**
 * ANDROID_V2_LIVE: turn on when Android 2.0 is in the Play Store. Android sends non-personalized ads
 * (npa=1) and restricted data processing only from 2.0, so the site must not say so before then.
 */
export const ANDROID_V2_LIVE = process.env.NEXT_PUBLIC_ANDROID_V2_LIVE === '1';
