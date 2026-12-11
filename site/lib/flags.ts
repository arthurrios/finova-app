/**
 * SYNC_LIVE: turn on at the 2.0 launch if cloud sync (Nituva Plus) ships with it.
 * Off (default): the site reads exactly as before sync was announced ("em breve" / "coming soon", "no other copy").
 * On: sync is a 2.0 feature with Nituva Plus, with the first-sync screen and the cloud row on /your-data.
 * To turn it on, build with NEXT_PUBLIC_SYNC_LIVE=1 (or change the default here).
 * The policy draft has its own switch: SHOW_SYNC_POLICY_DRAFT in lib/privacy.ts.
 */
export const SYNC_LIVE = process.env.NEXT_PUBLIC_SYNC_LIVE === '1';

/**
 * ANDROID_V2_LIVE: turn on when Android 2.0 is in the Play Store. Android sends non-personalized ads
 * (npa=1) and restricted data processing only from 2.0, so the site must not say so before then.
 */
export const ANDROID_V2_LIVE = process.env.NEXT_PUBLIC_ANDROID_V2_LIVE === '1';
