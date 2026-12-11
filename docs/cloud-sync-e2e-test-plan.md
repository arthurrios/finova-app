# Cloud sync: end-to-end test plan (simulators only)

Status: plan. Written 2026-12-09. Goes with `docs/cloud-sync-plan.md`.

Goal: test iCloud sync from start to end on iOS simulators, with a test account and test data
only. No real phone, no real ledger, no real Apple ID.

Scope now: **iCloud on iPhone and iPad** (plan steps 5–7).
Later: Google Drive cases (C19, C21, C22, C24) need a test Google account and the Android
emulator. They get their own section when we reach plan step 8.

---

## 1. Safety rules

1. **Apple ID:** only the spare company iCloud account. Never Arthur's own Apple ID on these simulators.
2. **Arthur signs in himself.** Claude never types an Apple ID password or a 2-factor code.
   The code goes to the company's trusted device, so Arthur needs it at hand once per simulator.
3. **CloudKit Development only.** Debug builds use the Development environment. Its data is fully
   separate from Production (App Store and TestFlight). A build-time check fails the Debug build
   if its entitlements say Production.
4. **A new CloudKit container** for the new sync (Arthur agreed to a new one on 2026-12-09).
   **Name: `iCloud.com.arthurrios.FinanceApp.sync`** (Arthur picked it on 2026-12-09). It is tied to the bundle id, so it does
   not depend on the brand. A container can never be renamed or deleted.
   The old container `iCloud.com.arthurrios.Finova` holds records from the 1.6.0 sync attempt.
   The new sync never opens it, so tests can never read, change or delete those old records.
   Debug builds get their own entitlements file with
   `com.apple.developer.icloud-container-environment = Development`; Release keeps Production.
5. **Test data only.** Each run starts from the seed command (section 4). No real bank data.
6. **Test Nituva logins only.** Two made-up email logins (`sync-test-a`, `sync-test-b`) that Arthur
   creates once. The debug commands refuse to run when the signed-in login is not on the test list.
7. **Debug commands are compiled out of Release.** All of section 4 lives inside `#if DEBUG`.
8. **Existing simulators only.** Do not create new ones (a full disk once wiped a runtime).

---

## 2. Devices

Use simulators that already exist and that other sessions are not using:

| Role | Simulator | Id |
|---|---|---|
| Device A | iPhone Air | `33BCFEB2-DB7C-4EA5-97CA-3FB4E6F70290` |
| Device B | iPad Pro 11-inch (M5) | `819CC087-40D6-4623-B7FA-6BA4C5B80363` |
| Device C (3-device cases only) | iPad mini (A20 Pro) | `C7E1A0AB-F3CD-4F3F-BCD8-FD712C6FC27C` |

Do not use the iPhone 18 Pro Max `E6706A50…`, the two Duo simulators or the iPad Pro 13-inch
`C7259E88…`. Other sessions use them (changed 2026-12-10 on the coordinator's request).
Shut down every simulator you booted when a run ends: the Mac is shared and often overloaded.

### One-time setup (Arthur, about 15 minutes)

1. Boot A, B and C. On each: Settings → Sign in → the company iCloud account → enter the code.
   Turn on iCloud Drive (CloudKit needs an iCloud account that is "available").
2. In the CloudKit Console, select the new container, **Development** environment.
   Check that it is empty.
3. Create the two test Nituva logins (email + password) in the app. Claude does not do this step,
   because it needs a password.
4. Tell Claude when this is done. From then on Claude can run the tests alone.

---

## 3. What we check after each case

Every device writes a **state dump**: one JSON file with every synced row
(`table`, `uuid`, all field values, `field_clocks`, `deleted`), plus:
- sync status (idle / working / error), number of dirty fields, last error,
- first-full-pull flag,
- list of local backups (reason, time, row counts).

A case passes when all of this is true:
1. All devices are idle, with 0 dirty fields and no error.
2. The dumps of all devices are **the same**, row by row (except local ids and backup lists).
3. The dumps match the expected end state of the case (from `sync-fixtures/`).
4. The number of live rows is what the case expects. No row lost, no row doubled.
5. Backups exist where the case expects them.
6. The CloudKit records match the dumps. A debug command reads the zone and writes a cloud dump.

---

## 4. How the tests are driven

The app gets a debug-only command channel (built in step 5): a file. A script on the Mac finds
the app's folder with `xcrun simctl get_app_container <device> <bundle id> data` and writes one
command line into `Documents/sync-debug/command.txt` (for example `sync-now`). The app reads it
within a second, deletes it, runs it and writes `Documents/sync-debug/result.json`. `dump` and
`cloud-dump` write `dump.json` and `cloud-dump.json` there. A file was chosen over a URL scheme
so nothing in Info.plist reaches Release builds.
No taps on the screen are needed, so the tests are repeatable.

Built so far: `enable`, `disable`, `pause`, `resume`, `sync-now`, `confirm-deletes`, `dump`,
`cloud-dump`, `wipe-cloud`, `edit`, `delete`. The others in the table below come next.

| Command | What it does |
|---|---|
| `seed?rows=1500&profile=mixed` | Wipe local data and add test rows (cards, recurring, installments, budgets). |
| `wipe-local` | Delete local data (after a backup). |
| `wipe-cloud` | Delete the test zone. Refuses unless the build is Debug **and** the environment is Development. |
| `pause` / `resume` | Stop / start sync on this device. Acts like "offline". |
| `sync-now` | Start a sync at once (if a push from Apple is late). |
| `clock?offset=3600` | Move this device's clock (for the logical clock tests). |
| `edit?table=transactions&uuid=…&field=amount&value=5000` | Change one field, like a user edit. |
| `delete?table=…&uuid=…` / `restore-deleted?…` | Delete / bring back one row. |
| `create-recurring?…` / `open-month?month=2027-06` | Make a series / show a month, so the app generates rows. |
| `dedupe` | Run the duplicate cleanup. |
| `backup` / `restore?file=…&mode=all|local` | Take a backup / restore one. |
| `dump` | Write the state dump. |
| `cloud-dump` | Read the CloudKit zone and write it to a file. |

Other tools:
- **Kill the app:** `xcrun simctl terminate <device> <bundle id>` (for C7 and C9).
- **Wait:** the script reads `dump` again every 5 seconds until the device is idle. Time limit: 3 minutes.
  If the limit passes, it sends `sync-now` once and waits again. Then it fails the case.

The runner: `scripts/sync-e2e/run.sh <case>` (or `all`). It:
1. Checks the three simulators are booted and signed in (`dump` shows the iCloud account "available").
2. Installs the current Debug build on each.
3. Sends `wipe-cloud`, then `wipe-local` on every device.
4. Runs the case steps.
5. Collects dumps, cloud dump and the app logs into `scripts/sync-e2e/results/<date>-<case>/`
   (not in git).
6. Prints PASS or FAIL with the first difference it found.

The iOS Simulator tool (screenshots and taps) is used only for the cases that test screens:
the brake question (C10), the "Recently deleted" list (C4) and the restore question (C11).

---

## 5. The cases

The same case numbers as `docs/cloud-sync-plan.md` section 6. "A", "B", "C" are the devices in section 2.

| # | Script steps | Extra check |
|---|---|---|
| C1 | seed A; sync A, B. pause A, B. A edit amount; B edit title. resume both. | Both edits on A and B. |
| C2 | seed A; sync both. pause both. A amount=50; wait 2 s; B amount=70. resume B, then A. | 70 on both. |
| C3 | seed; sync. A clock +3600. A edit amount=50. Then B edit amount=70. | 70 on both (B's edit is later in real order). |
| C4 | seed; sync. pause both. A delete row; B edit same row. resume both. | Row deleted on both, with B's edit inside. Screenshot of Recently deleted. Then restore-deleted on B: row back on both. |
| C5 | wipe; seed A and B with different rows + the same recurring series made on each. Turn sync on A, then B. | Union of rows. One row per recurring month. A "before first sync" backup on both. |
| C6 | seed A with 1,500 rows. Cloud empty. Sync A. | cloud-dump has 1,500 rows. No delete sent. |
| C7 | Cloud has 1,500 rows (from C6). B is empty. Start sync on B; terminate B after 5 s; launch again. | B has 1,500 rows. The cloud got no delete, no balance offset and no generated row from B before its first pull ended. |
| C8 | Same data as C7. | Count = 1,500 on B (more than one page). |
| C9 | seed A with 300 new rows. Start sync; terminate A after 3 s; launch. | 300 rows in the cloud, none twice. |
| C10 | seed; sync. A deletes 200 rows. B syncs. | B takes a backup, shows the question (screenshot), applies nothing until "Yes". |
| C11 | seed; sync. A backup. A edits 20 rows, B adds 5 rows. A restore mode=all. | The 20 rows go back to the backup values on both. B's 5 new rows still exist. |
| C12 | A signed in as test login a, synced. Sign out; sign in as test login b on A. | Nothing of a goes to b. Sync stops and asks. |
| C13 | A create-recurring. B paused, open-month for 6 future months. resume B. | One row per month on both. |
| C14 | seed with a due reminder; sync. A moves the due date. | B's pending notification list shows the new date (the dump lists pending reminders). |
| C15 | seed with 3 identical rows; sync. dedupe on A and on B at the same time. | One row left on both, the same uuid on both. |
| C16 | A sets a balance offset; sync. B is new. | A's offset stays on both. |
| C17 | Install an older test build (`schema` one lower) on B. B edits a row. | A's newer fields keep their values. |
| C18 | seed; sync. A edits 40 % of rows. B syncs. | B took a backup before it applied them. |
| C20 | Arthur signs out of iCloud on A by hand. | A keeps all local data. Sync shows "iCloud is off". Nothing deleted in the cloud. |
| C23 | (needs the Drive option, later) | — |

Three-device run (A, B, C): run C1, C2 and C4 again with all three devices. All three must agree.

---

## 6. Order and timing

1. **Unit harness first.** All cases pass in the two-device unit harness (plan step 4). No simulator.
2. **Smoke run:** C6, C7, C1 on simulators. About 10 minutes.
3. **Full run:** all cases above. About 60–90 minutes, most of it waiting for CloudKit.
4. Run the full set before every TestFlight build of a sync change.

Not in CI: the simulators need an iCloud sign-in. The runner works only on Arthur's Mac.

---

## 7. Known limits of simulators

- Simulators share the Mac's network. "Offline" is the `pause` command, not a real network cut.
- CloudKit pushes on the simulator can be late. The runner uses `sync-now` after a wait.
- Background app refresh does not run like on a phone. Background sync gets one by-hand check on
  a real device in the closed beta (plan step 6).
- iCloud sign-out (C20) and the 2-factor sign-in are by hand.

---

## 8. What Arthur must decide or do

1. Sign in the company iCloud account on the three simulators (section 2).
2. Create two test Nituva logins.
3. ~~Agree to a new CloudKit container~~ — agreed 2026-12-09. Name picked: `iCloud.com.arthurrios.FinanceApp.sync`.
   **DONE 2026-12-09:** Arthur registered the container and enabled it on the App ID
   `com.arthurrios.FinanceApp` (2 containers now: the old one stays ticked). Steps used:
   1. developer.apple.com → Certificates, Identifiers & Profiles → Identifiers → filter
      "iCloud Containers" → **+** → `iCloud.com.arthurrios.FinanceApp.sync`.
   2. Identifiers → App IDs → `com.arthurrios.FinanceApp` → look first: is **iCloud** already on,
      and is `iCloud.com.arthurrios.Finova` ticked? **Keep the old container ticked.** Add the new
      one next to it. Turn iCloud (with CloudKit) on if it is off → Configure → tick the new one → Save.
      Keeping the old one is safe: the new code never opens it, and it avoids breaking signing
      for any build that still lists it. (Shipping 1.6.2 lists no iCloud container.)
   3. The Demo App ID `com.arthurrios.FinanceApp.demo` needs **nothing**. The Demo build has no
      iCloud on purpose (see `Finova/FinovaDemo.entitlements`), so it can never reach real data.
   Claude adds the entitlements in the code (plan step 5), not in Xcode's capability screen.
