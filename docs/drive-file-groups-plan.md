# Drive family groups with the small `drive.file` access

Status 2026-12-31: PLAN. Only the test tools are built (`tools/drive-file-test/`). Arthur decided that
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
all". A normal tap REPLACES the selected file: the person must HOLD the first file, then tap the others.
Very fast taps get lost. So: few files, a clear hint before the page opens, and always check the picked ids.

Android emulator (2026-12-31): Google's built-in list (`AuthorizationRequest`, library 21.6.0) did NOT open.
What we saw: no consent page, no file list, and a token with ALL older access of this account, full Drive
included, although `setOptOutIncludingGrantedScopes(true)` was set. Cause NOT proven. Probable: Play services
there is 25.47.30 (November 2025), older than the library. The older full Drive permission of this account may
also play a part. Not tested without it, because removing it also cuts Nituva's sync for that account.
The app must always check `picked_file_ids` and the token's scopes, and needs another way when the list does
not open: the same browser page as on iPhone (being tested).

## Open, for the phone test (1 and 3 are answered for iPhone; Android and point 2 are not tested yet)

1. Is it easy to pick 8 files on a phone? If not, the number of files must go down.
2. Does a pick on an iPhone also count on Android, and the reverse? (Same Google Cloud project, other
   client id.) If not, each person picks once per system.
3. Can a View only member (Drive role reader) pick and read?

## The new shape

- A group folder holds a fixed set of files ("slots"), made by the owner at creation: one per PERSON,
  not per phone. First idea: 8. That is the most people the group can ever have, because a removed
  person's slot keeps their history and is not given to someone else.
- `SlotDriveFolder: DriveAPI` sits under `SealedDriveFolder`. It shows the slots as the numbered files
  that `DriveSyncCloud` knows (`list`, `download`, `create`), so the merge, the guard, the keys and the
  token stay as they are. One slot holds many entries: properties + sealed bytes.
- Who owns a slot: `appProperties.person` = the person's Google permission id. The phone that shares
  the folder sets it (Google returns the id). A joiner without a slot takes the first free one, reads
  it back, and moves to the next one if another person got it.
- Join proof: today it is the owner stamp of each file. All slots belong to the group owner, so the
  proof becomes: slot person == last writer. A slot last written by someone else is not trusted.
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

## Risks to settle while building

- A slot grows with every change and is sent again as a whole. Needs a size limit and a cleanup.
- A member who picks only some files: check the picked ids, ask again.
- `groupFolders()` finds a person's groups on a second phone by a Drive search. Check it with
  `drive.file`; the invite link is the fallback.
- Google settings to change (each needs Arthur's yes): remove `drive` and add `drive.file` on the Data
  Access page, turn on the Picker API if the phone test asks for it, and tell Google in the
  verification thread.
