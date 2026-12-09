# Cloud sync plan

Status: plan only. No app code. Written 2026-12-09.

Goal: the same data on iPhone and iPad. Android too, if we can.
Hard rule: sync must never lose money data.

---

## 0. Short answer

- Pick **B: Firebase Firestore**. Reasons are in section 9.
- The old sync did not fail because of CloudKit. It failed because of its **merge rules**.
  So the most important part of this plan is the same for A and B: sections 2 to 4.
- Build in small steps. Each step ships alone. Sync is the last thing to turn on.

---

## 1. What we read

- Old sync code, branch `release/v1.6.0-sync-family`:
  `SyncEngine.swift` (4,436 lines), `ConflictResolver.swift`, `CloudKitOperationsProvider.swift`,
  `DataRepairService.swift`, the sync columns in `DBHelper.swift`, and the fix commits
  (`9dbff23e`, `bc286d44`, `62269fc3`, `13034677`, `2315a629`, `4aa8e582`, `82a33f93`,
  `5027dacb`, `d43c1365`, `b4c3bd96`, `f48e8d04`).
- Memory notes: sync safety invariants, record names per zone, notification lifecycle,
  duplicate cleanup.
- Android: `android/app/src/main/java/com/arthurrios/finova/data/db/` (Room, version 4).

### What the code has today (release/v1.6.2)

iOS:
- SQLite through `DBHelper`. Rows have a local integer `id`.
- The sync-era columns are still there: `uuid` (filled by an insert trigger),
  `is_deleted`, `updated_at`, `ck_record_id`, `sync_status`, `rev`. Nothing writes sync state now.
- `DBHelper.snapshotDatabase(tag:)` makes a full copy of the database with `VACUUM INTO`.
  This is a good start for backups. There is no restore screen.

Android:
- Room database, one file per signed-in user (`UserDatabaseProvider`).
- Tables: `transactions`, `budgets` (key = month), `credit_cards`, `credit_card_statements`,
  `budget_allocations`, `recurring_exclusions`, `user_settings` (balance offset).
- **No `uuid` column. No `updated_at` on transactions. Most deletes are hard deletes**
  (`DELETE FROM transactions WHERE id IN (...)`). Links between rows use local integer ids.
- Login has email and Google only. **No Sign in with Apple on Android.**

So both apps need work before any sync can be safe. Android needs more.

---

## 2. Why the old sync lost real data

Each cause gets one rule. The rule blocks the cause. Every rule gets a test (section 6).

### Cause 1. The cloud overwrote local data

What happened:
- The merge compared the **whole row**, by `updatedAt`. That is the phone's wall clock.
  A phone with a fast clock won every conflict. The other edit was gone, with no error.
- When the local row had no change time, the code said "no basis, cloud wins"
  (`ConflictResolver.remoteShouldWin`: `guard let localModDate else { return true }`).
- On a push conflict (`serverRecordChanged`) the code applied the **full server record**
  over the local row. A local edit to a different field was lost.

**Rule R1 — merge per field, by a logical clock.**
- Every field has its own change time.
- The change time is a *hybrid logical clock* (HLC). Plain words: a clock that never goes
  back, and that jumps forward to the newest time it has seen from any device.
  A wrong phone clock can not make an old edit win.
- When two devices change different fields of one row, both changes stay.
- When two devices change the same field, the later clock wins. Ties go to the larger device id.
  Every device picks the same winner.
- A missing local clock does **not** mean "cloud wins". If the values differ, keep local,
  stamp it with a new clock, and log it.
- The cloud never writes a whole row over a local row. It only writes the fields it wins.

### Cause 2. Deletes ran before the device had all the data

What happened:
- On a new device, start-up repair passes ran `DELETE FROM Transactions ...` before the first
  pull had finished (`performTransactionRebuildIfNeeded`, `removeCloudInsertedRecords`).
- `cleanupOrphanedRecords` deleted local rows that it "did not see" in the pull.
- The pull only read the **first page** of a query (about 100 records). On a ledger with
  1,300 rows, the code saw 1,200 rows as "missing" (fixed late, in `d43c1365`).
- A new device pushed its default balance offset `0` over the real value on the other device.
- `backfillUserIds` did a hard `DELETE` of synced rows on every launch, with no cloud record of it.

**Rule R2 — a missing row is never a deleted row.**
- Only an explicit delete mark (a *tombstone*: the row stays, with `deleted = true`) can delete.
- No code anywhere compares "what I have" with "what the cloud sent" to find deletes.
- A device that has not finished its first full pull **can not** push a delete, the balance
  offset, a repair, or a generated row (recurring month, statement). It can push new rows the
  user typed.
- "First full pull finished" is stored in the database file, not in UserDefaults or
  SharedPreferences. A copied or restored database then carries the right state.
- Every read from the cloud follows every page until the end. A test with 1,500 rows checks the count.

### Cause 3. CloudKit record names are unique per zone, not everywhere

What happened:
- The same record name lived in two zones (personal and group).
- An inbound delete used only the record name. A delete meant for the group copy deleted the
  personal row. One restore emptied a ledger of 451 transactions (`4aa8e582`).
- A tombstone took over the name of a new record, so deleted recurring months came back (`82a33f93`).
- A guard that used "who made this row" was `nil` on 822 old rows. Personal rows moved into a
  group (`5027dacb`).

**Rule R3 — one row, one key, one place.**
- The key of a row is its `uuid`. The full cloud path is `users/{uid}/{table}/{uuid}`.
- There is exactly one cloud copy of each row. No zones, no projections, no copies.
- Every lookup and every delete uses the full key. A tombstone keeps its key forever and is
  never reused for another row.
- **Family groups are not in this plan.** They come later, with their own plan.

### Cause 4. Repair passes fought each other

What happened:
- Seven repair passes ran on every dashboard load. Each one changed rows and marked them for push.
- They picked a winner by local row id or by "card with most transactions". Each device got a
  different answer and uploaded it. The devices never agreed (`b4c3bd96`).

**Rule R4 — no automatic pass may change synced data.**
- A repair runs only when the user taps it. It needs a finished first pull. It takes a backup first.
- Any pass that must stay automatic (see duplicate cleanup in section 3.6) must pick the
  **same** answer on every device. It may only write tombstones, never hard deletes.

### Cause 5. Local ids and content matching

What happened:
- Links between rows used local integer ids. Another device has different ids.
  Links pointed at the wrong row or at nothing.
- Recurring months, installments and statements were made on each device with random ids.
  To join them, the code matched by title + amount + month. Two real R$12 coffees in one month
  became one row (`13034677`).

**Rule R5 — identity is a uuid, never content.**
- Every synced row has a `uuid`. Links between rows use the uuid of the other row.
  The integer id stays local only.
- Rows that the app generates get a **derived** uuid (UUIDv5 from parent + slot), so two
  devices make the same id without talking. The old branch already had this
  (`DeterministicIdentity`, `62269fc3`). Reuse the idea:
  - recurring month: `txinstance|<parentUuid>|<YYYY-MM>`
  - installment: `installment|<parentUuid>|<number>`
  - allocation month: `allocinstance|<parentUuid>|<YYYY-MM>`
  - statement: `statement|<cardUuid>|<YYYY-MM>`
  - budget: `budget|<YYYY-MM>`
- Never match two rows by title, amount or date.

### Cause 6. Errors that nobody saw

What happened:
- SQLite write errors on the "insert from cloud" path were thrown away. Budgets were dropped
  in silence (`9dbff23e`).
- The change token was saved before the records were applied.
- One new CloudKit field not deployed to production made **every** save fail, and the only
  sign was one log line.

**Rule R6 — no silent failure.**
- Every database write checks its result. A failed write stops the batch.
- The pull position (cursor) is saved in the **same** database transaction as the rows it covers.
- Sync errors show in a "Sync status" screen with a plain message and the last good sync time.

### Cause 7. Tests ran on real data

What happened:
- The old two-device tests used one shared database for both "devices". They passed with sync off.
- Real bugs were found on Arthur's own iCloud account, with real data.

**Rule R7 — test data and real data never meet.** See section 6.

---

## 3. Merge rules

### 3.1 What a synced row looks like

Each synced row has, next to its normal columns:

| Column | Meaning |
|---|---|
| `uuid` | The row key on every device and in the cloud. |
| `deleted` | Tombstone mark. `true` = deleted. |
| `field_clocks` | One HLC per field, for example `{"amount":"...","title":"..."}`. |
| `dirty_fields` | Fields changed here and not yet sent. |
| `schema` | Wire format version that wrote the row. |

One cloud document holds the field values, `field_clocks`, `deleted`, `schema`, and
`server_time` (set by the server on each write, used only for the pull cursor).

### 3.2 How one inbound row is applied

For each field in the inbound document:
1. Read the local clock for that field.
2. If the inbound clock is newer, write the inbound value and clock.
3. If the local clock is newer, keep local. Mark the field dirty, so the cloud gets the newer value back.
4. If the clocks are equal, do nothing.

The whole row is applied in one local database transaction, together with the cursor.
After the transaction, run the same side jobs a local edit runs: notification reconcile
(see the notification lifecycle note), cache reset, balance refresh.

### 3.3 Delete

- A delete sets `deleted = true` with a new clock. It is a field change like any other.
- A row with `deleted = true` stays in the database and in the cloud. It is hidden from all screens.
- **Delete against edit:** if device A deletes and device B edits the same row offline,
  the row ends deleted, and it keeps B's edit inside. The user sees it in
  **Recently deleted** and can bring it back with one tap. Nothing is gone.
- Bring back = `deleted = false` with a new clock. That wins on all devices.
- Tombstones are not purged in version 1. They are small. A purge needs its own plan.

### 3.4 Never a bulk delete

- The sync code has **no** function that deletes many cloud documents. It also has no
  function that deletes a cloud document at all. Only tombstones.
- The only hard delete of cloud data is "Delete my cloud data" or "Delete my account".
  It runs on the server, needs a typed confirmation, and takes a local backup first.
- **Brake:** if one inbound batch would set `deleted = true` on more than 50 rows, or on more
  than 20 % of live rows, sync takes a backup, stops, and asks the user:
  "Another device deleted 214 items. Apply this?" Yes / Not now.

### 3.5 Never replace local with an empty cloud

- First sync, cloud empty, local has data: upload local. Delete nothing.
- First sync, local empty, cloud has data: download. Push nothing that deletes.
- First sync, both have data: take a backup, then merge both sides by uuid (union).
  Rows with derived uuids join by themselves. Other rows stay separate.
  Show the user: "Merged 1,204 items from this device and 980 from the cloud." with a link to the backup.
- There is no "replace this device with the cloud" button. There is "Restore a backup"
  (section 4), which is local and explicit.

### 3.6 Special cases

- **Duplicate cleanup (iOS `cleanupDuplicateTransactions`).** It stays (Arthur's call, 2026-09-25).
  With sync on it must: run only after the first full pull; keep the row with the smallest
  `uuid` (same answer on every device); write tombstones, not hard deletes.
  Today it can keep a different row on each device, and between them both copies get deleted.
- **Recurring and allocation generation.** Generated rows use derived uuids (R5). Generation
  waits for the first full pull (R2). A tombstone on a generated month stops it from coming back.
- **Balance offset.** A synced setting with its own clock. A new device never sends its default `0`.
- **Statement totals.** These are a cache. Do not sync them. Each device computes them from rows.
- **Notifications.** Every inbound change runs the same reconcile as a local change.
- **Older app versions.** A device writes only the fields it knows (`set` with merge).
  It never removes fields it does not know. So a newer device's data survives an older device.

---

## 4. Backups and restore

### When a backup is taken (automatic)

- Before the first sync on this device.
- Before a first-sync merge when both sides have data.
- Before an inbound batch that hits the brake in 3.4.
- Before a user-run repair, a restore, or "Delete my cloud data".
- Once a day while sync is on, if anything changed.

### How

- iOS: `DBHelper.snapshotDatabase(tag:)` (already there, uses `VACUUM INTO`).
- Android: same SQLite command through Room's `SupportSQLiteDatabase`, after a WAL checkpoint.
- Keep the last 10 automatic backups and every backup taken before a first sync.
- A backup file holds a small header: date, reason, app version, row counts per table.

### What the user sees

Settings → **Backups**:
- A list: date, reason ("Before first sync"), number of transactions.
- **Restore** on each one. **Share** on each one (save to Files / Drive, so it survives a lost phone).
- **Import a backup file** (for a file the user saved before).

### What restore does

1. Take a backup of the current state first.
2. Pause sync.
3. Swap the database file and restart the data layer.
4. Ask: "Send this restore to your other devices?"
   - **Only this device:** sync stays paused. Nothing goes to the cloud.
   - **All devices:** every restored row gets new clocks, so it wins everywhere.
     Rows that exist in the cloud but not in the backup are **not** deleted. They come back
     on the next pull. The user deletes them by hand if needed. (This keeps rule R2.)

---

## 5. Option A and option B

| | A. CloudKit | B. Firestore |
|---|---|---|
| Devices | iPhone, iPad, Mac | iPhone, iPad, Android, web later |
| Login | The user's iCloud | Firebase Auth, which the app already uses |
| Who stores the data | Apple, in the user's iCloud. We can not read it. | Google, in **our** Firebase project. We are responsible for it. |
| Cost to us | Free. Uses the user's iCloud space. | Free at first. Grows with users (below). |
| LGPD duties | Small. We do not hold the data. | Real duties (below). |
| Offline | We write it all, or use `CKSyncEngine` (iOS 17+, our minimum is 17.6). | SDK has an offline cache and an offline write queue. |
| Schema changes | A new field must be deployed to production **before** any build writes it, or every save fails. This hurt us before. | No schema. Old and new fields live together. |
| Local test setup | CloudKit **Development** environment. Real Apple servers, test Apple IDs on simulators. Hard to reset or script. | **Firebase Emulator Suite** runs on the Mac. No network. Reset in one command. Easy to script. |
| Security | Apple handles it. | We must write Security Rules and test them. |
| Family groups later | CKShare, the hard part of the old code. | Shared paths and rules. Simpler, but still a separate plan. |

In both options the local database stays the truth. Screens never read from the cloud SDK.

### Cost of B (check current prices before deciding)

Firestore free quota per day: about 50,000 reads, 20,000 writes, 20,000 deletes, 1 GiB stored.
Paid prices are about US$0.06 per 100,000 reads, US$0.18 per 100,000 writes, and
US$0.18 per GiB per month. The São Paulo region costs a bit more.

Guess for one active user: 50 writes and 100 reads per day, 2,000 rows (about 2 MB).
A new device reads all rows once.

| Active users | Monthly cost (guess) |
|---|---|
| up to ~300 | US$0 (free quota) |
| 1,000 | under US$10 |
| 10,000 | about US$50–80 |

Cost risk: a bug that loops writes. Fix: a daily budget alert in Google Cloud, and a remote
**kill switch** (Remote Config) that pauses sync for all users with no app update.

### LGPD duties for B

With B, Finova stores people's money data on a server we control. So we are the
*controlador* (the one who decides why and how data is used). Duties:

- **Legal basis:** running the service the user asked for (art. 7, V). Sync is opt-in.
- **Privacy policy:** say what we store, where (Google Cloud, São Paulo region
  `southamerica-east1`), why, and for how long. Update the site and the App Store / Play listings.
- **User rights (art. 18):** in-app **Export my data** and **Delete my cloud data**.
  Turning sync off asks: "Keep my cloud copy / Delete my cloud copy".
  Apple and Google already require in-app account deletion; it must also delete the cloud data.
- **Security (art. 46):** Security Rules (each user reads and writes only `users/{their uid}`),
  App Check, no admin reads of user data, Google encryption at rest.
- **Incidents:** tell ANPD and users within 3 working days of a breach that can cause harm
  (Resolução CD/ANPD 15/2024). Write a one-page incident runbook.
- **Contact person (encarregado):** a small company can probably use the small-agent rules
  (Resolução CD/ANPD 2/2022) and give a contact channel instead. **Confirm with a lawyer**,
  because money data may count as high risk.
- **International transfer:** keep the database in São Paulo. Google's terms cover the rest.

Money data is not "sensitive data" in LGPD terms (art. 5, II), but a leak would hurt users. Treat it as high risk.

### Login on Android (B)

Android has no Sign in with Apple. An iPhone user who signed up with Apple can not reach the
same account on Android. Firebase Auth supports Apple on Android through a web flow.
Add it before Android sync ships. Also test that one person with Google on Android and
Apple on iPhone ends with **one** account (Firebase account linking).

---

## 6. Test setup that never touches real data

### Rules

- Development builds can **only** reach the Firebase Emulator or the test project.
  Release builds can **only** reach the production project.
  The app checks this at start and refuses to sync if the pair is wrong.
- The emulator uses a project id that starts with `demo-` (for example `demo-finova`).
  Firebase never sends a `demo-` project to real servers.
- Test logins are made-up emulator accounts, stored in a test seed file in the repo.
- Use the simulators that already exist: one iPhone and one iPad. Do not create new ones.
  Android: the existing emulator.
- No real bank data, no real ledger, in any test or fixture.

### Pieces

1. **Two-device unit harness (no network).** Two separate database files, one fake cloud
   that hands out copies (not shared objects), one fake clock per device. Runs in CI on both
   platforms. The old branch's `DeviceSimulator` + `MockCloudStore` show the shape.
2. **Shared conflict fixtures.** One folder of JSON cases (`sync-fixtures/`). Each case:
   start state of device A, device B, cloud; steps; expected end state. iOS and Android tests
   both run every case. This keeps the two apps' merge code the same.
3. **Emulator integration tests.** Start the emulator:
   `firebase emulators:start --only auth,firestore --project demo-finova --import ./sync-fixtures/emulator-seed`.
   iOS connects to `localhost:8080`; the Android emulator connects to `10.0.2.2:8080`.
   An XCTest target and an Android instrumented test run the same cases against it.
   Security Rules get their own tests in the emulator.
4. **Manual two-device runs.** iPhone and iPad simulators plus the Android emulator, all on the
   Firebase Emulator. A debug menu has: **Go offline / Go online** (Firestore network off/on,
   because simulators share the Mac's network), **Clock offset** (+1 hour, −1 hour),
   **Seed test ledger** (1,500 rows), and **Show sync log**.

### Scripted conflict cases

| # | Case | Steps | Must end with |
|---|---|---|---|
| C1 | Same row, different fields, offline | A and B offline. A edits amount. B edits title. Both online. | Both edits on both devices. |
| C2 | Same row, same field, offline | A sets 50, then B sets 70 (later). Both online in reverse order. | 70 on both devices. |
| C3 | Fast clock | A's clock +1 hour. B edits after A. | B's edit wins (HLC, not wall clock). |
| C4 | Delete vs edit | A deletes. B edits same row. Both online. | Deleted on both. In Recently deleted with B's edit. Bring back works on both. |
| C5 | First sync, both sides have data | A and B both have rows, plus the same recurring series generated on each. | Union. No duplicate months. Backup on both. |
| C6 | First sync, cloud empty | A has 1,500 rows. Cloud empty. | All rows in the cloud. Nothing deleted. |
| C7 | New empty device | Cloud has 1,500 rows. B is new. Kill B during the pull. Reopen. | B ends with 1,500 rows. B sent no delete, no balance, no generated row before the pull ended. |
| C8 | Paging | Cloud has 1,500 rows. | Pull count = 1,500. |
| C9 | Network drop mid-push | Push 300 rows. Drop network at row 150. Reconnect. | 300 rows in the cloud, no duplicates. |
| C10 | Mass delete brake | A deletes 200 rows. B pulls. | B takes a backup and asks before applying. |
| C11 | Restore to all devices | A restores an old backup, "All devices". | Restored rows win on B. Rows not in the backup still exist. |
| C12 | Account switch | Sign out of X, sign in as Y on A. | No row of X goes to Y's cloud. |
| C13 | Recurring on two devices | A creates a series. B, offline, opens future months. Both online. | One row per month. |
| C14 | Notification follow-up | A changes a due date. | B's reminder moves. |
| C15 | Duplicate cleanup on both | Both devices run it on the same duplicates. | Same survivor. Only one tombstone each. |
| C16 | Balance offset | B is new, default offset 0. | A's real offset stays. |
| C17 | Older app | B runs an older build with fewer fields. B edits a row. | A's newer fields keep their values. |
| C18 | Big cloud change | Cloud sends changes to 40 % of rows. | Backup taken before applying. |

---

## 7. Steps

Each step ships on its own, and the app works after each one. Sync is off for users until step 7.
Start after the 2.0 tables (wallets, custom categories) are stable, so they are part of the wire format.

### Step 1 — Wire format spec
- Write `docs/sync-wire-format.md`: every synced table, every field, its type, uuid links,
  derived uuid rules, the HLC format.
- Ships: a document. **Risk: low.** Risk is a wrong spec. Fix: review it against both apps' tables.

### Step 2 — Backups and restore screen (iOS + Android)
- Section 4, without the sync parts. Useful today, even with no sync.
- **Risk: medium.** Swapping the database file while the app runs can corrupt it.
  Fix: close the database, swap, restart the data layer. Test on the Demo build.

### Step 3 — Local identity and tombstones
- Android: Room migration to version 5. Add `uuid`, `deleted`, `field_clocks`, `dirty_fields`
  to every synced table. Fill `uuid` for old rows. Links get uuid columns. Hard deletes become
  tombstones. `recurring_exclusions` become tombstones on generated rows.
- iOS: reuse the existing `uuid` and `is_deleted`. Add `field_clocks` and `dirty_fields`.
  Switch generation to derived uuids. Make duplicate cleanup tombstone-based and deterministic.
- Every change to a synced field records its clock. Nothing is sent anywhere yet.
- **Risk: high.** A migration runs on every user's real data. Fix: automatic backup before the
  migration; migration tests on copies of the Demo database; release to a small group first.

### Step 4 — Merge core and two-device harness
- Pure code, no network: apply inbound row, choose winners, brake check.
- All cases C1–C18 in the unit harness, on both platforms, from the shared fixtures.
- **Risk: none for users.** It is not wired to anything yet.

### Step 5 — Firebase setup and transport, emulator only
- Two Firebase projects: `test` and `production`. Firestore in `southamerica-east1`.
- Security Rules and their tests. App Check.
- Push: send dirty fields with `set(merge: true)`. Pull: query by `server_time`, follow all
  pages, save the cursor with the rows. Kill switch through Remote Config.
- Only reachable from a hidden debug switch, only against the emulator.
- Add Sign in with Apple on Android.
- **Risk: low for users** (hidden). Risk of wrong rules. Fix: rules tests must pass in CI.

### Step 6 — Closed beta with test accounts
- TestFlight and Play internal testing, test project only, test accounts only.
- Run every scripted case on real devices. Watch the sync log.
- Then Arthur may try it on his own data, but only after he exports a backup file to his Mac.
- **Risk: medium.** Real devices show timing bugs the emulator does not. Fix: backups, kill switch,
  stay in this step until two weeks pass with no data issue.

### Step 7 — LGPD work, then public opt-in
- Privacy policy, Export my data, Delete my cloud data, incident runbook, lawyer check.
- Then release with sync **off by default**, labelled Beta, opt-in from Settings.
  The opt-in screen shows the first-sync backup.
- New feature, so it ships as a minor version (x.y.0).
- **Risk: medium.** Fix: kill switch, budget alert, automatic backups, a "Sync status" screen
  users can screenshot for support.

### Step 8 — Later, each with its own plan
- Family groups.
- A Security Rule that rejects a field write with an older clock (server-side guard).
- End-to-end encryption of titles and notes.
- Tombstone purge.

---

## 8. If we pick A instead

Sections 2, 3, 4 and 7 stay the same. Changes:
- Use `CKSyncEngine` (iOS 17+) instead of a hand-written engine. It handles change tokens,
  paging and retries.
- One private custom zone. No shared zones in version 1. Every key is zone + record name.
- Put `field_clocks` in **one** string field that is deployed to production on day one, so new
  fields never need a new schema field. Deploy the schema before any build writes to it.
- Tests use the CloudKit Development environment with test Apple IDs on the simulators.
  This is slower and harder to reset than the Firebase Emulator.
- Android gets no sync. Android users keep backups and export only.

---

## 9. My pick: B, Firestore

In plain words:

1. **Android too.** Arthur wants Android if possible. Only B does that. One Firebase login
   already works on iPhone, iPad and Android.
2. **Safer testing.** The old sync broke on real data because testing on Apple's servers was hard.
   The Firebase Emulator runs on the Mac, has no real data, resets in one command, and lets us
   script every conflict case. This is the biggest safety win.
3. **No schema trap.** CloudKit failed every save when a new field was not deployed first.
   Firestore has no such trap.
4. **Same safety rules either way.** The data loss came from the merge rules, not from CloudKit.
   We must write those rules ourselves in A or B. B does not add risk there.

What B costs us:
- Money: free at first, about US$50–80 a month at 10,000 active users.
- Duties: we hold users' money data, so LGPD work is required (section 5) before public release.
- Work: Android needs a bigger data change (step 3) and Sign in with Apple.

If Arthur does not want to hold user data on our server, pick A. It is free and private,
but iPhone and iPad only.
