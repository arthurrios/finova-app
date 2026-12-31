# Drive family groups with the small `drive.file` access

Status 2026-12-31: PLAN. The phone test passed with limits (below). Only the test tools are built (`tools/drive-file-test/`). Arthur decided that
group sharing must not need Google's restricted-access approval or the paid yearly check (CASA).
Deadline in Google's email: March 30, 2027.

## What is proven

Mac test, 2 real Google accounts, `drive.file` only (2026-12-30): a member picks the owner's FILES
once in Google's page and can then read and write them, also after later changes by the owner, after a
token refresh, and after a new sign-in. A file made after the pick answers 404. Picking the FOLDER
does not open the files in it (2026-12-14). Google names the last writer of a file.

iPhone Simulator test (iOS 27.2, 2026-12-31): Google's page shows only the files we ask for. The member
picked 8 of 8 and read all 8, and our tool had shared the folder with role reader
(View only). A write by that member failed with 403, as it must. There is no "select
all": the person taps each file. Normal taps add files (two taps in less than about a second can lose one). So:
few files, a clear hint before the page opens, and always check the picked ids.

Android emulator (2026-12-31): Google's built-in list (`AuthorizationRequest`, library 21.6.0) did NOT open.
What we saw: no consent page, no file list, and a token with ALL older access of this account, full Drive
included, although `setOptOutIncludingGrantedScopes(true)` was set. Cause NOT proven. Probable: Play services
there is 25.47.30 (November 2025), older than the library. The older full Drive permission of this account may
also play a part. Not tested without it, because removing it also cuts Nituva's sync for that account.
The app must always check `picked_file_ids` and the token's scopes.

Second way on Android, the iPhone's browser page: picked 8 of 8, token with drive.file only, read all 8.
BUT the installed Google Drive APP took over drive.google.com/picker, from Chrome and from a custom tab, and the
sign-in ended with error 400. It passed only after Drive's links were turned off on the emulator
(`pm set-app-links-allowed`), which we can not ask of users. Chrome's Auth Tab (Chrome 137+, androidx.browser
1.9+) may prevent this. The emulator has Chrome 133, so it is NOT tested.

Cross-phone: files picked on Android opened on iPhone with no new pick (404 before, 200 after), and files
picked on iPhone opened on Android. Both used the iPhone's client id. With an Android client id it is not tested.

Current Android software (2026-12-31, new Play Store emulator, Play services 26.49.34, Chrome 159, Nituva's own
Android client id): the BUILT-IN list opened inside the app, picked 8 of 8, token with drive.file only, read all 8.
Files picked only through the iPhone client id opened with the Android client id and no pick, so a pick counts for
the whole Google project. So Android uses the built-in list. The browser way, Auth Tab and "custom URI scheme" are
NOT needed. The oldest Play services that has the list is not known (25.47.30 did not open it): when the answer
has no `picked_file_ids`, ask the person to update Google Play services.

Slot check on the Mac, real Google (2026-12-31, `--slots`): 5 fast writes kept 5 versions, listed oldest first;
member and owner read an old version; every version names its writer; a View only member can list versions; the
member can NOT open the folder (404) but sees the owner of each slot. Two rules came out of it:
- Never find slots by search: the member's search showed 0 of 3 after 15 seconds. Slot ids travel in the invite
  link, are kept on the phone, and are opened by id.
- The proof is the writer of the newest VERSION, not the file's `lastModifyingUser`: that one became the owner
  when the owner changed only the app properties.
Not checked again on real Google after these two changes (the tool is updated for it).

## The new shape

- A group folder holds a fixed set of files ("slots"), made by the owner at creation: one per PERSON,
  not per phone. First idea: 8. That is the most people the group can ever have, because a removed
  person's slot keeps their history and is not given to someone else.
- `SlotDriveFolder: DriveAPI` sits under `SealedDriveFolder`. It shows the slots as the numbered files
  that `DriveSyncCloud` knows (`list`, `download`, `create`), so the merge, the guard, the keys and the
  token stay as they are. One slot holds many entries: properties + sealed bytes.
- Who owns a slot: `appProperties.person` = the person's Google permission id. The phone that shares
  the folder sets it (Google returns the id), once, before the person writes. A joiner without a slot takes the first free one, reads
  it back, and moves to the next one if another person got it.
- Join proof: today it is the owner stamp of each file. All slots belong to the group owner, so the
  proof becomes: slot person == writer of the newest version. A slot last written by someone else is not trusted.
- Two phones of one person write the same slot. Drive has no "write only if unchanged", so a phone
  reads, adds its entries, writes, then checks the file's revisions. A revision it did not include is
  read and added again. Each phone also keeps its own sent entries, and sends them again if missing.
- Key files are entries in the owner's slot. They count only when the owner is the last writer.

## Move of the groups that exist now

- They were made with full Drive. `drive.file` on the same project may not see those files, so the move
  must run BEFORE the app stops asking for full Drive, or the owner's phone rebuilds the slots from
  its own full copy.
- Plan: the owner's updated phone does a full verified pull, takes a backup, writes the slots into a
  NEW folder, and keeps the old folder until every member moved. Nothing is deleted before that.
- Each member opens a new invite link and picks once.
- Old app versions can not read the new shape: they must show "update Nituva" and stop writing.

- BUILT on both phones (2026-12-31), tested with a pretend Drive only: `GroupCloudMove.swift` (iOS) and
  `GroupDriveMove.kt` + `GroupDriveService.moveToSlotFiles` (Android).
  1. The owner taps "Update the group's sharing": backup, a last sync of the older folder, new slot files
     opened to every member (emails come from the older folder's access list), then the `moved_to` note goes
     out through the older folder.
  2. The owner's phone syncs with both places until every active member has `moved_for`. Nothing is deleted.
  3. A member gets one notice, opens the group, taps "Choose the group's files", and is in.
  4. The copy, and rows the owner's phone only carries across, make no alerts.
- Android keeps the older folder's sent marks in `GroupBridgeSent` (iOS has marks per place already).
- Limits: a View only member can not write "moved", so the owner's phone keeps the older folder in step for
  ever in such a group. A member whose login has no whole-Drive access can not read the note in the older
  folder: the owner sends them a new `d2.` invite.
- Until then an older group keeps working for a login that still has full Drive. A login without it
  gets "The group owner must update Nituva" and keeps its data (`oldGroup`), never "deleted".

## State, 2026-12-31

- Built on both phones: 6 slots per group (owner + 5), slot ids in the invite (`d2.` links), the pick
  with "missing files" repeat, scope `drive.file`, one more file when a person replaces another.
- "Not found" takes a group off the phone only when this Google login opened the files before
  (`DriveSlotAccess`). After "access taken back" the person picks again.
- Real Google, iPhone app: making the group (6 files) and the invite work. The first try took 50 s
  (130 calls one after the other); the calls for the 6 files now go at the same time.
- The website's join page accepts `d1.` and `d2.` links since 2026-12-31 (local branch `claude/join-page-d2`, `f30f4e29`, live).
- The apps in this test were built with the search for OLDER groups turned off (one line per app, never
  committed), so real groups stay out of the test. That search is therefore not tested on real Google.
- The move was tested on real Google on 2026-12-31: an older folder group on the iPhone moved in about 15 s, the
  Android member joined with a new `d2.` link and picked the 6 files, rows then went both ways with no copy or
  loss, and the older folder was let go once all active members had moved.
  Not tested on real Google: a member who was in the older group already and follows the `moved_to` note,
  alerts between the two phones, and a second phone of one person.
- Someone who has an older invite but never joined needs a new invite after the move: only members get the files.
- Both apps show a group in the phone's own currency, not in the group's currency (older behaviour, not changed).
- Android, 2026-12-31, real Google: the invite opens, the "Choose the group's files" screen shows (6 files),
  and Google asks only for "the specific Google Drive files you use with this app".
- To do before launch: that Google screen says Nituva has no Privacy Policy and Terms links. Add them in the
  Google settings (needs Arthur's yes).
- Android JOINED on real Google (2026-12-31): 6 files picked, both members show, a pretend transaction went
  into the member's own file (Drive names the member as its last writer; the owner's file did not change).
- The log line "refused groups.… fields [notice_key]" in a first pull is expected: group rows are judged
  before the owner's member row, so the owner's second group change comes from a phone not known yet.
  `needsRepull` reads again and accepts it (same key on both phones, checked).
- Alerts were NOT tested: a debug app without a registered App Check token cannot reach the relay
  ("groupNotice answered 0").
- Debug builds sync only `sync-test…` logins. The Android test build let its GROUP part use the signed-in
  login (Arthur's OK, never committed).
- Changes went BOTH ways on real Google (2026-12-31): the iPhone (owner) got the member and the member's row
  about 12 s after a cold start; its own new row was sent in about 5 s and Android showed it on its next open.
  Same total on both. A member without the right to delete was refused by
  the APP. Google does not check this: every phone checks each change it gets (`GroupChangeGuard`), and that
  check was not tried on real Google with a cheating phone.
- Time to make a group with the parallel calls: about 12 s until everything was sent (was about 50 s).
- For this test the iPhone's debug switch `debug.cloudSync.realAccountUid` was on for the test login only
  (Arthur's OK), and it is off again.
- NOT yet on real Google: finding the groups on a second phone, alerts, edits of the same row on both phones.

## Risks to settle while building

- A slot grows with every change and is sent again as a whole. Since 2026-12-31 each change file is packed
  (DEFLATE, `GroupDrivePacking`) before it is sealed. Old change files are still never joined or removed:
  a very busy group needs that later.
  Measured on 2026-12-31: the owner's file grew from 6.8 KB to 18.6 KB with one new row and one new member.
- A member who picks only some files: check the picked ids, ask again.
- `groupFolders()` finds a person's groups on a second phone by a Drive search. Check it with
  `drive.file`; the invite link is the fallback.
- Google settings to change (each needs Arthur's yes): remove `drive` and add `drive.file` on the Data
  Access page, turn on the Picker API if the phone test asks for it, and tell Google in the
  verification thread.
