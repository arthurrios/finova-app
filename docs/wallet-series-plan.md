# Wallet repeat, installments, card and business-day rule (P12 option B)

Status: PLAN. No data code yet. Arthur chose B (2026-12-08): wallet incomes and expenses get the
four options the main account has, on the same shared screens (add/edit sheet, details, allocation
details). Nothing is hidden any more in wallet mode.

## 0. Rules this plan keeps

- Migrations only ADD tables, columns and indexes. No column changes, no drops, no backfill that
  rewrites a user's existing data. Every new column is NULL on old rows, and NULL means "behaves as
  today" (a one-off entry, exact date, no card).
- Wallet money never enters `Transactions`. Wallet rows stay in `WalletEntries`.
- Amounts stay in the wallet's currency everywhere, notifications included.
- New columns are sync-shaped (uuid strings, no integer foreign keys), so the sync branch can carry
  them later without a rebuild.

## 1. How the main account does it (what we copy)

- Repeat: every month is a REAL row, made ahead for 36 months (`SeriesMonths.horizonMonths`), topped
  up from the dashboard (`materializeAllSeries`). Identity of one month = `series_period`.
- Installments: N real rows made at once; the remainder goes on installment 1.
- Card: purchase row holds `credit_card_id` + `statement_id`; the statement row in the list is made in
  memory (`generateStatementTransactions`); card purchases are hidden from the month list and the
  balance; the statement payment moves the money.
- Business-day rule: row stores `business_day_rule`, `unadjusted_date` (the picked date) and
  `series_period`; `date` is the shifted date. `OccurrenceDateCalculator` + `BusinessDayAdjuster`.
- Edit / delete scope: this month / this and next months / all (`RecurringEditOption`,
  `RecurringCleanupOption`).

The main managers are keyed on integer `Transactions.id`, so the wallet gets a small engine of its
own (`WalletSeries`) that reuses the date math (`OccurrenceDateCalculator`, `BusinessDayAdjuster`,
`SeriesMonths`) and the screens, not the managers.

## 2. Data (migration `migrateWalletSeriesColumns`, add-only, idempotent)

New nullable columns on `WalletEntries`:

| column | meaning |
|---|---|
| `series_uuid TEXT` | uuid of the first entry of a repeat or installment series. NULL = one-off. |
| `series_kind TEXT` | `recurring` or `installments`. |
| `series_period INTEGER` | month anchor this row was scheduled for (identity inside the series). |
| `installment_number INTEGER`, `total_installments INTEGER` | installments only. |
| `original_amount_minor INTEGER` | installments: the full purchase amount. |
| `business_day_rule TEXT` | `exact` / `nextBusinessDay` / `previousBusinessDay`; NULL = exact. |
| `unadjusted_date INTEGER` | the picked date; `date` stays the shifted date. |
| `credit_card_uuid TEXT` | card that paid (see §4). |
| `statement_uuid TEXT` | statement this purchase sits on (see §4). |

Indexes: `(series_uuid, series_period)` partial on `series_uuid IS NOT NULL`;
`(statement_uuid)` partial.

Row uuids for repeat months are deterministic: `DeterministicIdentity`-style hash of
`series_uuid + series_period`, so two devices make the same row and a re-run never duplicates.

A deleted month stays as a row with `is_deleted = 1` (a tombstone). The generator skips months that
have a tombstone. (The main account keeps this in UserDefaults per device; a row syncs.)

## 3. Series logic (`WalletSeries`)

- Create repeat: insert month 1, then make months up to `max(now, start) + 36`. Each new month copies
  the latest month at or before it (so "edit this and next" carries forward), dates from
  `OccurrenceDateCalculator.occurrencePair(unadjusted, month, rule)`.
- Top-up: run from the wallet dashboard load and from the main `materializeAllSeriesInBackground`.
- Create installments: N rows, amount = total / N, remainder on #1, months 1...N.
- Edit scope: same alert as the main sheet. This one = `series_period ==`; this and next = `>=`;
  all = every row. Installments: "all" only, like the main account.
- Delete scope: same three options. This one = tombstone; this and next = delete `>=` and mark the
  series ended (no more top-up); all = delete every row.
- Income rate: a wallet income stores the rate of the day it is received. For future months the rate
  stays NULL and is filled the first time the app runs on or after that date (§6 Q4).
- Budget: wallet budgets read `series_period` for the month (same as main `COALESCE`).
- Balance: uses `date` (the shifted date), and only rows whose date has come, like today.
- `WalletLedger` ids: move wallet ids to their own range (start at −1,000,000,000). Card statement
  rows already use small negative ids (`-(stmtId*1000+cardId)`), so today they can clash.

## 4. Paid by card in a wallet

Cards and statements have NO currency today; every card is in the app currency. Two ways:

- **4A (my pick): a card has a currency.** Add `currency TEXT` (NULL = app currency) to
  `CreditCards`. A wallet expense can pick only cards of the wallet's currency (e.g. a USD card).
  Its statement is in that currency, shows on the WALLET dashboard as one "Fatura" row (in memory,
  like the main one), and its payment is a wallet expense. The main account never sees it.
  Statement totals for such a card read `WalletEntries` (by `statement_uuid`) instead of
  `Transactions`. Cards screen shows the currency on the card.
- **4B: pay a wallet purchase with an app-currency card.** The USD amount converts to R$ at the day's
  rate (+ IOF) and lands on the normal R$ statement as a main-account row; the wallet balance does
  not move. This is really a main-account foreign purchase, so it belongs to the main sheet (its FX
  card), not to the wallet.

Statement link uses `credit_card_uuid` / `statement_uuid` strings (sync-shaped). `CreditCards` and
`CreditCardStatements` already have `uuid` (`migrateUuidColumnsV1`), and `Transactions` already uses
the same two column names, so the wallet copies that shape.

## 5. Notifications

- Wallet repeat and installment reminders use their OWN month buckets:
  `wallet_month_<currency>_<yyyy-m>` and `wallet_reminder_<currency>_<yyyy-m>`. Same 08:00 time,
  same one-year cap, same 30-day reminder as the main managers. Amounts in the wallet currency.
- One-off wallet entries keep no reminder (as today).
- Every wallet mutation (add, edit, delete, cloud-in later) reschedules the affected buckets, per the
  notification lifecycle rule. Cancels are batched (one `removePending…` call per reschedule, never
  per row).
- Wallet card statements reuse `StatementNotificationManager` (`statement_*_<id>`), amounts in the
  card currency.

## 6. Open questions (my pick first)

1. Card in a wallet: 4A (card has a currency, statement on the wallet) or 4B (app-currency card,
   converts to R$)? **Pick 4A.**
2. Split income: today a main income can be split into wallets (`split_of_transaction_id`). If that
   main income repeats, should the wallet part repeat with it? **Pick: yes, each main month makes
   its wallet part; editing the split edits this and next months.** Splitting a wallet income is
   not in scope.
3. Deleted repeat month: tombstone row (syncs) or UserDefaults like the main account (per device)?
   **Pick tombstone.**
4. Future wallet incomes: freeze the "value then" rate when the day comes (needs a rate on that
   day) or at save? **Pick: when the day comes; until then show "≈" with today's rate.**
5. Notification buckets: separate wallet buckets (above) or merge into the main month buckets?
   **Pick separate** (the main buckets already overwrite each other between series; not making
   that worse).

## 6a. Answers (Arthur, 2026-12-08, via the coordinator: "1A 2A")

- Q1 = 4A: a card can have its own currency (nullable `CreditCards.currency`, NULL = app currency).
  Guard: existing R$ cards must give exactly the same statement totals. Tests that lock today's
  R$ statement totals land BEFORE any change to the statement code.
- Q2 = yes: a split part repeats with its recurring income.
- Q3–Q5 (Arthur, 2026-12-08, via the coordinator: "All Picks"):
  - Q3: a deleted repeat month is a tombstone row (`is_deleted = 1`), so it syncs.
  - Q4: a future wallet income freezes its "value then" rate when its day comes; until then the
    screens show "≈" with today's rate.
  - Q5: wallet reminders use their own buckets (`wallet_month_<cur>_<yyyy-m>`,
    `wallet_reminder_<cur>_<yyyy-m>`), never the main month buckets.

What Q2 already has, and what is left (checked in code at a0b48124):
- Done: editing a recurring income's split for "this and next" / "all" writes the parts into every
  month that exists (`WalletService.applySplitToSeries`, tests in `WalletSeriesSplitFlowTests`).
- Left 1: the add sheet offers a split only for a one-off new income (`splitAvailable` in
  `AddTransactionModalView`). To match Q2, offer it on a new recurring income and write the parts
  into every generated month.
- Left 2: months made later by the rolling top-up (`materializeMissingOccurrences` in
  `RecurringTransactionManager`) get no parts; nothing there calls the split code. Each new month
  must copy the parts of the month it is copied from.

## 7. Order of work

1. Migration + model fields + read/write in `WalletService` (tests: old rows unchanged, new columns
   NULL).
2. `WalletSeries`: create / top-up / edit scope / delete scope + rule dates (unit tests).
3. Sheet: un-hide repeat, installments, "Data exata" in wallet mode; wallet save branch calls
   `WalletSeries`; edit opens the scope alert.
4. Details: series info rows ("Parcela 3/10", repeat icon) come from the projected `Transaction`.
5. Notifications.
6. Card (Q1 = 4A): first tests that lock today's R$ statement totals; then card currency, wallet
   statements, wallet "Fatura" row, payment.
7. Split follow-through (Q2 = yes): split on a new recurring income, and parts copied into months
   made by the top-up; tests for both.

Note for step 2: `WalletService.balance(walletUuid:asOf:)` with `asOf` nil counts EVERY entry. Once
future repeat months exist as rows, callers that mean "today" must pass today, or the balance
would include months that have not happened.
