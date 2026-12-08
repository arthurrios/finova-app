# Plan: the all-wallets "Budgets" tab (Finova 2.0)

Status: PLAN ONLY. No app code changes. Arthur answered Q1-Q7 on 2026-12-08: all picks (Q1 B, Q2 B, Q3 A, Q4 A, Q5 A, Q6 A, Q7 A). No question is open. Written 2026-12-08 on `claude/budget-tab-plan-a076ad`
(its base already contains `feature/usd-wallet` at `6623e6e3`). Another session builds it.

Decision source: Arthur, option A, 2026-12-08 (see "What Arthur asked" below).
The repo has no `CLAUDE.md`; this plan follows the project memory rules (build
`Finova.xcworkspace`, `FinovaTests` scheme, compare full-suite failures with the base branch).

---

## 1. What Arthur asked (option A)

- The 2nd tab becomes **Budgets** for ALL wallets.
- ~~Top: chip row `All · R$ · US$ · € …`.~~ CHANGED 2026-12-08 (Arthur, after the previews): no new
  component in the middle of the screen. The tab uses the **header account switch** that the
  dashboard already has (see §2a). Its items are `All`, `R$`, `US$`, `€`…, main account first.
- **All**: one chart, one bar per month. Each wallet currency is a coloured segment. Amounts are
  converted to R$. Future months show the projection. Tap a month = breakdown per wallet.
- **A currency item**: the current budget history screen, same look, in that currency, with its
  projection.
- Each currency's budget settings (the screen behind the card's gear) open from this tab.
- The month budget card loses its budget-history button. Everything else on the card stays.
- Each currency keeps its own budget history.
- Projection conversion uses today's rate, and the UI says so.

## 2a. The picker is the header account switch (not a chip row)

Where it lives (on `feature/usd-wallet`, `6623e6e3`, read-only for this plan):
- Component: `AccountSwitcher` in `Finova/Sources/Scenes/Wallet/WalletUI.swift` (~L366-470). One capsule
  button in the header (`US$ ▾`, gray100 fill, gray300 border, `Metrics.spacing9` high). Tap opens a
  `UIMenu`: one row per account (name, balance as subtitle, currency glyph, check on the active one),
  then an inline "Gerenciar carteiras" row. Press-drag-release also selects.
- Data: `AccountSwitcher.accounts()` = main balance (`id nil`), then **each wallet** (by
  `balancesByCurrency()`). `chipTitle` = currency symbol, plus the wallet's short name when two wallets
  share a currency (`US$ Wise`). `accountCount < 2` hides it (`DashboardView.refreshAccountSwitcher`, L770).
- Dashboard use: `DashboardView.swift` L178 (`AccountSwitcher(compact: true)`), L264-269 (in
  `headerItemsView`, left of the bell, L460-462), `onSelect` → `didSelectAccount`, `onManage` →
  Carteiras tab. `DashboardViewController.swift:1472` refreshes it.

What is missing for the Budgets tab:
1. **No "All" item.** The menu only lists accounts.
2. **It lists wallets, not currencies.** Budgets are per currency (§2).

Smallest change (one component, no new view):
- Add a `Mode` to `AccountSwitcher`: `.accounts` (today, unchanged on the dashboard) and `.budgets`.
- `.budgets` builds its rows from a new `AccountSwitcher.budgetItems()`:
  `All` first (title "Todas as carteiras", glyph `square.stack`, subtitle = month used/plan in R$),
  then one row per **currency**, main first (title "Conta principal" / "Dólar"…, subtitle = month
  used/plan in that currency). The button title is `Todas` or the currency symbol.
- `onSelect` gets a small enum (`.all` / `.currency(String)`) instead of `String?` in `.budgets` mode.
- The "Gerenciar carteiras" row stays (same action: Carteiras tab).
- Hidden when there is only one currency (same rule as today, counted per currency).
Arthur approved this on 2026-12-08 (Q6 = A, Q7 = A).

In the Budgets tab header: `ORÇAMENTOS` + subtitle (the picked item's name) on the left; on the right
the switch, the eye, the gear. Same place as on the dashboard.

## 2. One fact that changes the picker items

Budgets are **per currency, not per wallet**. `WalletBudgets.swift` header: "One budget per wallet
currency … Wallets of one currency share it." (Arthur, 2026-12-02, usd-wallet plan §5, Q4.)
So the picker items are **one per currency**: two USD wallets give one `US$` item. Its label is the
currency symbol (`ForeignCurrencyService.symbol(for:)`), main currency first.

## 3. Where things are today (file map)

### iOS

| What | File | Notes |
|---|---|---|
| Budget history screen (UIKit shell) | `Finova/Sources/Scenes/BudgetHistory/BudgetHistoryViewController.swift` | Glass back button + title + subtitle header (L18-145), hosts SwiftUI |
| Budget history SwiftUI content | `Finova/Sources/Scenes/BudgetHistory/BudgetHistoryContentView.swift` | Chart card L196+, forecast readout L297, forecast card L491, legend L423-474 |
| Budget history view model | `Finova/Sources/Scenes/BudgetHistory/BudgetHistoryViewModel.swift` | `init(ledgerScope:filter:monthAnchor:service:reference:defaults:)` L73, `load()` L94 |
| History data seam | `Finova/Sources/Core/Services/BudgetHistoryService.swift` | `protocol BudgetHistoryReading` L12 (`history`, `expenses`, `forecast`). `BudgetHistoryService` reads ONLY the main tables (`Transactions`, `Budgets`, `BudgetAllocations`) |
| History models | `Finova/Sources/Core/Models/BudgetHistory.swift`, `BudgetHistoryForecast.swift` | `BudgetForecastMonth` L14, `BudgetForecastFigures` L94, `BudgetForecast` L140 |
| Projection | `BudgetHistoryService.forecast` (~L113-141), `Finova/Sources/Core/Models/AllocationBalanceProjection.swift`, `BudgetCard.showsProjection` (`BudgetCard.swift:34`, L665) | Wallet card sets `showsProjection = false` (`WalletScreens.swift:1020`): **wallets have no projection today** |
| History chart | `Finova/Sources/SwiftUI/Charts/BudgetHistoryChartView.swift` | Forecast = hatched bars on a tinted band (`hatch()` L96, `forecastColumn` L117). Money axis uses `AppConfig.currencyCode` (L66): **main currency only** |
| Factory / flow to history | `ViewControllersFactory.makeBudgetHistoryViewController` (L251), `AppFlowController` `BudgetHistoryFlowDelegate` L745-775 | Pushed on the nav stack |
| 2nd tab today | `AppFlowController.selectTab` L352-370: `case 1` → `makeBudgetsViewController` (factory L67) | This is the budget **settings/register** screen (`Scenes/Budgets/BudgetsViewController.swift`) for the main account |
| Tab bar | `Finova/Sources/Core/Components/FinovaTabBar.swift`, `Core/Extensions/AppNavigationController.swift` (`markTabRoot` L48) | Being reworked by another session (system `UITabBarController`, sidebar on iPad/open Duo) |
| Month card history buttons | `MonthBudgetCard.swift` (`historyButton` L250, in header L89, `historyTapped` L863, `setHistoryButtonHidden` L1003); `BudgetCard.swift` (`historyButton` L113, header L374/378, `setHistoryButtonHidden` L583, `historyTapped` L600) | Both under `Scenes/Dashboard/DashboardCarousel/MonthCarousel/` |
| History taps wiring | `MonthCardFlipDelegate.swift:18`, `MonthCarouselCell.swift:2193` (`onBudgetHistoryTapped`), `DashboardViewController.swift:1615`; wide-screen `historyPreview` (`MonthCarouselCell.swift:772`) | |
| Coach mark on the history button | `Core/CoachMarks/CoachMarkGuides.swift:247` (`.dashboardHistory`), `CoachMarkModels.swift:36` | Must move to the tab |
| Wallet model / service | `Finova/Sources/Core/Wallet/WalletModels.swift`, `WalletService.swift` | `entries(currency:)` L262, `balance` L215, `availableByMonth` L505, `netAvailable` L487 |
| Wallet budgets (per currency) | `Finova/Sources/Core/Wallet/WalletBudgets.swift` | `budgetAmount(currency:month:)`, `budgetRows`, `categoryLines`, `usage`, `usedTotal`; tables `CurrencyBudgets`, `CurrencyBudgetAllocations` |
| Wallet follows-income | `WalletBudgets.swift` `FollowSettings` / `followSettings(currency:)` / `budgetAmount` (uses `availableByMonth`), `BudgetFollowsIncomeService.budget(income:percent:)` L219 | Main follows-income: `Core/Services/BudgetFollowsIncomeService.swift` |
| Wallet budget settings screen | `WalletScreens.swift:42` `WalletNavigator.showBudget(currency:from:)` → main `BudgetsViewController` with `WalletBudgetsStore` (`Scenes/Budgets/BudgetsStore.swift:62`) | Same look as main, own currency |
| Wallet budget card | `WalletScreens.swift` ~L700-1400; history button hidden L846, L1021; `didTapBudgetHistory` is a no-op L1393 | **Wallets have no budget history today** |
| FX rates | `Finova/Sources/Core/ForeignCurrency/ForeignCurrencyService.swift` | `cachedLatest(for:)` L219, `latest(for:)` L229, `historical(for:day:)` L261 (past days cached forever), `convert(...)` L160, `rateText` L407, `format` L429; provider `FxRateProvider.swift` |
| Strings | `Finova/Resources/Localizable.xcstrings` | |
| Tests today | `FinovaTests/BudgetHistoryTests.swift`, `BudgetHistoryViewModelTests.swift`, `BudgetHistoryForecastTests.swift`, `WalletTests.swift` | |

Important rule kept: transfers are never spending in either budget (usd-wallet plan §5, Q3-A). So
summing currencies never counts the same money twice.

### Android (`android/app/src/main/java/com/arthurrios/finova/`)

| What | File |
|---|---|
| History screen / VM / chart | `ui/history/BudgetHistoryScreen.kt`, `BudgetHistoryViewModel.kt`, `BudgetHistoryChart.kt` (Canvas; forecast uses `PathEffect.dashPathEffect` L125) |
| History data | `domain/history/BudgetHistoryReader.kt` (`read` L31, `forecast` L74), `BudgetHistory.kt`, `BudgetHistoryForecast.kt` |
| Budgets (settings) screen | `ui/budgets/BudgetsScreen.kt`, `BudgetsViewModel.kt` |
| Navigation | `ui/navigation/FinovaNavHost.kt` (`BUDGETS` L70, `HISTORY` L98, dashboard callbacks L250-257, history route L310-337, budgets route L416-424) |
| Card history button | `ui/dashboard/DashboardScreen.kt` (`onOpenHistory` L111, `onHistory` L358 and L448) |
| Follows income | `data/BudgetFollowsIncomeStore.kt` |
| FX | `data/fx/ForeignCurrencyService.kt` (`cachedLatest` L102, `latest` L112, `historical` L141 is `private`) |
| Tests | `app/src/test/.../domain/history/BudgetHistoryTest.kt`, `BudgetHistoryForecastTest.kt`, `ProjectedBalanceTest.kt` |

**Android has no wallets and no bottom tab bar in `android/` yet.** The Android part of this plan
waits for the Android wallet port (`CurrencyBudgetEntity` etc., usd-wallet plan §5) and the 2.0
layout port.

## 4. Data: one aggregate, no second budget math

Rule: every figure comes from the code that already computes it. The new code only **reads,
converts and sums**.

### 4.1 Wallet currency history (needed for a currency item)

New `WalletBudgetHistoryService: BudgetHistoryReading` (`Core/Wallet/WalletBudgetHistory.swift`),
built with one `currency`. It returns the same `BudgetHistory` / `BudgetForecast` models, so
`BudgetHistoryViewModel` and `BudgetHistoryContentView` render it **unchanged**.

- `history(...)`: month window = same rule as `BudgetHistoryService` (first month with a plan,
  min/max window from `BudgetHistory`). Per month:
  - `monthTotals[m] = (budget: budgetAmount(currency:month:) ?? 0, used: usedTotal(currency:month:))`
  - allocations from `categoryLines(currency:month:)`, spend from `usage(currency:month:)`.
- `expenses(...)`: the currency's `expense` entries. They are `WalletEntry`, not `Transaction`.
  Map them to a light read-only row type, or add a `BudgetHistoryExpense` protocol both conform to.
  A tap on a wallet row opens `WalletNavigator.showEntry`. (Decide in step 2; prefer the protocol.)
- `forecast(...)`: next `BudgetForecast.monthsAhead` months. Budget = `budgetAmount` (follows income
  already sees future-dated income and split parts through `availableByMonth`). Planned = future
  `categoryLines`. Scheduled = future-dated `expense` entries. Cards, statements, reserved plan = 0
  (wallets have no cards). Closing balance = sum of the currency's `balance(walletUuid:asOf:)` at
  month end. Needs a second `BudgetForecastMonth` init that takes these plain numbers.

Main currency keeps `BudgetHistoryService` as is.

### 4.2 The "All" aggregate

New pure type `AllCurrenciesBudgetSummary` (`Core/Models/AllCurrenciesBudget.swift`):

```
input:  [CurrencyHistory]  // currency, BudgetHistory.monthTotals, BudgetForecast.figures(.wholeMonth)
        RateBook           // rate per (currency, month) + its source (today / month close / none)
output: [AllMonth]         // anchor, isForecast, segments [(currency, usedMain, budgetMain,
                           //   usedOriginal, budgetOriginal, rate)], totalUsed, totalBudget, missing
```

- It reads only `monthTotals` (past) and `forecast.figures(for: .wholeMonth)` (future) of each
  currency's existing reader. No budget rule is copied.
- Month window = union of all currencies' windows, capped by `BudgetHistory.maximumWindowMonths`.
- A currency with no budget and no spend in a month adds nothing.
- A loader (`AllCurrenciesBudgetLoader`) builds one reader per currency and calls them off the main
  thread, once per screen load (same rule as today: "Read once on screen open, never on a render
  path").

## 5. Conversion rules

- Convert with `ForeignCurrencyService.convert(fxAmount:currency:rateMicros:appCurrency:)` — no fee,
  no spread (this is a view, not a transfer).
- Round each segment to whole main minor units. Total = sum of rounded segments, so the breakdown
  always adds up to the bar.
- **Future months**: today's rate (`cachedLatest`, refreshed with `latest()` on open). UI line under
  the chart: "Projection in R$ at today's rate: US$ 1 = R$ 5,50 · 14:02" (`rateText` + `sourceText`).
- **Current month**: today's rate.
- **Past months**: each month's closing rate: the last day of the month, via `historical(for:day:)`, saved forever (Q1 = B, decided). Before the first download it uses today's rate and shows "≈".
- No rate at all (offline, never fetched): that currency is left out of the All bar; a small banner
  says "No US$ rate yet. Connect to update." Its own item still works (no conversion there).
- `RateBook` is a value type filled before the summary is built, so the summary stays pure and
  testable.
- The currency screens never convert: they show the currency's own money.

## 6. Chart design (reuse first)

- **Currency item**: `BudgetHistoryChartView` and the whole history screen, unchanged in look. One
  change: a `currencyCode` parameter (default `AppConfig.currencyCode`) for the axis and every money
  text in `BudgetHistoryContentView` / view model formatters. Today they are hard-wired to R$.
- **All**: new `AllCurrenciesBudgetChartView` next to it in `SwiftUI/Charts/`. It shares, by moving
  them to one small `BudgetChartStyle` file: the money axis formatter, `hatch()`, the year marks,
  `anchor(atX:)` tap mapping, the selected-month styling, the forecast band and badge, the hidden
  values rule.
  - One stacked `BarMark` per month; one segment per currency, main currency at the bottom.
  - Total budget (converted) as a short `RuleMark` tick on each bar. Over the total: the percent label
    turns red (same rule the history chart uses).
  - Future months: same hatched bars on the tinted band as today's history forecast (Arthur said
    "dashed"; the iOS forecast style today is hatched; Android draws dashes. Keep each platform's
    current forecast style so the two charts on one platform match).
  - Colours: main = `Colors.mainMagenta`; other currencies from a fixed 4-colour list, checked for
    contrast in light and dark. Legend under the chart: one dot + symbol per currency.
  - Tap or drag selects a month (same `chartXSelection` + tap gesture as the history chart).
- **Breakdown under the chart** (selected month): one row per currency:
  `US$ · 420 of 800 · ≈ R$ 2.310 of R$ 4.400` plus a mini progress bar. A footer row with the
  total and the rate line. A tap on a row switches the header picker to that currency with that month selected.

## 7. Navigation and containers

- New `BudgetsTabViewController` (`Scenes/BudgetsTab/`). It is a container:
  - Header: title "Budgets", eye button, gear button.
  - Header account switch in `.budgets` mode (§2a): `All` first, then main currency, then the others
    A→Z. Opens on the last item used, `All` the first time (Q2 = B); saved per user.
  - Content: one child view controller, swapped with a cross-fade:
    - `All` → `AllCurrenciesBudgetViewController` (hosts the SwiftUI chart + breakdown).
    - a currency → `BudgetHistoryViewController` embedded as a child. Add an `embedded: Bool` init flag
      that hides its back button and its own title (the tab header shows them). One VM per currency,
      kept while the tab lives, so the selected month and range survive a switch.
- Gear: on a currency, opens that currency's settings (main → `makeBudgetsViewController`;
  wallet → `WalletNavigator.showBudget(currency:)`), pushed on the tab's own stack. On `All`: a short list of currencies; the pick opens that currency's settings (Q4 = A).
- `AppFlowController.selectTab` `case 1` → `BudgetsTabViewController` (or its `UITab` root once the
  tab-bar session lands).
- `navigateToBudgetHistory(ledgerScope:filter:monthAnchor:)` from the dashboard (wide
  `historyPreview`) → select the Budgets tab, pick the currency of the account the dashboard shows, select
  the month. The category entry from allocation details (`AppFlowController:769`) keeps pushing the
  history screen on its own stack, as today.
- **Any container** (bottom tabs on iPhone/closed Duo, system sidebar on iPad, right-edge bar on the
  open Duo): the tab content only uses the safe area and its own size class. No code reads the tab
  bar. Width ≥ 700 pt: chart and breakdown side by side; else stacked. The header switch is one
  capsule, so it fits every width. The + button keeps working (it opens add transaction for the main account, or add allocation
  when a flipped card is up — unchanged, it is the tab container's job).
- Refresh: reload on `viewWillAppear`, on `.walletDataChanged`, on the main transactions-changed
  notice, and after a rate refresh (`ForeignCurrencyService` notice).

## 8. Empty and edge states

| Case | Shows |
|---|---|
| Only the main currency (no live wallet) | No header switch (hidden, as on the dashboard). The main history directly, with the gear. |
| A wallet currency with no budget ever | Item shown. History's existing "no plan" state + a "Set a budget" button that opens that currency's settings. |
| No budget in any currency | All shows the empty state with the gear. |
| No rate for a currency | Left out of All with a banner; its own item works. |
| Archived wallets | A currency item shows if a live wallet has it, or it has budget or spending in the window. |
| Values hidden (eye) | Same rule as today: bars stay, amounts become dots. |
| Wallet deleted while it is picked | Fall back to `All` (or to the single-currency state). |

## 9. Commits (small, each builds and has tests)

Build `Finova.xcworkspace`, scheme `FinovaTests`. Compare full-suite failures with the base branch
(the suites depend on order; a subset run is not a baseline). Install on Arthur's phone as soon as a
visible step builds.

iOS:
1. `refactor(ios): history chart and texts take a currency code` — `BudgetHistoryChartView`,
   `BudgetHistoryContentView`, view-model formatters. Default main currency, so nothing changes.
   Test: a `US$` axis / readout string; existing history tests stay green.
2. `feat(ios): budget history for a wallet currency` — `WalletBudgetHistoryService` +
   `BudgetHistoryExpense` protocol + wallet `BudgetForecastMonth` init. Tests: a fixture DB with
   wallet budgets, a follows-income month, a future-dated expense → `monthTotals` equal
   `budgetAmount`/`usedTotal`; forecast has the scheduled expense; transfers never counted.
3. `feat(ios): history screen can be embedded` — `embedded` flag, wallet row tap → entry details.
   Test: VM loads with the wallet service (reuse `BudgetHistoryViewModelTests` fakes).
4. `feat(ios): all-currencies budget summary` — `RateBook`, `AllCurrenciesBudgetSummary`, loader.
   Tests: rounding (segments add up), missing rate, union of windows, today's rate for forecast,
   past months at each month's closing rate (Q1 = B), sums equal per-currency totals.
5. `refactor(ios): shared budget chart style` — move axis/hatch/selection helpers. No visual change.
6. `feat(ios): all-currencies chart and month breakdown` — chart + breakdown view. Snapshot test
   (light, dark, values hidden, forecast month selected).
7. `feat(ios): header switch picks the Budgets tab's currency` — `AccountSwitcher` `.budgets` mode
   (All + one row per currency), `BudgetsTabViewController`, gear routing, single-currency state,
   `selectTab(1)`. Tests: `budgetItems()` rules (All first, main next, one row per currency, archived,
   hidden with one currency); `.accounts` mode output unchanged.
8. `feat(ios): month card drops the history button` — remove `historyButton` from `MonthBudgetCard`
   and `BudgetCard`, `setHistoryButtonHidden` and its wallet callers, re-route
   `onBudgetHistoryTapped` / wide `historyPreview` to the tab, move the `.dashboardHistory` coach mark
   step to the tab item (and fix `CoachMarkGuides` tests), update `DemoSeedGenerator` if it opens
   history.
9. `chore(ios): strings` — pt-BR, en (and every language in `Localizable.xcstrings`) for the new
   texts; can be folded into each step instead.
10. Regression pass: iPhone Air, closed and open Duo, iPad (portrait, landscape, Split View); every
    picker item; gear from each item; tab switch keeps the item and month; rate offline; full test suite diff.

Android (after the Android wallet port and the tab layout land):
A1. `WalletBudgetHistoryReader` next to `BudgetHistoryReader.kt`, same output types. Tests in
    `domain/history/`.
A2. `AllCurrenciesBudgetSummary` + `RateBook` in `domain/history/` (port the iOS tests 1:1).
    Make `ForeignCurrencyService.historical` callable (today `private`): Q1 = B needs it.
A3. `BudgetHistoryChart.kt`: currency parameter; new `AllCurrenciesBudgetChart` sharing the Canvas
    helpers (dashed forecast).
A4. `BudgetsTabScreen` (header switch + content + gear) as a nav destination; route the 2nd tab to it.
    Reuse the Android port of `AccountSwitcher` (header dropdown) with the same `.budgets` items.
A5. Remove `onHistory` from the month card (`DashboardScreen.kt` L358, L448) and its route wiring;
    coach mark guide update. Emulator screenshots per screen (Arthur's rule).

## 10. Questions for Arthur — ANSWERED 2026-12-08: all picks

Decided: Q1 = B (each month's closing rate), Q2 = B (last item used), Q3 = A (spent stacked + budget tick),
Q4 = A (gear on All opens a currency list), Q5 = A (All is whole month only in v1).

**Q1. Past months in "All": which rate?**
- A: Today's rate for every month. Simple, works offline. But old bars change a little every day.
- B: Each month's closing rate (last day of the month; current month = today). Old bars never move.
  Needs one rate download per past month, saved forever. Offline before the first download → today's
  rate with an "≈".
- **Pick: B.** A past month should look the same every time you open it.

**Q2. Which item is picked when the tab opens?**
- A: Always `All`.
- B: The last item used (`All` the first time).
- **Pick: B.** If you mostly check R$, you do not tap again every time.

**Q3. What is one bar in "All"?**
- A: Spent, stacked by currency, with a small tick for the total budget.
- B: Two bars per month (budget and spent), each stacked by currency.
- **Pick: A.** Half the bars, easier to read on a phone; the tick still shows the plan.

**Q4. The gear on "All"?**
- A: Opens a short list (R$, US$, €…). You pick which budget to set.
- B: No gear on `All`. The gear is only on a currency.
- **Pick: A.** The settings stay one tap away from every item.

**Q5. Categories in "All"?**
- A: Whole month only in v1. Categories stay in each currency.
- B: Category filters in `All` too (same category summed across currencies, in R$).
- **Pick: A.** Each currency has its own allocations; mixing them is a later feature.

## 11. Risks

- `BudgetHistoryViewModel` / content view assume `Transaction` rows in drill-down lists. Step 2's
  protocol touches several call sites; keep it small or use a mapped read-only row.
- Many history texts use `AppConfig.currencyCode` indirectly through `CurrencyUtils`; step 1 must
  find them all (search `formatCurrency`, `CurrencyUtils.format`).
- The tab-bar rework (another session) changes `selectTab`. Land step 7 after it, or keep the change
  to one `case 1` line so the merge is trivial.
- Loading N currency histories plus rates: run off the main thread, once per open; never per frame.

## 12. Questions after the previews — ANSWERED 2026-12-08

Decided: Q6 = A (one row per currency in the Budgets tab switch), Q7 = A ("Todas as carteiras" is the
first row, only in the Budgets tab; the dashboard menu does not change). No question is open.

**Q6. The header switch in the Budgets tab: one row per currency, or one row per wallet?**
- A: One row per currency (`R$`, `US$`, `€`). Matches the budgets: two USD wallets share one budget.
- B: One row per wallet, as on the dashboard. Two USD wallets give two rows that open the same budget.
- **Pick: A.** One row per budget; no two rows that show the same screen.

**Q7. Where does "All" go?**
- A: A new first row "Todas as carteiras" in the switch menu, only in the Budgets tab (`.budgets` mode).
  The dashboard menu does not change.
- B: Also on the dashboard (an "All accounts" dashboard). That is a new feature, not a small change.
- **Pick: A.** Smallest change; the dashboard keeps showing one account at a time.
