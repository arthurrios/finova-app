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

Transaction details (and wallet entries) of a group row show "In the group": who added it (avatar
with initials; your own profile picture for you) and when, then the changes, newest first: "Pedro
changed the amount · 13 Dec 2026, 10:12".

Design picked: DERIVED from data every phone already has, nothing stored (`GroupRowHistory`).
- Each field has a clock `<ms>-<counter>-<device>`. One edit stamps all its fields with one clock,
  so fields with the same clock are one change. Device id → member through the member rows (removed
  members too, shown as former members; a phone of no member = "Someone").
- Added = `created_by_uid` and the oldest clock (the `*` clock on the maker's phone; elsewhere every
  field arrives with the making clock).
- App bookkeeping fields (`budget_month_date`, statement links, ...) are never listed.
- Why: no new table, no new cloud data, nothing to keep in step, every phone shows the same thing.
- Known limit: only the LAST change of each field shows (an older change of the same field is
  overwritten by the newer clock), and old values are not shown. The screen says so in one line.
  A full log would need a synced table of change rows (more cloud data, guard rules for it); not
  built.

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

### Change timeline log (2026-12-14)

Each phone keeps its own local `GroupChangeLog` (old -> new values). It is NOT synced: Arthur chose
(2026-12-14) that fast edits may show as one step on other phones, to save traffic. First and last
values are always right.
