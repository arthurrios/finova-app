# Nituva on the web (private test)

The web app, for now with made-up data only. Nothing here touches the public website, the phone apps or the other Cloud Functions.

- `client/`: the app (`src/`) and the sign-in page (`login/`). React, TypeScript, Vite. The money rules are in `src/model.ts`, with tests.
- `server/`: the door. One function, `nituvaWebTest`, hands out the app only after it checks the Google sign-in and the list.
- `public/` and `server/app/` are built, not in git. Only the sign-in page is public.

## The list

Firestore `webTesters/{e-mail in lower case}`, edited by hand in the Firebase console. An optional `features` array of text turns unfinished parts on for that person only. Removing the document closes the app for them within a minute.

To let someone see their own data: in the Firebase console, collection `webTesters`, Add document. Document ID = the Google e-mail in lower case. Field `features`, type array, one text value `drive`. It works at once, without a deploy. The person also needs Google Drive sync turned on in the phone app with the same Google account. Never write an e-mail in this repo.

## Run it here

```
npm --prefix client install && npm --prefix server install
npm --prefix client run build
firebase emulators:start --project demo-nituva     # from this folder, needs Java 25
```

Open http://localhost:5055. The Google window does not work against the emulators: get an ID token from the Auth emulator and send it to `/api/session`.

Checks: `npm --prefix client test`, `npm --prefix server test`, `npm --prefix client run check`.

## Put it online (each time only with Arthur's yes)

First time: `bash webapp/online.sh` in Google Cloud Shell, signed in as the project's owner. It makes the test site, allows its address for Google sign-in, puts only the signed-in account on the list, deploys, and prints the DNS record for app.nituva.com. It is safe to run again.

Later, from THIS folder, never from the root: `firebase deploy --only functions:web,hosting --project mybudget-9ac94`.

## Approve button (no terminal)

A push to the branch `web-test` makes Google Cloud Build hold a version. Arthur taps Approve on [the builds page](https://console.cloud.google.com/cloud-build/builds?project=mybudget-9ac94), then `deploy.sh` tests it, puts it on the test site and checks it. Each push to `web-test` needs Arthur's yes too.

Setup, once: connect this repo on [the repositories page](https://console.cloud.google.com/cloud-build/repositories?project=mybudget-9ac94) (1st gen tab, Cloud Build GitHub App, only finova-app), then run `bash webapp/approve.sh` as the owner. It lists each access and asks before it changes anything. `bash webapp/approve.sh off` takes it all away. Adding people or features to the list is still done by hand in Firestore.

## Real data from Google Drive (only viewing)

People with `drive` in their `features` get a first page that connects Google Drive. The browser asks Google for `drive.appdata` (Nituva's own hidden folder, the one the phone apps sync with) and `drive.file` (only files Nituva made or the person chose in Nituva), downloads the change files and merges them in memory. Nothing goes to our server, nothing is stored, and there is no code that writes to Drive.

- `client/src/drive.ts` lists, downloads and merges (`docs/sync-wire-format.md`). `client/src/real.ts` turns the tables into what the screens read and names the Swift rule behind each step. `client/src/google.ts` opens Google's window.
- Lists use `listed` in `model.ts` (the phone's `MonthList.swift` and `WalletSplit.swift` rules); balances use `ledger`. Never mix them: a row can count without being listed, and a card purchase is listed without counting.
- Family groups: a group is here when its owner keeps it in Google Drive too and the phone wrote a `group-access` record in this person's hidden folder. `client/src/group.ts` opens it (`docs/sync-wire-format.md`, "A group on the website"); its keys stay in memory. Personal and a group are separate data, so their numbers differ. `group-in-drive.test.json` is the phone side's made-up sample.
- Saving (feature `save`, next to `drive` in the same `features` array; without it everything stays read only). `client/src/write.ts` holds the rules and returns changes, `client/src/save.ts` sends them as new change files with their own device id and `from: 'web'` in the file's properties. Files a phone made are never changed or deleted. An empty Drive shows `client/src/start.tsx` first, so a person can begin on the web.
- Staying connected: `client/src/key.ts` keeps Google's key in `localStorage` for its one hour, for the same login only, so a reload opens the last place by itself. No finance data and no group key is kept. Logout and "Close my data" remove it. The Nituva sign-in lasts 14 days (`server/gate.js`).
- Staying connected for weeks: `server/connect.js`. Google gives a web page one hour at a time, so our server asks for the next one. The long-lasting key is locked with a key that only the server has and stays in the person's browser (`drive-lock`). The server stores nothing and sees no finance data. It ends after 60 days, at logout, or when the person takes the access away in their Google account. Setup, once: `bash webapp/stay-connected.sh`. Until then the web works one hour at a time.
- Cards: each card belongs to one wallet, from one statement on (`credit_cards.accounts`, `client/src/accounts.ts`). Its purchases, statements and payments count there.
- Search looks in every month (`search` in `model.ts`, same rules as the phones): "Coming up" with the next one of each repeat, then "Until today". Accents do not matter. Without a search text the filters stay in the month on screen.
- Ready-made splits of a total (`presets.ts`): all in the main wallet, equal, by percentage, or only the total.
- The address: app.nituva.com and nituva-web-test.web.app open the same site. Only the sign-in page's link preview names the address. An address needs three things: the domain in Firebase Hosting (site `nituva-web-test`) with its DNS record, the domain in Firebase Authentication's authorized domains, and `https://<address>/api/drive/back` as a redirect address of the Google client of `stay-connected.sh`. The sign-in, Google's key and what stays in the browser (own views in a family group, the theme, which guides were seen) belong to one address, so people sign in once more on a new one.
- Guides (coach marks): `client/src/coach.tsx`. Texts follow the phone apps' `coachMarks.<guide>.<step>`; `webStart` ones are only here. They start by themselves only in an empty Personal that can be changed, and are always in Settings, App guides. What a person saw is in `localStorage`, `guides-<login>`.
- Saving in a family group has its own feature, `save-group`, because it reaches the phones of other people: `client/src/groupsave.ts`. Each person has one file there and writes only that one, again as a whole, and puts in what a phone of the same person wrote in between. The owner may change everything, others what their switches say. This browser keeps one device id per login in `localStorage` (no key, no data) because the phones only accept devices named in the person's `group_members` row. Groups with a file that can not be read stay read only.
- Wallets: one for each bank works. `client/src/all.ts` is the view that adds them all up, with the rules the phone apps share. The rate of another currency is the one of the latest transfer. A wallet with no rate is left out and named. In a family group only the owner makes wallets.
- Budgets for all wallets: a total, and a part for each wallet if wanted. `split.ts` has the sums of that window and `split-windows.tsx` the screens. The rows are the phone's `currency_budgets` and `currency_budget_allocations`, with `all` or `wallet:<id>` in place of a currency. Which wallets "All wallets" counts is saved for Personal; in a group it stays on that computer.
- A person's own views (`views.ts`, `view-window.tsx`): a name and the accounts in it, one `settings` row each that starts with `view:`. They use the same sums as all wallets, with everything else left out, and a total of their own (`currency` = `view:<id>`). In a family group a view stays in this browser and has no total.
- Inviting and joining (`client/src/invite.ts`, `join.tsx`, feature `save-group`): the owner gives one Google account the group's files, as the phone apps do, and sends the link. The key is after the `#`, so no server gets it, and the page takes it out of the address at once. The person who joins ticks the files once in Google's own list (`trigger_onepick`, passed on through Firebase sign-in, so no extra Google setup). They see the whole group. Their e-mail must also be on the list of this test. Not for iPhones: those join through iCloud.
- People who see only a part of a group: `rights.ts` has the presets and limits (the phones' rules), `project.ts` says which rows a person may get, and `private.ts` keeps a Drive folder of their own for each (`docs/sync-wire-format.md`, "A limited person's part in Google Drive"). The owner's open page fills those folders after each change, takes in what the person wrote, and closes the group's files (with a new group key) once the person moved. So nothing moves while the owner has neither the page nor a phone open. The person's page (`limited.tsx`) never shows sums of the whole group, and says "not ready yet" when it has no part. People in iCloud: the website saves the choice and the owner's iPhone does the rest. `private.test.ts` checks that nothing hidden is ever readable. NOT TESTED with real Google, or with a phone on the other side.
- The way back: Settings, "Take back everything the web changed" writes new changes that put the phones' values back.
- Everyday money, with the phones' rules: editing and deleting a card (`editCard`, a deleted card stays readable through `goneOf` in `drive.ts`), repeats (`repeat.ts`, `repeat-form.tsx`), paying installments early, categories (`categories.ts`, `categories-page.tsx`), correcting the main balance, the final value of a foreign amount, and an allocation that follows a repeat (`allocate.ts`; it only fills months that have none). All the row changes are in `write.ts`.
- Tags: in Personal they are one text row in `settings`, named `allocationTagBook`, in the phones' own JSON. The phones do not read or write that row yet, so tags do not travel between phone and web. In a family group they stay in this browser.
- A group's life (`group-life.ts`, `group-windows.tsx`): made here it is a folder with six files in the owner's Drive, as on the phones. Phones do not find it by themselves: the owner's Android phone opens it with the link on the People page, and an iPhone can not. Nothing checks for the Family plan yet. Someone who is removed or leaves is marked in the group first; the owner's open page then closes the files and makes a new key. A group that lives in iCloud is only deleted on the iPhone, and someone in it through iCloud can only look here.
- Money between Personal and a group (`family-money.ts`): one row in each place with the same `family_transfer`, and ids made from it. The side that is not open is saved first (`beside.ts`). A person's views and wallet choices for a group are `settings` rows in their own Personal.
- Shown but not changeable on the web: split incomes (only their final value can be typed: it is for the part that stayed, and the parts follow its rate), and adjustments of another wallet.
- Cancelling an installment purchase makes one credit (`cancelPurchase`). Months that lost their repeat are linked again, and old copies next to a repeat are deleted, with the rules of the phones (`loose.ts`, from `LooseSeries.kt`).
- Checked with the Android app's own sync and group permission code on made-up data: nothing skipped, doubled or refused. NOT TESTED: saving with real Google, and on an iPhone.
- NOT TESTED with Google yet: if `drive.file` on the web opens group files that the iPhone app made. If not, the page says so and Personal still opens; the next step would be Google's file picker.
- Home says which data is open and when a phone last sent it.
- The key lasts about an hour and is gone after a reload, so the person connects again.
- Not read yet: allocation tags (they do not sync), budgets in other currencies, exchange rates (the total uses the rate of the latest transfer).
- Picking another Google account in the window makes a Firebase login for that account. It does not let that account in: the list decides.

## Two languages

The website is in English and Portuguese. It follows the browser, and Settings has a switch that is kept in that browser (`client/src/i18n.ts`).

- The code holds the English text: `tr('Nothing yet')`, or `trx('{0} of {1}', a, b)` when a part is bold or moves. `client/src/pt.ts` holds the Portuguese by that English text. A new text needs both, and `npm test` fails when one is missing.
- Use the words of the phone apps (`values-pt-rBR/strings.xml`, `Localizable.xcstrings`). A word with two meanings gets a note that is never shown: `tr('Open#do')`.
- The language is fixed while the page is open, because names made at the start are in it too. Changing it sends the unsaved changes and loads the page again.
- Nothing translated is written to Google Drive: `write.ts` keeps its own fixed words, and categories are saved by key.
- The sign-in page is public, so it has its own small list, `client/login/pt.ts`.
- Money follows its currency, not the language.

## Bank files, backups, photo, notifications

- Bank files (`/import`): `bank-file.ts` finds the columns of a CSV or Excel file, `sheet.ts` opens .xlsx and .xls, `statement.ts` reads the text of a PDF (the phones' rules), `bank-plan.ts` compares with what is there, `bank-write.ts` makes the rows. Nothing is added before the person presses the button, and the file never leaves the browser. Never commit a real bank file: `bank.test.ts` uses made-up ones.
- Limits: one wallet or card for each file; no list of what is in Nituva but not on the bill; scanned PDFs can't be read; the list of added files is in that browser only.
- Backups (`backup.ts`): Personal only, one readable JSON file. Bringing one back saves the present state in a file first.
- Notifications (`notices.ts`): worked out from the data each time, so a paid bill leaves the list. The "Reminders" switch is the phones' synced one; the others belong to the browser. The browser rings only while a tab is open: telling people with the site closed would need a server that knows their bills.
