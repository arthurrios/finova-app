# Nituva subscription plan (2.x)

Status: PLAN ONLY. No app code changed. Written 2026-12-10 on branch `plan/subscriptions`
(cut from `release/v2.0.0` at 9524bc6e). Decisions belong to Arthur.

Short version:
- **Free** keeps everything 1.7 has today, with ads.
- **Nituva Plus** (monthly / yearly / lifetime) removes ads and opens the new 2.0
  power features: more than one wallet (USD), PDF statement import, unlimited custom categories,
  the all-currencies Budgets view, and cloud sync (ships in 2.0).
- **Family / Família** (ships in 2.0, Arthur 2026-12-10): Plus for up to 6 people + shared family
  budgets (groups). See section 2b.
- **Existing users** keep everything they have, forever, and get a free "Founder" unlock of Plus
  (no ads, all 2.0 features). The app knows them by the date of their Firebase account.
- Ship the paywall **in 2.0** (Arthur's call, 2026-12-10). 2.0 features are new, so nobody loses anything.

---

## 1. Feature inventory (checked in code, not memory)

How I checked: `git log` feature commits between release branches, the scene and core folders,
and flags in Settings. Branches: `release/v1.7.0` (3d76ae82), `release/v2.0.0` (9524bc6e).

### 1a. What 1.7 users already have (iOS and Android)

| Feature | Since | Evidence |
|---|---|---|
| Transactions: income/expense, categories, sub-categories, tags | 1.0 | `Scenes/AddTransaction`, `AllocationTags` |
| Recurring transactions | 1.0 | `Core/Recurring` |
| Installments (parcelas) | 1.0 | installment code in `DBHelper` at tag v1.0.3 |
| Credit cards, statements (faturas), statement payment, early payment | 1.5 | `Scenes/CreditCards`, `StatementDetails`, `StatementPayment`, `EarlyPayment` |
| Monthly budget with allocations (per category/tag) | 1.x | `Scenes/Budgets`, `AddAllocation`, `BudgetAllocationDetails` |
| Budget history (savings, "why" card, projected months) | 1.6 | `Scenes/BudgetHistory` |
| Budget follows income (% of income) | 1.7 | `Core/Services/BudgetFollowsIncomeService.swift` on `release/v1.7.0`; Android dc324de9 |
| One budget for many months at once | 1.7 (Android) | Android cdce4ebc. iOS: no matching commit found on `release/v1.7.0` (UNVERIFIED for iOS 1.7) |
| Foreign-currency (FX) income: live rate, provider fee % | 1.7 | `Core/ForeignCurrency`; iOS "live market rate (AwesomeAPI)" commits |
| Balance adjust, daily balance chart on month card | 1.7 | `Scenes/AdjustBalance`; "daily balance chart" commits |
| Notifications: reminders, balance monitor, history | 1.x | `Scenes/NotificationSettings`, `NotificationHistory` |
| Coach marks (guided setup, replay in Settings) | 1.6.x | `Core/CoachMarks`, `Settings/Guides` |
| Face ID / biometric lock | 1.x | `Core/Utils/FaceIDManager.swift` |
| Sign in: email, Google, Apple (Firebase Auth, **required**, no guest mode) | 1.0 | no `signInAnonymously` anywhere |
| iPad windows, iPhone Duo layouts | 1.7 | many `feat(ipad)` / `feat(duo)` commits |
| **Ads** (AdMob native, dashboard + Settings, on by default) | 1.7 | `Core/Ads/AdsManager.swift`, `docs/ads-plan.md` |
| Statement import (CSV/OFX) | built in 1.6, **hidden on both apps** | iOS `isStatementImportEnabled = false`; Android `STATEMENT_IMPORT_ENABLED = false` (`SettingsScreen.kt:79` on `release/v1.7.0`). So no 1.7 user ever had import, and gating it takes nothing away. |

### 1b. What 2.0 adds

| Feature | iOS | Android | Evidence |
|---|---|---|---|
| Multi-currency wallets (USD wallet, spread/fee/IOF, income split, send to wallet) | yes | being ported for 2.0 | `Core/Wallet`, `Scenes/Wallet`; no `wallet` folder in `android/.../ui` |
| Budgets tab (own tab, all-currencies chart and summary) | yes | being ported for 2.0 | `Scenes/BudgetsTab` |
| PDF statement (fatura) import: bank detect, installments 1..m, undo | built | yes | see warning below |
| Custom categories (user data, own groups, 155 icons) | yes | yes | `Core/Categories`; Android "custom categories A1–A7" |
| Wallet entries with repeat, installments, business-day rule | yes | being ported for 2.0 | `feat(wallet) B1–B3` |
| Side rail menu on iPad / open Duo | yes | n/a | `feat(ios): side rail menu` |
| Rename to Nituva | yes | yes | — |

**Warning found while checking (not part of this plan, flag to coordinator):** on
`release/v2.0.0` at 9524bc6e, iOS still hides statement import outside the Demo build
(`Finova/Sources/Scenes/Settings/SettingsView.swift:140-144`, `#if DEMO ... true #else false`).
Android shows it (`SettingsScreen.kt:80`, `STATEMENT_IMPORT_ENABLED = true`). Memory says the
2.0 decision is "on in all builds, PDF only". That decision is not committed for iOS yet.

### 1c. Coming in 2.0 (scope change, Arthur, 2026-12-10)
- Cloud sync (iCloud + Google Drive app folder, no server, iPhone ⇄ Android) — being built on
  `feature/cloud-sync`. **Ships in 2.0, gated in Plus.**
- Family groups (shared budgets) — also in 2.0, to be rebuilt on the new sync. **Not built yet.**
  Sold as the Family / Família tier (section 2b).
- Investments — cut 2026-12-08.

---

## 2. Tiers

### Rule 1: free stays useful
A person must be able to run their whole monthly money life in Free: transactions, cards,
installments, recurring, budget, history, notifications. That is what 1.7 is. Taking it away
would break trust and hurt store ratings. So **Free = 1.7, with ads.**

### Rule 2: pay for "more", not for "basic"
Paid features are the ones that save a lot of time or serve a smaller, heavier user.

### Proposed tiers

Naming: the second tier is **"Family"** in English and **"Família"** in pt-BR, in the store
product names (localized per storefront) and in app strings. "Nituva Plus" is the same in both.


| | **Free** | **Plus** | **Family / Família** (2.0) |
|---|---|---|---|
| Everything in 1.7 (1a above) | ✅ | ✅ | ✅ |
| Ads | yes (current 2 native slots) | **none** | none |
| Main BRL account | ✅ | ✅ | ✅ |
| Extra wallets (USD etc.) | — (main BRL account only) | unlimited | unlimited |
| FX income (1.7 feature) | ✅ | ✅ | ✅ |
| Custom categories | — (built-in categories only, always free) | unlimited | unlimited |
| PDF statement import | — | unlimited, many files at once | unlimited |
| Budgets tab | ✅ main currency | ✅ + all-currencies view | ✅ |
| Cloud sync (2.0) | — (local only; restore from an old cloud copy always works, see 5f) | ✅ one person, own devices, iPhone ⇄ Android | ✅ |
| Family group / shared budget | — (can join a group as a member, see 2b) | — (same) | ✅ owner + up to 5 members |

Why these lines:
- **Update 2026-12-15 (Arthur):** extra wallets, own categories and PDF import are **Plus only**.
  Free gets none of them and stays exactly like 1.7, with ads. This replaces the old Free counts
  (1 extra wallet, 5 own categories, 1 PDF import a month). The apps no longer read the Remote Config keys
  `free_extra_wallets`, `free_custom_categories`, `free_pdf_imports_per_month`, so they cannot
  open a free count (none is set in the live template either).
- **Ads → off in Plus.** This is the clearest value, and `docs/ads-plan.md` already says
  "No 'remove ads' purchase yet (could come with Pro later)". The ad-free switch already exists
  (`AdsManager` + `ads_disabled_uids`). Plus just becomes one more reason to skip ads.
- **Wallets:** a second currency is for a smaller group (people paid in USD). Plus only.
- **PDF import:** big time saver, and costly to keep working (bank layouts change). Plus only.
  Never block undo of an import already done.
- **Custom categories:** the built-in categories stay free. Own categories are Plus only.
- **Cloud sync (in 2.0, Plus):** it costs Arthur nothing in servers (iCloud/Drive are the user's
  storage), but it is the feature people pay for in every competitor. It is in Plus, not Family,
  so one person can back up their own data (Arthur's pick). Founders get it too. Keep a manual
  "backup to file" free forever, so data safety is never paywalled.
- **Sync paywall moment:** the paywall shows when a Free user taps "Turn on sync" in Settings.
  Never during setup or sign-in, and never as a nag on launch.
- **Family:** groups need sync, so Family includes everything in Plus. Details in 2b.

### 2b. Family / Família (ships in 2.0)

**What it includes**
- Everything in Plus, **for every member** of the group (no ads, wallets, PDF, categories, sync).
- Family groups: shared budgets and shared transactions, activity notes for members.
- Size: **owner + up to 5 members = 6 people**. Same size as Apple Family Sharing (organizer + 5)
  [13]. The Apple family and the Nituva group are **different sets of people**: a group can
  mix Apple families, Android users and strangers to Apple Family Sharing.
- **Only the buyer owns.** Only a device with a Family purchase of `ownershipType == .purchased`
  (iOS) or an owned Play purchase (Android) can create a group and write the "family until"
  record. Apple family members who got Family through Family Sharing (`.familyShared`) get
  **member-level access only**: Plus features on their own devices, and they can join the
  buyer's group, but they cannot own a group. Without this rule one purchase could open up to
  6 groups of 6.

**How members get it, with no server**
- Only the **owner** pays. The owner's device writes a "family until <date>" record into the
  group's shared space (same idea as the "plus until" record in 5d). Every member's app reads it
  and turns on Plus features plus the group. When the owner lapses, members fall back to their
  own tier (Free, Plus or Founder). Their own data stays (5f).
- Joining a group never needs a purchase. A Free user can accept an invite; the group's record
  gives them access while they are in it.
- Same fake-ability trade-off as 5d: a technical user could forge the record. Accept it.

**Founders**
- Founders keep Plus forever, for free. That does **not** include Family.
- A Founder can join anyone's family group for free (like any member).
- To **own** a group, a Founder buys Family. **Decided: A** (Arthur, 2026-12-10). Options were:
  - A. **Founders pay the normal Family price.** Their free Plus already has real value.
    Simple: no special offers. **Chosen.**
  - B. Founders get a discount (first year of Family at the Plus price). Needs Apple offer codes /
    Play promo codes handed out per user, which is hard without knowing who they are.

**Upgrade paths**
- Plus → Family: same Apple subscription group, Family = level 1, so the upgrade is instant with a
  prorated refund [13]. Play: replace `nituva_plus` with `nituva_family` using a subscription
  replacement mode (see 5b).
- Plus lifetime owner → Family: buys the Family subscription; lifetime stays and returns when
  Family ends.

**Apple Family Sharing and Google Play family**
- Apple Family Sharing gives the purchase to the Apple family (up to 6 people) automatically
  [13][14]. Google Play does not share subscriptions at all [30][31].
- Turning it on is **one-way**: it cannot be turned off later [13][14].
- With a Family tier, Family Sharing on **Plus** would give Plus to 6 people for R$ 79,90 and
  undercut Family. **Decided: A** (Arthur, 2026-12-10). Options were:
  - A. **Family Sharing OFF for Plus, ON for Family.** Family members on iPhone get the tier from
    Apple even before they join the group; Android members get it from the group record. Can
    still turn it on for Plus later; never the other way. **Chosen.**
  - B. ON for both. More generous, but Plus becomes a cheap family plan for Apple families, and it
    can never be undone.
- This replaces the earlier line in 5a that said "turn it on for Plus".

**The hard part: groups across iPhone and Android**
- iPhone-only groups can use CloudKit sharing (CKShare), as the 1.6.0 groups did.
- Android groups over Google Drive are **not confirmed possible**. The sync uses the Drive
  **app data folder**, and Google's docs say files there **cannot be shared** with other users
  (error `notSupportedForAppDataFolderFiles`) [35]. A group would need a normal shared Drive
  folder (a different scope and Google review), and an iPhone member on iCloud could not see it.
- **Update 2026-12-26: Family is on Android too** (Arthur reversed option A on 2026-12-17). Android groups
  live only in Google Drive. The rest of this section is history.
- **If Android groups slip** — **Decided: A** (Arthur, 2026-12-10). Options were:
  - A. **Ship Family in 2.0 on iPhone only.** Play shows no Family product; Android users can
    still buy Plus. Add Android to Family later. (it keeps Arthur's 2.0 date and
    never sells something that does not work). **Chosen.**
  - B. Hold Family on both platforms until Android groups work. Same product everywhere, but no
    Family in 2.0.
- Whatever ships, the Family paywall must say "iPhone and iPad" if Android is not ready. Apple
  3.1.2 says the paywall must clearly describe what the user gets for the price [12], and Play's
  subscription policy requires clear, accurate offer terms [29]. Promising Android groups that
  do not exist breaks both.

### Ads and paid tiers together
- Free: ads stay exactly as in 1.7 (2 native slots, 3-day grace, Remote Config switch).
- Plus/Family/Founder: `AdsManager.shouldShowAds` returns false. The ads SDK must **not start**,
  and the tracking note / ATT prompt / UMP form must not show (same path as `ads_disabled_uids`).
- If an entitlement check is unknown (first launch, offline, no cache): show no ads until it is
  known. Never show an ad to someone who paid.
- A paywall is never shown in the middle of a flow (same rule as ads). Show it only when the user
  taps a locked thing, and from a "Nituva Plus" row in Settings.

---

## 3. Prices

Prices read 2026-12-10. Numbers in brackets point to Sources.

| App | Free tier | Paid price | Trial | Notes |
|---|---|---|---|---|
| Mobills (BR) | yes, limits UNVERIFIED | R$ 99,90/ano on own site [1]; App Store items R$ 14,90 to R$ 199,90, periods not shown [2] | yes, length UNVERIFIED | reports, all cards, plan |
| Organizze (BR) | no | Manual R$ 39/mês or 12× R$ 29,90/ano; Conectado R$ 49 / 12× 39,90; Plus R$ 79 / 12× 69,90 [3] | 7 days, no card [3] | bank links (Open Finance) in higher plans |
| Minhas Economias (BR) | yes (free app + IAP) [4][5] | "Meu Clube" R$ 24,90/mês; yearly items R$ 119 to R$ 199,90; what it unlocks UNVERIFIED [5][6] | UNVERIFIED | now part of TradeMap plans [6] |
| YNAB (US) | no | US$ 14.99/mo or US$ 109/yr [7] | 34 days [7] | |
| Copilot Money (US) | no | US$ 9/mo or US$ 109/yr (promo, "limited time") [8] | 1 month [9] | |
| Monarch Money (US) | no | US$ 14.99/mo or US$ 99.99/yr [10] | about 7 days [10] | |
| Guiabolso (BR) | — | shut down Nov 2022 [11] | — | |

What this says:
- Brazilian apps charge R$ 8 to R$ 40 a month. US apps charge about US$ 100/yr.
- The pricier BR plans sell **bank links** (Open Finance). Nituva has no server and no bank link;
  its pitch is "private, on your phone, import your fatura PDF". So it should sit **at or below
  the cheapest** paid BR option (Mobills ≈ R$ 8,30/mês on yearly).
- R$ 9,90/mês and R$ 79,90/ano are below Mobills and Organizze. Checked against [1][3].

### Proposed prices (store price points, taxes included in BRL)

| Product | BRL | USD | Notes |
|---|---|---|---|
| Plus monthly | R$ 9,90 | US$ 4.99 | below Mobills/Organizze monthly |
| Plus yearly | R$ 79,90 | US$ 39.99 | the one to push. Both stores require the billed amount (R$ 79,90/ano) to be the biggest price; "≈ R$ 6,66/mês" may only appear smaller [13][29] |
| Plus lifetime (non-consumable) | R$ 199,90 | US$ 79.99 | for people who hate subscriptions; excludes Family |
| Family monthly | R$ 14,90 | US$ 7.99 | up to 6 people |
| Family yearly | R$ 119,90 (7-day trial) | US$ 59.99 | the one to push; 1.5× Plus yearly, = R$ 20/person/yr at 6 |
| Family lifetime | none | none | a lifetime group would have no end and no ongoing revenue; keep Family a subscription |

USD prices raised 2026-12-15 (Arthur confirmed): Plus US$ 4.99 / 39.99 / 79.99 lifetime, Family
US$ 7.99 / 59.99 (were 2.99 / 24.99 / 59.99 and 4.99 / 39.99). Brazil prices did not change.

Why these Family prices: 1.5× Plus is the usual step for family plans; at 3+ people it is
cheaper than Plus each. Still far below Organizze's cheapest plan per person [3]. UNVERIFIED that
1.5× is "usual"; it is my estimate, not a source.

- **Free trial:** 7 days on yearly only (Plus and Family). Apple gives one trial per
  subscription group, so someone who trialled Plus gets no Family trial.
- Trial details: (Apple introductory offer / Play free-trial offer).
  Apple: one introductory offer per subscription group per customer [13]. Play: trials can run
  3 days to 3 years, and Play checks for a payment method before the trial starts [27][28].
  7 days matches Organizze and Monarch [3][10].
- Why low: Nituva has very few ratings and no brand yet. Price to convert, not to maximise. Raise
  later for new buyers only (both stores let existing subscribers keep their price).
- Store fees: join the Apple Small Business Program. In Brazil since the CADE agreement: 10% commission for small-business members + a separate 5% Apple payment fee [21][22]. Google Play: 15% on subscriptions in Brazil [24].
- Brazil law (CDC art. 49) gives a 7-day right to cancel purchases made outside a shop [34]. Whether it applies to app-store subscriptions is UNVERIFIED; the stores handle refunds anyway.
- USD prices are for the US/international storefronts. Let the stores auto-convert the rest.

---

## 4. Existing users (1.7 and earlier)

### 4a. Rules that do not change
- Nothing a 1.7 user has today is taken away. Everything in 1a stays free for everybody (that is
  the Free tier anyway).
- Data is never locked. Read, edit and export always work (see 5f).
- No silent change: the first launch of the paywall version shows a one-time sheet that says what
  changed and what they get.

### 4b. Options for the "thank you"

| Option | What they get | Good | Bad |
|---|---|---|---|
| A. Founder unlock (my pick) | Plus forever, free (no ads, all 2.0 features). Not Family. | Simple, generous, builds goodwill and reviews; user base is small so lost revenue is small | Gives away the lifetime product to everyone who installed before the cutoff |
| B. Free Plus for 12 months, then Free | Plus until a date, then normal Free (with ads) | Some will convert later | Needs a "your gift ends" message; feels like a bait for some; more code (end date, reminders) |
| C. Grandfather only (nothing extra) | Just keep 1.7 features + ads | Zero cost | Users who installed for an ad-free future get nothing; weaker story |

Pick **A**, with the cutoff = the 2.0 release date (the paywall version). Anyone with an
account created before that date is a Founder. Reason: the base is small (6 App Store ratings),
(memory note from earlier sessions; Arthur should confirm the current count in App Store Connect), so the money lost is small, and loyal early users are the best source of reviews and word of
mouth. Founders see the Family upsell (section 2b).

Data to collect before choosing (Arthur can get these, I cannot):
- Active users per version: App Store Connect → Analytics → Metrics → "Active devices" by app
  version; Play Console → Statistics → "Active devices" / "Installed audience" by app version.
- Total accounts and accounts active in the last 30 days: Firebase console → Authentication →
  Users (creation date, last sign-in); Firebase Analytics → active users if enabled.
- AdMob revenue per month (AdMob → Reports). This is what Founder unlock gives up per user.

If active users are tiny (say < 500), A costs almost nothing. If it is in the tens of thousands,
reconsider B.

### 4c. How the app knows "existing user" with no backend

| Signal | iOS | Android | Trade-offs |
|---|---|---|---|
| **Firebase Auth account creation date** (`user.metadata.creationDate` / `creationTimestamp`) | ✅ | ✅ | Same on both platforms. Sign-in is required, so every user has one. Survives reinstall and new phone. Set by Google's servers, so the user cannot fake it without modifying the app. Cached after sign-in, so works offline. Lost if the user deletes the account and makes a new one. **Best signal.** |
| `AppTransaction.originalPurchaseDate` (StoreKit 2) | ✅ | — | Date the Apple ID first got the app; same after reinstall [16]. Signed by Apple. Good second check on iOS. In sandbox **and TestFlight** it is always 2013-08-01, so every tester looks like a Founder [16][17]. May need network the first time [18]. |
| `AppTransaction.originalAppVersion` | ✅ | — | **Do not use alone.** It returns the build number (CFBundleVersion), not 1.7.0. In this repo the build number restarts per version: 1.7.0 and 2.0.0 are **both build 8** (checked in `project.pbxproj` on both branches; Xcode Cloud may also stamp its own numbers). So "8" cannot tell 1.7 from 2.0. In sandbox and TestFlight it is always "1.0" [15][17]. Apple's own business-change example uses this field [20], so the build-number problem matters. |
| Play first-install time (`PackageInfo.firstInstallTime`) | — | ✅ | "The time at which the app was first installed" [33]. Very likely resets on reinstall or a new phone (UNVERIFIED). Weak. Play has no `AppTransaction` equivalent in the docs reviewed. |
| Age of local data (oldest transaction `created_at`) | ✅ | ✅ | Users can type old dates; resets on reinstall. Use only as a hint. |
| Manual list in Remote Config (`founder_uids`) | ✅ | ✅ | Arthur adds UIDs by hand for support cases (deleted and remade account). Same pattern as `ads_disabled_uids`. |

Rule: **Founder = Firebase creation date < cutoff, OR (iOS) originalPurchaseDate < cutoff, OR
UID in `founder_uids`.** Store the result in the Keychain (iOS) / encrypted prefs (Android) once
true, so it never flips back.

Never resolve a Founder to Free by accident (fix 2026-12-15, after a test login showed Free):
- The app remembers each account's creation date once Firebase gives it. If Firebase later gives
  the user without the date, the remembered date counts, and the app reloads the account once.
- While no date is known at all, an install from before 2.0 (iOS: Documents folder date;
  Android: `firstInstallTime`) counts as Founder for that launch only. It is never stored.
- iOS keeps the Founder flags in the Keychain and a second copy in UserDefaults, and writes a lost
  copy back. If Firebase has not loaded its user yet (a background launch before first unlock),
  iOS uses the uid the app saved at sign-in.

Risk: a determined user can patch the app to unlock. Accept it. With no server, every on-device
unlock can be patched. The money at risk is small, and the store receipts still protect real
purchases.

---

## 5. Tech

### 5a. iOS — StoreKit 2
- Products: one subscription group "Nituva Plus" with levels: Family (level 1),
  Plus yearly / monthly (level 2). Plus lifetime is a non-consumable.
- `EntitlementStore` (new, `Core/Purchases/`): on launch and on `Transaction.updates`, loop
  `Transaction.currentEntitlements`, verify (`VerificationResult.verified`), and set
  `tier = .free | .plus | .familyOwner | .familyMember` (+ `isFounder`). A Family entitlement with
  `ownershipType == .familyShared` maps to `.familyMember`, never `.familyOwner` (see 2b). Publish changes so screens and `AdsManager`
  react.
- Paywall: SwiftUI `SubscriptionStoreView` inside a UIKit host is fastest and already shows the
  legal text Apple wants; or a custom UIKit screen built with the design system.
- Restore: "Restore purchases" button calls `AppStore.sync()`. Required by review.
- Family Sharing: see 2b. Pick: **OFF for Plus and Plus lifetime, ON for Family.** Once on for a
  product it **cannot be turned off** [13][14]. Shared copies show
  `ownershipType == .familyShared`; handle revocation.
- Offline: Apple's docs do not say how `currentEntitlements` behaves offline (UNVERIFIED) [19],
  and `AppTransaction.shared` "may require network" [18]. So cache the last tier with its expiry
  date and trust the cache until it expires + 3 days grace.
- Testing: StoreKit configuration file in Xcode for unit/UI tests; sandbox for real flows.

### 5b. Android — Google Play Billing
- Products: subscription `nituva_plus` with base plans `monthly`, `yearly` (+ free-trial offer on
  yearly); one-time product `nituva_plus_lifetime`; subscription `nituva_family` with base plans
  `monthly`, `yearly` (+ free-trial offer on yearly). The app sells both since
  2026-12-26; Family also needs Remote Config `family_offer_enabled`.
- Plus → Family is a subscription replacement with `CHARGE_FULL_PRICE`: Plus ends at once, the Family
  price is charged at once, and the unused Plus time is added to Family. Google suggests
  `CHARGE_PRORATED_PRICE` for a higher tier, but only allows it when the price per unit of time goes up.
  The app cannot see if the old plan is monthly or yearly, and Plus monthly → Family yearly is almost
  the same price per month, so that mode could fail in some countries [28]. No second free trial.
- Lifetime Plus, Founders and gifts have no subscription to replace: a normal Family purchase.
- Family ends: no new group can be made. Groups that exist stay, sync and keep their data (same on iOS).
- `EntitlementRepository`: `BillingClient` + `queryPurchasesAsync` on start and in
  `onPurchasesUpdated`; **acknowledge** every purchase within 3 days or Google refunds it.
- No server means no Real-time Developer Notifications. Google's guide says to call
  `queryPurchasesAsync()` once connected and again in `onResume()`, and to grant access only in
  state PURCHASED [32].
- Restore: no button strictly needed (Play restores by account), but add "Restore purchases"
  that calls `queryPurchasesAsync`, so both apps match.
- No family sharing: Play Family Library does not share in-app purchases, and a family payment
  method cannot pay for subscriptions [30][31].
- Offline: Google gives no offline guidance for apps without a backend (UNVERIFIED). Cache the
  last tier + expiry locally, as on iOS.
- Signature check on device: verify the purchase signature with the app's public key. Weak (key
  is in the app), but stops casual fakes.

### 5c. One rule for both: what is locked, exactly
A small `Feature` enum with `isAvailable(_:)` in one place per platform:
`.extraWallets(count)`, `.pdfImport`, `.customCategories(count)`, `.allCurrencyBudgets`,
`.cloudSync`, `.familyGroup`, `.noAds`. Every gate calls it. Tests cover every gate.

### 5d. Cross-platform
**Sync makes this matter now.** A user who pays on iPhone and syncs with an Android phone would
find sync locked on the Android side. **Decided: A** (Arthur, 2026-12-10). Options were:
- A. **Plus on one device unlocks sync for the whole sync space.** The paying device writes a
  small "plus until <date>" record into the login's sync space; the other device reads it and
  allows sync (other Plus features stay per platform). This works because sync uses **one store
  per login**: an iPhone and an Android phone can only sync together when both are on Google
  Drive (`accounts/<uid>/…`), since Android cannot read iCloud (see the `feature/cloud-sync`
  decisions). So the record lives in that shared Drive space. iPhone-only users on iCloud keep it
  in their CloudKit zone, where only Apple devices read it. Easy to fake for a technical user,
  but fair to real users. **Chosen.**
- B. Each platform needs its own Plus. Simple and strict, but feels unfair, and iPhone ⇄ Android
  sync is a headline perk.

Apart from sync, App Store and Play purchases do not move between platforms. Without a server, a person who pays on
iPhone and also uses Android pays twice. Say so in the FAQ. (Later, a tiny server or Firebase
Function could link purchases to the Firebase UID. Out of scope now.)

### 5e. Store rules that matter (from the sources)
- **Apple 3.1.1:** any unlock inside the app must use In-App Purchase [12].
- **Apple 3.1.2(a):** a subscription must give ongoing value and work on all the user's devices.
  When moving to subscriptions, "you should not take away the primary functionality existing
  users have already paid for" [12]. 1.7 users paid nothing, so this rule does not strictly apply,
  but this plan keeps everything anyway.
- **Apple 3.1.2(c) and the subscriptions page:** before purchase show the name, duration, what is
  included, the full renewal price (biggest price on screen), trial length and the price after the
  trial, a restore button, and links to Terms of Use (EULA) and Privacy Policy, in the app and the
  store listing [12][13].
- **Apple groups:** one group for the app. One subscription per group per user. Upgrade = at once
  with prorated refund; downgrade = at next renewal [13]. So Family is level 1,
  Plus is level 2, in the same group.
- **Play policy:** show price, billing period, renewal terms, trial length and when the trial
  turns paid; the monthly equivalent of a yearly plan must not be the main price; no extra steps
  to see the terms; a visible close button; an easy way to cancel in the app [29].
- **Play offers:** base plans `monthly` / `yearly`; trial offer for new customers; keep "one free
  trial per app" on [27][28].
- Own rule (not a store rule): never show the paywall inside a flow or on first launch.

### 5f. When a subscription lapses (never lock data)
- All data stays. Read, edit, delete and export always work.
- Extra wallets made on Plus: still visible and editable; adding a new one is blocked.
- Own categories made on Plus: keep working on old and new transactions; creating more is blocked.
- PDF import: past imports stay; undo still works; a new import shows the paywall.
- Cloud sync: stops sending and receiving; local data stays; a banner says sync is paused and
  how to turn it back on. Never delete the cloud copy on lapse (see `sync-safety-invariants`).
- **Restore is never paywalled:** a lapsed or Free user on a new phone can still do a one-time
  download of their existing cloud copy. Only ongoing sync is Plus. Otherwise their own data
  would be locked in the cloud.
- Two devices, one lapses (5d decided A): sync keeps running on every device while **any**
  device in the sync space has a valid "plus until" record. Sync pauses on all devices once
  every record has expired.
- On resubscribe, a normal full pull runs first (hydration rules), never a blind push.
- Ads come back.
- Floor: **read-only is the minimum, and this plan is above it** (editing stays open).

---

## 6. Rollout

### Version
- **2.0 ships the paywall** (Arthur's call, 2026-12-10). Founder cutoff = 2.0 release date.
- Every 1.7 (or older) user is a Founder, so they get all 2.0 features free and lose nothing.
- New users after 2.0 see the paywall only when they tap a Plus feature.
- Risk: 2.0 is already big (rename, wallets, PDF, categories). Adding purchases adds more to test
  before release. Keep it safe with a Remote Config switch `paywall_enabled` (default true): if
  purchases break after release, turn it off and every user gets Plus until the fix ships.
- Android ships 2.0 with the **same features as iOS** (wallets and Budgets tab are being ported
  now; Arthur, 2026-12-10). Android Plus gates exactly what iOS Plus gates. No Android fallback.

### A/B test or not
No A/B test at launch. The user base is too small for a significant result. Instead:
- Put prices and limits in Remote Config only where the stores allow (the free counts for PDF
  imports, categories and wallets are fixed at 0 in the app; prices cannot — they live in
  the stores).
- Revisit after 60 days with the numbers below.

### What to measure (Firebase Analytics events, no personal data)
- `paywall_shown` (with source: settings / wallet / pdf / categories / ads)
- `trial_started`, `purchase_completed` (product id), `purchase_restored`
- Conversion = purchases / paywall_shown; trial → paid rate (App Store Connect → Subscriptions;
  Play Console → Monetize → Subscriptions)
- Churn and refunds from the same store pages
- AdMob revenue before vs after (Free users only)
- Store rating trend after 2.0 (watch for "they took X away" reviews)

### Rough effort (coding + tests only, AI-assisted, not a date)

| Work | iOS | Android |
|---|---|---|
| Entitlement store, product loading, purchase, restore, cache | 2 days | 2–3 days |
| Paywall screen (+ legal text, en + pt-BR) | 1–2 days | 2 days |
| Feature gates (wallets, PDF, categories, budgets view, ads) + lapse rules | 2 days | 2 days |
| Founder detection + one-time "what changed" sheet | 1 day | 1 day |
| Sync gate: turn-on paywall, pause on lapse, free restore, shared "plus until" record | 1–2 days | 1–2 days |
| Tests (StoreKit config / Play billing fakes, gate tests) | 1–2 days | 1–2 days |
| Family tier: products, upgrade path, "family until" record, member access, paywall copy (not the groups feature itself) | 2 days | 2 days |
| **Total** | **~10–13 days** | **~11–14 days** |

**Not in these totals, and a risk to the 2.0 date:** the family groups feature itself (rebuild
on the new sync, iPhone sharing via CKShare), and Android groups, which need a normal shared Drive
folder instead of the app data folder [35], a new Google OAuth scope, and possibly Google's
verification review for that scope (UNVERIFIED how long it takes). Size that work with the sync
team before promising Family on Android in 2.0.

Not counted: App Store Connect / Play Console product setup, tax/banking forms, screenshots,
App Review back-and-forth. These need Arthur.

---

## 7. Web payments (research, 2026-12-10)
Full research, fees, tax, link-out rules by country, entitlement tools and privacy:
`docs/web-payments.md`.
- At R$ 9,90 the store path leaves Arthur R$ 8,42. A web sale with Stripe + Pix leaves R$ 9,71:
  R$ 1,29 more, but **only if the buyer reaches the website without an in-app link**. A sale
  that starts from the iOS link-out in Brazil still pays Apple 10% and leaves R$ 8,72 (about
  R$ 0,30 more). Android in Brazil cannot link to the web at all.
- The web path adds a company (CNPJ) + NFS-e per sale, VAT abroad, a third-party entitlement
  service (RevenueCat) and privacy changes. In-app links to the web are allowed only in the US,
  EU, Brazil (iOS only, not for users under 18) and Japan, each with its own fee; banned
  elsewhere.
- **Decided: A** (Arthur, 2026-12-10): 2.0 sells only through the App Store and Google Play.
  Revisit at about 300 paying users or many Pix requests.

## Decisions (Arthur, 2026-12-10)
1. Paid tiers: **Plus and Family / Família, both in 2.0** (Arthur, 2026-12-10).
2. Existing users: **Founders get Plus forever** (cutoff = 2.0 release date). Before launch,
   still check active users per version and AdMob revenue (section 4b).
3. Paywall version: **2.0**.
4. Lifetime purchase: **offered** (R$ 199,90 / US$ 79.99).
5. Cloud sync: **in Plus, ships in 2.0** (scope change 2026-12-10).
6. Android 2.0 has the same features and the same gates as iOS.
7. Plus on one platform unlocks sync on the other (5d, A): "plus until <date>" record in the
   user's Drive space (`accounts/<uid>/`); sync runs while any device has a valid record.

8. Founders and Family (2b, A): Founders pay the normal Family price.
9. Apple Family Sharing (2b, A): off for Plus and Plus lifetime, on for Family.
10. If Android groups slip (2b, A): Family ships on iPhone only in 2.0; Android shows no Family
    product (`nituva_family` created in Play Console but not offered). **Reversed 2026-12-17: Family is
    on Android too.**
11. Family prices: R$ 14,90/mês, R$ 119,90/ano with a 7-day trial on yearly; US$ 7.99 / US$ 59.99 (raised 2026-12-15);
    no lifetime.

12. Web payments (section 7, A): App Store and Google Play only in 2.0. Revisit at about 300
    paying users or many Pix requests.

## Open facts
- Is Arthur in Apple's Small Business Program? Unknown. It decides the net per R$ 9,90 sale in
  Brazil: **R$ 8,42** in the program vs **R$ 7,33** without it (26% instead of 15%, first year;
  10% + 5% after a subscriber's first year). Check App Store Connect → Agreements, Tax, and
  Banking / Small Business Program; enrol before 2.0 if not.
- Is Arthur enrolled in Google Play's 15% service-fee program? Unknown. Subscriptions are 15% on
  Play anyway, but the **Plus lifetime** purchase (a one-time product) is 15% only inside that
  program; outside it the standard fee is higher [24]. Check Play Console → the 15% service fee
  program (it needs an account group set up); enrol before 2.0 if not.

## Sources
All read 2026-12-10 by a research subagent. "Search result, not opened" = less reliable.
1. https://www.mobills.com.br/planos/
2. https://apps.apple.com/BR/app/id921838244
3. https://www.organizze.com.br/planos
4. https://www.minhaseconomias.com.br/
5. https://apps.apple.com/br/app/minhas-economias/id520869873
6. https://trademap.com.br/loja
7. https://www.ynab.com/pricing
8. https://www.copilot.money/pricing
9. https://www.copilot.money/faq
10. https://www.monarch.com/pricing
11. https://www.mobiletime.com.br/noticias/27/10/2022/guiabolso-vai-encerrar-sua-operacao-em-novembro/ (search result, not opened)
12. https://developer.apple.com/app-store/review/guidelines/
13. https://developer.apple.com/app-store/subscriptions/
14. https://developer.apple.com/documentation/storekit/supporting-family-sharing-in-your-app
15. https://developer.apple.com/documentation/storekit/apptransaction/originalappversion
16. https://developer.apple.com/documentation/storekit/apptransaction/originalpurchasedate
17. https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox
18. https://developer.apple.com/documentation/storekit/apptransaction/shared
19. https://developer.apple.com/documentation/storekit/transaction/currententitlements
20. https://developer.apple.com/documentation/storekit/supporting-business-model-changes-by-using-the-app-transaction
21. https://developer.apple.com/app-store/small-business-program/
22. https://developer.apple.com/support/app-distribution-in-brazil/
23. https://developer.apple.com/help/app-store-connect/manage-app-pricing/set-a-price/
24. https://support.google.com/googleplay/android-developer/answer/112622
25. https://support.google.com/googleplay/android-developer/answer/138000
26. https://support.google.com/googleplay/android-developer/answer/6106161
27. https://support.google.com/googleplay/android-developer/answer/12154973
28. https://developer.android.com/google/play/billing/subscriptions
29. https://support.google.com/googleplay/android-developer/answer/9900533
30. https://support.google.com/googleplay/answer/7007852
31. https://support.google.com/googleplay/answer/15775614 (search result, not opened)
32. https://developer.android.com/google/play/billing/integrate
33. https://developer.android.com/reference/android/content/pm/PackageInfo
34. https://www.planalto.gov.br/ccivil_03/leis/l8078compilado.htm
35. https://developers.google.com/workspace/drive/api/guides/appdata (read 2026-12-10)

Code evidence: branches `release/v1.7.0` (3d76ae82) and `release/v2.0.0` (9524bc6e), files named
in section 1.
