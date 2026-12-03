# USD wallet: plan (iOS + Android)

Status: plan only. Branch `plan/usd-wallet` from `origin/release/v1.7.0` (3d76ae82). No feature code.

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
| rate_micros | INTEGER | main currency per 1 wallet unit. Transfers: the **real** rate implied from the two amounts. `income` entries: the rate on the day received (market + provider difference/fee defaults), for follows-income (§5). NULL for `expense`/`adjustment` |
| counter_currency, counter_amount_minor | TEXT, INTEGER | Transfers: the other leg's money, so the entry reads alone ("R$ 5.600,00 → US$ 1,000.00"). `income` entries: the value in the main currency on the day received, frozen at save; this is what follows-income counts |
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
| Budget follows income | do not count a wallet→main transfer as income | `BudgetFollowsIncomeService.countedIncome` :263 | `BudgetFollowsIncome.incomeByMonth` :52, `BudgetFollowsIncomeStore` |
| Import duplicate matching | ignore transfer legs | import matcher | importer |
| Reminders | no reminders for transfer legs | `TransactionNotificationManager` | `NotificationPlanner.kt:91` |

Balances, forecasts, the negative-balance alert and the dashboard total need **no** change: the reais
really left (or arrived), so they must count.

### Salary into the wallet must still count as income (Q1-A + Q3-A)

With both picks, a dollar salary received into the wallet is a wallet `income` entry, which
budget-follows-income never reads (it reads `Transactions`), and the later wallet→main transfer is
excluded from follows-income. So that salary would **never** count as income for budgets. Two fixes:

- **(a) Planned behaviour (coordinator's pick, Arthur to confirm).** Follows-income also reads wallet `income` entries, at their value in the main
  currency **on the day received**: the entry saves `rate_micros` (the same market rate + provider
  difference/fee defaults as a foreign income in 1.7.0) and `counter_amount_minor` (the converted
  value). Wallet→main transfers stay excluded.
  - Month attribution: right. The salary counts in the month it arrived, like a foreign income landing
    in Main does today.
  - Double counting: none. The income is counted once (the wallet entry); the transfer is a move.
  - Cost: one extra source in `BudgetFollowsIncomeService.countedIncome` (iOS) and
    `BudgetFollowsIncome.incomeByMonth` (Android), plus a test. About 0.5 d per platform.
- **(b)** A wallet→main transfer counts as income when its dollars came from wallet income.
  - Month attribution: wrong. The salary counts in the month he moves it, which can be months later,
    or never if he keeps it in dollars.
  - Double counting: risky. It needs to track which dollars came from income and which came from an
    earlier main→wallet transfer (or he moves the same dollars out, back and out again), which needs
    per-dollar lot tracking.

**Every** wallet `income` entry counts: a salary received through "Received into: USD wallet" (Q1-A)
and one added with "Add income" on the wallet screen (Q2-A). Income is income, wherever it lands.
Wallet `transfer_in` never counts (those reais were already counted when they first arrived in Main),
and neither does a wallet→main transfer. Wallet `expense` entries do not touch budget usage, charts or
reminders: budgets stay on the main balance.

## 6. UX

### Entry points
- Dashboard: under the month card, a small **"Balances"** row ("R$ 37.358 · US$ 1,240") that opens the
  Balances screen. Hidden until a wallet exists.
- Settings → "Wallets": create, rename, archive. Creating asks for the name, the currency (USD first)
  and "How much do you have now?" (the opening balance).

### Balances screen
- One row per currency: **Main · R$ 37.358,58**, **USD · US$ 1,240.00**. Wallets of the same currency
  are summed; tap a row to see each wallet.
- Footer: "≈ R$ 44.350 total at today's rate (Market rate · 18:59)". It uses
  `ForeignCurrencyService.cachedLatest`, which already quotes into the display currency. Offline with
  no cached rate: hide the total, never guess.
- If the display currency equals a wallet's currency, the rate is 1.

### Transfer (main → wallet)
Form: From **Main** → To **USD wallet**; "You send R$ [5.600,00]", "You get US$ [1,000.00]", date.
- He types either amount. The other one is prefilled from today's rate **with the provider difference
  and fee defaults he already saved for USD** (1.7.0 FX work); he then corrects it to what really
  happened.
- Under the fields: "Rate 5,6000". The saved rate is implied from the two typed amounts.
- Both legs are written in one DB transaction. Editing or deleting either leg edits or deletes both.

### Transfer from a received income
On a received income's Details (any currency): **"Send part to a wallet"** opens the same form, with
"You send" prefilled with the income amount. The income row does not change; the transfer is a
separate pair, so budgets and follows-income still see the full income.

A foreign income received straight in dollars (the Higlobe case): see Q1.

### Transfer back (wallet → main)
The same form reversed: "You send US$", "You get R$". The main leg is an income row in category
Transfer, excluded from follows-income (§5).

### Wallet screen
The balance on top in its own currency, the entries below (a transfer shows both sides), and the
buttons **Transfer**, **Add expense**, **Add income** (see Q2).

## 7. Out of scope for v1

Recurring wallet entries; budgets per wallet; credit cards in a wallet; wallet→wallet between two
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
- Budgets: a transfer leg is not in category usage, charts or follows-income; wallet→main is not
  counted as income.
- Follows-income fix (a): a wallet `income` of US$ 1,000 on day D, saved at rate 5,6000, adds
  exactly R$ 5.600,00 (`counter_amount_minor`) to D's month, also when the rate moves later or the
  display currency changes. A later wallet→main transfer of those dollars adds nothing, and a
  main→wallet transfer (wallet `transfer_in`) adds nothing: the salary is counted once. A wallet
  `expense` changes no budget figure.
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

With **all A picks** (Q1-A, Q2-A, Q3-A and fix (a) above), steps 1–8 come to **about 6–8 days per
platform, coding and tests only**. This is a rough size, **not a date**: it does not include waiting
for Arthur's answers, review, or QA on both platforms. iOS first, then Android, as with the FX work. It is a new
feature, so it ships as a minor version (1.8.0 line) unless Arthur folds it into 1.7.x.

## 10. Decisions (2026-12-02)

Arthur decided **Q1 = A, Q2 = A, Q3 = A** on 2026-12-02. The income gap that Q1-A + Q3-A open is
closed by fix (a) in §5, which is the planned behaviour: **coordinator's pick, Arthur to confirm**.
The options below are kept for the record.

**Q1. Can a foreign salary land straight in the wallet?** Decided: **A**.
- A (pick): yes. A foreign income gets "Received into: Main / USD wallet". "USD wallet" writes a wallet
  `income` entry in dollars only; the main balance does not see it until he transfers. Budgets still
  count it as income, at its value in reais on the day received (§5, fix (a)); without that fix,
  Q1-A + Q3-A would lose the salary from budget-follows-income. This fits a provider that holds his
  dollars (Higlobe). Adds about 1 d per platform (the "Received into" choice + fix (a)).
- B: no. Income always lands in the main balance; he then transfers part to the wallet. No extra
  work, and follows-income already counts it.

**Q2. Can he spend dollars directly from the wallet?** Decided: **A**.
- A (pick): yes, "Add expense" / "Add income" on the wallet screen. Both stay out of the main balance
  and reminders. A wallet expense also stays out of budgets. A wallet income **does** count in
  budget-follows-income at its value in reais on the day received (§5, fix (a)), the same as a salary
  received into the wallet. Adds about 0.5–1 d per platform.
- B: transfers only in v1. Simpler, but a payment in dollars has no place to go.

**Q3. Does a transfer count as spending in the budget?** Decided: **A**.
- A (pick): no. Moving money between his own balances is not spending; transfer legs are skipped in
  budget usage, category charts and follows-income (§5). The main balance still drops. With Q1-A, a
  dollar salary still counts as income through fix (a) in §5, so excluding the transfer never loses
  it and never counts it twice. About 0.5 d per platform (already inside step 3).
- B: yes, like the Investments category today. No reader changes, but buying dollars looks like a
  R$ 5.600 expense in his budget, and moving dollars back looks like new income.
