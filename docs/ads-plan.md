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
- `ads_enabled` (bool, in-app default **true** — Arthur's choice, 2026-11-27), `ads_dashboard_enabled`,
  `ads_settings_enabled` (default true), `ads_grace_days` (default 3).
- The default is ONE constant per platform (`adsEnabledByDefault` in AdsPolicy.swift,
  `ADS_ENABLED_BY_DEFAULT` in AdsPolicy.kt), so opt-in is a one-line change.
- Remote Config is the off switch: `ads_enabled = false` turns every ad off on the next app
  start; no release needed.
- The consent form (UMP) and the tracking prompt (ATT) appear only when ads will load: never
  while ads are off, and never during the grace period.
- Debug builds only: a "force ads" switch (iOS launch argument `-FinovaForceAds YES`, Android
  intent extra `--ez finova.debug.forceAds true`) skips Remote Config and the grace
  period, for testing.

## "Ads are off" path
- One small `AdsManager` (iOS) / `AdsController` (Android) decides `shouldShowAds`.
- When ads are off, not consented-to-load, the SDK fails, or there is no fill: the ad slot is
  **not in the list at all** (no empty gap, no placeholder). The app behaves exactly as today.
- The SDK does not start at all when `ads_enabled` is false.

## Privacy
- iOS: App Tracking Transparency prompt (`NSUserTrackingUsageDescription`, en + pt-BR), asked
  once, never on the launch screen. Order: Finova's own note (bottom sheet, one "Continue"
  button, `TrackingExplainerViewController`) → iOS tracking prompt → Google's consent form
  (only where the law needs it). Android has no tracking prompt, so it has no note. If the user declines, ads are
  **non-personalized** (no IDFA). `SKAdNetworkItems` list from Google in Info.plist.
- Android: `com.google.android.gms.permission.AD_ID` permission (comes with the SDK, made explicit).
- Settings gets a "Privacy choices" row (UMP requires a way to change consent) — shown only
  where UMP says it is required.
- The store answers to change are listed below, under "What Arthur must do".

## IDs
- Only Google's official **test** app IDs and test ad unit IDs in the code.
- Real IDs sit in one config place per platform with a `TODO(ads)` note. Arthur creates the
  AdMob app and ad units himself.

## Out of scope
- No "remove ads" purchase yet (could come with Pro later).
- No version bump; not in 1.7.0.

## What Arthur must do (before 1.8.0 ships)

Ads are ON by default, so do all of this BEFORE 1.8.0 ships (or ship with `ads_enabled = false`
in Remote Config until it is done). With test ids in a release build, users see only "Test Ad".

### AdMob (admob.google.com)
1. Create two apps: Finova iOS (bundle `com.arthurrios.FinanceApp`) and Finova Android
   (`com.arthurrios.finova`). Link each to the existing Firebase project.
2. Create 4 **Native advanced** ad units: iOS dashboard, iOS settings, Android dashboard,
   Android settings.
3. Put the ids in the code (each spot is marked `TODO(ads)`):
   - iOS app id: `Finova/Info.plist` → `GADApplicationIdentifier`.
   - iOS unit ids: `Finova/Sources/Core/Ads/AdsManager.swift` → `adUnitID(for:)` (release branch).
   - Android app id + unit ids: `android/app/build.gradle.kts` → the `release { }` block.
4. **Privacy & messaging**: create a GDPR (EEA/UK) message and a US states message. Without a
   published GDPR message, EEA users get no ads. Do NOT create an "IDFA explainer" message:
   Finova shows its own note (in the app's design) before the iOS tracking prompt. The code asks
   for tracking before Google's form, so Google's explainer would not show anyway.
   Google's GDPR form itself cannot be styled from code on iOS or Android; only the options in
   AdMob's message editor apply (logo, and whatever colors it offers).
5. Add `app-ads.txt` (the line AdMob gives) at the root of the developer website listed in
   App Store Connect and Play Console.
6. Before submitting to App Review: Remote Config `ads_grace_days = 0`; back to 3 after
   approval. See "App Review note" below.

### Firebase console → Remote Config
Add these parameters (in-app defaults in brackets): `ads_enabled` [true],
`ads_dashboard_enabled` [true], `ads_settings_enabled` [true], `ads_grace_days` [3],
`ads_refresh_seconds` [60]. Ads are on by default; set `ads_enabled = false` and publish to
turn them off.

### App Store Connect → App Privacy (iOS)
Add these data types. For each: **linked to the user = No**, **used for tracking = Yes**
(only users who allow tracking are tracked, but Apple asks about the app as a whole):
- Identifiers → **Device ID** (IDFA) — purposes: Third-Party Advertising.
- Usage Data → **Product Interaction** and **Advertising Data** — Third-Party Advertising,
  Analytics.
- Diagnostics → **Performance Data** — Third-Party Advertising.
- Location → **Coarse Location** (Google derives it from the IP) — Third-Party Advertising.
Also: answer "Yes, the app uses the Advertising Identifier" where asked, and keep the
`NSUserTrackingUsageDescription` text (already in the app, en + pt-BR).

### Play Console (Android)
- **App content → Ads**: "Yes, my app contains ads".
- **App content → Advertising ID**: "Yes", purpose **Advertising or marketing**.
- **Data safety**, add (collected and **shared** with Google, not required, encrypted in
  transit, users cannot request deletion through the app):
  - Device or other IDs (advertising ID) — Advertising or marketing, Analytics.
  - App activity → App interactions — Advertising or marketing, Analytics.
  - App info and performance → Diagnostics — Analytics, Advertising or marketing.
  - Location → Approximate location — Advertising or marketing.
- Target audience must not include children under 13, or AdMob needs child-directed settings.

## Testing notes
- Debug iOS: launch argument `-FinovaForceAds YES`. Debug Android:
  `adb shell am start -n com.arthurrios.finova/.MainActivity --ez finova.debug.forceAds true`.
- Android emulator `Pixel_9_Pro_API_36` (a "Google APIs" image): every test native ad fails with
  "Incorrect native ad response. Click actions were not properly specified". Its Play Store
  cannot open `market://` links, and forum reports tie this message to that. This is a likely
  cause, NOT proven. Check on a real phone or a "Google Play" emulator image.

## App Review note (paste into App Store Connect → App Review Information → Notes)

**Before you submit:** in Firebase Remote Config set `ads_grace_days = 0` and publish. A fresh
install (which is what App Review uses) then shows the consent form (where it applies), the
tracking prompt and ads the first time the dashboard opens. The app reads Remote Config before
it checks the grace period, so this works on a first launch. After approval, set it back to 3.
Without this, the reviewer sees no ads and no tracking prompt, while the app declares tracking —
a common rejection (Guideline 2.1 / 5.1.2, "could not locate the App Tracking Transparency
prompt").

Note to paste:

> Finova shows Google AdMob native ads in two places only: one ad row in the dashboard
> transaction list (below the third transaction, when the month has at least three) and one
> ad card at the bottom of Settings. Each ad is labeled "Ad". There are no full-screen, video
> or app-open ads, and no ads inside any flow (adding a transaction, budgets, cards, payments,
> sign-in). The first time the dashboard opens after sign-in, Finova shows a short note about
> ads with one "Continue" button, then the App Tracking Transparency prompt, then Google's
> consent form in regions where that form applies. Declining tracking gives non-personalized ads. To review: sign in, open the dashboard (the prompt
> appears), add three transactions to see the dashboard ad, then open Settings to see the
> Settings ad. Ad privacy choices: Settings → About → "Privacy choices" (shown in regions
> where consent rules apply).
