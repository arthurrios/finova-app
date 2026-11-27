# Ads in Finova — plan (ships in 1.8.0)

Goal: earn some revenue with ads, but keep the app calm and trustworthy. Ads never cover
amounts, buttons or the add (+) button, and never appear inside a flow (add transaction,
budget, card, payment, import, login, onboarding).

## SDK
- **Google AdMob** through the Google Mobile Ads SDK (iOS pod `Google-Mobile-Ads-SDK`,
  Android `com.google.android.gms:play-services-ads`). Firebase is already in the app.
- **Google UMP** (User Messaging Platform) for the consent form (GDPR/EEA, UK, US states).
- **Firebase Remote Config** for the on/off switch.

## Formats and placements (2 placements, max 1 ad per screen)
| Where | Format | Rule |
|---|---|---|
| Dashboard transaction list | **Native ad** styled as a list card, with a clear "Ad / Anúncio" label | After the 3rd transaction row. Only when the month has ≥ 3 transactions. Scrolls with the list. Never in the header (balance), never near the (+) button. |
| Settings | **Native ad** card | At the bottom of the list, below the last section. |

- **No interstitials, no app-open ads, no rewarded ads.** No ads in sheets or modals.
- Native, not banner: it looks like the app's own cards, so it is the least noisy option.

## Frequency
- One ad request per screen visit; the loaded ad is reused for 60 s before a refresh.
- **No ads in the first 3 days** after the first launch (a new user sees a clean app first).
- Both numbers are Remote Config values, so Arthur can change them without a release.

## Remote switch (Firebase Remote Config)
- `ads_enabled` (bool, in-app default **false** — approved change), `ads_dashboard_enabled`,
  `ads_settings_enabled` (default true), `ads_grace_days` (default 3).
- If Remote Config cannot load, the in-app defaults apply, so **no ads** until Arthur sets
  `ads_enabled = true` in the Firebase console. App Review and the first 1.8.0 users see a clean
  app. Setting it back to false turns every ad off on the next app start; no release needed.
- Debug builds only: a "force ads" switch (iOS launch argument `-FinovaForceAds YES`, Android
  intent extra `force_ads`) skips Remote Config and the grace period, for testing.

## "Ads are off" path
- One small `AdsManager` (iOS) / `AdsController` (Android) decides `shouldShowAds`.
- When ads are off, not consented-to-load, the SDK fails, or there is no fill: the ad slot is
  **not in the list at all** (no empty gap, no placeholder). The app behaves exactly as today.
- The SDK does not start at all when `ads_enabled` is false.

## Privacy
- iOS: App Tracking Transparency prompt (`NSUserTrackingUsageDescription`, en + pt-BR), asked
  once, after the UMP form, never on first launch screen. If the user declines, ads are
  **non-personalized** (no IDFA). `SKAdNetworkItems` list from Google in Info.plist.
- Android: `com.google.android.gms.permission.AD_ID` permission (comes with the SDK, made explicit).
- Settings gets a "Privacy choices" row (UMP requires a way to change consent) — shown only
  where UMP says it is required.
- The doc lists the App Store privacy label and Play Data safety answers to change.

## IDs
- Only Google's official **test** app IDs and test ad unit IDs in the code.
- Real IDs sit in one config place per platform with a `TODO(ads)` note. Arthur creates the
  AdMob app and ad units himself.

## Out of scope
- No "remove ads" purchase yet (could come with Pro later).
- No version bump; not in 1.7.0.
