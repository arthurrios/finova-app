# Cloud sync plan

Status: plan only. No app code. Written 2026-12-09, updated the same day.

Goal: the same data on iPhone and iPad. Android between Android devices too.
Hard rules:
- Sync must never lose money data.
- The data lives on the user's devices and in the **user's own** cloud space. Not on our server.
- Sync costs Arthur nothing.

---

## 0. Short answer

- **iPhone and iPad: CloudKit** by default, in the user's own iCloud. Use Apple's `CKSyncEngine`.
- **Android: Google Drive "app data folder"**, in the user's own Google Drive.
  A hidden folder that only our app can read and write.
- **iPhone and iPad can also pick Google Drive** instead of iCloud. For example: the user has no
  iCloud space left, or also uses Android. Each account syncs to **one** place at a time (section 5.3).
- Both cost us US$0. Both keep the data owned by the user. We can not read it.
- The local database stays the main copy on every device. The cloud only carries changes.
- The old sync did not fail because of CloudKit. It failed because of its **merge rules**.
  So sections 2 to 4 are the most important part. They are the same on both platforms.
- iPhone ↔ Android sync comes free with the Drive option: put every device on Google Drive.
  It ships after Android sync is stable (step 10).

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
- Minimum iOS is 17.6, so `CKSyncEngine` (iOS 17+) is available.

Android:
- Room database, one file per signed-in user (`UserDatabaseProvider`).
- Tables: `transactions`, `budgets` (key = month), `credit_cards`, `credit_card_statements`,
  `budget_allocations`, `recurring_exclusions`, `user_settings` (balance offset).
- **No `uuid` column. No `updated_at` on transactions. Most deletes are hard deletes**
  (`DELETE FROM transactions WHERE id IN (...)`). Links between rows use local integer ids.
- Login has email and Google only.

So both apps need local work before any sync can be safe. Android needs more.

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
  This includes `serverRecordChanged`: merge field by field, then send again.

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
- The key of a row is its `uuid`.
- CloudKit: **one** private custom zone (`FinovaSync`). Record name = `<table>-<uuid>`.
  No shared zones, no projections, no copies. Code always uses the full `CKRecord.ID`
  (zone + name), never the name alone.
- Drive: one folder per Finova account, and each row's key is its uuid (section 5.2).
- A tombstone keeps its key forever and is never reused for another row.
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
- The sync position (CloudKit engine state, or the Drive read position) is saved in the
  **same** database transaction as the rows it covers.
- CloudKit schema: the record types and fields are fixed in the wire format (step 1) and
  deployed to Production **before** any build writes them. New app fields go inside existing
  fields where possible (see 3.1), so we almost never need a new CloudKit field.
- Sync errors show in a "Sync status" screen with a plain message and the last good sync time.

### Cause 7. Tests ran on real data

What happened:
- The old two-device tests used one shared database for both "devices". They passed with sync off.
- Real bugs were found on Arthur's own iCloud account, with real data.

**Rule R7 — test data and real data never meet.** See section 6.

---

## 3. Merge rules (same on iOS and Android)

### 3.1 What a synced row looks like

Each synced row has, next to its normal columns:

| Column | Meaning |
|---|---|
| `uuid` | The row key on every device and in the cloud. |
| `deleted` | Tombstone mark. `true` = deleted. |
| `field_clocks` | One HLC per field, for example `{"amount":"...","title":"..."}`. |
| `dirty_fields` | Fields changed here and not yet sent. |
| `schema` | Wire format version that wrote the row. |

On the wire, one **change** is the same on both platforms:
`table`, `uuid`, the changed field values, their clocks, `deleted`, `schema`, `device`.

- CloudKit: one `CKRecord` per row. Plain fields for values, plus `fieldClocks` (one string)
  and `deleted` and `schema`.
- Drive: changes are lines in JSON files (section 5.2).

### 3.2 How one inbound change is applied

For each field in the inbound change:
1. Read the local clock for that field.
2. If the inbound clock is newer, write the inbound value and clock.
3. If the local clock is newer, keep local. Mark the field dirty, so the cloud gets the newer value back.
4. If the clocks are equal, do nothing.

The whole batch is applied in one local database transaction, together with the sync position.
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

- The sync code has **no** function that deletes CloudKit records. Only tombstones.
- On Drive, a device may delete only its **own old change files**, and only after it wrote a
  snapshot that holds the same data (section 5.2). It never deletes another device's files.
- The only full delete of cloud data is "Delete my sync data" in Settings. It needs a typed
  confirmation and takes a local backup first. It never touches local rows.
- **Brake:** if one inbound batch would set `deleted = true` on more than 50 rows, or on more
  than 20 % of live rows (counted from 10 deletes up, so a small ledger is not asked about
  one delete), sync takes a backup, stops, and asks the user:
  "Another device deleted 214 items. Apply this?" Yes / Not now.

### 3.5 Never replace local with an empty cloud

- First sync, cloud empty, local has data: upload local. Delete nothing.
- First sync, local empty, cloud has data: download. Push nothing that deletes.
- First sync, both have data: take a backup, then merge both sides by uuid (union).
  Rows with derived uuids join by themselves. Other rows stay separate.
  Show the user: "Merged 1,204 items from this device and 980 from iCloud." with a link to the backup.
- First-sync progress screen (Arthur, 2026-12-10): on a device's first sync, or when more than
  200 records come in, show a full screen "Bringing your data from iCloud… 1,200 of 2,347" and
  block edits until it ends. Day-to-day syncs keep the skeletons. Strings in pt-BR and en. Build
  it right after the step 5 edits/deletes run; do not push.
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
- **Older app versions.** A device keeps fields it does not know and never clears them.
  So a newer device's data survives an older device.
- **Account switch.** The sync space is tied to the Finova account (section 5).
  Data of one Finova account never goes to the cloud space of another.

---

## 4. Backups and restore

### When a backup is taken (automatic)

- Before the first sync on this device.
- Before a first-sync merge when both sides have data.
- Before an inbound batch that hits the brake in 3.4.
- Before a user-run repair, a restore, or "Delete my sync data".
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

## 5. Where the data goes

Both options are free for us and keep the data in the user's own account.

| | iCloud (CloudKit) — iPhone / iPad | Google Drive app data folder — Android, and iPhone / iPad as an option |
|---|---|---|
| Where | User's iCloud, private database | User's Google Drive, hidden app folder |
| Space used | User's iCloud space | User's Drive space (15 GB free) |
| Cost to us | US$0 | US$0 (Drive API has no charge) |
| Can we read it? | No | No (only the app on the user's phone, with the user's login) |
| Data shape | Records (one per row) | Files (lists of changes) |
| "Something changed" signal | Push from Apple | None. The app checks when it opens and every 15–30 min in the background. |
| Login needed | iCloud on the device | Google sign-in with the `drive.appdata` permission |
| Background on iOS | Push wakes the app | No push. The app checks when it opens, and when iOS gives background time (`BGAppRefreshTask`). |

Our privacy policy must still say that sync uses the user's iCloud or Google Drive, and that we
do not receive the data. Because we never hold the data, the heavy LGPD duties of a server do not apply.

### 5.1 iPhone and iPad: CloudKit with `CKSyncEngine`

- `CKSyncEngine` is Apple's sync helper. It handles change tokens, paging, retries and push.
  We do not write a sync engine by hand again.
- We give it our changes (from `dirty_fields`) and apply what it hands us with the merge rules in section 3.
- Its saved state goes into our database in the same transaction as the rows (R6).
- One private zone, `FinovaSync`. The old zones from the 1.6.0 sync attempt are not reused.
- The zone holds a small `owner` record with the Finova account id. If a different Finova
  account signs in on a device with the same iCloud, sync stops and asks (case C12).

### 5.2 Google Drive app data folder (Android, and iOS as an option)

The same folder layout and the same files on Android and iOS. One set of rules, two apps.
On iOS the app already has the `GoogleSignIn` pod (for login). Drive calls are plain web requests.

Drive stores files. It has no records and no way to lock a file. So:

- **Each device writes only its own files.** Two devices never write the same file.
  So one device can never overwrite another device's data.
- Folder layout inside the app data folder:
  - `owner.json` — the Finova account id (same check as CloudKit).
  - `devices/<deviceId>/changes-<number>.json` — a batch of changes. Never edited after it is written.
    The numbers only go up.
  - `devices/<deviceId>/snapshot-<number>.json` — the full state this device knew, with clocks,
    up to change number `<number>`.
- **Sending:** write a new `changes-<n>.json` with the dirty fields.
- **Receiving:** for each other device, read its files after the last number we applied.
  Apply them with the merge rules. Save "last number applied per device" with the rows (R6).
  Use Drive's change list (`changes.list` with a page token) so we only read new files.
- **New device:** read the newest snapshot of each device, then the change files after it.
  Merging a snapshot is safe, because it has clocks like any change.
- **Cleanup:** a device may delete its own change files only when a newer snapshot of its own
  covers them, and only when they are older than 30 days. Nothing else is ever deleted.
- **Login:** Google sign-in with only the `drive.appdata` permission. This permission can not
  see the user's own Drive files. Users who log in to Finova with email still connect a Google
  account just for sync. Check with Google if this permission needs their app review before step 8.
- **Limits:** Drive API has a free quota per minute. One user's sync uses a tiny part of it.
  Check the quota numbers before step 8.

Note: Android's existing "Auto Backup" to Drive only restores a new phone once. It is not sync.

### 5.3 One sync place at a time

- Each Finova account syncs to **one** place: iCloud or Google Drive. Never both at once.
  Two places at once means two copies of the ledger that can drift apart.
- iOS: Settings → Sync → "Sync with: iCloud / Google Drive". iCloud is the default.
  Android: Google Drive only.
- Each place holds an owner marker with the Finova account id: the `owner` record in CloudKit,
  `owner.json` on Drive. The marker also has `movedTo` and `movedAt` when the account left that place.

**How a device finds the place (no server):**
- A device can only read the places it can reach. An iPhone can reach iCloud, and Drive only if
  the user signs in to Google. Android can reach only Drive.
- **iOS, before it picks a place:** it checks iCloud. If the user picks Drive, it also checks Drive.
  If the account is already in the other place, it asks: "Your data syncs with iCloud on another
  device. Move everything to Google Drive?" Nothing syncs until the user answers.
- **Android can not see iCloud.** So when Android joins Drive and Drive is empty, Android can not
  know that an iPhone syncs this account with iCloud. Before its first sync, Android asks:
  "Do you use Nituva on iPhone or iPad with iCloud? Switch them to Google Drive first."
  This is a known limit. Two places can drift apart if the user ignores the question.
  Nothing is lost (each place keeps its data, and each device keeps backups), but the devices
  do not show the same data until the user moves all devices to Drive.
- If this limit is not good enough, the fix is a tiny record "sync place = iCloud or Drive" on
  the Finova account. That needs a small server record (no money data). It is not in this plan,
  because Arthur wants no server.

**Switch place** (for example iCloud → Drive), on the device that switches:
1. Take a backup.
2. Send all unsent changes to the old place, if it can be reached.
3. Write the marker in the old place: `movedTo = drive`, `movedAt = now`. Do not delete the old data.
   The user may switch back.
4. Do a first sync to the new place (section 3.5: union, never replace).

**Every other device** reads the old place's marker on its next sync. When it sees `movedTo`:
1. It stops syncing with the old place and takes a backup.
2. It pulls the old place one last time, so it has everything.
3. It moves to the new place with the same first sync (union). Its own unsent edits are still
   marked dirty in the local database, so they go to the new place. Nothing is lost.
4. If it can not reach the new place (for example an iPad with no Google login), it shows:
   "Your data moved to Google Drive. Sign in to Google to keep syncing." Its edits stay local
   and dirty until then.

- To sync iPhone with Android, the user puts all devices on Google Drive.

---

## 6. Test setup that never touches real data

### Rules

- **Test accounts only:** a separate test Apple ID and a separate test Google account,
  made only for testing. Never Arthur's real accounts.
- Use the simulators that already exist: one iPhone and one iPad. Do not create new ones.
- Android needs two devices for the two-device tests: the existing emulator plus a real Android
  phone, both signed in to the test Google account. If no spare phone is at hand, ask Arthur
  before making a second emulator, and delete it when the test run ends.
- No real bank data, no real ledger, in any test or fixture.

### CloudKit environments (important)

- Builds run from Xcode use CloudKit **Development**. Its data is fully separate from Production.
- **TestFlight and App Store builds use CloudKit Production.** So a TestFlight beta touches
  Production. In the beta (step 6) use the test Apple ID on the test devices only.
- Before the first TestFlight build, deploy the schema from Development to Production in the
  CloudKit Console. No build may write a field that is not in Production (R6).

### Do simulators work with CloudKit?

Yes.
- Sign the simulator in to the test Apple ID (Settings → Sign in). Sync then works.
- Sign the iPhone simulator and the iPad simulator in to the **same** test Apple ID.
  They act as two devices of one user.
- Push from CloudKit also reaches the simulator on Apple Silicon Macs. If one is late,
  a debug button starts a sync by hand.
- The simulators share the Mac's network, so we can not cut the network for only one.
  Instead, a debug button **pauses sync** on one device. That acts like "offline".

### Pieces

1. **Two-device unit harness (no network).** Two separate database files, one fake cloud
   that hands out copies (not shared objects), one fake clock per device. Runs in CI on both
   platforms. The old branch's `DeviceSimulator` + `MockCloudStore` show the shape.
   Most bugs are found here, fast, with no cloud at all.
2. **Shared conflict fixtures.** One folder of JSON cases (`sync-fixtures/`). Each case:
   start state of device A, device B, cloud; steps; expected end state. iOS and Android tests
   both run every case. This keeps the two apps' merge code the same.
3. **Fake cloud per platform.** iOS: a fake behind the same protocol as `CKSyncEngine`'s
   inputs and outputs. Drive (Android, and iOS for step 10): a fake Drive folder (files in a
   temp directory), with the same fake on both platforms.
4. **Real-cloud runs, by hand.** iPhone + iPad simulators on CloudKit Development with the test
   Apple ID. The existing Android emulator plus a real Android phone, on the test Google account.
   For the iOS Drive option: the iPhone simulator signed in to the same test Google account.
   A debug menu has:
   **Pause sync / Resume sync**, **Sync now**, **Clock offset** (+1 hour, −1 hour),
   **Seed test ledger** (1,500 rows), **Show sync log**, and **Wipe test sync data**
   (Development / test account only; this button does not exist in Release builds).

### Scripted conflict cases

| # | Case | Steps | Must end with |
|---|---|---|---|
| C1 | Same row, different fields, offline | A and B paused. A edits amount. B edits title. Both resume. | Both edits on both devices. |
| C2 | Same row, same field, offline | A sets 50, then B sets 70 (later). Both resume in reverse order. | 70 on both devices. |
| C3 | Fast clock | A's clock +1 hour. B edits after A. | B's edit wins (HLC, not wall clock). |
| C4 | Delete vs edit | A deletes. B edits same row. Both resume. | Deleted on both. In Recently deleted with B's edit. Bring back works on both. |
| C5 | First sync, both sides have data | A and B both have rows, plus the same recurring series generated on each. | Union. No duplicate months. Backup on both. |
| C6 | First sync, cloud empty | A has 1,500 rows. Cloud empty. | All rows in the cloud. Nothing deleted. |
| C7 | New empty device | Cloud has 1,500 rows. B is new. Kill B during the pull. Reopen. | B ends with 1,500 rows. B sent no delete, no balance, no generated row before the pull ended. |
| C8 | Paging | Cloud has 1,500 rows. | Pull count = 1,500. |
| C9 | Drop mid-send | Send 300 rows. Kill the app at about row 150. Reopen. | 300 rows in the cloud, no duplicates. |
| C10 | Mass delete brake | A deletes 200 rows. B pulls. | B takes a backup and asks before applying. |
| C11 | Restore to all devices | A restores an old backup, "All devices". | Restored rows win on B. Rows not in the backup still exist. |
| C12 | Account switch | Sign out of Finova account X, sign in as Y, same iCloud / Google. | No row of X goes to Y. Sync stops and asks. |
| C13 | Recurring on two devices | A creates a series. B, paused, opens future months. Both resume. | One row per month. |
| C14 | Notification follow-up | A changes a due date. | B's reminder moves. |
| C15 | Duplicate cleanup on both | Both devices run it on the same duplicates. | Same survivor. Only one tombstone each. |
| C16 | Balance offset | B is new, default offset 0. | A's real offset stays. |
| C17 | Older app | B runs an older build with fewer fields. B edits a row. | A's newer fields keep their values. |
| C18 | Big cloud change | Cloud sends changes to 40 % of rows. | Backup taken before applying. |
| C19 | Drive cleanup (Android) | A writes a snapshot and old change files age out. B was offline 40 days. | B catches up from A's snapshot. Nothing lost. |
| C20 | iCloud off (iOS) | User signs out of iCloud on A. | Local data stays. Sync shows "iCloud is off". Nothing deleted. |
| C21 | iPhone + Android on Drive | iPhone and Android both on Drive. Run C1–C4 between them. | Same end state on both. |
| C22 | Switch iCloud → Drive | iPhone and iPad on iCloud. iPad is paused. iPad edits a row. iPhone switches to Drive. iPad resumes. | iPad sees the marker, takes a backup and moves to Drive. iPad's edit reaches Drive and the iPhone. No row lost or doubled. iCloud data still there. |
| C23 | Two places by mistake (iOS) | iPhone on iCloud. iPad picks Drive for the same account. | iPad checks iCloud, finds the account there, and asks first. Nothing syncs until the user answers. |
| C24 | Android joins, iPhone on iCloud | iPhone on iCloud. Android turns on Drive sync. Drive is empty. | Android shows the "switch your iPhone first" question before its first sync. (Known limit: Android can not check iCloud.) |

---

## 7. Steps

Each step ships on its own, and the app works after each one. Sync is off for users until it is ready.
Start after the 2.0 tables (wallets, custom categories) are stable, so they are part of the wire format.
New features ship as minor versions (x.y.0).

### Step 1 — Wire format spec
- Write `docs/sync-wire-format.md`: every synced table and field, uuid links, derived uuid rules,
  the HLC format, the change format, the CloudKit record types, the Drive file layout.
- **Risk: low.** Risk is a wrong spec. Fix: review it against both apps' tables.

### Step 2 — Backups and restore screen (iOS + Android)
- Section 4, without the sync parts. Useful today, even with no sync.
- **Risk: medium.** Swapping the database file while the app runs can corrupt it.
  Fix: close the database, swap, restart the data layer. Test on the Demo build.

### Step 3 — Local identity and tombstones (iOS + Android)
- Clocks live in their own tables, `SyncClock` and `SyncFieldState`, stamped by SQL triggers
  (decided 2026-12-09, see `sync-wire-format.md` section 7). No `field_clocks` or
  `dirty_fields` columns on the app tables, so app code keeps its shape.
- Android: Room migration to version 9 (2.0 is at 8). Add `uuid` and `deleted` to every synced
  table. Fill `uuid` for old rows. Links get uuid columns. Hard deletes become tombstones.
  `recurring_exclusions` become tombstones on generated rows.
- iOS: reuse the existing `uuid` and `is_deleted`. Add `split_of_tx_uuid` on `WalletEntries`.
  Switch generation to derived uuids. Make duplicate cleanup tombstone-based and deterministic.
- Every change to a synced field records its clock. Nothing is sent anywhere yet.
- Order: (a) iOS clock tables and triggers; (b) iOS derived uuids and tombstones;
  (c) Android migration 9 with the same triggers; (d) Android tombstones.
  Each part ships with migration tests on a copy of the Demo database.
- **Risk: high.** A migration runs on every user's real data. Fix: automatic backup before the
  migration; migration tests on copies of the Demo database; release to a small group first.

### Step 4 — Merge core and two-device harness (iOS + Android)
- Pure code, no network: apply inbound changes, choose winners, brake check.
- All cases C1–C18 in the unit harness, on both platforms, from the shared fixtures.
- **Risk: none for users.** It is not wired to anything yet.
- **As built (2026-12-10).** `SyncSession` (iOS `Core/Sync/SyncSession.swift`, Android
  `domain/sync/SyncSession.kt`) over two interfaces, `SyncLocalStore` and `SyncCloud`. One run:
  check the cloud's account, fetch every page, merge in memory, check (delete brake, backup on a
  first sync with local data or when ≥ 30 % of live rows change), apply one transaction per page
  with its pull position, run the follow-up jobs, then send in batches (only after the first full
  pull). Android got ports of the clock and the field merge. The shared cases are in
  `sync-fixtures/cases` (C1–C18); both apps run them with an in-memory store and a fake cloud that
  overwrites in arrival order. Breaking the merge or the brake on purpose fails the same cases on
  both apps.
- **Left for step 5:** the `SyncLocalStore` on the real database (reads `SyncFieldState`, writes
  with `applying = 1`, wire values and uuid links ↔ local columns and ids); clocks of a row's `*`
  insert row count for every field.

### Step 5 — iOS: CloudKit with `CKSyncEngine`, Development only
- Define the zone and record types. Wire `CKSyncEngine` to the merge core.
- Only reachable from a hidden debug switch.
- Run all cases on the iPhone + iPad simulators with the test Apple ID.
- **Risk: low for users** (hidden). Risk: CloudKit behaves differently from the fake.
  Fix: the by-hand runs in section 6.
- **As built, part 1 (2026-12-10): code and unit tests. Not run against CloudKit yet.**
  - `DatabaseSyncStore` (`Core/Sync`): the `SyncLocalStore` on the real database. Values are the
    stored columns (`is_*`, `has_*`, `fx_is_received` travel as yes/no; `is_deleted` as `_deleted`).
    Clock of a field = max(own row, `*` row). Inbound rows are written with `applying = 1`, in one
    transaction with their clocks and the pull token; then uuid links get local ids. Unknown fields
    and tables go to `SyncExtraFields` and are sent again. Only rows with `user_id` = the account
    are read, counted or sent (C12). Rows from before sync get one `*` clock after the first full
    pull and go out. The SQL clock moves past every clock a run saw (24-hour guard).
  - `CloudKitSyncCloud` (`Core/Sync`): `CKSyncEngine`, `automaticallySync = false`, container
    `iCloud.com.arthurrios.FinanceApp.sync`, zone `FinovaSync`, records as in the wire format
    section 6. The pull token is the engine's state. A save conflict merges the server copy and
    ours field by field by clock, then sends again. No record is ever deleted. A deleted zone makes
    every row go out again with the clocks it has (no new clocks). System fields are cached in
    `SyncCloudRecords`.
  - `SyncController` (`#if DEBUG` only): off until the hidden switch is on, and runs only when the
    Nituva login's email starts with `sync-test`. Runs at launch, on foreground, 3 s after a local
    edit, and every 30 s (no push yet; push is part of step 6). Follow-up jobs after an apply:
    cache reset, notification reconcile, screen refresh.
  - Every iCloud and Google call has a time limit (60 s; a fetch or send: 120 s without any sign of
    progress). All clouds and family groups share one queue, so a call without an answer stopped
    them all. After a limit the run fails, the local data stays as it was, and the next run tries again.
  - Debug builds use `Finova/FinovaDebug.entitlements` (CloudKit **Development**). Release and Demo
    have no iCloud. This is checked by a **unit test, not a build step** (the e2e plan asked for a
    build check): it reads the entitlements files and the project's Debug/Release settings.
    The App ID already has iCloud with the new container (Arthur, 2026-12-09). A Debug build on a
    real device needs a fresh development profile with it (Xcode makes one with automatic signing).
  - Command channel: a file, not a URL scheme (no Info.plist change reaches Release). See the
    e2e test plan section 4.
  - Tests: `DatabaseSyncStoreTests`, two real database files and a fake cloud that merges like
    CloudKit: round trip, C1, C2, C4, links, rows from before sync, unknown fields, C12, record format.
  - Scripts: `scripts/sync-e2e/cmd.sh` sends one command to a simulator and waits for the answer;
    `scripts/sync-e2e/compare.py` compares dumps. `compare.py` was checked on sample files.
    **`cmd.sh` has not run on a simulator yet** (it needs the signed-in test setup).
- **Left for part 2:** the runs on the simulators with the test Apple ID (Arthur signs in), a
  script that runs a whole case, the commands `seed`, `clock`, `create-recurring`, `open-month`,
  `dedupe`, `backup`, `restore`, and the month value on the wire for Android (step 8).

### Step 6 — iOS: closed beta
- Deploy the schema to Production. TestFlight, test Apple IDs only.
- Run every case on real devices for two weeks with no data issue.
- Then Arthur may try it on his own data, but only after he exports a backup file to his Mac.
- **Risk: medium.** Real devices show timing bugs. Fix: backups, the brake, a remote switch
  that turns sync off (a small JSON file on the Nituva website that the app reads; free).

### Step 7 — iOS: public, opt-in
- Sync **off by default**, labelled Beta, turned on in Settings. The opt-in screen shows the
  first-sync backup. Privacy policy line added.
- **Risk: medium.** Fix: same as step 6, plus a "Sync status" screen for support.

### Step 8 — Android: Google Drive, hidden
- Google sign-in with `drive.appdata`. Drive transport from section 5.2, wired to the same merge core.
- Fake Drive tests for every case, plus C19. Then by-hand runs on the Android emulator with the
  test Google account: the existing emulator plus a real Android phone, as two devices (see section 6).
- Check Google's app review rules for the permission.
- **Risk: low for users** (hidden). Risk: Drive file listing is slow or late.
  Fix: the device-owned files make lateness safe; it only delays sync.

### Step 9 — Android: beta, then public opt-in
- Play internal testing with test accounts, then public, off by default.
- **Risk: medium.** Same fixes as steps 6 and 7.

### Step 10 — iOS: Google Drive option
- The Drive transport from section 5.2 on iOS, with the same files as Android.
- The "Sync with: iCloud / Google Drive" choice and the switch flow (section 5.3).
- Tests: the Drive fake for every case, C21–C24, then by-hand runs: iPhone simulator on Drive
  with the test Google account, plus the Android emulator on the same account.
- Ships hidden first, then as opt-in, like steps 5–7.
- **Risk: medium.** The switch flow moves a whole ledger to a new place. Fix: backup first,
  union merge, the old place is kept, and the brake in 3.4.

### Step 11 — Later, each with its own plan
- Family groups.
- Tombstone purge.

---

## 8. iPhone and Android together

CloudKit can not be used from Android in a good way. Drive works on both.
- With step 10, a user who has an iPhone and an Android phone puts both on Google Drive.
  The files and the merge code are the same, so nothing extra is needed.
- We do **not** build a "bridge" (one iPhone syncing with iCloud and Drive at the same time).
  Section 5.3 explains why.

---

## 9. Why this choice

In plain words:

1. **It keeps the data with the user.** iCloud and Google Drive are the user's own space.
   We never hold or read money data.
2. **It is free for Arthur.** Apple and Google pay for the storage. The user's own plan covers it.
3. **The data stays local.** The local database is the main copy. The cloud only carries changes.
4. **It is safer than the old sync.** The data loss came from the merge rules, not from CloudKit.
   This plan fixes the rules (section 2), adds backups (section 4), uses Apple's
   `CKSyncEngine` instead of hand-written code, and tests on test accounts only (section 6).
5. **Android gets sync too**, through the user's Google Drive, with the same rules.
6. **iPhone has a second choice.** Google Drive works on iPhone and iPad too. It helps users
   with no iCloud space, and it lets iPhone and Android share data.

What we give up:
- iPhone ↔ Android sync only arrives with step 10, and only when all devices use Google Drive.
- Android checks for changes on a timer, not with an instant push.
- We do not choose to use a server database such as Firestore. It would cost money as users grow
  and make us responsible for users' money data under LGPD.
