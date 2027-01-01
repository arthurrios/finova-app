# Sync wire format, version 1

Status: draft for review. Written 2026-12-09 on `feature/cloud-sync` (based on `release/v2.0.0`).
Plan: `docs/cloud-sync-plan.md` step 1. Columns were read from a 2.0 Debug database
(simulator data, `pragma table_info`).

This file says **what** travels between devices, and how. iCloud and Google Drive carry the
same thing. iOS and Android write the same thing.

---

## 1. The unit: one change

```json
{
  "t": "transactions",
  "id": "8F0C…-UUID",
  "v": { "amount": 5000, "title": "Coffee" },
  "c": { "amount": "0001765300000000-0003-A1B2C3D4", "title": "0001765300000000-0001-A1B2C3D4" },
  "s": 1
}
```

| Key | Meaning |
|---|---|
| `t` | Table wire name (section 4). |
| `id` | Row uuid. The row key everywhere. |
| `v` | Field values. Only fields this change carries. |
| `c` | One clock per field in `v`. Same keys as `v`. |
| `s` | Wire format version of the writer. |

The delete mark is the field `_deleted` (`true` / `false`). It has its own clock, like any field.

A device keeps every field it receives, also fields it does not know (an older app).
It never removes a field it does not know.

---

## 2. The clock (HLC)

Text: `<ms>-<counter>-<device>`
- `ms`: 16 digits, zero-padded, milliseconds since 1970.
- `counter`: 4 hex digits, zero-padded.
- `device`: 8 hex digits, the device id (section 2.1).

Because every part has a fixed width, **comparing two clocks as text gives the right order**.
Ties can only happen on the same device, and a device never gives the same clock twice.

New clock on this device:
1. `now` = phone time in ms.
2. If `now` > last `ms`: use `now`, counter 0.
3. Else: keep last `ms`, counter + 1.

When a change arrives: the local clock moves to at least the arriving `ms` (and counter), so the
next local edit is later than everything this device has seen. A clock more than 24 hours in the
future is not adopted as "now" (it is still stored and compared). This stops a broken clock on
one device from pushing every other device far into the future.

### 2.1 Device id

- 8 random hex digits, made once per app install.
- Stored outside the database (iOS: Keychain, "this device only"; Android: no-backup files),
  so a database copied to another phone or restored from a backup does not bring the id along.

---

## 3. Values

| Kind | On the wire |
|---|---|
| Money | Integer, minor units (cents), as stored today. |
| Date / time | Integer, as stored today (epoch seconds, or the app's month anchor). |
| Text | String. |
| Yes / no | `true` / `false`. |
| Link to another row | The other row's uuid (string). Never a local integer id. |
| Empty | `null`. |

---

## 4. Tables

"Local only" columns never travel. In every table these are local only:
`id`, every integer link (`*_id` that points at a local row), `ck_record_id`, `ck_modified_at`,
`ck_system_fields`, `ck_parent_record_name`, `sync_status`, `rev`, `rev_device`, `updated_at`,
`user_id`, `shared_group_id`, `created_by_uid`. `is_deleted` travels as `_deleted`.

### transactions (iOS `Transactions`)

Travels: `title`, `category`, `type`, `amount`, `date`, `budget_month_date`, `is_recurring`,
`has_installments`, `installment_number`, `total_installments`, `original_amount`,
`is_credit_card_statement`, `is_statement_overridden`, `credit_card_uuid`, `statement_uuid`,
`parent_transaction_uuid`, `settled_by_transaction_uuid`, `is_early_payment`,
`cancelled_by_transaction_uuid`, `is_cancellation_refund`, `statement_payment_uuid`,
`is_statement_payment`, `business_day_rule`, `unadjusted_date`, `series_period`,
`repeat_rule`, `import_batch_uuid`, `fx_currency`, `fx_amount`, `fx_rate_micros`, `fx_rate_date`, `fx_locked_at`,
`fx_entry_rate_micros`, `fx_entry_rate_date`, `fx_is_received`, `fx_rate_source`, `fx_fee_bps`,
`fx_spread_micros`, `wallet_transfer_uuid`.
`family_transfer` (text, only on money between a Personal and a family group): see `family-groups-build.md`.

Local only, rebuilt from uuids: `credit_card_id`, `statement_id`, `parent_transaction_id`,
`settled_by_transaction_id`, `cancelled_by_transaction_id`, `statement_payment_id`.

`repeat_rule` is text: `1|<group>|<unit+interval>|<days>|<first day>|<last day>|<lane>`, for example
`1|6F0…|m1|15,W|20270115||W` (the 15th and the last workday of every month) or `1|6F0…|w2||20270108|20271231|0`.
Unit `m` = months, `w` = weeks. Days are yyyymmdd. Each lane is its own series (own parent, one row per
month) and its first row has `is_recurring = 0`, so a version that does not know the rule adds no rows.
A rule that can not be read is kept as it is, and its rows are not topped up.

Derived uuid: row of a rule `txrepeat|<group>|<lane>|<yyyymmdd>`,
recurring month `txinstance|<parentUuid>|<yyyymm>`,
installment `installment|<parentUuid>|<installment_number>`.

**Month keys in every derived name are `yyyymm`** (for example `202612`), on both apps. Not the
iOS month anchor: the anchor is a time stamp that depends on the time zone, and Android stores
`yyyymm`. iOS reads the month of an anchor in UTC after adding 14 hours, so the result does not
depend on the zone the phone is in now (an anchor is midnight on the 1st somewhere in UTC−12 to
UTC+14). A derived uuid that a row of another slot already holds is not taken: the new row keeps a
random uuid. The value of a month field on the wire is a separate question (step 4).

### budgets (iOS `Budgets`)

Travels: `month_date`, `amount`. Derived uuid: `budget|<accountId>|<sharedGroupId or "">|<yyyymm>`.
The account is in the name because a budget month is unique per account. Currency budgets:
`currencybudget|<accountId>|<currency>|<yyyymm>`.

### credit_cards (iOS `CreditCards`)

Travels: `name`, `last_four_digits`, `card_brand`, `closing_day`, `due_day`, `credit_limit`,
`card_color`, `is_default`, `created_at`, `accounts`.
`accounts` — whose the card is: text, null = the main account always. Entries `<yyyymm>=<account>`
separated by commas, oldest first. `<yyyymm>` is the closing month of the first statement the entry
holds for (`000000` = from the start), `<account>` a wallet uuid, `main`, or `none` (counted nowhere:
the wallet was deleted). One value with one clock. A statement belongs to the last entry not after its
closing month, and its purchases with it. An account that is not an open or archived wallet in the
main currency, in the same space, counts as `main`. In a copied group the wallet uuids become the
copies'. A person who sees only a part of a group gets the card without this field.

### credit_card_statements (iOS `CreditCardStatements`)

Travels: `credit_card_uuid`, `closing_date`, `due_date`, `is_paid`, `paid_date`, `paid_amount`,
`is_dates_overridden`, `created_at`.
Local only: `total_amount` (a cache; each device adds up its own rows).
Derived uuid: `statement|<cardUuid>|<closing yyyymm>`.

### budget_allocations (iOS `BudgetAllocations`)

Travels: `month_date`, `category_key`, `allocated_amount`, `is_recurring`, `parent_allocation_uuid`,
`repeat_rule`.
Derived uuid: allocation month `allocinstance|<parentUuid>|<yyyymm>`; a month of a `repeat_rule`
`allocrepeat|<group>|<yyyymm>`.

`repeat_rule` on an allocation (also in `currency_budget_allocations`) has the format of a transaction's
`repeat_rule`, with these differences:

- One row per month and category. By months the amount is for the whole month. By weeks `allocated_amount`
  = amount per time x how many times the repeat falls in the month. A month with none has no row.
- By months there is no day to choose: the days are always `1`, the first day is day 1 of a month and the
  last day is the end of a month. A rule with several days (made by a test build of 2026-12-31) still has one
  amount per month: lane x number of days. The next edit of "this and later" or "all", or a changed repeat,
  writes it with day 1 and the month's amount.
- The lane (the last part) is the amount per month (months) or per time (weeks) in minor units, for example
  `1|<group>|m2|1|20270101||15000`.
  If it is not a number, use the newest live row's amount divided by its count. An edit of one month, or
  "through this month", does not change it. "This and later" and "all" do.
- The rows have `is_recurring` 0 and no parent. The group ties them. An app that does not know the rule
  sees plain one-month allocations.
- Every month with no end has no rule: it stays a series with `is_recurring` 1.
- The first day of a repeat by weeks is the picked date.
- A month the user deletes keeps its rule and is never made again. A row removed by a change, by "this and
  later" or by "all" gets `repeat_rule` = NULL before it is deleted, except when its group still has later
  rows after a new end.
- Months are added only after the group's last row, up to 36 months ahead, and not where the category
  already has another allocation. A month that comes back takes its derived uuid again.
- A changed repeat starts at the opened month or the current one, whichever is later. Earlier rows keep the
  old rule, ended the day before. An old series that is changed becomes `m1` rows with the same group.

A new or changed repeat replaces the category's other allocations from its first month (never a past one)
to its end, or 36 months ahead: months of the repeat get its amount, and the ones in between are removed,
unless the category has its own expenses there: then the month gets a plain allocation of their total.
Another series that loses months ends there. The user sees the months first.

### wallets (iOS `Wallets`)

Travels: `name`, `currency`, `opening_balance_minor`, `opening_date`, `sort_order`, `is_archived`,
`cost_spread_micros`, `cost_fee_bps`, `cost_iof_bps`, `cost_fixed_fee_minor`,
`cost_fixed_fee_currency`, `created_at`.

### wallet_entries (iOS `WalletEntries`)

Travels: `wallet_uuid`, `kind`, `amount_minor`, `date`, `title`, `category`, `transfer_uuid`,
`rate_micros`, `counter_currency`, `counter_amount_minor`, `market_rate_micros`,
`cost_spread_micros`, `cost_fee_bps`, `cost_iof_bps`, `cost_fixed_fee_minor`, `fee_main_minor`,
`iof_main_minor`, `cost_fixed_fee_currency`, `split_source_minor`, `series_uuid`, `series_kind`,
`series_period`, `installment_number`, `total_installments`, `original_amount_minor`,
`business_day_rule`, `unadjusted_date`, `credit_card_uuid`, `statement_uuid`, `series_end_period`,
`created_at`.
A transfer straight between two wallets is two rows with one `transfer_uuid`, a `transfer_out` and a
`transfer_in`, and no row in `transactions`. Each keeps the other side in `counter_currency` and
`counter_amount_minor`. `rate_micros` (main currency per unit) is set only when one side is in the
main currency. An app that does not know this shows both rows as transfers with the main account.
Derived uuid for series rows: `walletinstance|<series_uuid>|<yyyymm>`.

### currency_budgets (iOS `CurrencyBudgets`)

Travels: `currency`, `month_date`, `amount`, `created_at`.
Derived uuid: `currencybudget|<accountId>|<currency>|<yyyymm>`.
`currency` names a plan, here and in `currency_budget_allocations`: a currency code is the plan the
wallets of that currency share, `wallet:<wallet uuid>` one wallet's own plan in its currency, and
`all` the total for every account in the main currency. The main account's part is `budgets` and
`budget_allocations`. An app that does not know the last two keeps the rows and shows neither.
`view:<view uuid>` is the total of one of the person's own views (see settings), only in Personal: it
is left out when Personal is copied or moved into a group, and a group alert never tells it.

### currency_budget_allocations (iOS `CurrencyBudgetAllocations`)

Travels: `currency`, `month_date`, `category_key`, `allocated_amount`, `is_recurring`, `repeat_rule`,
`created_at`. `repeat_rule` works as in `budget_allocations`. Where a repeat starts in the middle of a
row with `is_recurring` 1, that one ends with an amount 0 row in the same month.
`is_recurring` 1 holds from its month until the next such row, and amount 0 ends it. `is_recurring` 0
is for its own month only and wins there, and amount 0 leaves that month without a plan. Of two rows
for one month and kind, the newest counts.

### categories (iOS `Categories`)

Travels: `key`, `is_builtin`, `name`, `name_language`, `icon_asset`, `color_index`, `sort_order`,
`is_hidden`, `created_at`.
Built-in categories use the literal uuid `builtin.<key>` on both apps (not a UUIDv5). Every
device has the built-ins from the start, so they get the same uuid everywhere. Custom categories
use a random uuid.

### settings (iOS `SyncSettings`)

One row per setting, `t = "settings"`, `id` = derived uuid `setting|<name>` (UUIDv5, the same
namespace as the other derived uuids). Field `value` holds the value (an integer,
except `mainAccountName`, `allWalletsOut`, `walletSplit` and the views, which are text).
Local table: `SyncSettings (uuid, user_id, name, value, is_deleted)`. `name` is local only;
`value` has no type, so integers stay integers.
- `balanceOffset` — integer, minor units. A user edit (Adjust balance) is clocked like any edit.
- `balanceHistoryStart` — integer month anchor the balances start from, or `Int.min` for
  "all history" (see the balance-history note). Decided by the app, so written with NO clock.
- `accountCurrency` — the currency the account's amounts are kept in, as one integer: the three
  ASCII capitals, 8 bits each (`BRL` = `0x42524C`). A pick in Settings is a clocked user edit. A
  device offers its own currency with NO clock, and only after its first full download. Every
  device adopts the value as its app currency (also over "auto"), and the automatic rate pass
  writes nothing while the device's currency differs from it (2026-12-12 incident).
- `mainAccountName` — text, at most 40 characters: what the person calls the main account, for
  example its bank. Empty means no name. Personal only. A clocked user edit.
- `allWalletsOut` — text: the accounts this person leaves out of "All wallets", as wallet uuids and
  `main`, separated by commas. Empty: all are in. For a group the name is `allWalletsOut|<group id>`,
  and the row stays in the person's own settings. Unknown ids are ignored. A clocked user edit.
- `walletSplit` — text: how a total is split between the wallets when nobody splits it by hand. Empty,
  `one:<id>`, `equal`, or `percent:main=60,<uuid>=40` (whole percents, sorted by id, at most 100
  together). Groups as in `allWalletsOut`. Anything else means no split. A clocked user edit.
- A person's own view of chosen wallets: one row for each, always in the person's own settings. `id` is
  a RANDOM uuid, and the name does not travel, so `value` says what it is: `view:` and JSON with sorted
  keys, `{"accounts":["main","<wallet uuid>"],"group":"<group id>","name":"…","order":0}` (`group` is
  left out for Personal). Unknown accounts are ignored, and a view with none left is not shown. Deleting
  a view also deletes its `view:<id>` totals. A clocked user edit.
- `allocationTagBook` — the allocation tags (today in `AllocationTagStore`). Not built yet.

Rules (both apps):
- A value the user did not edit on this device (decided by the app, or held from before sync)
  gets a row with no clock. The first full pull replaces it with another device's value; it is
  sent only when the cloud has none, after the first full pull (plan rule R2).
- Defaults never get a row and never travel: offset `0`, start "all history". An empty device
  decides "all history" before it has seen the other device's offset.
- Seeded built-in categories never travel either: every device seeds the same rows with the same
  fixed uuids, so a seed is marked as sent (2026-12-12). A rename or a hide gets a real clock.
- A reset that is not a user edit (the demo seeder) writes no row.
- After a pull, the rows are copied to where the app reads them (iOS: UserDefaults).
Other UserDefaults values stay local (screen state, coach marks, cache values).

### Not synced

`ImportBatches` (import history of this device), `FxRates` (a rate cache), `BudgetGroups`,
`GroupMembers`, `GroupInvitations`, `SyncMetadata`, `ProjectionSyncState` (old sync and groups),
`Budgets_new` (migration leftover).

---

## 5. Gaps to fix before sync (plan step 3)

1. `WalletEntries.split_of_tx_id` is a local integer link to a transaction. Add
   `split_of_tx_uuid`, fill it, and send that.
2. Generated rows must use the derived uuids above: recurring months, installments, statements,
   allocation months, wallet series rows, built-in categories, budgets. Today some use random uuids.
3. Default wallet: **checked 2026-12-09, there is none.** Wallets are made only by the user
   (`WalletForms`) or the Demo seed. A random uuid is right.
4. Statement transactions (`is_credit_card_statement = 1`): **checked 2026-12-09.** The
   statement row in the list is built in memory (`CreditCardService`, negative ids) and is
   never stored, so it does not sync. Each device builds it from its synced card rows.
5. Android has fewer columns than iOS (no uuid, no fx, no wallets yet). Android maps what it has
   to the same wire names and keeps all other fields as they arrive (section 1).

---

## 6. Where it goes

### iCloud (CloudKit)

- Container: `iCloud.com.arthurrios.FinanceApp.sync` (new; see the test plan, rule 4). Never the old
  `iCloud.com.arthurrios.Finova`. Private database. One zone: `FinovaSync`.
- **One record type for every table: `SyncRow`.** Record name: `<t>.<id>`
  (for example `transactions.8F0C…`). Fields:
  - `t` (String), `s` (Int64),
  - `payload` (encrypted String): the JSON of all current field values of the row,
  - `clocks` (encrypted String): the JSON of all field clocks.
- Why one generic type: new app fields go inside `payload`. **We never add a CloudKit field
  again**, so the "field not in production schema" failure (old cause 6) can not happen.
  We deploy `SyncRow` to Production once, before the first TestFlight build.
- `payload` and `clocks` use CloudKit's encrypted fields: Apple stores them encrypted with the
  user's keys. If the user loses those keys, CloudKit loses the copy, but the local database
  still has everything and uploads it again (no data loss).
- The record always holds the **whole row** (all fields and clocks). The receiver still merges
  field by field (plan section 3.2), so a whole record never overwrites a newer local field.
- Owner marker: record `owner` (type `SyncOwner`) with `account` (the Finova account id),
  `movedTo`, `movedAt`.

### Google Drive (app data folder)

- Files as in the plan, section 5.2. Each line of a `changes-<n>.json` file is one change (section 1).
- `snapshot-<n>.json` is a list of whole rows: `{ "t", "id", "v" (all fields), "c" (all clocks), "s" }`.
- `owner.json`: `{ "account", "movedTo", "movedAt" }`.

---

## 7. Local sync state (both apps)

Design, decided in plan step 3 (2026-12-09). What was built is in 7.1.

- **Table `SyncFieldState`**: `(table, uuid, field, clock, dirty)`. One row per synced field.
  This keeps all sync data out of the app tables, so the existing app code does not change shape.
- **Clocks are stamped by database triggers** (`AFTER INSERT` and `AFTER UPDATE OF <column>` on
  each synced table). So every write path gets a clock, also the ones we forget. (The old branch
  used a trigger for uuids for the same reason.) The clock is made in plain SQL (see below).
  While the app applies inbound changes, the `applying` flag stops the triggers, and the inbound
  path writes the arriving clocks with `dirty = 0` itself.
- **Table `SyncState`** (key, value): first full pull done, the CloudKit engine state, the Drive
  read positions per device, the chosen place. Saved in the same transaction as the rows.
- **No app function is needed (checked 2026-12-09).** Android's built-in SQLite can not take
  app functions, so the clock is made in plain SQL inside the trigger, the same on both apps:
  a one-row table `SyncClock (last_ms, counter, device, applying)`. The trigger first moves the
  clock (`last_ms = MAX(last_ms, now_ms)`, `counter` back to 0 when `now_ms` is newer, else
  `+ 1`), then writes `printf('%016d-%04x-%s', last_ms, counter, device)` into `SyncFieldState`.
  `now_ms` is `CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)`.
  Every trigger has `WHEN (SELECT applying FROM SyncClock) = 0`; the inbound path sets
  `applying = 1` and writes the arriving clocks itself.
- The trigger writes `SyncFieldState` with **no conflict clause**: first a plain
  `UPDATE SyncFieldState SET clock = …, dirty = 1 WHERE tbl = … AND uuid = NEW.uuid AND field = …`,
  then `INSERT INTO SyncFieldState SELECT … WHERE NOT EXISTS (same row)`.
  - Not upsert (`ON CONFLICT … DO UPDATE`): it needs SQLite 3.24 (Android 11). minSdk is 26,
    Android 8.0, which ships SQLite 3.18.
  - Not `INSERT OR REPLACE`: SQLite uses the conflict clause of the statement that fires the
    trigger instead of the one inside it. Room sends `UPDATE OR ABORT` and `INSERT OR ABORT`, so
    a REPLACE inside the trigger turns into ABORT, and the second edit of a field fails with
    "UNIQUE constraint failed: SyncFieldState". Proven in a scratch run (2026-12-09).
- Proven in a scratch SQLite 3.54 run with the UPDATE-then-INSERT form: five edits of one field
  through `UPDATE OR ABORT`, `UPDATE OR ROLLBACK` and plain `UPDATE` keep one row with rising
  clocks; a far-future clock keeps winning (so the 24-hour guard of section 2 runs in the inbound
  path, not the trigger); `applying = 1` stops stamping. To prove again on an Android 8 emulator
  in step 3.

### 7.1 As built on iOS (step 3a, 2026-12-09)

Code: `Finova/Sources/Core/Database/SyncFieldClocks.swift`, installed by `DBHelper` at the very end
of start-up (an earlier step rebuilds `Budgets`, and a rebuild drops its triggers). Android copies
the same SQL in step 3c.

- **An insert writes one row with field `*`** ("every field, at this clock"), not one row per
  field. One row per field made about 40,000 rows for the Demo data, 3 times the database size.
  An edit writes one row per changed field. **The clock of a field = the larger of its own row and
  the `*` row.** A field is dirty when either row is dirty.
- **A hard delete writes field `_deleted`** for the old uuid, so the delete is on record although
  the row is gone. Step 3b/3d turn hard deletes into tombstones; this is the safety net.
- **Four triggers per table**, named `trg_sync_<wire table>_ins | _uuid | _upd | _del`:
  - `_ins`: after insert, when `uuid` is set.
  - `_uuid`: after `uuid` changes to a new value. This also catches rows whose uuid the old
    backstop trigger fills just after the insert. The old uuid's rows stay as they are (step 3b
    decides what a uuid change means for derived uuids).
  - `_upd`: after an update that changes at least one travelling column. Local-only columns
    (`sync_status`, `updated_at`, `rev`, `ck_*`) and same-value writes give no clock.
    One row change gives one clock for all its fields.
  - `_del`: after a hard delete.
- **Counter overflow:** at counter 65535 the clock moves 1 ms ahead and the counter goes back to 0.
  One long statement has one fixed `now`, so without this a 5th hex digit could break the order.
- **Device id:** Keychain, "this device only" (`SyncDeviceId`). Written into `SyncClock` on every
  open, so a restored or copied database stamps this install's id. `applying` goes back to 0 on
  every open, in case the app stopped in the middle of an apply.
- **Rows from before step 3a have no clock rows.** No clock = never sent. The first sync uploads
  them (step 4). No backfill, so the migration writes nothing into user rows.
- The triggers are rebuilt when their SQL changes or one is missing (hash in `SyncState`,
  key `clock_triggers_hash`).
- **A future migration that drops or renames a column of a synced table must drop the
  `trg_sync_*` triggers of that table first.** SQLite refuses to drop a column that a trigger
  uses. The next start-up rebuilds the triggers. (Found when two `WalletTests` that drop columns
  to fake an old database failed.)

### 7.2 As built on iOS (step 3b, 2026-12-09)

- **Deletes are tombstones.** A delete sets `is_deleted = 1`; the row stays, so the delete can
  travel. Transactions, budgets, statements and allocations changed from hard deletes. Every read
  filters `is_deleted = 0`.
- **A row made again for the same slot takes over its tombstone's uuid.** Before the derived uuid
  is set, a local-only tombstone that holds it is removed (with `applying = 1`, so no clock). A
  budget month set again revives its tombstone row instead.
- **One exception:** the cleanup of recurring months past a series' end still hard-deletes
  (`leaveTombstone: false`), so a longer series can make the month again.
- `WalletEntries.split_of_tx_uuid` added and filled; triggers keep it in step with `split_of_tx_id`.
- **One-time re-key** (`SyncState` key `natural_key_uuids_v1`): budgets and live currency budgets
  get their derived uuid. A snapshot `pre-sync-identity` is taken first, only when a row changes.
- Rows generated before 3b keep their old derived uuids (they were made from the month anchor).
  Nothing was ever sent, so this is safe; step 4 may re-key them before the first upload.

### 7.3 As built on Android (steps 3c/3d, 2026-12-09)

Room version 9, `Migration8To9`. Code: `data/db/SyncFieldClocks.kt`, `Migration8To9.kt`,
`data/repo/SyncIdentity.kt`.

- **Columns:** `uuid` on transactions, budgets, credit_cards, credit_card_statements,
  budget_allocations (categories had one). `is_deleted` on transactions, budgets, statements.
- **Old rows:** random uuid, except names every device must make the same way: budgets, statements,
  recurring months, installments, allocation months. Android never sent a row, so this is safe.
  A derived uuid another row already holds stays random on the later row.
- **Takeover:** a row made again for a slot removes its local tombstone and takes the uuid, with
  `applying = 1`, so the removal writes no `_deleted` clock (the same as iOS).
- **Deleted recurring months:** each `recurring_exclusions` row with no transaction becomes a
  tombstone row (a copy of the series head, `is_deleted = 1`, the derived uuid), so the delete can
  travel. The exclusions stay: they still hide the head's own month.
- **Clocks:** the same SQL as iOS, installed on every open by a Room `onOpen` callback (also for a
  new database). Two more triggers per table: `trg_<table>_uuid_fill` gives a random uuid to a row
  inserted without one; `trg_<table>_uuid_keep` stops an update from setting the uuid to NULL
  (a mapper that drops it). Device id: file `noBackupFilesDir/sync-device-id`.
- **Links stay local ids.** Android stores `statement_id`, `credit_card_id` and the other links as
  ids only. The trigger stamps the wire field name (`statement_uuid`), and the step 4 sender looks
  up the uuid when it sends. This differs from "links get uuid columns" in the plan.
- **Backup first:** `BackupService.savePreMigrationCopyIfNeeded()` saves a `pre-migration` copy
  before Room opens a file with an older schema. A failed copy does not stop the app.
- **Checked on a read-only `Finova_Play_API_36` emulator:** a 2.0 debug build seeded with Demo
  data (version 8: 107 transactions, 8 budgets, 129 allocations), then this build installed over
  it. Result: version 9, all rows kept with the same total, every row has a uuid, no duplicates,
  49 child rows derived, 0 clock rows, 36 triggers, one `pre-migration` backup.
  Device test `SyncMigrationDeviceTest` (5 tests) builds a version 8 file from `8.json`.
- **Not proven:** SQLite 3.18 (Android 8, minSdk 26). There is no API 26 emulator here.

### 7.4 As built on iOS (step 5, 2026-12-10)

- **Yes/no columns:** columns named `is_*`, `has_*` and `fx_is_received` travel as `true` / `false`.
  All other integer columns travel as integers. Android must map the same columns the same way.
- **Month values on the wire** are, for now, what iOS stores (the month anchor, epoch seconds).
  iOS ↔ iOS is fine. Before Android joins (step 8), the wire value becomes `yyyymm` on both apps.
- **`SyncExtraFields (tbl, uuid, field, value)`**: fields and tables this app does not know, kept as
  JSON and sent again with the row (section 1: a device never drops a field it does not know).
- **`SyncCloudRecords (name, system_fields)`**: the CloudKit change tag of each record (a cache).
- **`SyncState` keys** for sync runs carry the account: `sync_pull_token:<account>`,
  `sync_first_pull_done:<account>`. Another login on the same device starts from zero.
- **`SyncSettings`** (section 4 "settings"): `balanceOffset` and `balanceHistoryStart` are built
  (`SyncedSettings.swift`). Before each run, values from before sync are backfilled with no clock.
  Android has the same table and rules since 2026-12-12 (`SyncedSettings.kt`, local table
  `SyncSettings` without `user_id`; values copied to `user_settings.balance_offset` and
  `balance_history_start`, database version 11). Before that, Android kept the rows aside and
  counted the whole history: a real Drive restore showed -$211,017.37 where the iPhone showed
  R$13,063.00. Android never decides a start itself (it always counted all history).

## Space generation ("Start the cloud fresh", 2026-12-12)

A device can empty the space and send its own data as the new copy (iOS Settings → Sync →
"Start the cloud fresh from this device"). It writes a generation marker:

- iCloud: a record of type `SyncOwner` named `generation` in the login's zone. Its `account`
  field holds `gen:<id>|<device>|<0 or 1>` (no new record type or field in the Production schema).
- Drive: a file `<space>.generation.json` with app properties `space`, `kind=generation`,
  `generation`, `device`, `ready` (`0`/`1`) and `at` (ms). The newest `at` wins; older ones are
  removed after the new one is written.

Order on the resetting device: backup, delete the space, claim the owner, write the generation
with `ready=0`, forget this place's sync state, send every row, then write `ready=1`.

Every other device reads the generation before each run and compares it with the one it synced
with last:
- `ready=0` and written by another device: the run waits (nothing read or sent).
- A device with no sync state for the place (never connected, or disconnected): records it and
  joins like a new device (iOS asks "use the cloud's data" or "add mine").
- A device that synced before: iOS takes a backup, drops its own synced rows, and reads every
  cloud from the start. Android (2026-12-27) does the same, but downloads the whole copy first and
  drops its rows only then.

Android as the resetting device writes the generation (`ready=0`) BEFORE it deletes the change files,
keeps the owner and "plus until" files, and goes on with the delete at the next run if it stopped.
Readers need no change: `ready=0` already means "wait". Older Android builds (up to versionCode 28)
stop syncing Drive after a fresh start by another device.

Safety rules (review, 2026-12-12):
- One reset uses ONE generation id for every cloud it resets. It refuses to start if a cloud
  this device syncs with is not reachable or belongs to another account.
- A cloud left out of a reset (on the resetting device, or on a device that took the copy) gets a
  "required generation": it is disconnected, never read, until it holds that id.
- A device that sees its iCloud zone deleted with no marker waits 10 s and reads again before it
  sends every row back (the reset writes its marker right after the delete).
- A reset that never ends (`ready=0` forever) is undone only by another "Start the cloud fresh"
  (a newer generation). There is no timeout.

---

## A group in iCloud and in Google Drive (2027-01-01)

A group has one main place. When that is iCloud, the owner can also keep it in Google Drive
(`GroupDriveCopy`). Every sync of an owner's iPhone carries changes both ways, so Drive is as new as the
owner's iPhone's last sync.

- `groups.also_in` (text, or null): the Drive files of the copy, `slots:<folder>,<slot1>,<slot2>,...`. Never a key.
- The Drive files are those of any Drive group (next section). Members on iCloud keep their iCloud
  identity (`cloud_id` starts with `_`) in both places. Someone who joined through Drive has a Google id.
- In Drive, the owner's member row also has an iCloud `cloud_id`. A new device of the owner is proven there
  by Google: the person of the slot is the owner of the files.
- A person who is limited gets no access to the group's own Drive files. They have a part of their own: in
  iCloud, or in Drive when they joined through Drive (next section but one).

## A group on the website

The website has no keychain and never sees the invite link. So each iPhone that syncs a group with Drive
writes one small file per group in that person's OWN hidden app folder (`appDataFolder`), when Personal is
kept in Google Drive too. Made-up sample of everything below, with the expected rows:
`docs/samples/group-in-drive.json`.

**1. The record.** App properties `space` = the Nituva account, `kind` = `group-access`, `group` = the
group id, `rev` (only tells that it changed). Content, plain JSON:

```json
{ "v": 1, "group": "<id>", "name": "Casa", "place": "slots:<folder>,<slot1>,...",
  "owner": "<Google permission id>", "keys": { "0": "<base64, 32 bytes>" }, "current": 0 }
```

It holds the group's keys: whoever can read this app folder and the group's files can read the group. Never
log it or store it outside the tab. It is deleted when the person leaves, when the group or the copy is
deleted, and with the account.

**2. The slots.** One file per person, named in `place` (read them by id, a search does not find them for
members; a file added later is in the owner's slot, app properties `more1`, `more2`...). App property
`person` = the Google permission id it belongs to; no `person` = free, skip it. An empty file has no entries.

```json
{ "version": 1, "gone": ["<entry id>"],
  "entries": [{ "id": "...", "name": "...", "properties": { }, "data": "<base64>" }] }
```

- **Trust a slot only when the writer of its newest revision** (`revisions.list`, `lastModifyingUser.permissionId`)
  **is its `person`.** Otherwise skip the whole slot. Read the content of that same revision.
- `version` other than 1: stop and ask for an update. Skip entries whose id is in `gone`.
- An entry is what a file is in the Personal app folder (section 6), with `space` = `group-<group id>`. Use the
  ones with `kind` = `changes`, per `device` in the order of `seq`.

**3. Opening `data` of a `changes` entry.** Bytes: `NVG1`, epoch (4 bytes, big end first), nonce (12),
text, tag (16). AES-256-GCM with the key of that epoch; authenticated data is the text
`nituva-group|<group id>|<epoch>|changes`. Then: first byte 1 = the rest is raw DEFLATE (RFC 1951); `{` = plain.
The result is one change per line (section 1), merged field by field with the clocks, newest wins.

**4. New keys.** The owner makes a new key when someone is removed. Entries with `kind` = `key` (trust them only in
the slot of `owner`) have `data` = plain JSON `{ "e": 1, "next": "...", "history": "..." }`. `next` is the key
of epoch `e`, sealed with the key of `e - 1`, purpose `next-key` in place of `changes`. `history` is JSON
`{ "<epoch>": "<base64 key>" }`, sealed with the key of `e`, purpose `history`. The record normally has all
keys already; read these only when an entry names an epoch that it does not have.

**5. Reading only.** The website does not write to a group. Phones also check who may change what
(`GroupChangeGuard`); the owner's phone writes a refused value back with a newer clock, so a reader that only
merges shows the right value after that sync.

Not tested yet: whether a web login with `drive.file` opens files that the iPhone app made in the same
Google project, for the owner and for a person who chose them on their phone.

## A limited person's part in Google Drive

Someone who may not see the whole group never gets the group's own files. The owner's phone makes a Drive
folder just for them and copies there only what they may see. Made-up sample with the expected result:
`docs/samples/group-part-in-drive.json`. Code: `FamilyDriveParts.kt`, and `FamilyDriveParts.swift` (the owner's side).

**1. The place.** Like a group (slots, entries, encryption, all of "A group on the website"), except:

- Exactly two slots: the owner's and the person's. A `slots:` place with two slots is a part.
- Shared as writer with that one person. The folder has app property `nituvaPart` = `1` and its slots have
  `kind` = `part`, so no list of groups shows it.
- A key of its own, epoch 0, never changed. Same group id, same `space`, same authenticated data.
- The person's `group_members.place` is `{"zone": "GroupPart-<group>-<tag>", "url": "<Drive invite with the
  part's key>"}`. Back to the whole group: `zone` = `Group-<group>`, `url` = the group's invite.
- The website's record (`group-access`) of a limited person has the part's place and the part's key only.

**2. The owner's slot is one whole copy**, not a list of changes. Each time it is replaced as a whole. Its
entries have `kind` = `changes`, `device` = a random id of the copy, `seq` from 1, and also `copy` (the same id),
`at` (milliseconds), `digest`, `view` and `viewClock` (only for the owner's phone, to skip equal copies). **Use only the
entries whose `copy` is that of the entry with the largest `at`.** A row that is hidden later is not in the next copy.

**3. The person's slot** has their changes, like in any group.

**4. Which rows count.** A row counts when it is in the owner's newest copy, or when its `created_by_uid` is the
person. Any other row in the person's slot does not count: it was hidden since. Merge field by field as always.
A row with `_deleted` true is deleted.

**5. What a limited person sees.** `groups.part_view` is there only in a part. Its JSON has what the owner's phone
worked out: `months` by "2027-01", each with `balance`, `forecast`, `dayBalances` (only when they may see it),
`limits` (`used` is always 0: add up the person's own expenses), `whole`, `progress` (rounded, no amounts) and
`addOnly`; and `refused`, the ids of questions that got a no. `group_members.access` of the person has their
preset, switches and limits. Never add up the rows and show the result as the group's: the part is not whole.
While `access` says limited and the place is not a part yet, show only "being set up", never the group.

**6. Moving there.** The owner's phone fills the part, then writes `place`. The person's phone opens the part, and
writes the folder it reads from in `family_notes.at`. The owner's phone sees that, takes the person out of the
group's own folder and makes a new group key. When the person gets the whole group back, the part stays 24 hours
after their phone moved (30 days if it never did), then goes to the trash.

What was on the person's phone before they were limited can not be taken back from a phone that stays offline.
