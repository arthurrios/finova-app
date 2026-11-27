# Ads in Finova — plan (ships in 1.7.0, Arthur's call on 2026-11-27)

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

## IDs (one place per platform; not secrets)
- **iOS:** Xcode → Finova target → Build Settings → search "FINOVA_" → **Release** row of
  `FINOVA_ADMOB_APP_ID`, `FINOVA_AD_UNIT_DASHBOARD`, `FINOVA_AD_UNIT_SETTINGS`. Find them by
  name: the `TODO(ads)` comment in `project.pbxproj` disappears the next time Xcode saves the file.
  Debug and Demo keep Google's test ids. Info.plist reads these settings.
- **Android:** top of `android/app/build.gradle.kts`: `admobRealAppId`,
  `admobRealDashboardUnit`, `admobRealSettingsUnit` (marked `TODO(ads)`). Debug keeps test ids.
- **Guards** (fail while any test id is left):
  - iOS: the **"Check AdMob ids"** build phase (`scripts/check_admob_ids.sh`) fails every
    **Release** build, so archives fail in Xcode Cloud AND in Xcode/CLI on a Mac. Xcode Cloud also
    re-checks the archived Info.plist in `ci_scripts/ci_post_xcodebuild.sh`. The Demo app is allowed.
  - Android: `checkReleaseAdMobIds` runs before `packageRelease` / `packageReleaseBundle`, so
    `assembleRelease` and `bundleRelease` fail. Tests, lint and debug builds are not blocked.

## Out of scope
- No "remove ads" purchase yet (could come with Pro later).
- No version bump.

## What Arthur must do (before 1.7.0 ships)

Until step 3 is done, every iOS Release build/archive and every Android release APK/bundle FAILS on purpose.

### AdMob (admob.google.com)
1. Create 2 apps:
   - iOS: bundle id `com.arthurrios.FinanceApp`.
   - Android: package `com.arthurrios.finova`.
   - Link each app to the existing Firebase project when AdMob offers it.
2. In each app, create 2 ad units of type **Native advanced**: "Dashboard" and "Settings".
   That is 4 ad units in total.
3. Paste the 6 ids (see "IDs" above for the exact spots):
   - iOS: app id (with `~`), dashboard unit id, settings unit id.
   - Android: app id (with `~`), dashboard unit id, settings unit id.
4. **Privacy & messaging** (both apps):
   - **CREATE and publish the European regulations (GDPR, EEA + UK) message.** This is the
     consent form. Without it the form never shows, and users in the EEA and UK get only
     "limited ads" (less money).
   - **CREATE and publish the US states message.**
   - **Only the "IDFA explainer" message must NOT exist.** If one exists, turn it off. Finova shows
     its own note before the iOS tracking prompt instead.
   - Google's forms cannot be styled from app code; only the editor's own options apply.
5. **app-ads.txt** (proves the ads are really yours):
   - Copy the line AdMob shows under Apps → app-ads.txt. It looks like
     `google.com, pub-XXXXXXXXXXXXXXXX, DIRECT, f08c47fec0942fa0`.
   - Put it in a plain text file named `app-ads.txt` at the ROOT of the developer website:
     `https://<your-site>/app-ads.txt`.
   - Use the same website in both stores: App Store Connect (Marketing URL) and Play Console
     (Store settings → Website).
   - If you skip it: many advertisers do not bid on unverified apps, so fewer ads and less money,
     and AdMob shows a warning on the app.
6. **Before App Review:** Remote Config `ads_grace_days = 0`; set it back to 3 after approval.

### Firebase console → Remote Config
Add these parameters (in-app defaults in brackets): `ads_enabled` [true],
`ads_dashboard_enabled` [true], `ads_settings_enabled` [true], `ads_grace_days` [3],
`ads_refresh_seconds` [60], `ads_disabled_uids` [empty]. Ads are on by default; set
`ads_enabled = false` and publish to turn them off.

### Ad-free accounts (`ads_disabled_uids`)
Accounts on this list never see ads: no ads load, the ads SDK never starts, and the tracking
note, the iOS tracking prompt and Google's consent form never show. Same on iOS and Android.
1. Find your UID: Firebase console → **Authentication** → **Users** → find your email → copy
   the **User UID** column.
2. Firebase console → **Remote Config** → add or edit `ads_disabled_uids` (type String).
   Paste the UID. For more accounts, separate them with commas: `uidA,uidB`.
3. Click **Publish changes**. The app picks it up on its next start (within about an hour).

**Never tap your own real ads**, on any phone or account. AdMob counts it as invalid clicks and can
limit or close the AdMob account. Test with Debug builds (they use Google's test ads), or put
your account on the ad-free list.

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
- **App content → Advertising ID**: "Yes, my app uses advertising ID", purpose **Advertising or
  marketing**. Required: the app declares `com.google.android.gms.permission.AD_ID`, and Play
  rejects the release until this form is filled.
- **Data safety**, add (collected and **shared** with Google, not required, encrypted in
  transit, users cannot request deletion through the app):
  - Device or other IDs (advertising ID) — Advertising or marketing, Analytics.
  - App activity → App interactions — Advertising or marketing, Analytics.
  - App info and performance → Diagnostics — Analytics, Advertising or marketing.
  - Location → Approximate location — Advertising or marketing.
- Target audience must not include children under 13, or AdMob needs child-directed settings.
- **Release blocker:** no Android test ad has loaded yet (see Testing notes). Check on a real
  phone before the Android release.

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
> consent form in regions where that form applies. Declining tracking gives non-personalized
> ads. To review: sign in, open the dashboard (the prompt appears), add three transactions to see the dashboard ad, then open Settings to see the
> Settings ad. Ad privacy choices: Settings → About → "Privacy choices" (shown in regions
> where consent rules apply).
