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
Never in a group (personal only in 2.0): categories,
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
7. View only stays a read-write CKShare participant (2026-12-14): read-only broke the save and would stop the member writing their own member row. The guard and the write gate enforce it.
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
