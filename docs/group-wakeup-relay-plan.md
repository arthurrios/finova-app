# Group wake-up relay: plan (2026-12-14)

Goal: a change in a Google Drive group reaches the other members' phones in seconds, on Android
and iPhone, like an iCloud group. Arthur asked for parity between iOS and Android.

Status: PLAN ONLY. Nothing is built. Drive groups themselves are not built yet either
(plan `docs/family-groups-plan.md` section 4: iCloud groups first, Drive groups after a
two-account test).

## 1. Why we need it

- iCloud groups: CloudKit sends a silent push to the members when the zone changes. No server of ours.
- Drive groups: Google Drive cannot push to a phone. Its change notices (`changes.watch`) only
  call a web address (HTTPS) that we own. Without a server, phones must poll: Android WorkManager
  every 15 minutes at best, often hours in Doze; iPhone only when the app opens or iOS gives it
  background time.
- Apple's notification-filtering permission is not an option (Arthur stopped it 2026-12-14).

## 2. What exists today (checked in the repo)

- Firebase project `mybudget-9ac94`. `firebase.json` has a `functions` codebase (Node 22,
  `firebase-functions` 4.5, `firebase-admin` 11.11).
- `functions/index.js`: `notifyNewVersion` (Firestore trigger) and `sendVersionNotification`
  (HTTPS) push to the FCM topic `app_updates`. So the project already sends FCM pushes.
- `firestore.rules`: only `app_config` (read) and `notification_logs` (closed).
- iOS: `Firebase/Messaging` pod is in, used by `AppDelegate` for update pushes.
- Android: Firebase Auth and Remote Config only. **No FCM yet** (`firebase-messaging` must be added).
- Login is Firebase Auth on both apps: the server already knows each user's uid and email.
- NOT checked: which Firebase plan the project uses, and whether the functions are deployed.
  Cloud Functions need the Blaze (pay as you go) plan. Blaze keeps a free monthly amount; a
  wake-up relay should stay inside it (about 2 million calls a month free). Arthur checks
  console → Usage and billing.

## 3. How it works

1. Each phone gets its FCM push address (token) and registers it: callable function
   `registerGroupDevice(groupId, token, platform)`.
2. A phone pushes a change to the group's Drive folder, then calls `groupChanged(groupId)`.
3. The function checks:
   - the caller is signed in (Firebase Auth, callable functions do this),
   - the caller is a member of that group (see 4),
   - a rate limit: at most one wake-up per group per 30 seconds; later calls in that window are merged.
4. The function sends a **data-only, high-priority** FCM message to every other member device of
   the group. Body: `{ "type": "group-wake", "g": "<group id>" }`. Nothing else.
5. The phone wakes, pulls the group from Drive, runs `GroupChangeGuard`, and shows the local
   notice with the full text, exactly as iCloud groups do now (`GroupActivityNotifier`). All the
   rules stay: no notice for my own change, "Notify me" off, refused changes, summaries.

iPhone-only iCloud groups do NOT use the relay: CloudKit already pushes. The relay is only for
Drive groups (that is where Android members are).

## 4. What the server stores (privacy)

Firestore collection `groupDevices/{groupId}/devices/{tokenHash}`:
- `uid` (Firebase user id, already known to the server), `token` (FCM push address),
  `platform`, `updatedAt`.
- `groupId` is the group's random UUID. No group name, no member names, no amounts, no titles.

Membership check: the server trusts only what the group itself says. The owner's phone writes
`groupMembers/{groupId}` = list of member uids when members change (only uids, no names).
Rule: only the group's owner uid may write it; the function reads it with the admin SDK.
Closed to clients otherwise (`allow read, write: if false` except the owner write).

What the server learns that it does not know today: which uids share a group, and when a group
changes (not what). No logs are kept: the function does not write `notification_logs` for groups.

Deletes:
- Leave or removed: the phone (or the owner's phone) deletes its device docs; the owner removes the uid.
- Group deleted: the owner's phone deletes `groupMembers/{groupId}` and its devices.
- Account delete: a function on Auth user delete removes all docs with that uid.
- FCM says a token is dead: the function deletes that doc.

Privacy text (website and policy) to add:
> For group notices, our server keeps a push address for each phone and which groups it is in,
> so it can wake the other members' phones. It never receives your transactions, amounts,
> categories or names.

The headline stays true: "Your financial data stays on your phone and in your own iCloud or
Google Drive. It never goes to our servers."

## 5. Limits (honest)

- Android: high-priority data messages usually arrive in seconds; Android may lower the
  priority if the app often wakes and shows nothing. We always do something visible or useful.
- iPhone in a Drive group: FCM goes through APNs as a silent push. iOS limits silent pushes and
  does not deliver them after the user swipes the app away. Same limit as iCloud groups today.
  Option for later: the function sends a generic visible notice ("Casa has changes") to iPhones
  only when the app was swiped away; we can not know that from the server, so not planned now.
- The server knows when a group is active (metadata).
- Costs money only past the free amount; a spam guard (rate limit + membership) keeps calls low.

## 6. Work, in order

1. Arthur: confirm the Blaze plan (or turn it on) for `mybudget-9ac94`.
2. Functions: `registerGroupDevice`, `groupChanged`, `setGroupMembers` (or a rules-guarded write),
   Auth-delete cleanup; rate limit; Firestore rules; emulator tests for "not a member is refused"
   and "rate limit merges calls".
3. Android: add `firebase-messaging`, a `FirebaseMessagingService` that starts the group pull
   (expedited WorkManager job), token register on login and on token refresh.
4. iOS: reuse the Messaging pod; handle `group-wake` in `didReceiveRemoteNotification` → group pull.
5. Group code: owner phone keeps `groupMembers` in step; every phone calls `groupChanged` after a
   successful push to a Drive group.
6. Privacy policy + website line (section 4).
7. Two-phone test: Android + iPhone in one Drive group; time from change to notice; app in
   background; app swiped away.

This all waits for Drive groups (step 0). Building the relay first gives nothing to wake.

## 7. Decisions for Arthur

1. Blaze plan on `mybudget-9ac94`: yes / no. Without it there is no relay.
2. When: build the relay together with Drive groups (my pick), or after Drive groups ship with polling.
