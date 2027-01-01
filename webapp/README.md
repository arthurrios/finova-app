# Nituva on the web (private test)

The web app, for now with made-up data only. Nothing here touches the public website, the phone apps or the other Cloud Functions.

- `client/`: the app (`src/`) and the sign-in page (`login/`). React, TypeScript, Vite. The money rules are in `src/model.ts`, with tests.
- `server/`: the door. One function, `nituvaWebTest`, hands out the app only after it checks the Google sign-in and the list.
- `public/` and `server/app/` are built, not in git. Only the sign-in page is public.

## The list

Firestore `webTesters/{e-mail in lower case}`, edited by hand in the Firebase console. An optional `features` array of text turns unfinished parts on for that person only. Removing the document closes the app for them within a minute.

## Run it here

```
npm --prefix client install && npm --prefix server install
npm --prefix client run build
firebase emulators:start --project demo-nituva     # from this folder, needs Java 25
```

Open http://localhost:5055. The Google window does not work against the emulators: get an ID token from the Auth emulator and send it to `/api/session`.

Checks: `npm --prefix client test`, `npm --prefix server test`, `npm --prefix client run check`.

## Put it online (each time only with Arthur's yes)

First time: `bash webapp/online.sh` in Google Cloud Shell, signed in as the project's owner. It makes the test site, allows its address for Google sign-in, puts only the signed-in account on the list, deploys, and prints the DNS record for test.nituva.com. It is safe to run again.

Later, from THIS folder, never from the root: `firebase deploy --only functions:web,hosting --project mybudget-9ac94`.
