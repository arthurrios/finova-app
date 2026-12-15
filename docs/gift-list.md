# Gift list (Nituva Plus / Family with no purchase)

Arthur gives Plus or Family to named people (relatives, testers). Everyone else still buys in the
store. Code: iOS `Finova/Sources/Core/Purchases/GiftList.swift`, Android
`data/purchases/GiftList.kt`. Rules: `firestore.rules` (block `gifts`).

## How it works

- Firestore, project `mybudget-9ac94`, database `(default)`, collection `gifts`.
- One document per person. **Document ID = the person's sign-in email, all lower case**, or their
  **Account ID** (Firebase uid, exact case). The app reads both and uses the better gift.
- Fields:
  - `tier` (string): `plus` or `family`. On Android, `family` gives Plus (Family is iPhone only).
  - `until` (timestamp, optional): the gift ends at this moment. No field = no end.
  - `note` (string, optional): for Arthur only. The app never reads it.
- The app reads the doc at launch, at sign-in and when it comes back to the screen.
- A gift works like a paid plan: no ads, all Plus features. A Family gift on iPhone may own a group.
- A person who also buys keeps the higher plan. Settings shows "Gift" ("Presente") when the gift is
  the higher one.
- Offline, the app trusts the last answer for at most 14 days (or until `until`, if sooner).
- Remove the doc: the gift ends at the person's next app start or return to the app (online).
- Gifts are never written to the sync space. Each device of the person reads the gift itself.

## Which key to use

- Google or Apple sign-in with a normal email: use the **email** (lower case). Verified, works.
- Apple "Hide My Email": the email Firebase sees is `...@privaterelay.appleid.com`, never the
  real one. Use the **Account ID** instead.
- Email + password: the email is NOT verified (the app sends no check email), so an email key does
  not work. Use the **Account ID** instead.

### How a person finds their keys

- iPhone: Profile > Account: "Sign-in email" and "Account ID". Tap a row to copy it.
- Android: Profile > Account: "Sign-in email" and "Account ID". Tap a row to copy it.
The person sends the copied text to Arthur. When in doubt, use the Account ID: it always works.

## One time: put the rules live

Run from a checkout that has this file (the rules file also holds the relay rules, keep them):

```bash
firebase deploy --only firestore:rules --project mybudget-9ac94
```

Check: Firebase console > Firestore Database > Rules shows the `match /gifts/{email}` block.

## Add a person

1. Firebase console > project mybudget-9ac94 > Firestore Database > Data.
2. Click `+ Start collection` (first time, name it `gifts`) or open `gifts` and click `+ Add document`.
3. Document ID: the email, lower case, for example `ana.silva@gmail.com`, or the Account ID
   exactly as the person sent it (for example `Xy7Qk2...`; upper and lower case matter).
4. Add field `tier`, type string, value `plus` (or `family`).
5. Optional: add field `until`, type timestamp, pick the end date.
6. Optional: add field `note`, type string, for example `Mom, tester`.
7. Click Save. The person reopens Nituva (or leaves it and comes back).

## Set or change an end date

Open the document, add or edit the `until` timestamp, Save.

## Remove a person

Open the document, click the three dots > Delete document. The gift ends when their app next
checks (start or return to the app, online). Offline phones lose it after 14 days at most.

## App Review

Free access outside in-app purchase for a few named people is a review risk if Apple sees it as
selling or unlocking content outside IAP. Keep it small, never sell or advertise it, and do not
mention it in the app or store text.
