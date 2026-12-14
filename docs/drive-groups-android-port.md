# Drive family groups: Android port plan (2026-12-14)

Status: PLAN. Nothing is built on Android. iOS is built on branch `claude/drive-groups-1a0042`
(how it works: `docs/drive-groups-build.md`). Android must behave the same, so an iPhone and an
Android phone can share one Drive group (device test G14).

Android today (checked in `android/`): Drive sync for one account (`domain/sync/DriveSyncCloud.kt`,
`data/sync/DriveRestClient.kt`, `SyncSession.kt`, `SyncFieldMerge.kt`, `HybridLogicalClock.kt`),
Room store `RoomSyncStore.kt`, WorkManager `SyncWorker.kt`. No groups at all: no group tables, no
`shared_group_id` scoping in the sync store, no `GroupChangeGuard`, no FCM.

## What must match iOS byte for byte (wire)

- Folder: a normal Drive folder, `appProperties {nituvaGroup: "1", groupId}`, scope `drive.file`.
- Files: the same as personal Drive sync, space `group-<groupId>`, kinds `changes` and `key`.
- Sealed body: `NVG1` + epoch (4 bytes, big end first) + AES-GCM `nonce|text|tag` (12-byte nonce,
  16-byte tag; `javax.crypto` `AES/GCM/NoPadding`). Authenticated data:
  `nituva-group|<groupId>|<epoch>|<purpose>`, purpose `changes`, `next-key` or `history`.
- Key file JSON `{e, next, history}` (base64). Only files whose Drive owner is the folder owner count.
- Join secret `HMAC-SHA256(key, "wake-join")` hex; join hash `SHA-256(secret)` hex.
  Test vector: key = 32 bytes of 7 → `5a99f17641e4c696d6f1ea626afefddf93ec352ffb2fd574f741980ae939f634`.
- Invite link `https://nituva.com/join#d1.<base64url JSON {g,f,o,e,k,n,on}>`, also `nituva://join#…`.
- `savedBy` of a change = the Drive owner `permissionId` of its file. `cloud_id` of a member row =
  the member's `about.user.permissionId`.
- Group rows, member rows, permissions JSON, field clocks: same as iCloud groups (`GroupWire`).

Add a shared fixture: one sealed change file + one key file made on iOS, checked into
`sync-fixtures/`, opened by an Android unit test (and the reverse). That proves the wire.

## Work, in order

| # | Work | Size |
|---|---|---|
| 1 | Room: `shared_group_id` + `created_by_uid` on synced tables, `FamilyGroups` and `FamilyGroupMembers` tables, categories unique index per space (iOS `migrateCategoriesTable`) | 2 days |
| 2 | Sync store per space (`RoomSyncStore(space)`), separate state keys and sent marks, group rows never read by the personal store and the reverse; hydration flag per space | 2 days |
| 3 | Port pure code with its tests: `GroupPermissions`, `GroupRules`, `GroupChangeGuard`, `GroupGuardedCloud`, `GroupActivityNotifier` text rules, `GroupChangeLog` | 3 days |
| 4 | Drive transport: `DriveGroupCloud` (folder check → gone; key files; sealed folder wrapper), `DriveRestClient` folder mode with `owners(permissionId)`, folder/permission calls | 2 days |
| 5 | `GroupDriveService`: create, invite (e-mail → writer), join (owner check, full pull first, member row), View only = reader, remove → key change, leave, delete (trash), account delete | 2 days |
| 6 | Picker: Android has a native Drive Picker flow for `drive.file`; the member picks the group folder once on join | 1 day + 2-account test |
| 7 | FCM: add `firebase-messaging`, a `FirebaseMessagingService` that starts an expedited WorkManager group pull on `group-wake` / `account-wake`; register on login and token refresh (`registerAccountDevice`, `registerGroupDevice`); call `groupChanged` / `accountChanged` after a send | 1.5 days |
| 8 | UI: space switcher, create (place = Drive only on Android), group screen, permissions, invite share sheet, join screen, leave/delete, notices | 4 days |
| 9 | Device tests G1–G20 between Android and iPhone in one Drive group (G14) | 2 days + devices |

About 3.5 weeks. Steps 1–3 can start now; 4–7 need the 2-account Picker test first.

## Open before Android starts

1. The 2-account Drive test (plan section 1): does picking the folder once give access to files
   other members add LATER? If not, Drive groups need another design. Not yet run.
2. Android test accounts: never use emulator `Finova_Play_API_36` (Arthur's real Google account).
