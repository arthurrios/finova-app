# Family groups on Google Drive: as built (iOS, 2026-12-14)

Branch `claude/drive-groups-1a0042` (from `claude/family-groups-505293` f3b7ef33). Not pushed.
Only the transport differs from iCloud groups (`docs/family-groups-build.md`): `GroupGuardedCloud`,
`GroupChangeGuard`, `GroupRules`, `GroupWriteGate`, `ActiveSpace`, notices and `GroupChangeLog`
are reused unchanged.

## Pieces

- `GroupZoneTarget` (GroupLocalStore.swift): a Drive group is `zoneOwner = drive|<folderId>|<owner>`
  (owner = folder owner's Google permission id, or `CKCurrentUserDefaultName` for my own folder).
  `isDrive`, `place`, `driveFolderId`, `cloudOwner`. Hydration reads the store of the target's place.
- `DriveGroupCloud` (+ `DriveGroupBackend`, `DriveGroupRESTBackend`, `SealedDriveFolder`): the
  personal `DriveSyncCloud` in a normal folder (scope `drive.file`), space `group-<id>`, every
  change file sealed with the group key. Folder gone for this account (404, trashed) →
  `zoneWasDeleted` → the controller removes the group from this phone only (backup first). A
  network error is never "gone".
- Join proof: `DriveFile.owners[].permissionId` becomes `SyncChange.savedBy` (hook in
  DriveSyncCloud.swift); personal sync ignores it.
- `GroupDriveKeys.swift`: `GroupKeyChain` (epochs), AES-GCM seal bound to group + epoch, key files
  (`next` for old members, `history` for late joiners; only the folder owner's count), keychain store
  (iCloud Keychain synced), invite link `https://nituva.com/join#d1.<payload>` / `nituva://join#…`,
  relay join secret `HMAC(key, "wake-join")`.
- `GroupDriveService`: create, invite (e-mail → writer + link), join (Google must show the folder,
  owner must match the link; full pull before the member row), View only → reader, removed →
  permission gone + new key + relay remove/rotate, leave, delete (trash), account delete.
  `GroupCloudKitService` sends Drive targets here, so screens keep one entry point.
- `GroupSyncController`: makes a `DriveGroupCloud` for Drive targets, never removes a Drive target
  because iCloud did not list it, adopts listed Drive folders whose key is on the phone (second
  phone of a person), calls the relay after a Drive send.
- `GroupWakeRelay`: callable functions over HTTPS with the Firebase ID token, fire-and-forget.
  AppDelegate routes `group-wake` / `account-wake` pushes to `SyncController.handleRelayWake`.
  SyncController calls `accountChanged` after a personal Drive send and registers this phone.
- Screens: create has "Where the group lives" (iCloud / Google Drive); a Drive group's Invite asks
  for the Google e-mail, then the share sheet sends the link. SceneDelegate opens Drive invites.
- Functions (`functions/relay.js`, `relayStore.js`, `index.js`), Firestore rules closed. Not deployed.

## Shared files touched (small hooks)

DriveSyncCloud.swift (owners + savedBy), DriveRESTClient.swift (folder location, `drive.file`
scope, `send` internal), SyncController.swift (relay wake, accountChanged, register), AppDelegate,
SceneDelegate, Info.plist (`nituva` URL scheme), Localizable (8 keys, en + pt-BR).

## Not done / limits

- The Google Picker step on join is NOT built. With `drive.file`, a member's app sees the shared
  folder only after the member picks it once. Until then join fails with "can not open the folder".
- The 2-account Drive test (does one pick give access to files other members add later?) is not run.
- Universal link: needs `applinks:nituva.com` + an apple-app-site-association file and a /join page
  on the site (deploy = Arthur's yes). The `nituva://` scheme works now.
- A changed app with writer access can still fake device ids in change files (same limit as iCloud).
- Relay not deployed; Blaze budget alert not confirmed.
