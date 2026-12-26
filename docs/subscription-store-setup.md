# Nituva Plus — what Arthur sets up in the stores (2.0)

The app code is on branch `claude/subscriptions-acf4d3`. The ids below must match the code exactly
(`Finova/Sources/Core/Purchases/PurchaseProducts.swift`, `android/.../domain/purchases/EntitlementPolicy.kt`).
Prices and decisions: `docs/subscription-plan.md`.

## A. App Store Connect (iOS)

1. Agreements, Tax, and Banking: the **Paid Apps** agreement must be active (bank + tax forms).
2. Small Business Program: enrol if not yet (15% instead of 30%; Brazil 10% + 5%).
3. App → Monetization → **Subscriptions** → create one group:
   - Reference name: `Nituva Plus`. Group display name (localize): en "Nituva Plus", pt-BR "Nituva Plus".
4. In that group, create 4 auto-renewable subscriptions:

   | Product ID | Reference name | Duration | Level | Price (BRL / USD) | Family Sharing |
   |---|---|---|---|---|---|
   | `com.arthurrios.FinanceApp.family.yearly` | Family Yearly | 1 year | 1 | R$ 119,90 / US$ 59.99 | **ON** |
   | `com.arthurrios.FinanceApp.family.monthly` | Family Monthly | 1 month | 1 | R$ 14,90 / US$ 7.99 | **ON** |
   | `com.arthurrios.FinanceApp.plus.yearly` | Plus Yearly | 1 year | 2 | R$ 79,90 / US$ 39.99 | OFF |
   | `com.arthurrios.FinanceApp.plus.monthly` | Plus Monthly | 1 month | 2 | R$ 9,90 / US$ 4.99 | OFF |

   - Level 1 = Family (higher), level 2 = Plus. Both Family items on level 1, both Plus on level 2.
   - Family Sharing can never be turned off once on. Turn it on **only** for the two Family items.
   - Display names (localize): en "Nituva Plus (yearly)" / pt-BR "Nituva Plus (anual)", etc.;
     Family: en "Nituva Family", pt-BR "Nituva Família".
5. Introductory offer: **7-day free trial** on `plus.yearly` and `family.yearly` only (new subscribers).
6. In-App Purchases → create 1 **Non-Consumable**:
   - `com.arthurrios.FinanceApp.plus.lifetime`, "Nituva Plus Lifetime", R$ 199,90 / US$ 79.99,
     Family Sharing **OFF**.
7. Each product needs a review screenshot (the paywall) and a description, then "Submit with the
   next app version" (attach them to the 2.0 build in the version page → In-App Purchases and
   Subscriptions).
8. App Store listing: add the Terms of Use (EULA) link and the Privacy Policy link in the app
   description (Apple rule 3.1.2). The app uses Apple's standard EULA and
   https://nituva.com/privacy (change `PurchaseProducts.termsURL/privacyURL` if the
   Nituva site gets its own pages).
9. Testing: Xcode uses `FinovaTests/Nituva.storekit` (no App Store needed). For sandbox on a phone,
   create a Sandbox Tester (Users and Access → Sandbox). Note: in sandbox and TestFlight every tester
   is NOT a Founder by the App Store date (the app ignores that date there); Founder comes from the
   Firebase account date.

## B. Google Play Console (Android)

1. Payments profile active; enrol in the **15% service fee** program (needed for the lifetime
   one-time product to be 15%).
2. Monetize → Products → **Subscriptions** → create `nituva_plus` ("Nituva Plus"):
   - Base plan `monthly`: auto-renewing, 1 month, R$ 9,90 / US$ 4.99.
   - Base plan `yearly`: auto-renewing, 1 year, R$ 79,90 / US$ 39.99.
   - Offer on `yearly`: id `yearly-trial`, eligibility "New customer acquisition — never had this
     subscription", phase "Free trial 7 days". Keep "one free trial per app" on.
3. Create subscription `nituva_family` ("Nituva Família") with base plans `monthly` R$ 14,90 /
   US$ 7.99 and `yearly` R$ 119,90 / US$ 59.99 (+ 7-day trial offer). Active. The app
   sells it when Remote Config `family_offer_enabled` is `true` (Decision 10 was reversed 2026-12-17).
4. Monetize → Products → **In-app products** → `nituva_plus_lifetime` ("Nituva Plus Lifetime"),
   R$ 199,90 / US$ 79.99, active.
5. Monetize → Monetization setup → **Licensing**: copy the base64 public key. Put it in
   `~/.gradle/gradle.properties` on the release machine as `nituvaPlayLicenseKey=MIIB...`
   (not in git). Without it the app skips the purchase signature check.
6. Testing: Setup → License testing → add tester Gmail accounts (test cards, no real charge).
   Purchases only work in a build installed from a Play test track (internal testing).

## C. Firebase Remote Config (both apps, same keys)

| Key | Type | Value at launch | What it does |
|---|---|---|---|
| `founder_cutoff` | String | **the 2.0 release date**, e.g. `2027-01-20` | accounts made before it are Founders (Plus forever) |
| `paywall_enabled` | Boolean | `true` | `false` = kill switch: everybody gets Plus (use if purchases break) |
| `founder_uids` | String | empty | comma list of UIDs that are Founders by hand (support cases) |
| `family_offer_enabled` | Boolean | `false` | shows the Family tab on the paywall of BOTH apps (Android from the build after versionCode 26). Turn on only when family groups ship |
| `free_extra_wallets` | Number | not used: the app does not read it (removed 2026-12-15) | free extra wallets. Plus only since 2026-12-15 |
| `free_custom_categories` | Number | not used: the app does not read it (removed 2026-12-15) | free own categories. Plus only since 2026-12-15 |
| `free_pdf_imports_per_month` | Number | not used: the app does not read it (removed 2026-12-15) | free PDF imports a month. Plus only since 2026-12-15 |

## D. Launch-day checklist

1. Set Remote Config `founder_cutoff` to the real release date **on launch day**, and publish.
   (Until then the app uses 2027-01-15 for this launch only, and never stores a Founder from that
   fallback. Any account made before 2026-12-12 is always a Founder, even offline.)
2. Check that all 5 iOS products and the 2 Play products are "Ready to Submit" / "Active".
3. Buy each plan once with a sandbox / license tester on a real phone; then Restore.
4. If purchases break after release: set `paywall_enabled` = `false` (everybody gets Plus) until the fix ships.
