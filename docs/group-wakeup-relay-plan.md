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
- Checked 2026-12-14 with `firebase functions:list --project mybudget-9ac94`: both functions are
  DEPLOYED (v1, us-central1, nodejs22). Deployed functions need the Blaze plan, so Blaze is on.
  Blaze keeps a free monthly amount (about 2 million calls); the relay should stay inside it.
- Auth code read: iOS `SplashViewController`, `SettingsViewModel` (FirebaseAuth); Android
  `auth/AuthRepository.kt`.

## 3. How it works

0. Join proof. A Drive group invite link already carries the group key (plan section 4, pick 1).
   From it each phone derives `joinSecret = HMAC(groupKey, "wake-join")`. The server never sees the
   group key. When the owner makes the group, the owner's phone calls
   `createRelayGroup(groupId, sha256(joinSecret))`; the server saves the hash and the owner uid.
   A joiner calls `joinRelayGroup(groupId, joinSecret)`; the server checks the hash and adds the
   caller's uid to the members. So nobody needs to learn another member's uid, and the owner's
   phone may be offline when someone joins.
   Removed member: the owner's phone calls `removeRelayMember(groupId, uid)` and
   `rotateJoinSecret(groupId, newHash)` (the group key is rotated anyway when a member is removed).
1. Each phone gets its FCM push address (token) and registers it: callable function
   `registerGroupDevice(groupId, token, platform)`. The server refuses it unless the caller's uid
   is in that group's members.
2. A phone pushes a change to the group's Drive folder, then calls `groupChanged(groupId)`.
3. The function checks:
   - the caller is signed in (Firebase Auth, callable functions do this),
   - the caller is a member of that group (see 4),
   - a rate limit: at most one wake-up per group per 30 seconds. A call inside the window sets
     `pending = true` and does not send. At the end of the window a delayed task (Cloud Tasks,
     30 s) sends ONE more wake-up if `pending` is true. So the last change is never lost.
4. The function sends a **data-only, high-priority** FCM message to every other member device of
   the group. Body: `{ "type": "group-wake", "g": "<group id>" }`. Nothing else.
5. The phone wakes, pulls the group from Drive, runs `GroupChangeGuard`, and shows the local
   notice with the full text, exactly as iCloud groups do now (`GroupActivityNotifier`). All the
   rules stay: no notice for my own change, "Notify me" off, refused changes, summaries.

iPhone-only iCloud groups do NOT use the relay: CloudKit already pushes. The relay is only for
Drive groups (that is where Android members are).

## 4. What the server stores (privacy)

Firestore collection `relayGroups/{groupId}`: `ownerUid`, `joinHash`, `members` (uid list),
`lastSent`, `pending`. Subcollection `devices/{tokenHash}`:
- `uid` (Firebase user id, already known to the server), `token` (FCM push address),
  `platform`, `updatedAt`.
- `groupId` is the group's random UUID. No group name, no member names, no amounts, no titles.

Rules: `relayGroups/**` is `allow read, write: if false` for all clients. Only the functions
write it (admin SDK), after their checks. Members join with the join proof (section 3 step 0).

What the server learns that it does not know today: which signed-in accounts share a group, and
when a group changes (not what). The uid is not anonymous: Firebase Auth links it to the
account's e-mail (and name, if the login gave one). So the server CAN tell that two real people
share a group. No logs are kept: the functions do not write `notification_logs` for groups.

Deletes:
- Leave: `leaveRelayGroup(groupId)` removes the caller's uid and devices.
- Removed: the owner's call removes that uid and its devices.
- Group deleted: `deleteRelayGroup(groupId)` (owner only) removes the doc and its devices.
- Owner leaves or deletes the account: ownership moves to the member who joined first (same rule
  as the group itself; must match the Drive group plan). If no member is left, the doc is removed.
- Account delete: a function on Auth user delete removes that uid from every group and its
  devices, and moves ownership as above.
- FCM says a token is dead: the function deletes that doc.

Privacy text (website and policy) to add:
> For group notices, our server keeps a push address for each of your phones and which groups
> your account is in, so it can wake the other members' phones. Because you sign in, this is
> linked to your account. It never receives your transactions, amounts, categories, or the
> group's name.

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

1. Blaze: already on (functions are deployed). Nothing to do.
2. Functions: `createRelayGroup`, `joinRelayGroup`, `registerGroupDevice`, `groupChanged`,
   `leaveRelayGroup`, `removeRelayMember`, `rotateJoinSecret`, `deleteRelayGroup`, Auth-delete
   cleanup with owner move; rate limit with the trailing send; closed Firestore rules. Emulator
   tests: not a member is refused (register and changed), a wrong join secret is refused, two
   calls in one window give two wake-ups (the second at the window end), owner delete moves ownership.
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

1. When: DECIDED 2026-12-14 by Arthur: build the relay together with Drive groups.

## Decision 2026-12-14: one account on Drive too (Arthur chose A)

The relay also wakes the user's OWN other devices on Drive (one login, no group), with the same
function: the "group" is the personal space, its members are that login's devices. Without it,
Drive sync on one account reaches other devices only when the app opens (Android: every 15 min at
best). Same rate limit and trailing send. Build together with Drive groups.
