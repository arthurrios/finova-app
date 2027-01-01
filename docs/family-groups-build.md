# Family groups: build brief (iOS iCloud first), 2026-12-12

Read `docs/family-groups-plan.md` first (sections 1-3, 9, 10). This file says HOW to build it on
the sync that exists now. Arthur: "relay what we already built for sync; it must work for groups;
reconciliation and invitations must work; keep it separate from the user's personal data."

## Core idea

A group is a sync SPACE. The engine (`SyncSession`, `SyncFieldMerge`, HLC clocks, triggers) is
reused unchanged. Each space has:
- its own local store: `DatabaseSyncStore(db:, account:, place:, space:)`;
- its own cloud: a CloudKit zone. Personal = `FinovaSync-<hash>` in the private DB (as now).
  Group = zone `Group-<groupUuid>` in the OWNER's private DB, shared with a zone-wide `CKShare`;
  members reach it through `sharedCloudDatabase` (same zone ID, ownerName = owner).
- its own state keys (`SyncSpace.stateSuffix`) and its own sent marks (`SyncSent.place` =
  `<place>` for personal, `<place>:group:<id>` for a group).

Local rows: a group row has `shared_group_id = <groupUuid>`. Personal = `shared_group_id IS NULL`
AND `user_id = <account>`. Never mix: the personal store never reads, counts, sends or drops a
row with `shared_group_id` set; a group store touches only rows with its own `shared_group_id`.

## Tables in a group space

Synced in a group: `transactions`, `budgets`, `budget_allocations`, `credit_cards`,
`credit_card_statements`, plus two new group tables:
- `groups` (local `FamilyGroups`): uuid = group id; fields `name`, `currency`, `owner_uid`,
  `created_at`, `is_deleted`. Local-only columns: `shared_group_id` (= uuid), `ck_zone_owner`.
- `group_members` (local `GroupMembers`): uuid = `GroupWire.memberRowUuid(group, uid)`; fields
  `uid`, `name`, `role`, `permissions`, `publishes`, `device_ids`, `cloud_id`, `is_removed`,
  `joined_at`, `is_deleted`. Local-only: `shared_group_id`, `user_id`.
Also synced in a group (Arthur, 2026-12-13): `wallets`, `wallet_entries`, `currency_budgets`,
`currency_budget_allocations`, each with `shared_group_id` and `created_by_uid`. Only the owner
makes, edits or deletes a wallet and corrects its balance; entries follow the transactions switch,
currency budgets the budgets switch. Before release, the wallet record types need `created_by_uid`
in the CloudKit production schema.
Also synced in a group (2026-12-14, item 7.2): `categories`, CUSTOM rows only (see "Custom
categories in a group" below). Never in a group (personal only in 2.0): built-in category rows,
settings. `CreditCardStatements` gets a `shared_group_id` column (migration).
Wire names must match `GroupWire` in `Finova/Sources/Core/Groups/GroupChangeGuard.swift`.

## Rules that must hold (tests for each)

1. Separation: personal store ignores group rows (read, count, dirty, send, drop, restamp, allRows).
   Group store ignores personal rows and other groups' rows.
2. Inbound group row is inserted with `shared_group_id = group`, `user_id = created_by_uid` (else
   the account). A uuid that exists in another space is skipped, never overwritten.
3. Hydration: no delete, generated row or repair in a group before that space's first full pull
   (`firstPullDone` of the group store). `SyncSession` already sends nothing before it.
4. Zone + name, never name alone (CloudKit record names are per zone).
5. `GroupChangeGuard` judges every inbound group change before the merge (a `SyncCloud` wrapper,
   so `SyncSession` is not changed). Refused fields are dropped; on the owner's phones the local
   value is re-marked dirty so it is sent back (`ownerRestores`).
6. `GroupRules` (layer 1) is checked by every group write path and by the screens (lock + reason).
7. View only = read-only CKShare participant (layer 3).
8. Personal data is never copied into a group, except Transparent Mode (a copy, opt-in, OFF).
9. Owning a group is gated by `GroupOwnershipGate.canOwnGroup()` (stub returns true until
   `Entitlements.shared.canOwnGroup` from branch claude/subscriptions-acf4d3 merges).

## Small hooks allowed in shared sync files (list each in the report)

- `DatabaseSyncStore`: a `space` parameter and scope SQL. Default `.personal` keeps today's behavior.
- `CloudKitSyncCloud`: a second init with (database scope, zone ID). `SyncChange` may get an
  optional `savedBy` (CloudKit user record name of the last saver) for the join proof.
- `SyncController`: ONE call at the end of a pass to `GroupSyncController.shared.runAll(...)`, and
  routing of shared-database pushes. Nothing else. The sync session is editing this file.
Everything else goes in new files under `Finova/Sources/Core/Groups/` and `Finova/Sources/Scenes/Groups/`.

## Work rules

- Commit per step: `git commit --no-gpg-sign`, message ends with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. `docs/` needs `git add -f`.
  Never push, merge, stash, reset or switch branches.
- Build `Finova.xcworkspace`, scheme `FinovaTests`. Simulator `1F78EA8C-C768-4954-8804-4A24E9638F3F`
  only; never create or erase simulators. Before xcodebuild wait until `pgrep -x xcodebuild` is
  empty and `xcrun simctl list devices booted` shows nothing booted (other sessions share the Mac);
  shut the simulator down after. Use `-derivedDataPath /private/tmp/claude-501/s/020848872820/scratchpad/dd`.
  Run with `-only-testing:` for the suites you touch plus `FinovaTests/GroupRulesTests` and
  `FinovaTests/GroupChangeGuardTests`. Do not run AuthenticationTests.
- In zsh, quote refs like `"${B}:path"` (a bare `$B:path` is a zsh modifier).
- Never print or commit GoogleService-Info.plist, google-services.json, keystores, local.properties.
- No new CloudKit FIELD on an existing record type (groups use the same `SyncRow` type).
</content>
</invoke>

## Custom categories in a group (item 7.2, 2026-12-14)

Bug seen on two phones: member B used a custom category in a group transaction; owner A saw
"unknown". The category row was personal only, so A never got it.

Design:
- `Categories` has `shared_group_id` + `created_by_uid` (migration in `migrateCategoriesTable`).
  The unique index is now `(IFNULL(user_id,''), key, IFNULL(shared_group_id,''))`
  (`idx_categories_user_space_key`, the old `idx_categories_user_key` is dropped): B's personal row
  and the group copy of the same key live side by side.
- A group row of a category keeps the KEY (rows point at it) and has its own uuid. A group only has
  custom categories; built-ins are on every phone and are never sent in a group.
- `categories` is in `SyncSpace.groupTables`. The personal store's scope now adds
  `shared_group_id IS NULL` for categories (it has the column), so a group copy is never sent,
  read or dropped by the personal store, and the reverse.
- `CategoryCatalog` reads the ACTIVE space: personal = this user's rows with no group; a group =
  this user's built-ins (their own look of the defaults) + the group's custom rows. Names, icons and
  colours of a key the space has no row for come from any copy on the phone (`lookEntry`), read
  only. So a group row never shows "unknown" while a copy is on the phone.
- Pickers in a group offer the group's categories, not the member's personal ones. A category made
  while a group is on screen is a group row (`created_by_uid` = me). Personal writes find their row
  by key AND `shared_group_id IS NULL`; group writes by uuid inside the group.
- Rules: categories follow the TRANSACTIONS switches (`GroupWire.kind`): add = create, rename/hide =
  edit own/all, delete = delete own/all. Checked by `CategoryCatalog` (`CategoryError.groupDenied`,
  screens show the lock alert) and by `GroupChangeGuard` on every phone (owner restores).
  So: Member default may add categories and rename/delete only their own; Full access (edit all)
  may rename another member's; View only may do nothing. Tests in `GroupCategoriesTests`.
- `GroupCategoryCopies.ensure`: group rows that point at a member's PERSONAL custom key (rows from
  before this fix, Transparent Mode, Start from my personal data) get a group copy, made by the
  member who has that personal row. Copy uuid = v5("groupcategory|group|key"), so two phones of one
  member make one copy. Runs in `GroupSyncController.run` only after the group's first full pull,
  never over an existing group row (live or deleted), only with the create switch. Personal rows
  are only read. `GroupPersonalCopy` calls it too (Summary.categories).
- Reorder in a group changes only built-ins (personal); the group's own rows keep the order they
  were made in. Deleting a group category leaves the maker's personal tag link and translations.
- Leaving or losing a group removes its category rows with the rest (`removeGroupLocally`).
- Android: not done. Android's Categories table needs the same two columns and index before Android
  groups.

## Who added and change history (item 5, 2026-12-14)

Transaction details (and wallet entries) of a group row show "In the group" as a vertical timeline,
folded behind "Show changes (n)": who added it (avatar with initials; your own profile picture for
you), when, and the first amount; then each change from oldest to newest.

Two sources (2026-12-14):
1. **Local log `GroupChangeLog`** (transactions only), with old -> new values. Each phone writes it:
   an SQLite trigger for edits made on that phone, and the before/after of each group sync run for
   the other members' edits. Yes/no flags count NULL as 0. When a row has log lines, they are the
   timeline.
2. **Clock view `GroupRowHistory`** (fallback: no log lines, or a wallet entry). Each field has a clock
   `<ms>-<counter>-<device>`; fields with one clock are one change; device id -> member through the
   member rows. Only the LAST change of each field, no values (the screen says so in one line).
   Yes/no flags that are "no" today are left out (old edit forms wrote 0 over NULL on every save).

App bookkeeping fields (`budget_month_date`, statement links, ...) are never listed.

**The log is NOT synced** (Arthur, 2026-12-14: saves traffic). So phones can differ:
- A phone that syncs after two fast edits gets one step (first old value -> last new value).
- A phone that joins the group later, or that first pulled the row after it was edited, has no
  log lines for those edits: it shows the clock view, and its "Added" amount is today's amount,
  not the first one.
- Only changes made after this build are in any log.

## Member photos (2026-12-31)

- Each `group_members` row has a text field `photo`: a base64 JPEG, 192 px square, quality 0.7, no
  metadata, at most 96 KB of text (larger is not sent and not read). It is part of the encrypted row
  like every other field, so it lives only in the group's own iCloud zone or Drive file. Nothing new
  in the CloudKit schema, nothing kept on Nituva's servers.
- Only the member (or the owner) may change it; the guards refuse anyone else. Leaving or being
  removed clears it.
- A View only member can not write to the group (read-only in iCloud, a reader in Google Drive), and that
  stays so. Their phone sends the photo to the owner's phones the way it sends its push address: sealed
  with the notice key, as quiet pushes through the notice relay (`kind: "address"`, no server change),
  which can not read it and keeps nothing. The owner's phone writes it on the member's row
  (`GroupPhotoRelay`, both apps). The relay takes one box size, so the photo is smaller (at most 112 px,
  2,880 bytes) in up to 4 signed parts, field `p` of the box. Only a key already in the member's row
  counts, only for their own photo, and only while they are View only. Quiet pushes can be lost: it is
  tried hourly (6 times), then daily, until the photo is on the row; each try starts at another part and
  the owner's phone keeps what came. An owner's phone on an older build ignores the parts.
- Each phone remembers what it sent in `group_photo:<groupId>:<account>` (`<mark>|<seconds>`). A photo
  already in the row is kept the first time; one erased by an old app is sent again after 24 h.
- Builds without the column keep the field in `SyncExtraFields`; the upgrade adopts it and pulls the
  group again (Android: Room version 15, `Migration14To15`).
- A new column is empty on every old row. `SyncFieldClocks.lateFields` says that an empty photo with no
  clock means "never heard of it", so the cloud's photo is taken. Otherwise the rule that keeps local
  values from before sync would erase the other person's photo (`GroupPhotosAfterUpdateTests`).
- List rows: photo (or initials) and day, no name (the list is one month; lists that can cross months
  show the full date). The name is in the details, the history, and what VoiceOver and TalkBack say. The
  date is never cut, and the foreign amount shows whole or not at all (`GroupRowLine`). A row with no
  known maker, and a card statement, look as before.
- On iPhone the photo is written before a pass pulls and sends, and group and member rows are sent first.
  A slow pass, or one that fails on another row, would otherwise hold the photo back.
- The change history with photos is also on allocation details and the edit card form. Month budgets
  have none.

## Guard fix: a new row and another member's edit in one pull (2026-12-14)

- Bug (old, since ac2d4e49): CloudKit keeps one merged record per row. A phone that was offline, or a
  phone that joins later, can get A's new row and B's later edit in one pull. The guard judged B's
  field as "a new row made by the wrong person" and refused it. The row then missed a needed field
  and the phone skipped the whole row. Found while seeding the demo.
- Fix: on a new row, a field signed by someone other than the maker is judged as that person's edit
  of the maker's row, if the maker field is signed by the maker's own phone. If the maker field is
  refused, the whole row is refused (as before).
- Tests: GroupChangeGuardTests (3 merged-row tests), GroupCategoriesTests
  `testAPhoneThatPullsANewRowAndAnotherMembersEditAtOnceKeepsBoth` (3 phones). They fail on the old guard.
- Limit still open: if B was NOT allowed to edit and changed a needed field (amount), the late phone
  still cannot keep the row: the cloud has only B's value. The owner's phone puts the allowed value
  back, so the late phone should get the row on its next pull after that (not tested yet).

## CloudKit production schema (items 5 and 7.2)

No new CloudKit field and no new record type. Category rows travel inside the encrypted `payload`
of the existing `SyncRow` record type, like every other synced table; `created_by_uid` is a key in
that JSON, not a CloudKit field. Nothing to deploy for these two items.

The local `GroupChangeLog` (item 5) is a local SQLite table only: nothing to deploy either.

## Delete notes for the delete brake (2026-12-14, Arthur chose A)

A big delete made on purpose (DeleteAct.run around repository deletes) writes a synced `delete_acts`
row per space when 10+ rows go: maker device + clock range of the act. A receiving device lets a
delete through when a note covers its `_deleted` clock (same device, inside the range). Deletes no
note covers still stop and ask (SyncDeleteBrake). No new CloudKit field: the note rides in the SyncRow
payload like every row.

**Android: ported 2026-12-14.** Same notes table, counting triggers (one count: one database per
account, no groups), DeleteAct.run around FinanceRepository/AllocationRepository/WalletService
deletes, and the same brake (series units, raw >50% rule, cover check). JVM tests only: the Room
triggers and DeleteAct.run are not tested on a device yet. An act counts any local delete made
while it is open, also one from another screen at the same moment (rare, accepted).
**Device check 2026-12-14:** iPhone deleted a whole repeating series in Casa; the iPad applied it with no stop (delete note covered it). Edit-started sync also reached the iPad after the app was closed at once.

## What each person sees (2027-01-01, iCloud groups)

- `group_members.access`: what the owner chose for a person (`FamilyAccess`, JSON). Missing: today's switches count.
- `group_members.place`: where that person's phone syncs the group (`FamilyPlace`: zone and share link).
- `groups.part_view`: only in a person's part. The amounts the owner's phone worked out (`FamilyPartView`).
- `groups.family_visibility`: single expenses shown to or hidden from a person, by transaction id.
- A limited person has their own zone, `GroupPart-<groupId>-<tag>`. Only the owner's phone fills it and
  carries that person's changes to `Group-<id>` (`FamilyPartService`). Hidden rows are removed as records.
- Screens: the owner edits a draft (`GroupFamilyStore`), saved with Save. A limited person's dashboard,
  allocation details, tabs and balance alert read `FamilySpace`, never sums of the local rows.
- Alerts (`FamilyAlerts`): the owner picks them per person (`access.alertNames`; missing: the usual ones), only
  the kinds that fit what the person sees. Their own phone makes them from their part; no push is sent to them.
- No wallets or group budgets for a limited person yet.
- People who came in through Google Drive have their part there (`FamilyDriveParts`, both apps; format in
  docs/sync-wire-format.md). On iPhone only the owner's side, for an iCloud group also kept in Drive: an iPhone can
  not join a group through Drive yet. `FamilyPartService` leaves these people alone.
- When access changes, the old zone of that person stays one day (`FamilyPartService.partStays`). Their phone
  follows the group to its new zone, takes what was not sent with it, and keeps the group on the phone until
  iCloud answers. A group that was lost is looked for during 14 days. Save waits until everything is sent
  (at most 60 s).

## An adult with their own money (2027-01-01, iCloud groups)

- Preset "Independent": stored as `teen` with `hasOwnMoney`, so an older build still hides the same things.
- Their own money stays in Personal. It crosses only by a transfer (`FamilyMoney`): two rows with the same
  `transactions.family_transfer`, one in the group and one in Personal. The group's row counts; the other follows.
  Each phone writes only its own Personal, so money from the group waits for the person's yes.
- Only the owner and a Partner who sees everything take money out. Others ask (`group_members.family_notes`).
- `group_members.family_share`: what the adult shows the owner (nothing, totals, everything). It stays in that
  person's zone: the owner's phone reads it from its mirror and never copies it to `Group-<id>`, where the
  Partners would read it. Never in the group's balance.
- Shared card (`access.cards`): the person gets the card without its limit, and the dates of its statements. They see
  their own purchases and installments (`FamilyCardViewController`), never the bill.
- Needs the same currency on both sides. Android: built for version 33.

## A person who comes back (2027-01-01)

There is one member row per person for the life of a group, so a person who left or was removed returns to the
same row. Nothing new is synced, and the guard did not change: a removed person's own "not removed" is refused.

- Only the owner's phone writes `is_removed` = false, and nothing else on the row: role, limits and name stay.
- It notes, for itself only, that a removed person is really out of the iCloud share or the Drive folder:
  `SyncState` key `group_member_out@<icloud|drive>:<groupId>:<cloudId>`. In again after that note = invited again.
  In without the note = not out yet: taken out, and noted.
- The returning phone adds its device id and sends `joined_at` again with a new clock and the same value. The
  others refuse it; for the owner's phone it is the sign to look. Until then the join screen says the group opens
  by itself.
- While a person is out, other phones refuse the rows they made. So when someone removed is a member again, a
  phone reads the whole group once more. Until that is saved it keeps the note `group_repull:<groupId>:<account>`
  (`SyncState`, set before the first read is saved): the app makes no months of a repeat in that time, and a run
  that was cut off starts over.
- The first download of a group takes what was right when it was made. A field of a data row that today's rules
  refuse is accepted from a former member's device with a clock up to the clock of `is_removed`, and from an active
  member's device with a clock up to the owner's last change of their `permissions` (not `access`: the guard does not judge by it). An active member's
  edit of a row whose maker is out follows today's rules, as if nobody had left. A new row's `created_by_uid` must
  still name who made it. Without that a phone that joins later missed rows and deletes, the app made those months
  again, and its copy replaced later edits for everyone. In a later read from the start this counts only for rows
  the phone does not have, and for active members only the part about today's rules.
- The group opens by itself only from the plain dashboard (no sheet, form or keyboard): a half typed personal
  entry must never be saved in the group.
- Android tries a re-read that did not finish again by itself after 5 minutes, then later each time.
- Known limit: a person who returns with another Apple or Google account stays out.
- Who leaves gives up every place of the group they can open, a limited person's part too.

Code: `GroupMemberOut` (both apps).
