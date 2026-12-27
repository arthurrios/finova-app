# USD wallet: plan (iOS + Android)

Status: plan only. Numbers in this document's prose use en-US style (US$ 1,000 = one thousand
dollars); the app itself shows every full amount in the phone's format (§6, "Money format"). Branch `plan/usd-wallet` from `origin/release/v1.7.0` (3d76ae82). No feature code.

## 0. The idea in one paragraph

Finova today has one money balance. Arthur wants a second, separate balance held in US dollars, so he
always knows how many dollars he has. The wallet is never converted into the main balance. Money moves
between the two with a **transfer**, which records both amounts (R$ out, US$ in) and the real rate.
A **Balances** screen lists every balance in its own currency (R$ x, US$ y) and an approximate total
in the display currency at today's rate. The design works for any currency; v1 offers USD first.

## 1. What the code says today (checked on 3d76ae82)

| Fact | Where |
|---|---|
| One balance, no account/wallet/transfer entity. `transfer` and `investments` are plain categories. | iOS `TransactionModel.swift:342,352`; Android `domain/model/Enums.kt:45,55` |
| Investment/savings funding debits the balance like any spend. | iOS `AllocationBalanceProjection.swift:94-95,170-171` |
| iOS balance figures all go through `TransactionLedgerService` (`fetchAllTransactionsIncludingStatements` :43, `cashTransactionsForBalance` :68). `AllocationBalanceProjection` gets its base from the ledger (`BudgetCard.swift:667`); it computes no balance of its own. `DashboardViewModel.calculateCurrentBalance` (:191) has no callers. | iOS `Sources/Core/Services/TransactionLedgerService.swift` |
| But **34 non-test iOS files** call `TransactionRepository.fetchAllTransactions()` (budgets, follows-income, charts, notifications, import, coach marks…); `git grep -l "fetchAllTransactions()" 3d76ae82 -- '*.swift' \| grep -vi test`. | `TransactionRepository.swift:226` |
| Android: one funnel, `FinanceRepository.transactions` (:52); math in `LedgerCalculator.kt`. | `data/repo/FinanceRepository.kt`, `domain/ledger/LedgerCalculator.kt` |
| iOS migrations: `initializeDatabase()` try-chain (`DBHelper.swift:70-112`), additive `addColumnIfNotExists` (:6299); the last one is `migrateForeignCurrencyColumns()` (:100, :6110). | `DBHelper.swift` |
| Android Room: version 5, `exportSchema = true`, AutoMigrations 1→5 only, schemas in `android/app/schemas/.../1..5.json`. Android already has all `fx_*` columns. | `data/db/FinovaDatabase.kt:20-35` |
| Display currency: `"auto"` → phone locale, else the code picked (`UserDefaultsManager.swift:16,21,90-101`, `AppConfig.currencyCode`; Android `UserSettingsStore.kt:31-40`). Nothing converts amounts except `ForeignCurrency/`; changing the setting relabels the same numbers. | |
| Rates: `ForeignCurrencyService` (iOS :174; Android `data/fx/ForeignCurrencyService.kt:83`): AwesomeAPI market mid, Frankfurter fallback, cached; always quotes **into the app currency**. | |
| No sync engine on this branch (no CloudKit import), but every table is sync-shaped: `uuid`, `ck_record_id`, `ck_modified_at`, `ck_system_fields`, `sync_status`, `rev`, `rev_device`, `user_id`, `updated_at`, `is_deleted`. | `DBHelper.swift:2708-2914` |
| No server: `firebase.json` names functions, `functions/` is empty. Everything stays on device. | |

## 2. The key design choice: wallet money lives in its own tables

**Wallet entries do NOT go into `Transactions`.** If they did, all 34 iOS readers of
`fetchAllTransactions()` (and the Android funnel) would need a `wallet IS NULL` filter, and one missed
reader would leak dollars into the reais balance, a budget or a notification. That is the "drifting
balance" trap the code already warns about.

Instead:
- The wallet has its own two tables and **one** balance function (§4).
- A transfer writes **two legs**: one ordinary `Transactions` row in the main currency (so every
  existing balance, chart and forecast sees the reais leave or arrive, with zero reader changes) and
  one wallet entry in dollars. Both carry the same `transfer_uuid`.
- The main balance needs no new exclusion at all: wallet-only movements (spending dollars, dollar
  income) never touch `Transactions`.

The only readers that change are the few that must not treat a transfer leg as spending or income
(§5): budget usage, category charts, budget-follows-income, import matching, reminders.

## 3. Data model

### iOS (SQLite, `DBHelper`)

New migration `migrateWalletTables()`, placed after `migrateForeignCurrencyColumns()` in the try-chain.
All `CREATE TABLE IF NOT EXISTS` / `addColumnIfNotExists`: idempotent, additive, no backfill.

`Wallets`
| column | type | note |
|---|---|---|
| id | INTEGER PK | |
| uuid | TEXT UNIQUE NOT NULL | stable id, sync-ready |
| name | TEXT NOT NULL | "Dólares", "Higlobe" |
| currency | TEXT NOT NULL | ISO 4217, "USD" |
| opening_balance_minor | INTEGER NOT NULL DEFAULT 0 | what he already holds on day one |
| opening_date | INTEGER NOT NULL | |
| sort_order | INTEGER DEFAULT 0 | |
| is_archived | INTEGER DEFAULT 0 | hide without losing history |
| user_id, created_at, updated_at, is_deleted | | same as Transactions |
| ck_record_id, ck_modified_at, ck_system_fields, sync_status, rev, rev_device | | same names/types as Transactions, unused until sync |

`WalletEntries`
| column | type | note |
|---|---|---|
| id | INTEGER PK | |
| uuid | TEXT UNIQUE NOT NULL | |
| wallet_uuid | TEXT NOT NULL | indexed |
| kind | TEXT NOT NULL | `transfer_in`, `transfer_out`, `income`, `expense`, `adjustment` |
| amount_minor | INTEGER NOT NULL | always positive, in the wallet's currency; `kind` gives the sign (`adjustment` is signed) |
| date | INTEGER NOT NULL | |
| title, category | TEXT | optional; category reuses the transaction keys |
| transfer_uuid | TEXT | set on both legs of a transfer |
| rate_micros | INTEGER | main currency per 1 wallet unit. Transfers: the **real** rate implied from the two amounts. `income` entries: the rate on the day received (market + provider difference/fee defaults), kept for history and the Balances ≈ total. No budget reads it (§5). NULL for `expense`/`adjustment` |
| counter_currency, counter_amount_minor | TEXT, INTEGER | Transfers: the other leg's money, so the entry reads alone ("R$ 5.600,00 → US$ 1.000,00" on pt-BR). `income` entries: the value in the main currency on the day received, frozen at save, for history only |
| user_id, created_at, updated_at, is_deleted, ck_*, sync_status, rev, rev_device | | as above |

`Transactions`: one new nullable column, `wallet_transfer_uuid TEXT`, set only on the main-side leg of
a transfer. Partial index `WHERE wallet_transfer_uuid IS NOT NULL`.

### Android (Room)

- `WalletEntity`, `WalletEntryEntity` with the same columns; `TransactionEntity.walletTransferUuid`.
- Database **5 → 6** as `AutoMigration(from = 5, to = 6)` (new tables + one nullable column are
  auto-migratable). Commit `schemas/.../6.json`. Add a `MigrationTestHelper` test 5→6.
- New `WalletDao` (`observeWallets()`, `observeEntries(walletUuid)`, insert/update/soft-delete, and a
  `@Transaction` method that writes both transfer legs).

### Existing users

Nothing changes until they create a wallet: the tables start empty, the new column is NULL on every
row, and no existing number moves. The dashboard looks the same until a wallet exists.

### Sync compatibility (`release/v1.6.0-sync-family`)

- Same identity and sync columns as every synced table, so a later `SyncEngine` record type
  (`Wallet`, `WalletEntry`) maps 1:1. Links use `uuid`s, never local ids.
- All DDL is additive and idempotent, so merging 1.7.x into the sync branch just appends this
  migration to its chain. No column renames, no table rebuilds.
- Wallets are personal: no `shared_group_id` in v1. Family groups never see wallet money.

## 4. Where the wallet balance is computed (one place)

- iOS: new `WalletService` (`Sources/Core/Wallet/`). `balance(walletUuid:asOf:)` =
  `opening_balance_minor + Σ in − Σ out` over non-deleted entries up to `asOf`, in **one SQL query**
  (`SUM(CASE kind …)`). Every wallet screen, the Balances screen and the tests call only this.
- Android: `WalletLedger.balance(...)` in `domain/wallet/`, fed by `WalletDao`; same rule.
- `TransactionLedgerService` / `LedgerCalculator` are **not** touched. The main balance already includes
  the main-side transfer legs, because they are normal rows.

## 5. Readers that change (a transfer leg is not spending or income)

| Reader | Change | iOS | Android |
|---|---|---|---|
| Budget "used" by category | skip rows with `wallet_transfer_uuid` | `BudgetAllocationService.calculateUsageByCategory` :737/751 | `LedgerCalculator.kt:59` |
| Category charts / history | same | `BudgetHistoryService` :83, :108; dashboard ring | `CategorySpendHistory.kt:65-74`, `AllocationTagBreakdown` |
| Budget follows income | main budget: never reads wallet income; transfer legs count as decided in Q4 = (b): net transfers in − out, minus carried | `BudgetFollowsIncomeService.countedIncome` :263 | `BudgetFollowsIncome.incomeByMonth` :52, `BudgetFollowsIncomeStore` |
| Import duplicate matching | ignore transfer legs | import matcher | importer |
| Reminders | no reminders for transfer legs | `TransactionNotificationManager` | `NotificationPlanner.kt:91` |

Balances, forecasts, the negative-balance alert and the dashboard total need **no** change: the reais
really left (or arrived), so they must count.

### One budget per currency (Arthur, 2026-12-02)

Arthur: wallet income counts "on the day it arrives", **"but separate budgets for separate global
currencies balances"**. Interpretation (coordinator's reading, kept here):

1. Each currency has its **own budget in its own currency**. The main budget (app currency, today's
   `Budgets` / `BudgetAllocations`) does not change. The USD budget is e.g. US$ 800/month with its own
   category allocations, used by USD wallet `expense` entries.
2. **Several wallets of one currency share one budget** (decided with Q4: one budget per currency), matching the Balances screen, which
   sums by currency.
3. Wallet `income` entries count **on the day they arrive, in that currency's budget-follows-income**
   (if he turns it on for USD). The main follows-income does **not** read wallet income any more.
   This replaces the earlier fix (a).
4. Transfers are never **spending** in either budget (Q3-A).

**Check: is a salary lost or counted twice?**
- US$ 1,000 salary into the wallet on 5 March → counted once, in March, in the USD follows-income.
  The main budget never sees it. Not lost, not doubled.
- He moves US$ 500 to Main in March (R$ 2.800 arrive).
  - With Q4 = (b) (decided): the USD budget follows US$ 500 (1,000 − 500) and the main budget
    follows its own income + R$ 2.800. Not lost, not doubled.
  - (Rejected (a) would have left the main budget blind to converted money.)

**Q4. Does converted money count in the R$ "budget follows income"?** Decided: **(b)** (Arthur,
2026-12-02: "B, but separate budgets for each real money currency").
- (a) No. A wallet→Main transfer never counts as income. His R$ budget does not follow a salary he
  receives in dollars; he sets the R$ budget by hand.
- **(b) (decided): yes. A wallet→Main transfer counts as R$ income for follows-income
  only, at the reais actually received.** Never as spending, and never as income anywhere else
  (balances, charts, reports, import).
  - **What (b) also needs so no money counts twice** (added by me, not in the coordinator's
    wording): the same transfer comes off the **USD** follows-income, by the dollars sent. Otherwise
    US$ 500 of a US$ 1,000 salary counts in the USD budget (as salary) and again in the R$ budget
    (as R$ 2.800). For the same reason a Main→wallet transfer works the other way: it lowers the R$
    follows-income and raises the USD one.
  - So under (b) each currency follows: income from outside + transfers in − transfers out. A month
    that ends below 0 shows 0 and carries the minus into the next month of that currency.
  - March: US$ 1,000 salary, US$ 500 → R$ 2.800. USD follows US$ 500; R$ follows its own income +
    R$ 2.800.
  - Counted once **over time**, not always inside one month. January R$ 10.000 income (R$ follows
    10.000). February no income, R$ 5.600 → US$ 1,000: R$ February shows 0 and carries −5.600; USD
    February +1,000. March R$ 10.000 income → R$ follows 4.400. Jan–Mar: 14.400 + R$ 5.600 in dollars
    = 20.000, the outside income.
  - **Cost of (b): buying dollars lowers the R$ follows-income.** R$ 10.000 income and R$ 5.600
    converted in the same month → the R$ budget follows R$ 4.400.
  - Month attribution: income in the month it arrives; converted money in the month he converts it.
- An earlier draft clamped a negative month at 0 and claimed "every real counts once". That was
  wrong: the clamp counted the January R$ 5.600 twice. The carry rule replaces it.

### Reuse per currency (iOS / Android)

| Piece | Reuse | New |
|---|---|---|
| Storage | same shape as `Budgets` (`month_date`, `amount` + sync columns) and `BudgetAllocations` | new tables `CurrencyBudgets` and `CurrencyBudgetAllocations` with a `currency` column, keyed by (currency, month). Leaving the existing tables alone means none of their readers change. Android: `CurrencyBudgetEntity`, `CurrencyBudgetAllocationEntity` in the same 5→6 AutoMigration |
| Allocation logic (create, recurring series, materialize, edit options) | `BudgetAllocationService` (iOS, 795 lines) already routes through `LedgerScope`; add a currency to the scope and swap the storage and usage source | usage comes from `WalletEntries` (kind `expense`) instead of `fetchAllTransactions()` |
| Follows-income | `BudgetFollowsIncomeService` settings (switch, percent, start month, opt-outs) already sit in keyed `UserDefaults`; add the currency to the key | the income source per currency (Q4) |
| Budget UI (card, allocation rows, category picker, progress) | reused | money formatting: today it uses `AppConfig.currencyCode` via `CurrencyUtils`; the views need a currency parameter |
| Android | `BudgetsViewModel`, `BudgetFollowsIncome`, `LedgerCalculator` budget math | same split: a currency parameter + wallet expense source |

A wallet in the app currency itself is **not allowed** in v1, so there are never two R$ budgets.

## 6. UX

### Entry points
- Dashboard: under the month card, a small **"Balances"** row ("R$ 37.358 · US$ 1.240" on pt-BR) that opens the
  Balances screen. Hidden until a wallet exists.
- Settings → "Wallets": create, rename, archive. Creating asks for the name, the currency (USD first)
  and "How much do you have now?" (the opening balance).

### Money format (all wallet screens)
Full money amounts follow the **phone's locale, whatever the currency**: on pt-BR "US$ 1.240,00" and
"R$ 37.358,58"; on en-US "US$ 1,240.00". Only compact amounts use a point ("R$28.3k", "US$1.2k"), as
everywhere in the app. This is what 1.7.0 already does for foreign amounts on iOS (31ca0a6c) and
Android (bf752791), so the wallet only reuses it.

### Balances screen
- One row per currency: **Main · R$ 37.358,58**, **USD · US$ 1.240,00** (pt-BR). Wallets of the same currency
  are summed; tap a row to see each wallet.
- Footer: "≈ R$ 44.350 total at today's rate (Market rate · 18:59)". It uses
  `ForeignCurrencyService.cachedLatest`, which already quotes into the display currency. Offline with
  no cached rate: hide the total, never guess.
- If the display currency equals a wallet's currency, the rate is 1.

### Transfer (main → wallet)
Form: From **Main** → To **USD wallet**; "You send R$ [5.600,00]", "You get US$ [1.000,00]", date.
- He types either amount. The other one is prefilled from today's rate **with the provider difference
  and fee defaults he already saved for USD** (1.7.0 FX work); he then corrects it to what really
  happened.
- Under the fields: "Rate 5,6000". The saved rate is implied from the two typed amounts.
- Both legs are written in one DB transaction. Editing or deleting either leg edits or deletes both.

### Transfer from a received income
On a received income's Details (any currency): **"Send part to a wallet"** opens the same form, with
"You send" prefilled with the income amount. The income row does not change; the transfer is a
separate pair, so budget usage and charts still see the full income. Follows-income (Q4 = (b),
decided): the main→wallet transfer lowers the main follows-income and raises the USD one by the same
money.

A foreign income received straight in dollars (the Higlobe case): see Q1.

### Transfer back (wallet → main)
The same form reversed: "You send US$", "You get R$". The main leg is an income row in category
Transfer, never counted as spending. For follows-income (Q4 = (b), decided) it adds the reais received to
the main follows-income and subtracts the dollars sent from the USD one.

### Wallet screen
The balance on top in its own currency, the entries below (a transfer shows both sides), and the
buttons **Transfer**, **Add expense**, **Add income** (see Q2).

## 7. Out of scope for v1

Recurring wallet entries; credit cards in a wallet; wallet→wallet between two
foreign currencies; investments (a later, separate feature); sync (the schema is ready, the engine is
not on 1.7.0); statement import into a wallet.

## 8. Tests

iOS (`FinovaTests`), Android (`app/src/test` + one `androidTest`):
- Migration: an old DB opens, the new tables exist, every existing row has `wallet_transfer_uuid` NULL,
  and the main balance is the same before and after (golden DB). Android `MigrationTestHelper` 5→6.
- `WalletService.balance`: opening balance, each kind, soft-deleted entries ignored, `asOf` cut-off.
- Transfer: both legs written atomically; implied rate = main ÷ wallet (Decimal, half-even, like
  `FxMath`); edit and delete move both; a failure mid-write leaves neither.
- Main balance: a R$ 5.600 transfer lowers the main balance by 5.600 on that day and changes nothing
  else.
- Budgets: a transfer leg is never in category usage or charts, in either currency. Follows-income:
  see the Q4 = (b) tests below (transfers count as net money moved).
- Per-currency budgets: a USD wallet `expense` of US$ 50 in March raises the USD budget's March usage
  by US$ 50 and changes no main-budget figure. Two USD wallets share one USD budget. A main
  `Transactions` expense never touches the USD budget.
- Follows-income per currency, Q4 = (b):
  - March: US$ 1,000 wallet income and US$ 500 → R$ 2.800. USD March = US$ 500; main March = its
    own income + R$ 2.800.
  - Carry: January R$ 10.000 income; February no income and R$ 5.600 → US$ 1,000; March R$ 10.000
    income. Main: Jan 10.000, Feb shown 0 (carry −5.600), Mar 4.400. USD: Feb 1,000. Over Jan–Mar
    the main sums 14.400 and the USD part is US$ 1,000 (= R$ 5.600 at the transfer rate): together
    20.000, the outside income, counted once.
  - Same month: R$ 10.000 income and R$ 5.600 converted → main follows R$ 4.400.
  - A wallet `income` entry never reaches the main follows-income.
- Balances screen: same-currency wallets summed; the total uses the cached rate; no rate → no total.
- The same golden numbers on both platforms.

## 9. Step order and size

| # | Step | iOS | Android |
|---|---|---|---|
| 1 | Schema + migration + CRUD + migration tests | S (0.5 d) | S (0.5 d) |
| 2 | `WalletService` / `WalletLedger` balance + tests | S (0.5 d) | S (0.5 d) |
| 3 | Transfer write path (two legs, atomic) + §5 reader changes + tests | M (1–1.5 d) | M (1–1.5 d) |
| 4 | Wallet create/edit (Settings) + wallet screen | M (1.5 d) | M (1.5 d) |
| 5 | Transfer form (both directions, rate prefill with the FX defaults) | M (1 d) | M (1 d) |
| 6 | Balances screen + dashboard row | S (0.5–1 d) | S (0.5–1 d) |
| 7 | "Send part to a wallet" from income Details | S (0.5 d) | S (0.5 d) |
| 8 | Q1/Q2 extras (income and expense directly in the wallet) | S–M | S–M |
| 9 | Budget per currency: tables, scope with currency, wallet-expense usage, currency-aware budget UI, follows-income per currency (Q4) + tests | L (2.5–3.5 d) | L (2.5–3.5 d) |

With **all A picks** and budgets per currency (Q4-(b)), steps 1–9 come to **about 9–11 days per
platform, coding and tests only**. This is a rough size, **not a date**: it does not include waiting
for Arthur's answers, review, or QA on both platforms. iOS first, then Android, as with the FX work. It is a new
feature, so it ships as a minor version (1.8.0 line) unless Arthur folds it into 1.7.x.

## 10. Decisions (2026-12-02)

Arthur decided **Q1 = A, Q2 = A, Q3 = A** on 2026-12-02. Then, on the wallet income question:
**"1" (it counts on the day it arrives), "but separate budgets for separate global currencies
balances"**. So:
- Wallet income counts on arrival, **in its own currency's budget**, not in the main one (§5).
  This replaces the earlier fix (a).
- Budgets per currency are in v1 (§5, §9 step 9). Wallets of one currency share one budget.
- **Q4 = (b), decided 2026-12-02** ("B, but separate budgets for each real money currency"). Each
  currency's follows-income = income from outside + transfers in − transfers out, for follows-income
  only (never spending or income anywhere else):
  - a transfer **out** lowers the sending currency's follows-income by the money sent;
  - a transfer **in** raises the receiving currency's follows-income by the money actually received;
  - a month that ends below 0 shows 0 and carries the minus into that currency's next month(s).
  Buying dollars therefore lowers the R$ budget.
- **Each currency that holds real money has its own budget: confirmed, already in the plan.** The
  main balance's currency (R$) keeps today's budget (`Budgets` / `BudgetAllocations`, untouched),
  and each wallet currency gets one budget in that currency (`CurrencyBudgets` /
  `CurrencyBudgetAllocations`, §5). Wallets of one currency share that currency's budget, matching
  the Balances screen. A wallet in the main currency is not allowed in v1, so R$ never has two
  budgets. "Real money" is read as the currencies he actually holds (main + wallets); the ≈ total on
  the Balances screen is only an estimate and has no budget.

The options below are kept for the record.

**Q1. Can a foreign salary land straight in the wallet?** Decided: **A**.
- A (decided): yes. A foreign income gets "Received into: Main / USD wallet". "USD wallet" writes a wallet
  `income` entry in dollars only; the main balance does not see it until he transfers. It counts as
  income on the day it arrives in the **USD** budget's follows-income (§5). This fits a provider that
  holds his dollars (Higlobe). Adds about 0.5 d per platform (the "Received into" choice).
- B: no. Income always lands in the main balance; he then transfers part to the wallet. No extra
  work, and follows-income already counts it.

**Q2. Can he spend dollars directly from the wallet?** Decided: **A**.
- A (decided): yes, "Add expense" / "Add income" on the wallet screen. Both stay out of the main balance
  and reminders. A wallet expense counts in the **USD** budget; a wallet income counts in the USD
  follows-income on the day it arrives (§5). Neither touches the main budget. Adds about 0.5–1 d
  per platform.
- B: transfers only in v1. Simpler, but a payment in dollars has no place to go.

**Q3. Does a transfer count as spending in the budget?** Decided: **A**.
- A (decided): no. Moving money between his own balances is not spending; transfer legs are skipped in
  budget usage and category charts in **both** budgets (§5). The main balance still drops. How a
  transfer moves follows-income between currencies is Q4. About 0.5 d per platform (already inside
  step 3).
- B: yes, like the Investments category today. No reader changes, but buying dollars looks like a
  R$ 5.600 expense in his budget, and moving dollars back looks like new income.

## 11. Mockups (2026-12-02)

Static HTML/CSS mockups in the app's style (Lato, gray100–700, mainMagenta, card radius 12, glass
back button), pt-BR, phone size. They are pictures of the plan, not app code. PNGs and their HTML
sources are kept in the coordinator's notes folder, `usd-wallet-mockups/`:
(a) dashboard "Saldos" row, (b) Saldos screen by currency with the ≈ total, (c) USD wallet with its
balance, USD budget and entries, (d) transfer R$ → US$ with the rate used, (e) foreign income with
"Recebido em: Principal / Carteira USD", (f) USD budget screen. Screen (f) shows the decided Q4 = (b) rule.


## 12. iOS build notes (feature/usd-wallet, 2026-12-02)

Where the iOS build differs from the plan above. Android must copy the build, not the older text.

- **Transfer legs are skipped in one place.** `TransactionRepository.statementPaymentDebitIds()` now
  also returns every row with `wallet_transfer_uuid`. All "used / usage / history" readers already skip
  that set, so §5's per-reader edits were not needed. Balances still count the legs.
- **Editing a transfer:** the main leg has no Edit button; it shows a note instead. To change a
  transfer, delete it (either leg deletes both) and make it again.
- **Prefill when buying dollars (main → wallet):** the form uses the market rate only. The saved
  provider difference and fee defaults are applied only for wallet → main, where they match how the
  1.7.0 defaults were made (money arriving in reais). He still corrects the amounts by hand.
- **"Recebido em: Carteira"** is offered only for a new, one-time, foreign-currency income. A
  recurring or installment income always lands in the main balance (recurring wallet entries are out
  of scope, §7).
- **Per-currency allocations** (`CurrencyBudgetAllocations`): v1 only had carry-forward rows. Since
  2026-12-27 they offer the main account's month choices. Create: one month, always, or until a month.
  Edit: this month, this and later, through a month, all. Delete: this month, this and later, all.
  The rules are in `WalletAllocationPlan` (Swift and Kotlin, the same cases tested on both):
  - `is_recurring = 1` holds from its month until the next such row. Amount 0 ends the series.
  - `is_recurring = 0` is for its own month only, and wins over the repeating row there. Amount 0
    leaves that month without a plan.
  - Rows made before this change are all `is_recurring = 1`, so they mean what they always meant.
- **Not done in v1 iOS:** import duplicate matching and reminders do not skip transfer legs yet
  (§5 rows 4-5). The transfer writes its main leg with `DBHelper.insertTransaction` and schedules no
  reminder itself. Whether a later app-wide reminder pass picks up a future-dated leg was not checked.
- **Dashboard row:** the dashboard never calls `MonthCarouselCell.configure`; the row refreshes when the
  dashboard hands out the cell and on `.walletDataChanged`.

## 13. Per-wallet costs (Arthur, 2026-12-02; units corrected the same day)

Each wallet is one account with its own costs. They prefill transfers; each transfer can override them.

**Units match 1.7.0 exactly** (checked on 3d76ae82):
- Provider difference: app currency per 1 wallet unit × 1,000,000 (R$ 0,05 → 50000), like `fx_spread_micros`.
- Provider fee and IOF: basis points (1,1% → 110), like `fx_fee_bps`. IOF is empty (NULL) by default; no
  legal rate is ever assumed.
- Fixed fee: minor units in its own currency, the wallet's (default) or the main one.

**Defaults** on a new wallet: the saved 1.7.0 defaults for that wallet's currency
(`fxProviderDiffMicros.<CUR>`, `fxProviderFeeBps.<CUR>`); IOF empty; fixed fee 0.

**Data model (additive):**
- `Wallets`: `cost_spread_micros` (0), `cost_fee_bps` (0), `cost_iof_bps` (NULL), `cost_fixed_fee_minor` (0),
  `cost_fixed_fee_currency`.
- `WalletEntries` (transfer legs and incomes): `market_rate_micros`, `cost_spread_micros`, `cost_fee_bps`,
  `cost_iof_bps`, `cost_fixed_fee_minor`, `cost_fixed_fee_currency`, `fee_main_minor`, `iof_main_minor`. All
  NULL on old rows. Display only: the saved rate is still `rate_micros`, implied from the two real amounts.

**Math** (`WalletCostMath.quote`):
- Main → wallet: fee and IOF are taken from the reais sent (and a main-currency fixed fee); the rest converts at
  market + difference; a wallet-currency fixed fee comes off the dollars.
- Wallet → main: a wallet-currency fixed fee comes off the dollars first; the rest converts at market −
  difference; then fee, IOF and a main-currency fixed fee come off the reais.
- "Recebido em: carteira": no conversion, so only a wallet-currency fixed fee applies (net income is saved,
  the fee is stored on the entry).

**Not spending (decided, Arthur 2026-12-02):** fees and IOF stay out of budgets. They are not budget
spending in any currency. They show only on the wallet entry and the transfer details.

## 14. Screens and where they are reached from (iOS build, 2026-12-03)

Bottom menu (all tabs): Início · Orçamentos · + · Carteiras · Perfil. A tab root has no back button.
The dashboard has no row under the month card (Arthur: it took space from the transactions list).

```
Início (dashboard) ─ header switcher "R$ | US$" (left of the bell; only with a wallet)
   └─ US$ ─► USD dashboard (same layout: header switcher, month selector, dark month card,
             Transferir / + Gasto / + Receita, search, the same transaction rows) ─ R$ ─► back
   USD dashboard ─ card ─► Currency budget (f/j)    ─ row ─► Entry details (l) ─ Editar / Excluir
Carteiras tab ─► Balances (b) ─ wallet row ─► Wallet (c) ─ Editar carteira ─► Edit wallet (i)
                              ─ "+ Nova carteira" ─► Create wallet (h)
Settings ─ CARTEIRAS ─ "Minhas carteiras" ─► Wallets list (g; first-time explainer when empty)
Wallet (c) ─ Transferir ─► Transfer form (d/m; wallet picker with 2+ wallets; per-transfer costs)
          ─ + Gasto / + Receita ─► Entry form (k)   ─ empty: "Nenhum movimento ainda" (o)
Add transaction (foreign income) ─ "Recebido em: Carteira" (e)
Transaction details (income) ─ "Enviar parte para uma carteira" ─► Transfer form (n)
```

## 15. Balances total card (Arthur picked option A, 2026-12-10)

The ≈ total card on Balances replaced its line chart, scrubber and month slider with ONE control:
13 month bars. iOS: `Finova/Sources/Scenes/Wallet/BalancesTotalCard.swift` (`BalancesTotalCard`,
`MonthBarsView`). Android has no Balances screen yet; the port builds this design, not the old one.

What the card shows, top to bottom:
1. Caption "TOTAL APROXIMADO" / "APPROXIMATE TOTAL" (`wallet.balances.totalTitle`).
2. Month row: magenta month label on the left — "Hoje" / "Today" at index 0, else "Até mar/2027" /
   "By Mar 2027" (`wallet.balances.until`, end of that month). On the right, an outlined magenta
   capsule "Hoje" / "Today" that jumps back to today. The capsule is there only when not at today.
3. The big number "≈ R$ 50.400,00" (rolls when it changes). Hidden values: the mask `••••••` instead;
   VoiceOver reads the hidden-value label, never the amount.
4. The bars: index 0 = today (known, solid gray600), 1...12 = end of each month ahead (forecast,
   dashed outline gray500). Selected bar = magenta (today: solid magenta; ahead: magenta dashed
   outline + 35% magenta fill). One letter under each bar (the month's first letter; today = first
   letter of "Hoje"/"Today"); the selected letter is magenta and bold. Height = 0.15 + 0.85 ×
   (value − min) / (max − min); all equal → 0.6 each. Hidden values: bars keep their shape (as on
   the Budgets tab).
   Tap a bar = pick it. Drag sideways across the bars = the number and label follow live, with a
   selection haptic per bar; on release the rows above reload for that month. A vertical drag
   still scrolls the screen. Accessibility: one adjustable element, label "Mês"/"Month", value
   "<month label>, ≈ <amount>"; swipe up/down = next/previous month.
5. One short line "Estimativa com a cotação de hoje" / "Estimate at today's exchange rate" with an
   (i) button. The (i) opens/closes the full notes under it: each rate line ("US$ 1 = R$ 5,42 · source")
   and "Só uma estimativa. Os saldos ficam separados: nada é convertido."
6. No rate yet: no month row, number or bars; show `wallet.balances.noRate`.

Android (Compose, Material 3):
- Card: same dark gradient `Card`, 12dp corners.
- Month row: `Text` (MainMagenta, bold 14sp) + `OutlinedButton` (or `AssistChip`) "Hoje", shown only
  when `months != 0`.
- Number: `AnimatedContent`/`Text` with the "≈ " prefix; `ValueMask` when values are hidden.
- Bars: one `Canvas` (height 128dp) with `pointerInput { detectTapGestures }` and
  `detectHorizontalDragGestures` (so a vertical drag still scrolls the `LazyColumn`);
  `LocalHapticFeedback` `TextHandleMove` per bar; dashed outline via
  `PathEffect.dashPathEffect(floatArrayOf(3f, 2f))`. Semantics: `progressBarRangeInfo` +
  `setProgress` (or `customActions` next/previous) with the same label and value as iOS.
- Note: `Text` (12sp, Gray400) + `IconButton(Icons.Outlined.Info)` that toggles the notes with
  `AnimatedVisibility`.
- The rows above the card (Main, each currency, each wallet) show `ValueMask` (••••••) in place of
  the amount while values are hidden; the row's content description says the value is hidden, never
  the bullets (iOS: `WalletText.shown`, 2026-12-10).
- Every wallet screen masks while values are hidden and redraws on the eye toggle (iOS 2026-12-10):
  Wallets list rows; a wallet's big balance and its "≈ R$ … today" line; its month budget (used and
  "of"); its entry rows and their "sent/received R$ …" subtitles; an entry's big amount, "value
  then", split-income total ("Parte de … (total)"), both transfer legs, and saved fee / IOF / fixed
  fee lines; the transfer form's wallet picker subtitles. VoiceOver reads "value hidden" wherever
  the mask shows. Left visible on purpose: exchange rates and spread per unit (a price, not the
  user's money) and the fee/quote lines inside the open transfer and split forms (the user is
  typing those amounts). The month card already masks itself.
- Strings to add: `wallet_balances_estimate_short`, `wallet_balances_more_info`,
  `wallet_balances_month_picker` (same en / pt-BR text as iOS).
