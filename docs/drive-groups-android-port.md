# Drive family groups: Android port plan (2026-12-14, alerts added 2026-12-17)

**2026-12-17 Arthur: Android groups AND their alerts must work for release ("Yes, plan all").** This
reverses the 2026-12-15 call "Family iPhone-only in 2.0, Drive groups hidden, Android 2.0 Plus only".
Android can only be in a **Drive** group (iCloud is Apple only), so Drive groups must also be shown
again on iOS for mixed iPhone + Android families. An iCloud group can never hold an Android phone.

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
| 7 | FCM + sealed alerts: see "Alerts" below (7a–7f). Replaces the old wake-only step | 5.25 days |
| 8 | UI: space switcher, create (place = Drive only on Android), group screen, permissions, invite share sheet, join screen, leave/delete, notices | 4 days |
| 8b | iOS: Drive groups on for everyone. Flip `driveGroupsEnabled` (`GroupViewModels.swift:65`, false today), update `DriveGroupsSwitchTests`, run the iOS Drive device tests with a REAL Drive (only a fake Drive so far) | 1 day + devices |
| 9 | Device tests G1–G20 between Android and iPhone in one Drive group (G14) | 2 days + devices |

About 4.5 weeks of work (2026-12-14 sizes; step 7 now 5.25 days; step 8b added for iOS); device waits come on top. Steps 1–3 and 7b can start now; 4–6 need the 2-account Picker test first.

## Alerts (added 2026-12-17)

iOS now sends end-to-end sealed alerts for EVERY group run, Drive groups included
(`GroupSyncController.sendNotices`, no `isDrive` guard; called after each run at about line 520).
So an iPhone in a Drive group already sends to every member's push address, Android ones included,
once Android writes its address in the group. Checked 2026-12-17:

- Server: ready, no change. `functions/notice.js` `groupNotice` takes plain FCM addresses
  (`checkTokens`, line ~84) and already sends an Android part: high priority, data only,
  `{type: "group-notice", nb: <box>}` (line ~122); `{type: "group-address", nb}` for addresses (~143).
- Android today: Firebase BOM + `google-services` plugin present (`android/app/build.gradle.kts`
  134–136, `gradle/libs.versions.toml`); `POST_NOTIFICATIONS` in the manifest; NO `firebase-messaging`,
  no messaging service, no group code on any branch (0 files on `claude/group-add-alert`,
  `claude/drive-groups-testers`, `claude/drive-groups-1a0042`).

Wire to match byte for byte (all in `Finova/Sources/Core/Groups/`):

- Notice key: `FamilyGroups.notice_key`, 32 random bytes base64, made by the owner's phone, owner-only
  field (`GroupNoticeData.ensureNoticeKey`). Key change when a member leaves (`rotateIfMemberLeft`).
- Box (`GroupNoticeBox`): box key = HKDF-SHA256(notice key, info `nituva-notice-v1`, 32 bytes, no salt).
  Plain = 2-byte length (big end first) + JSON + zero fill to 1,536 bytes. AES-256-GCM, base64 of
  `nonce(12)|text|tag(16)` = 2,088 characters. Too long: drop `r`, then `d`, then cut `b` (`fitted`).
- Content JSON `{v, g, id, b, d, r, a}` (`GroupNoticeContent`). Shown: no `d` → body `b`;
  with `d` → title `b`, body = `d` joined by new lines. `a` set = an address box, not an alert.
- Relay proof: join secret = HMAC-SHA256(notice key, "wake-join") hex (`joinSecret`).
- Addresses: `FamilyGroupMembers.push_tokens` = JSON `{sync device id: FCM address}`, each member
  writes their own row (`GroupNoticeData.setMyToken`). View only members can not write: they send
  a signed address box to the owner (`GroupNoticeAddress {u,d,t,k,ts,s}`).
- Device keys (`GroupDeviceKeys`): P-256 per group + login, never leaves the phone; public key =
  raw 64 bytes base64 in `FamilyGroupMembers.device_keys`. Signed text:
  `nituva-address-v1|<groupId>|<u>|<d>|<t>|<time>`, ECDSA P-256 with SHA-256.
  ENCODINGS (CryptoKit `rawRepresentation`, `GroupDeviceKeys.swift:103`, `:111-113`): signature = 64
  bytes `r||s`; public key = 64 bytes `x||y` (no 0x04 prefix). Android Keystore gives a DER signature
  and an X.509 key (91 bytes): convert DER ↔ raw `r||s` (each 32 bytes, left-padded) and X.509 ↔ raw
  `x||y` both ways, or every signature fails on the other phone. Time window: at most 24 h old
  (`maxAge`, `:86`) and at most 10 min in the future (`:116`). New phone with no key in the row: owner confirms a
  16-digit code (`GroupNoticeData.confirmAddress`).
- Text: in the MAKER's language, one notice per maker, series collapse into one, membership lines
  (`GroupActivityNotifier.notices`, `GroupNoticeOutgoing`). Title is the app name "Nituva".

Work:

| # | Work | Size |
|---|---|---|
| 7a | Add `firebase-messaging`; `NituvaMessagingService` (manifest, `exported=false`); save the FCM address; on `onNewToken` write it to every group (`setMyToken`) and resend addresses | 0.5 day |
| 7b | Port `GroupNoticeBox` (javax.crypto AES/GCM, HKDF by hand with `Mac("HmacSHA256")`), `GroupNoticeContent`, join secret. Fixture tests in `sync-fixtures/`: a box sealed on iOS opens on Android, and the reverse; an address signed on iOS verifies on Android, and the reverse | 1 day |
| 7c | Receive: `onMessageReceived` for `group-notice` → open with the keys of the groups this login holds → post on channel "Family group" with the real text; on any failure post the generic text `groups.push.alert.body` (same as iOS). Then start an expedited group pull. Skip a notice whose `id` the app already showed (`r` rows) | 1 day |
| 7d | Send: port `GroupNoticeOutgoing` + `GroupActivityNotifier` text rules (en + pt-BR strings), call `groupNotice` after each group run that sent rows, one call per run (iOS test `testTheFifthChangeSendsOneAlertNotFive`) | 1 day |
| 7e | Addresses for View only members: device key in Android Keystore (P-256, not exportable), raw ↔ DER/X.509 conversion (see "Device keys"), signed address box, owner side accept + 16-digit code screen | 1.5 days |
| 7f | Android 13+: ask for the notification permission when the person joins or makes a group, not on first launch | 0.25 day |

How to test alerts on the emulator (after 7a–7c), with no second phone: a unit test seals a box with
a test key; an instrumented test hands that data to the service and checks the shown text. Real end
to end needs step 9 (an iPhone and an Android phone in one Drive group).

## Open before Android starts

1. The 2-account Drive test (plan section 1): does picking the folder once give access to files
   other members add LATER? If not, Drive groups need another design. Not yet run.
2. Android test accounts: never use emulator `Finova_Play_API_36` (Arthur's real Google account).
   Since 2026-12-14 `Pixel_9_Pro_API_36` also has a real account: ask Arthur before launching Nituva.
3. (2026-12-17) Drive groups on iOS are hidden for 2.0 and were tested only with a fake Drive
   (`docs/drive-groups-build.md` line 46). They must pass the iOS-only device tests before the
   Android work can be tested against them.
4. (2026-12-17) Google verification of the Drive scope is still pending: new users see Google's
   "unverified app" warning on both phones until it passes.
5. (2026-12-17) Release order: steps 1–3 and 7b can start now (no Drive or device needed); 4–6 wait
   for open item 1.
