# Family groups — step 1 design (2026-12-10)

Session: family-groups (branch `claude/family-groups-505293`, cut from `feature/cloud-sync` 90e357e3).
Status: design for Arthur to pick from. No group sync code yet.

## 0. Short answer

- A group is a **space**, like the personal space. Same rows, same merge (per-field clocks),
  same rules (no delete before full pull, tombstones only). The only difference: more than one
  Nituva login reads and writes it. That is Arthur's model ("all together in one group space").
- Personal space stays personal. A group never sees a personal row, unless the member turns on
  Transparent Mode (a copy, per member, default OFF). No conflict with "all together": the group
  ledger itself is shared by everyone; personal ledgers are not.
- **iCloud:** each group = its own CloudKit zone in the owner's private database, shared with a
  zone-wide `CKShare`. Members reach it through their shared database. Works only for Apple users.
- **Google Drive:** the `drive.appdata` folder **can not be shared**. Google's docs:
  "You can't share files or folders inside the application data folder."
  https://developers.google.com/workspace/drive/api/guides/appdata
  So Drive groups need a normal Drive folder (scope `drive.file`) and a one-time Google Picker
  step for each member. The docs do not say if this works for files other members add later.
  It needs a 1–2 day test with two test Google accounts before we build on it.
- **iPhone + Android in one group:** only on Drive. Android can not use CloudKit.

## 1. Where group records live

### iCloud (iOS)
- Container `iCloud.com.arthurrios.FinanceApp.sync` (same as personal).
- Owner: zone `Group-<groupUuid>` in the owner's **private** database. Zone-wide `CKShare`
  (`CKShare(recordZoneID:)`), participants have read-write.
- Members: the same zone appears in their **shared** database after they accept.
- Records: the same `SyncRow` type (`<t>.<id>`, encrypted `payload` + `clocks`). **No new
  CloudKit record type or field.** `CKShare` is a system type. Group info and members are rows
  inside the zone (`t = "groups"`, `t = "group_members"`), so new group fields go into `payload`.
- Engines: one `CKSyncEngine` for the private database (personal zone + zones I own) and one for
  the shared database (zones I joined). Each fetched record carries its zone. The cloud layer
  splits pages per zone, and each space runs its own `SyncSession`.
- Storage: all group data counts against the **owner's** iCloud space (Apple's rule for shares).

### Google Drive (Android, and iOS later)
- Not possible in `drive.appdata` (link above).
- Option A (my pick): the owner's app makes a normal Drive folder "Nituva – <group>" with scope
  `drive.file` (non-sensitive, no review cost). It shares the folder by e-mail (writer) with
  each member. Inside: the same layout as personal sync: `group.json`, and
  `devices/<deviceId>/changes-<n>.json` + `snapshot-<n>.json`. Each device writes only its own
  files, so accounts never overwrite each other. A member's app gets access once, through the
  Google Picker (Android has a native Picker flow:
  https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker).
  Files are encrypted with a group key that travels only inside the invite link, so the
  folder is not readable as plain money data in "Shared with me".
  **Open question for the test:** does picking the folder give access to files other members
  add later? Docs are silent.
- Option B: scope `drive` (full Drive). It is a **restricted** scope: Google requires a security
  assessment when restricted data leaves the device (api-specific-auth page). That costs money
  and time every year, and it asks the user for all of their Drive. Not my pick.
- If the test for A fails: Drive groups wait for 2.1, and 2.0 has iCloud groups only.
  That breaks "Android has the same features". Arthur would decide then.

## 2. Local model (both apps)

- Group rows live in the **same tables** as personal rows. `shared_group_id` = group uuid
  (NULL = personal). This column already exists on iOS.
- The sync store is opened **per space**: personal = `user_id = me AND shared_group_id IS NULL`;
  group G = `shared_group_id = G` (rows of every member).
- In a group space `created_by_uid` **travels** (it drives the ownership rule).
- Every uuid on a device is unique across spaces:
  - Transparent copies get a derived uuid `publish|<groupUuid>|<personalUuid>`.
  - Group budgets already put the group id in the derived name.
  - Built-in categories (`builtin.<key>`) are **not** sent in a group space (every app has them).
    Custom categories made for the group get a random uuid.
- Sync state per space: `first_pull_done`, pull token, and the CloudKit system-fields cache are
  keyed by **zone + record name** (today the cache is keyed by name only:
  `SyncCloudRecords.name`). This is a sync-core change; I will ask the sync session.

## 3. Roles, invite, join, leave

- **Roles:** Owner (made the group; pays the iCloud/Drive space; may rename, remove members,
  delete the group) and Member (reads and writes group data). Nothing else in 2.0.
- **Permissions:** see section 9. Each member row holds that member's own switches per kind of
  data and action (section 9.1), set by the owner, in the `group_members` payload. Three presets
  are only quick starts: View only, Member default, Full access. Transparent Mode
  (`publishes`) is set by the member only.
- **Dropped from the old code:** "Import personal data into the group" **moved** personal rows
  (set `shared_group_id`). That broke "personal stays personal". Transparent Mode (a copy)
  replaces it. Invite-by-email records in the public database are dropped too (they held e-mails
  in a public place); Apple's share sheet replaces them.
- **Reuse:** the old screens on `release/v1.6.0-sync-family` (`Scenes/BudgetGroups`,
  `GroupDetails`, `InviteMember`, `MemberPermissions`, `GroupInvitation`, about 2,700 lines of
  views) and the ~100 `budgetGroups.*` / `groupDetails.*` strings. Their view models are rewritten.
- **Ownership rule (updated, see 9.4):** edit and delete go by the member's switches (own rows or
  everyone's rows), never by "I made it" alone. Never before the space's first full pull. Always
  by zone + uuid. Automatic passes (duplicate cleanup, generation repair) need the
  delete-everyone's switch for that kind.
- **Hydration rule (kept):** no delete, no generated row, no repair in a space until that space's
  first full pull is done. Per space, stored in the database.
- **Invite (iCloud):** owner taps Invite → Apple's share sheet (`UICloudSharingController`),
  "only people you invite", sent by Messages/WhatsApp/Mail. Needs `CKSharingSupported` in
  Info.plist.
- **Invite (Drive):** owner types the member's Google e-mail → the app adds a writer permission
  → sends a link `nituva.app/join#<folderId>.<groupKey>`. The member opens it, signs in to
  Google, picks the folder once in the Picker.
- **Space switcher (Arthur's pick, 2026-12-11):** at the top of the Dashboard. The title shows the
  space ("Personal" or the group name) with a chevron. A tap opens a sheet: Personal, every group
  (member count, iCloud or Drive), and "Create group". The tab bar does not change.
- **Join:** the app accepts the share, does a **full pull of the group space** (progress screen
  if > 200 rows), then shows the group. Personal data is not touched.
- **Leave (member):** backup → the app leaves the share → the group's rows are removed **from
  this device only** (with `applying = 1`, so no tombstones go out). Nothing in the cloud is
  deleted. The member's own personal data stays.
- **Remove member (owner):** the owner removes the participant (iCloud) or the permission
  (Drive). On that member's devices the zone/folder disappears → same local cleanup as Leave.
  Rows the removed member made stay in the group (they belong to the group).
- **Delete group (owner only):** typed confirmation + backup. iCloud: the owner deletes the zone
  (the one explicit bulk delete, like "Delete my sync data"). Drive: the owner trashes the folder.
  Members' devices take a backup, then remove the group rows locally.
- **Transparent Mode:** per member, per group, default OFF. ON = copies of this member's personal
  rows go into the group space (derived uuid above), owned by that member, read-only for others.
  OFF = the member's own copies get tombstones. Personal rows are never changed.

## 4. Choices

**Arthur's picks (2026-12-10):** 1 = A (drive.file folder + Picker, encrypted with a key in the
invite link; run the 2-account test and report BEFORE building Drive groups). 2 = A (owner picks
iCloud or Drive at creation; iCloud groups ship first). If Android groups slip, Family ships on
iPhone only in 2.0 (Android shows no Family product). Second test device: still open.

Original options:

1. **Drive groups:** A) `drive.file` shared folder + Picker, after a 1–2 day test (my pick).
   B) full `drive` scope (yearly security review, costs money).
2. **Where a group lives:** A) picked when the group is made: "iCloud (Apple only)" or
   "Google Drive (iPhone + Android)" (my pick: iCloud groups can ship first, with push and no
   Google login). B) every group on Drive (one code path, but every iPhone member needs Google
   sign-in, and updates come on a timer, not a push).
3. **Testing needs a second Apple ID on a real device.** Simulators can not finish iCloud
   sign-in, and the "Nituva Sync" app on Arthur's iPhone uses his Apple ID. Group tests need two
   different Apple IDs: Arthur's iPhone (test app) + one more real iPhone/iPad signed in to the
   company test Apple ID. Which device can Arthur use?

## 5. Size and order

| # | Work | Size |
|---|---|---|
| 1 | Local model: group tables as synced tables, store per space, ownership + hydration checks, uuid rules (iOS) | 3–4 days |
| 2 | Sync core: space key in sync state and the CloudKit cache (with the sync session) | 1–2 days |
| 3 | iOS CloudKit groups: zones, CKShare, shared-database engine, invite/join/leave/remove/delete | 4–5 days |
| 4 | iOS UI: group list, create, members, invite, switcher, Transparent Mode (reuse old screens) | 3–4 days |
| 5 | iOS tests: 2-account unit harness, then device runs G1–G13 | 3 days + device time |
| 6 | Drive test with two test Google accounts (Picker + shared folder) | 1–2 days |
| 7 | Android: local model, Drive group transport, UI | 8–10 days |
| 8 | iOS Drive groups (needs sync step 10) + mixed runs G14 | 3–4 days |

About 5–6 weeks in total. iOS iCloud groups can be ready in about 2.5 weeks.

## 6. Device tests (C21-style, two accounts)

A = account 1 (Arthur's iPhone, test app). B = account 2 (second device). B2 = a second device of B.

| # | Case | Must end with |
|---|---|---|
| G1 | A makes a group, invites B, B joins | B has every group row after a full pull. No personal row of A on B. |
| G2 | A and B paused; A edits amount, B edits title of one group row | Both edits on both. |
| G3 | Same field, B later | B's value on both. |
| G4 | A deletes (A made the row), B edits | Deleted on both, B's edit inside; bring back works. |
| G5 | B tries to delete A's row | Blocked in the app; nothing sent. |
| G6 | B joins a group with 1,500 rows, app killed mid-pull | B ends with 1,500 rows; B sent no delete/generated row before its pull ended. |
| G7 | Personal stays personal | Cloud dump of the group zone has no personal row of A or B. Built-in categories not doubled. |
| G8 | B turns Transparent Mode on, then off | Copies appear for A; off = only copies tombstoned; B's personal rows unchanged. |
| G9 | B leaves | B: backup, group rows gone locally; A: group unchanged; cloud: nothing deleted. |
| G10 | A removes B | Same as G9 on B. |
| G11 | A deletes the group | Typed confirm; backups on A and B; personal data intact everywhere. |
| G12 | Account switch on a device in a group | No group or personal row of X is sent as Y. |
| G13 | Group recurring series + reminder | One row per month on A and B; B's reminder follows A's due date edit. |
| G14 | iPhone + Android in one Drive group | G1–G4 between them. |
| G15 | B2 (B's second device) | Gets the group through B's account, same end state. |

## 7. Built so far (local model, no sync)

- `Finova/Sources/Core/Groups/FamilyGroup.swift`: `FamilyGroup`, `GroupMember`, `GroupRole`,
  `SyncSpace` (personal or group; zone name `Group-<id>`; per-space state suffix, personal keeps
  today's keys), `GroupIdentity` (derived uuid of a Transparent copy; built-in categories never
  sent in a group space).
- `Finova/Sources/Core/Groups/GroupPermissions.swift`: per member, one switch per kind x action
  (section 9, with the own/everyone's split), invite, remove, Transparent Mode; presets View only,
  Member (default), Manage money, Full access. Wire: flat JSON, a missing key is OFF.
- `Finova/Sources/Core/Groups/GroupRules.swift`: one `decide(action, me, group, hydrated)`:
  permissions, hydration, owner-only actions, Transparent Mode. **Nothing calls it yet**; the
  group screens and group sync will. A row with no `created_by_uid` is never "own".
- Tests: `FinovaTests/Groups/GroupRulesTests.swift`.

## 8. Account deletion and groups (Arthur picked A and A, 2026-12-10)

Arthur's rule: deleting a Nituva account deletes that user's own sync copy. For groups:

**(a) Groups the user owns** (the group data lives in the owner's iCloud zone or Drive folder).
- A) Ask first, then delete the group with the account. The delete screen lists each owned group
  with other members ("Casa has 2 other members. It will be deleted for them too."). Members'
  devices see the group go, take a backup, and remove the group rows locally (as in "Delete
  group"). **My pick:** simple, matches "deleting my account deletes my copy", no new sync path.
- B) Hand the group to another member first. The new owner's device copies every group row into a
  new zone/folder in their own cloud, and the other members join again by a new invite. CloudKit
  can not move a zone between accounts, so this is a full copy plus re-invite: about 3–4 more days
  and a new test set. Could come in 2.1.

**(b) Rows the user made in groups owned by others.**
- A) The rows stay in the group (others' balances and history depend on them). Before the account
  goes, the device: does a full pull of each group, tombstones the user's Transparent Mode copies
  (those are personal data), marks the member row removed, and replaces the member's name with
  "Former member". If the device can not reach the cloud, the account delete waits and says why.
  **My pick.**
- B) Tombstone every row the user made in every group. The creator may delete own rows, so the
  rules allow it, but it changes other members' balances and history without their action.

## 9. Permissions (Arthur's model; all picks A, 2026-12-10)

**Arthur's picks (2026-12-10):** owner deleting the account = warn with the member list, then
the group goes with the account (ownership transfer is a **2.1 item**); deleting rows only by the
member's delete permission; own and everyone's are separate switches (15 data switches); a
denied action shows a lock and a tap says who did not give access; enforcement = all three
layers of 9.3 A.

Arthur: group data belongs to the GROUP, not to the member who made it. Removed members' and
deleted accounts' rows stay ("Former member"). A member who may delete, deletes for everyone.
The owner can do everything. Every other member has their own set of switches.

### 9.1 The list

Data, per kind x action. Edit and delete have two switches: "own rows" (rows I made) and
"everyone's rows" (all others, and rows with no known maker).

| Kind | Create | Edit own | Edit everyone's | Delete own | Delete everyone's |
|---|---|---|---|---|---|
| Transactions | x | x | x | x | x |
| Budgets and allocations | x | x | x | x | x |
| Credit cards and statements (incl. paying a statement) | x | x | x | x | x |

Members:
- Invite members.
- Remove members (never the owner).
- Owner only, never a switch: change permissions, rename, delete the group. (If a member could
  change permissions, they could give themselves everything.)
- Transparent Mode: the member's own choice, not a permission.

There is no "view" switch: every member's phone holds the whole group, so hiding would only be
cosmetic. The old "View credit cards" switch is dropped.

### 9.2 Presets (three; every switch can be changed after)

Arthur dropped "Can add" (2026-12-10): it had the same switches as Member default. Members are
saved as switches, never as a preset name, so one set up with "Can add" reads as Member default.


| Preset | What it allows |
|---|---|
| View only | nothing |
| Member default (**default for a new member**) | transactions and budgets/allocations: create, edit own, delete own |
| Full access | every data switch + invite + remove |

The old permission keys (`canCreateTransactions`, ...) are not read. They only lived in the old
sync's CloudKit container, which the new sync never opens, and no shipped build had groups.

### 9.3 Open choices

1. Own / everyone's split. A) two switches for edit and delete, as above, 15 data switches
   (**pick**: lets "add and fix my own spending" exist without "delete my partner's").
   B) one switch per kind x action, 9 data switches (simpler screen).
2. A denied action in the app. A) the button shows with a lock; a tap says
   "Ana did not give you access to delete transactions." (**pick**: no hunting for a missing
   button). B) the button is hidden.
3. Enforcement. There is no server, so every phone checks.
   A) (**pick**) three layers:
      - The phone that edits refuses what the member may not do (screens and the data layer).
      - Every phone checks every change that comes in. Each member row lists the device ids of
        that member, and every field clock already ends with the device id, so each phone knows
        who made each field change. A change the maker was not allowed to make is not applied,
        and the owner's phones put the old value back. Data from unknown devices is refused.
      - A member set to View only is also made read-only in the iCloud share or the Drive folder.
        Apple or Google enforce that one, so even a changed app can not write.
   B) only the first layer (about 2 days less). A changed app could change anything; backups and
      Recently deleted are the only safety net.
   Limit of A: a changed app with write access can fake a device id, so only View only is a hard
   guarantee. Backups and Recently deleted stay the safety net.

### 9.4 Ownership rule, updated

- Delete is allowed by permission (own or everyone's), not by "I made it" alone.
- Never before the space's first full pull on this device.
- Always by zone + uuid, never by record name alone.
- Automatic passes (duplicate cleanup, repairs) need the delete-everyone's permission for the
  kind, besides the full pull. A row with no known maker counts as "everyone's".

### 9.5 As built: incoming-change check (layer 2, 2026-12-10)

`Finova/Sources/Core/Groups/GroupChangeGuard.swift`, tests `GroupChangeGuardTests`. Pure code;
the group sync will call it before every merge in a group space. Nothing calls it yet.
- Only fields newer than this phone's copy are judged (a whole CloudKit row comes back each time).
- Maker of a field = the member whose `device_ids` hold the clock's device. Unknown or removed
  phones are refused. A removed member's late offline edits are refused too (known limit).
- New data row: `created_by_uid` must be the maker; it never changes after.
  Delete and bring back need the delete switch; other fields the edit switch.
- Tables with no switch (wallets, and anything new) and the `groups` row: owner only;
  `owner_uid` is fixed.
- Member rows (`group_members`, uuid `v5(groupmember|<group>|<uid>)`): a joiner's first save
  must carry the cloud's proof (`saverCloudId` = CloudKit user record name or Drive file owner)
  matching the row's `cloud_id`, role member and default permissions. A new phone adds itself to
  `device_ids` only with that proof, and may only add. Members may change their own name,
  Transparent Mode and phones; permissions are the owner's; `uid`, `role`, `cloud_id` are fixed.
  Leave = own `is_removed`; removing others needs the remove switch; nobody removes the owner.
- Refused fields: on the owner's phones the caller keeps the local value and sends it again
  (`ownerRestores`).
- Wire fields of the group tables: `groups` (`name`, `currency`, `owner_uid`, `created_at`);
  `group_members` (`uid`, `name`, `role`, `permissions`, `publishes`, `device_ids`, `cloud_id`,
  `is_removed`, `joined_at`).

## 10. Group activity notifications (Arthur, 2026-12-11)

Need: when any member adds, edits or deletes something in a group, the owner and every other
member get a notification ("Ana added Groceries, R$ 50,00 in Casa"). The person who made the
change does not get one.

What the phone knows: every incoming change carries its maker (device id -> member, the same
lookup as layer 2 in 9.3). So the receiving phone can write the text itself. No server.

Rules (all options):
- Only changes that pass `GroupChangeGuard` notify. Refused changes never notify.
- No notification for my own devices' changes, for the first full pull after join, or for
  automatic passes (generated recurring rows, repairs).
- Many changes in one pull = one summary ("Ana made 6 changes in Casa").
- A switch per group in group settings: "Notify me about changes" (default ON). Text never
  shows amounts on the lock screen if the phone hides previews (system setting).
- Group-activity notifications are their own category, apart from the bill reminders of
  [notification lifecycle]; they never cancel or reschedule reminders.
- The old code wrote activity records to the PUBLIC CloudKit database (titles readable outside
  the group). Dropped. Nothing about a group goes to the public database.

iCloud: CloudKit `CKQuerySubscription` does not work in the shared database (members reach the
group there), only `CKDatabaseSubscription`. Its push can not say who did what by itself.

Open choice:
- A) Silent push wakes the app; the app syncs, then shows a local notification with the full
  text. About 1.5 days. Limit: if the member swiped the app away, or iOS throttles silent
  pushes, the notice comes only when the app next opens or refreshes.
- B) A, plus a visible push that a Notification Service Extension (a small helper that runs
  before iOS shows a push, even if the app is closed) rewrites into the full text.
  Limit: an extension can only change a visible push, not drop it, unless Apple grants the
  `com.apple.developer.usernotifications.filtering` entitlement (on request, may say no).
  Without it, B breaks the rules above: refused changes, "Notify me" OFF, my own other devices
  and the first pull after join would still show a notice, and each change is its own push
  (no summary). The extension also has about 30 s and little memory to fetch the change from
  CloudKit, open the database through an app group and run `GroupChangeGuard`. About 3 days
  plus Apple's answer.
- **2026-12-14: B is dropped.** Apple's request form grants filtering only for encrypted messaging,
  earthquake, education and healthcare alerts; Nituva fits none. Arthur chose not to ask. A stays.
- **Pick (revised 2026-12-11): A now; ask Apple for the filtering entitlement in parallel; add B
  only if Apple grants it.** A generic visible push ("Casa has changes") was rejected: it can
  not be turned off per group or skip my own changes either.

Drive groups: Google has no push to phones without a server. Android checks at most every 15
minutes (WorkManager); iPhone when the app opens or iOS runs a background refresh. So Drive
group notices can be late. Android: 15 minutes at best, often hours when the phone is idle
(Doze, App Standby). Same text and rules.

Device tests: G16 B adds a row -> A and C get one notice, B gets none. G17 B adds 6 rows offline,
then syncs -> one summary. G18 A turns the switch off -> no notice. G19 a refused change -> no
notice. G20 B joins a group with 1,500 rows -> no notices.

## 11. Built, iOS iCloud groups (2026-12-12)

Branch `claude/family-groups-505293` on `feature/sync-in-release` ac4072f0. Not pushed. How it is
built: `docs/family-groups-build.md`.
- Sync per space: `DatabaseSyncStore(space:)`; group rows `shared_group_id = <group>`; separate
  state keys and sent marks; tables `FamilyGroups`, `FamilyGroupMembers`; `created_by_uid` travels
  in group spaces only. (02748584)
- iCloud: group zone + zone-wide CKShare; members through the shared database; `GroupGuardedCloud`
  runs `GroupChangeGuard` on every inbound change; `GroupSyncController` runs one session per group
  after the personal pass; invite accept in SceneDelegate; leave/remove/delete; account deletion
  per section 8. (bd133f7e, fc273b2d, 1a549405, 898f24c1)
- Notifications plan A: `GroupActivityNotifier`, per-group switch, summaries. (39e97d2b)
- Active space everywhere: `ActiveSpace` + `LedgerScope`; group writes gated by `GroupWriteGate`
  (GroupRules layer 1); group deletes are tombstones; automatic passes wait for hydration;
  switcher at the top of the Dashboard. (db2c5947, 8ef86b12, 943bcfbb, 4b84ab27)
- Screens: create, group screen, permissions editor, invite, join + progress, leave/delete,
  account-deletion warning; DEBUG `-GroupsDemo` mode with a fake CloudKit for screenshots.
  (8dcff730, ac8891d5, 9142ba4f, 951e2751)
Not yet proven: real iCloud sharing and accept (two-device tests G1-G20); notification tap on a
real banner; one CKSyncEngine per group at scale. Transparent Mode copy is not built (shown
"coming soon"). Group categories: custom categories stay personal in 2.0.
