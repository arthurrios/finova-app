# PDF import plan — Finova 1.8.0

Status: draft for Arthur's approval. The PDF import is not built yet. Only the test tool for
cleaning friends' PDFs exists (`tools/pdf-cleaner/`, §8.3).
Branch: `feature/pdf-import` (from `release/v1.7.0`, tip `90e4f706`).
Date: 2026-12-01.

## 1. Goal

The user picks a PDF from their bank. Finova reads it on the phone. The user sees every row on
the existing review screen. The user confirms. Finova saves the rows as one batch that they can
undo.

Two kinds of PDF:

- **Extrato** (account statement): money in and money out, often with a running balance.
- **Fatura** (credit-card bill): card charges, credits, installments ("parcela 3/10"), and a total.

Hard rules:

- Bank data never leaves the phone. No cloud model. No server call.
- No model training.
- Dates and amounts always come from the PDF text, read by our own code. A model can never write a
  date or an amount.
- Rows must add up to the total or balance printed on the PDF. If not, the review screen shows a
  warning with the difference.
- The user confirms every row. Nothing is saved before the review screen.

## 2. What already exists (and what we reuse)

The CSV/Excel importer already does almost everything after "get rows from the file".

iOS (`Finova/Sources/Core/Services/Import/`):

| Part | File | Reuse for PDF? |
|---|---|---|
| Entry point, bytes → plan | `CSVImportEngine.makePlan` / `replan` | Add a PDF branch |
| File picker | `CSVDocumentImporter` | Add `.pdf` type |
| Format check | `CSV/FileFormatSniffer.swift` (`.pdf` already detected) | Yes |
| Amount text → cents | `Inference/AmountParser.swift` (`Decimal`, `R$`, NBSP, minus sign) | Yes, unchanged |
| Date text → date | `Inference/DateFieldParser.swift` | Yes |
| Title clean-up, `n/m` installment hint | `Normalization/TitleCleaner.swift` | Yes |
| Rows → review plan, duplicates | `Plan/ImportPlanner.swift`, `Matching/DuplicateIndex.swift` | Yes, unchanged core |
| Plan model | `Plan/ImportPlan.swift` | Add a few fields |
| Categories | `DeterministicCategorizer`, `FoundationModelsCategorizer` (iOS 26+) | Yes, unchanged |
| Save as one batch | `Apply/ImportApplyService.swift` | Add card link |
| Undo | `Apply/ImportRollbackService.swift` | Yes |
| Screens | `Scenes/DataImport/` (History, Mapping, Review) | Review: add banner. Mapping: skip for PDF |

Android has the same shape: `domain/importer/CsvImportEngine.kt`, `ImportPlanner.kt`,
`AmountParser.kt`, `DateFieldParser.kt`, `Titles.kt`, and `ui/importer/ImportViewModel.kt`,
`ImportScreens.kt`. Card logic is in `domain/card/` (`Installments.kt`, `StatementBook.kt`,
`StatementPeriod.kt`).

The whole screen is hidden today:

- iOS: `isStatementImportEnabled = false` in `Finova/Sources/Scenes/Settings/SettingsView.swift:138`.
- Android: `STATEMENT_IMPORT_ENABLED = false` in `android/.../ui/settings/SettingsScreen.kt:79`.

## 3. The pipeline

```
PDF bytes
  │
  ├─ 1. Open PDF. Locked? → ask password (memory only) → unlock
  │
  ├─ 2. Get text WITH positions (x, y) for each page
  │       iOS: PDFKit          Android: pdfbox-android
  │       No text layer on a page? → 3.
  │
  ├─ 3. OCR fallback (scanned page)
  │       iOS: Vision           Android: ML Kit Text Recognition v2 (Latin)
  │
  ├─ 4. Build lines (group words by y, sort by x, drop repeated page header/footer)
  │
  ├─ 5. Read the header: kind (extrato / fatura), bank, period, due date, totals, balances
  │
  ├─ 6. Line parser → transaction rows (deterministic, see section 4)
  │
  ├─ 7. Reconcile rows against the printed total / running balance
  │
  └─ 8. Rows + fixed schema → existing ImportPlanner.plan(...) → existing review screen
```

### Where it plugs in — iOS

1. `CSVDocumentImporter.acceptedTypes`: add `.pdf`. The 10 MB limit stays.
2. `CSVImportEngine.makePlan`: today a PDF reaches `FileFormatSniffer.detect` (line 58) and
   throws `wrongFileFormat`. Before that check, add:
   `if format == .pdf { return try PDFImportEngine.makePlan(input) }`.
3. New folder `Services/Import/PDF/`:
   - `PDFTextExtractor.swift` — PDFKit, returns `[PDFPageText]` (words + bounds).
   - `PDFOCRExtractor.swift` — Vision fallback for pages with no text.
   - `StatementLineBuilder.swift` — words → lines, removes repeated headers and footers.
   - `StatementHeaderReader.swift` — kind, bank, dates, totals.
   - `StatementLineParser.swift` — lines → rows (section 4).
   - `BankProfiles/` — small per-bank rules (section 4.3).
   - `StatementReconciler.swift` — section 5.
   - `PDFImportEngine.swift` — glue. Output is the SAME type the CSV path gives:
     `ImportPlanner.plan(rows:schema:confidence:source:)`.
4. Each parsed transaction becomes one `CSVTokenizer.Row` with fixed cells:
   `[date "dd/MM/yyyy", description, amount text as printed, balance text or "", raw line text]`.
   The schema is fixed, not inferred:
   `roles = {0: .date, 1: .description, 2: .amount, 3: .balance, 4: .ignored}`,
   `numberFormat = .ptBR` (checked on every amount first),
   `signConvention = .negativeIsExpense` for extrato, `.positiveIsExpense` for fatura.
   So `ImportPlanner`, duplicate checks, overrides, apply and undo work with almost no change.
   **The fingerprint must change for PDFs.** Today `ImportPlanner.fingerprint` uses the file
   SHA-256 + line + raw cells. That does not work for PDFs:
   - A PDF downloaded again from the bank has different bytes (`CreationDate`, `/ID`), so the
     file hash changes.
   - OCR text can change from run to run, and the raw line text is one of the cells.
   - Two extratos can overlap in dates (1–15 Nov and 1–30 Nov).

   So `ImportPlanner.plan` gets a fingerprint strategy. The CSV path keeps today's one. The PDF path
   uses a **content fingerprint**: v5 over
   `pdfimport | bank | account or card last 4 | date (day) | signed cents | normalized title | n`,
   where `n` counts repeats of the same key in the same statement (two R$ 8,00 coffees on one day
   are `n = 1` and `n = 2`). No file hash, no raw OCR text.
   Result: the same statement from a new download, and the overlap part of two extratos, land in
   the "already imported" tier. The existing exact/fuzzy ledger match (`DuplicateIndex`) still
   runs as a second net (for example when the user edited a title after the first import).
   Tests (iOS and Android): import the same statement from two files with different bytes;
   import two overlapping extratos; the same statement once from text and once from OCR.
5. `ImportSource.encoding` = `"pdf-text"` or `"pdf-ocr"`. `dialect` = nominal, as workbooks do now.
6. `ImportPlan` gets two optional fields (default `nil`, so the CSV path is not touched):
   - `document: StatementDocumentInfo?` — kind, bank, period, due date, printed totals.
   - `reconciliation: ReconciliationResult?`
7. The PDF path has no column mapping, so the flow goes from file pick straight to the review
   screen (`ImportHistoryViewModel.parse` → `onParsed`). If a re-plan is needed (for example the
   user picks another card), it does NOT re-open the PDF. `PDFImportEngine` keeps the extracted
   `StatementDocument` (lines + header, no password) in memory for the life of the import flow,
   and re-plans from that. So a locked PDF is never unlocked twice, and the password is never
   kept. `CSVImportEngine.replan` (which re-decodes bytes as CSV text) is never called for a PDF.
   The `StatementDocument` is dropped when the import flow closes.
8. New `RowWarning` cases: `.fromOCR`, `.foundByModel`, `.yearInferred`, `.balanceBreak`,
   `.statementPayment`. The review cell shows them as badges.

### Where it plugs in — Android

1. Picker in `ImportScreens.kt:105`: add `"application/pdf"` to the MIME list.
2. `CsvImportEngine.readTable` / `makePlan`: today `FileFormatSniffer.detect` throws
   `WrongFileFormat` for a PDF. Branch to `PdfImportEngine.makePlan(input)` first.
   `ImportPlanner.kt` gets the same fingerprint strategy as iOS: the content fingerprint for PDFs,
   today's file-hash fingerprint for CSV/Excel. Re-plans use the in-memory `StatementDocument`
   held by `ImportViewModel`, never `CsvImportEngine.replan`, and never the password.
3. New package `domain/importer/pdf/` with the same parts as iOS. Same fixed row shape, same fixed
   schema, then the existing `ImportPlanner`.
4. Text: **pdfbox-android** (`com.tom-roush:pdfbox-android`, Apache 2.0). The built-in
   `PdfRenderer` only draws pages as images on our minSdk 26. It cannot give text. pdfbox gives
   text with positions and opens password PDFs. It needs `PDFBoxResourceLoader.init(context)` once.
   Check APK size after adding it (expect a few MB).
5. OCR: **ML Kit Text Recognition v2, Latin** (on-device). Render the page to a bitmap with
   `PdfRenderer` (or pdfbox), then OCR it.

**Why the app does not use MuPDF** (the library the clean-up page uses). MuPDF is AGPL-3.0:
shipping it inside Finova would oblige us to publish Finova's whole source under the AGPL, or to
buy a commercial license from Artifex. The app does not need it: PDFKit (iOS) and pdfbox-android
(Apache-2.0) already give the text with positions, which is what the parser needs. Real users'
PDFs are never scrambled: they are read as they are, on the user's own phone. Scrambling exists
only so friends can give us test files without giving us their data.

## 4. Text → rows: the choice

### 4.1 The options

| | (a) On-device model extracts rows | (b) Deterministic line parser | (c) Hybrid |
|---|---|---|---|
| How | Give page text to the model; it returns rows | Regex + column positions + per-bank rules | (b) for all; the model only helps with lines (b) cannot read |
| iOS 17.6–25 | Nothing | Full feature | Full feature |
| iOS 26+ with Apple Intelligence | Works | Full feature | Full feature + rescue |
| Most Android phones | Nothing (Gemini Nano is on few phones) | Full feature | Full feature |
| Dates/amounts safe? | No. The model can copy a number wrong. We must re-check every value. | Yes. Our parsers read the text. | Yes, if the model only POINTS at text (see 4.4) |
| Speed | Slow. Apple's model has a small context (about 4k tokens), so many calls per PDF | Fast (ms) | Fast; model only for a few lines |
| Same result every time? | No | Yes | Yes for the parser part |
| Testable with fixtures? | Hard | Easy | Easy for the main part |

### 4.2 Recommendation: (c) hybrid, with (b) as the base

The deterministic parser is the base. Every user gets it. The model is there to RAISE ACCURACY
(Arthur, 2026-12-01: keep the AI step). It never replaces the parser, and it never writes a date or
an amount (§4.4).

What users get:

- **iOS 17.6–25 and most Android phones:** full PDF import. Text PDFs and scanned PDFs (OCR).
  Lines the parser cannot read are listed on the review screen as "not read", with the raw text,
  so the user knows they exist.
- **iOS 26+ with Apple Intelligence:** the same, plus the three model jobs in §4.4 (rescue lines,
  second opinion on every line, find sections). Rows the model touched get a badge.
- **Android with Gemini Nano** (ML Kit GenAI Prompt API, few phones): the same three jobs with the
  same pointer-only contract, behind a flag, only after the iOS version proves a gain on the
  fixtures (step 7b). Other Android phones get the parser only.

### 4.3 The deterministic parser

Generic rules (all banks):

- A transaction line starts with a date: `dd/MM`, `dd/MM/yy`, `dd/MM/yyyy`, or `dd MMM`
  (`12 NOV`, Portuguese month names).
- It ends with one amount, or with an amount and a balance:
  `1.234,56`, `-1.234,56`, `1.234,56-`, `R$ 1.234,56`, `- R$ 12,00`, `(12,00)`, `1.234,56 D`/`C`.
  All parsed by the existing `AmountParser` with `.ptBR`.
- The text between date and amount is the description.
- Column positions (x) decide which number is the amount and which is the balance. The header
  words ("Valor", "Saldo", "Lançamentos") give the x ranges.
- A line with no date that sits under a transaction line, inside the description column, is a
  second description line. It joins the line above.
- Skip lines: "Saldo anterior", "Saldo do dia", "SALDO", "Total", page headers, footers,
  "continua na próxima página". These still feed the reconciler (section 5).
- Fatura extras: USD + BRL columns → take BRL, keep USD in the title. IOF and "Encargos" lines are
  real charges. "Estorno" / "Crédito" lines are money in.

Per-bank profiles (`BankProfiles/`): small data, not code forks. A profile can say: how to detect
the bank (text marker), header words, skip words, date style, sign style, where the total is
printed. Start with the banks we get PDFs for. The generic rules still run for every other bank.

Year: fatura lines often have no year (`12/11`). The year comes from the header (due date or
period). If a line month is later than the statement month, it is the year before (a December
purchase on a January fatura). These rows get the `.yearInferred` badge only when the header had no
year at all.

### 4.4 The model step (iOS 26+ only)

The model never returns a date or an amount. It returns POINTERS into the text we already have:

```swift
@Generable struct LineReading {
    let lineIndex: Int           // which "not read" line
    let isTransaction: Bool
    let dateTokenIndex: Int?     // which word is the date
    let amountTokenIndex: Int?   // which word is the amount
    let descriptionTokens: ClosedRange<Int>?
}
```

Our code then reads those exact words with `DateFieldParser` and `AmountParser`. If a pointed word
does not parse, the line stays "not read". The model output is checked like any other untrusted
input. The reconciler still runs after.

**The three model jobs** (all pointer-only):

1. **Rescue.** Lines the parser could not read → `LineReading` above. Rescued rows get
   `.foundByModel`.
2. **Second opinion.** For EVERY line, the model gives a label: transaction, bill payment,
   balance, subtotal, total, section header, scheduled, other. Where the model and the parser
   disagree (for example the parser took a "Saldo" line as a transaction), the row gets a
   "check this" badge. The parser's reading stays; the user decides.
3. **Find sections.** For a bank with no profile, the model points at the line indexes of section
   headers (card sections §6.1b, "Lançamentos futuros" §6.4) and of the printed total. Our code then
   reads the total with `AmountParser`. The reconciler tells us if the guess was right.

**Accuracy is measured, not assumed.** On the fixtures, a test harness compares, with and without
the model: rows read correctly, rows missed, wrong rows, and how many statements reconcile. A job
ships only if it raises these numbers and adds no wrong rows. The numbers go in the step 7 PR.

Same rules as `FoundationModelsCategorizer`: check availability at call time, small batches
(Apple's model has a context of about 4k tokens, so one page or less per call), a fixed time
budget (about 8 s per job), and never block the review screen. The parser result is shown first;
model badges arrive after.

## 5. Safety and reconciliation

The reconciler compares what we read with what the bank printed.

**Extrato with running balance** (strongest check):

- For each line: `previous balance + amount = printed balance`.
- A break shows exactly where a row is missing or misread. That row gets `.balanceBreak`.
- Also: `opening balance + sum(rows) = closing balance`.

**Extrato with no balance per line:** check `opening + sum = closing` when both are printed.

**Fatura:**

- Find the printed total ("Total desta fatura", "Valor total", "Total da fatura").
- Try the known formulas, in order, per profile:
  1. `sum(charges) − sum(credits) = total of purchases` (when printed), or
  2. `previous balance − payment received + sum(new rows) = fatura total`.
- The "Pagamento recebido" / "Pagamento de fatura" line is NOT a new expense. It is shown,
  excluded by default, with `.statementPayment` (the user already logged that payment in Finova).

**Result on the review screen:**

- Match (to the cent): a green line, "Rows match the statement total R$ X".
- No match: a yellow banner, "Rows add up to R$ X. The statement says R$ Y. Difference R$ Z.
  Check the rows marked below." The user can still import. We never "fix" the difference.
- No total found: a grey line, "We could not find a total to check against."

Other safety rules:

- OCR rows always get `.fromOCR` and start as included but marked "check".
- Model rows get `.foundByModel`.
- The user confirms every row on the review screen (existing behaviour).
- The whole import is one batch with undo (existing `ImportRollbackService`).

## 6. Card faturas

### 6.1 Linking to the card

- After the PDF is read as a fatura, the review screen asks "Which card is this?".
- Pre-select a card when the last 4 digits printed on the PDF match `CreditCard.lastFourDigits`.
- If the user has no card, offer "Create card" (existing card form), then come back.
- Import without a card is allowed, as plain expenses, with a note.

### 6.1b One fatura, many cards (adicional and virtual cards)

Brazilian faturas often list the main card, extra cards for family (adicional) and virtual cards
(Nubank, Inter, Itaú) in separate sections. Each section has its own last 4 digits and often its
own subtotal.

- **Find the sections:** the line builder looks for section headers: a line with a holder name
  and/or a masked card number (`**** 1234`, `final 1234`, `Cartão virtual final 1234`), often
  followed by a subtotal line ("Total do cartão 1234", "Subtotal"). Each bank profile can add its
  own header words. Every row gets the last 4 of the section it is in.
- **Where the rows go:** all sections belong to ONE bank bill, so all rows go to ONE Finova card
  and ONE statement. In Finova, extra and virtual cards are not separate cards. They pay the same
  bill.
  - The review screen groups rows by section ("Final 1234 — Maria", "Virtual final 9876").
  - The card picker matches ANY section's last 4 with `CreditCard.lastFourDigits`. The main card
    wins when more than one matches.
  - If two sections match two DIFFERENT Finova cards, the user picks one card per section. That
    can make two statements from one PDF. This is rare, so it is allowed but not the default.
  - The section last 4 is kept in the content fingerprint (§3), so the same R$ 20,00 on the same
    day on two cards is two rows, not a duplicate.
- **Totals check:** each section with a printed subtotal is checked alone:
  `sum(section rows) = section subtotal`. A mismatch marks that section, not the whole bill. Then
  the bill total is checked with the formulas in §5, using all sections. If no subtotals are
  printed, only the bill total is checked.
- Tests: a fixture with main + adicional + virtual sections, with and without subtotals, and one
  section with a wrong subtotal.

### 6.2 Statement month

- The fatura belongs to ONE statement. Use the due date (or closing date) from the header.
- All rows go to that statement: `CreditCardService.routingDate(forStatementMonthOf:)` and
  `getOrCreateStatement(for:transactionDate:userId:)` on iOS; `StatementBook` / `StatementPeriod`
  on Android. We do NOT route each row by its purchase date, because installment lines carry the
  original purchase date (months ago).
- After apply: `recalculateStatementTotal(statementId:)`.
- If the Finova statement total after import differs from the PDF total, show it in the result.

### 6.2b The Finova statement already has charges, or is already paid

Common case: the user logged some purchases by hand during the month, and maybe already marked
the bill as paid.

**Charges already there (not installments):**

- The existing `DuplicateIndex` already runs on every row: exact match (same day, same cents,
  same normalized title) → excluded by default; fuzzy match (same cents, a few days apart,
  similar title) → included with a "maybe duplicate" badge. That covers hand-entered charges.
- For a card import, the index is limited to rows of the SAME card. A cash or other-card purchase
  with the same amount is not a duplicate.
- Hand-entered rows on this statement that match NO PDF row are listed on the review screen as
  "In Finova, not on the bank bill" (read-only). We never delete them.
- Tests: hand-entered exact match; hand-entered match with a 2-day date gap and a different title;
  a same-amount row on another card (must NOT match).

**Statement already paid (`isPaid` / `paidAmount` set):**

- Import is allowed. We never change `isPaid`, `paidDate` or `paidAmount`.
- The review screen shows a note: "This bill is marked paid (R$ X). After import its total is
  R$ Y." If Y > X, the difference shows as still open, as Finova already does today.
- If the PDF total equals `paidAmount` and the total before import was lower, the note says the
  import makes the bill match what was paid.
- Undo puts the total back. `isPaid` stays as the user set it.
- Tests: import into a paid statement (flags unchanged, total changes); undo after that (total
  goes back); paid amount = PDF total.

### 6.3 Installments ("parcela 3/10") — create the series, match it later

Decision (Arthur, 2026-12-01): an import works across more than one month. A parcela line creates
the future parcelas. Later faturas MATCH those rows. They never add a second copy.

How Finova stores a series today (iOS `AddTransactionModalViewModel.addTransactionWithInstallments`,
Android `domain/series/SeriesRules.kt`):

- A hidden parent row: amount 0, `hasInstallments = true`, `originalAmount` = full price,
  `totalInstallments = m`.
- One child per parcela: `parentTransactionId`, `installmentNumber`, `totalInstallments`,
  `seriesPeriod`. Child `n+1` goes on the statement right after child `n`
  (`CreditCardService.nextStatement(after:for:userId:)`). Its date and budget month move to that
  statement's due date.
- Reminders: `InstallmentNotificationManager.scheduleNotifications(for:)`.

**Step 1 — find the series.** `TitleCleaner` already reads the `n/m` hint (today it only adds
`.installmentHintIgnored`). For each parcela row, look for an existing series on the SAME card:

- same `totalInstallments = m`;
- child `n` amount equal to the row amount (child 1 may differ by the rounding cents, as Finova
  puts the remainder on parcela 1);
- similar title (`TitleSimilarity`, the same check the fuzzy duplicate tier uses);
- child `n` sits on this statement, or on the one before or after (card cycles can drift by one).

**Step 2 — what the row becomes.** New disposition `.matchesPlanned(existingId)`:

| Case | On the review screen | On apply |
|---|---|---|
| Series found, child `n` matches | "Already planned in Finova (3/10)". Included. | Nothing new is inserted. The child is marked confirmed by this batch. If it sits on a neighbour statement, it moves to this one (`moveTransactionToStatement`). |
| Series found, amount differs | Both amounts shown. The user picks "keep Finova's" or "use the bank's". Default: the bank's. | The chosen amount is written to child `n` only. |
| No series found | "New installment purchase: 10 × R$ 100,00. Creates parcelas 3–10." | A new series: parent + children `n…m`. |

**Step 3 — creating a new series from parcela `n/m`.**

- Parent: `originalAmount = m × row amount` (an estimate; the PDF rarely prints the full price.
  Some banks print it, for example "Total R$ 1.000,00"; then we use that).
- Children `n…m`. Child `n` goes on THIS statement. Children `n+1…m` go on the next statements, with
  the same chain logic as the add-transaction screen (`nextStatement`), due-date remap, and budget
  month.
- Children `1…n-1` are NOT created. Those statements are in the past, and some are already paid.
  Creating them would change old totals. If the user later imports an older fatura with
  parcela 2/10, that row matches this series (step 1) and adds child 2 to it.
- Reminders are scheduled for the new children, the same as the add screen.
- The shared series code must accept a series with missing early children. Today's repair passes
  (`deduplicateAndFixCCInstallments`, `repairInstallmentStatementLinks` on iOS) were written for
  full series. Step 4b starts by checking each of them against a partial series, with tests. If one
  of them would "fix" it, we add a guard.

**Step 4 — later faturas.** The January fatura shows "Loja X 4/10". Step 1 finds the series that
the December import created. The row becomes `.matchesPlanned`. Nothing is duplicated. The
content fingerprint (§3) is not enough here, because the date differs each month. Series
matching is the tool.

**The same rule for series the user typed by hand.** If the user created the purchase in Finova
on the day they bought it, step 1 finds that series too. So the hand-made and imported series
behave the same.

### 6.4 Past months and scheduled (future) rows

An import can touch more than one month.

**Past months.**

- Extrato rows keep their own dates. A PDF covering Sept–Nov puts rows in Sept, Oct and Nov.
- Fatura rows all go to the one statement (§6.2), even when the purchase date is older.
- A row in a month whose Finova card statement is already paid follows §6.2b (allowed, flags not
  changed, note shown).

**Scheduled rows printed in the PDF.**

- Extratos often have a "Lançamentos futuros" / "Agendamentos" section (scheduled PIX, boletos,
  debits). Faturas often have "Próximas faturas" / "Compras parceladas a vencer".
- The header reader finds these sections by their titles (per bank profile).
- Fatura "próximas faturas" lines are NOT imported as rows. They are used only to CHECK the
  series we create in §6.3 (same count and amount). A mismatch shows a warning on the review
  screen.
- Extrato scheduled lines import as future-dated rows, with a "Scheduled" badge. When a later
  extrato shows the real posted row (same amount, similar title, date within a few days), it
  matches the scheduled row (`.matchesPlanned`), and the scheduled row takes the posted date.
  No second copy.

**Recurring rows already in Finova** (salary, rent, Netflix):

- Before "insert", look for a recurring instance with the same title and amount in that month
  (`TransactionRepository.fetchMatchingRecurringInstance(title:amount:budgetMonthDate:)` on iOS;
  the same query is added on Android). A match becomes `.matchesPlanned`, not a new row.
- If that month's instance is not created yet, the match creates it through the existing
  recurring code, not as a loose row.
- We do NOT create new recurring series from an import in 1.8.0. Later idea: "This looks monthly.
  Make it recurring?"

### 6.5 Apply and undo

`ImportApplyRequest` gets:

- an optional `cardLink { creditCardId, statementId }`;
- `newSeries` (parent + children to create);
- `matches` (existing row id + the change, if any: confirm, move statement, new amount, new date).

`ImportApplyService`:

- inserts rows and new series with the batch id, as today;
- for each match, saves a "before" copy of the changed fields in a new table
  `import_matched_rows (batch_uuid, transaction_id, before_json)`, then applies the change;
- recalculates the total of EVERY touched statement (this one and the future ones);
- schedules reminders for new future rows, and reconciles reminders for moved rows. It cancels
  in bulk, never one row at a time (a per-row cancel hangs bulk work, as seen before).

`ImportRollbackService` (undo):

- deletes rows and series created by the batch (as today, plus series parents);
- puts matched rows back from `before_json`;
- recalculates every touched statement total and cancels reminders for deleted rows.

**Undo when batches depend on each other.** Batch B depends on batch A when B matched a row that
A created (Jan's 4/10 matched a child of Dec's series), or added a child to a series that A
created (an older fatura's 2/10 joined Dec's series). Rule: **undo goes newest first.**

- When B is applied, it records its dependency on A (new column
  `import_matched_rows.depends_on_batch_uuid`, and `depends_on_batch_uuid` on any child B adds to
  A's series).
- Undo of A is blocked while any live batch depends on it. The screen says: "Undo 'Fatura Jan'
  first. It uses rows from this import." with a button to that batch.
- So A's undo never deletes a row B changed or added, and B's `before_json` never points at a
  deleted row.
- We do not move row ownership between batches. That would make an undo delete rows the user
  did not bring in with that batch, which is harder to explain.
- User edits keep today's `EditedRowPolicy`. A matched row the USER edited after the match is
  "edited": with `.keepEdited`, undo of B does not restore `before_json` over the user's edit; it
  only removes the batch link. With `.removeEdited`, it restores `before_json`.

The `maxRowsPerBatch` cap (1,000) counts created future children too.

Tests (iOS and Android, shared JSON fixtures):

- Dec fatura with 3/10 → series with children 3–10 on Dec…Jul statements.
- Then Jan fatura with 4/10 → match, no new row, no duplicate.
- Same purchase typed by hand first → match, no new series.
- Amount off by rounding cents on parcela 1 → still a match.
- Older fatura with 2/10 imported after → child 2 added to the same series.
- Undo Jan, then Dec → child 4 back to its old state, then the series is gone and every
  statement total is back.
- Undo Dec while Jan is live → blocked, with the "undo Jan first" message. Nothing changes.
- Older 2/10 batch joined Dec's series → undo Dec is blocked until the 2/10 batch is undone.
- User edits child 4 after Jan matched it → undo Jan with `.keepEdited` keeps the edit;
  with `.removeEdited` restores `before_json`.
- Extrato scheduled PIX → future row; next extrato posted PIX → match.
- A recurring Netflix instance → match, not a new row.

## 7. Password-locked PDFs

Inter locks fatura PDFs with the first 6 digits of the CPF. Other banks may do the same.

- iOS: `PDFDocument(data:)`, then `isLocked` → `unlock(withPassword:)`.
- Android: `PDDocument.load(bytes, password)`; catch `InvalidPasswordException`.
- New error `ImportError.pdfPasswordRequired` (and `.pdfPasswordWrong`). The screen shows a secure
  text field: "This PDF has a password. Inter uses the first 6 digits of your CPF."
- The password lives only in a local variable for the unlock call. Never saved: not in
  UserDefaults/DataStore, not in the batch record, not in logs, not in crash reports, not in the
  `column_mapping` JSON. The text field is cleared on dismiss.
- After unlock, the engine reads all text right away into a `StatementDocument` and closes the
  PDF. Only that text is kept for the rest of the flow (§3 item 7). No later step unlocks the PDF
  again, so the user types the password once per import.
- Wrong password: say so, let the user try again. No retry limit is needed (it is local).
- Test: a unit test asserts the password string is not present in the plan, the batch record, or
  the log output.

## 8. Test data

We have no real bank PDFs yet. Real PDFs must never be committed.

### 8.1 What Arthur must provide

Per bank (lowered by Arthur on 2026-12-08, because the variant generator in §8.2 makes the rest):

- **Required: 1 real fatura and 1 real extrato.** Best: a fatura month that has parcelas, a
  purchase abroad and a refund; an extrato that prints a running balance.
- **Good to have:** files from a second person at the same bank, or another month that shows a
  case the first file did not have (extra or virtual card, refund, "próximas faturas").
- If the bank locks its PDFs: 1 locked PDF.
- Scanned PDFs: we make our own from fake PDFs (§8.2 item 5), none needed.
- **For §6.4 (scheduled rows):** if the bank prints scheduled payments in the extrato
  ("Lançamentos futuros", "Agendamentos"), 1 extrato that shows at least one. A friend can
  schedule a small PIX before downloading. The generator cannot make this block.
- Consecutive months are no longer required for faturas: the generator makes "next month"
  from one file.
  For BTG only, where Arthur has his own history, 2 real faturas in a row are used once to check
  that the generated "next month" matches what the bank really prints.

Banks (Arthur, 2026-12-01): **BTG, Nubank and Banco do Brasil.** These get bank profiles in step 5,
in this order: BTG, Nubank, Banco do Brasil. Corrected by Arthur on 2026-12-01: the bank he has
his own statements for, with real values and history, is BTG. Nubank and Banco do Brasil PDFs
come from friends, cleaned on their own device with the clean-up page (§8.3); their profiles
start when those files arrive. Notes:

- BTG first also tests Finova's BTG-specific card code early
  (`CreditCardService.repairBTGStatementAssignments`); BTG card cycles need extra tests.
- Arthur's own BTG PDFs, cleaned or not, are only read locally. Committed fixtures are fake copies
  of the layout with made-up values (§8.2).
- Nubank is next because its fatura has virtual cards and parcelas (§6.1b, §6.3). Until a Nubank
  file arrives, §6.1b is tested with a hand-made fixture.
- Other banks: the generic parser + the model jobs (§4.4) only. No profile in 1.8.0.

Where: a private folder OUTSIDE the repo, e.g. `~/FinovaPrivateFixtures/<bank>/`. Never in git.

### 8.2 How we build safe fixtures

**Rule (Arthur, 2026-12-09, replaces the earlier version of this section):** no bank PDF is ever
committed, cleaned or not, and no PDF from another person is committed. Every committed test
fixture is a FAKE PDF with made-up values: drawn by hand to copy a bank's layout, or generated by
code. This covers the variants under `fixtures/pdf/<bank>/` too. It holds for step 4 and every
later step.

1. **Real PDFs stay local.** Arthur's own PDFs and the friends' PDFs stay in
   `~/FinovaPrivateFixtures/<bank>/`, outside git. Tests may read them on Arthur's Mac only, and
   report counts and match / no-match. No value from them (names, CPF/CNPJ, agência/conta,
   amounts, dates) goes into git, a commit message or a test name.
2. **Base fixture = a fake copy of the layout.** For each bank, we build a fake PDF that copies
   the layout a real file showed us: the same column positions, header lines, section lines,
   totals and page breaks, with made-up names, card digits, amounts and dates. It is drawn by
   code (`SyntheticPDF` on iOS, `SyntheticPdf` on Android, or a script under
   `tools/pdf-fixtures/`). We write its expected-rows JSON by hand (date, title, amount, card
   section, parcela, kind). The §5 reconciler must agree with that JSON. The fake PDF and its JSON
   may be committed.
3. **Variant generator** (`tools/pdf-fixtures/variants`, step 3b). It runs on the FAKE base
   fixtures only, never on a real or cleaned PDF, with a fixed seed, and writes each variant with
   its own expected-rows JSON. Variants: new amounts; more or fewer rows (page breaks where the
   bank breaks pages); next month ("parcela n/m" becomes "n+1/m", a few new purchases); year turn
   (a December purchase on a January fatura). Output is committed under
   `fixtures/pdf/<bank>/variants/` and regenerated with the same seeds when a base changes.
   **What it cannot do:** invent a layout part the bank prints that no real file showed us (a
   purchase abroad with USD and IOF, a refund line, an extra card section, "próximas faturas").
   A test built on a guess tests the guess, so those cases wait until a real file shows the
   layout, and then get a fake copy.
4. Locked fixtures: a fake PDF encrypted with `qpdf --encrypt` and a fake password.
5. Scanned fixture: a fake PDF rendered to an image, with noise, wrapped back as a PDF.
6. A check script (run in tests and before commit) fails if any fixture text matches a CPF
   pattern (`\d{3}\.?\d{3}\.?\d{3}-?\d{2}`), a 16-digit card number, or words from a local
   deny-list of Arthur's real names.

### 8.3 Friends' PDFs: the clean-up page

**Where friends use it (2026-12-08):** https://mybudget-9ac94.web.app/limpar-pdf (Finova's website,
Firebase Hosting, `site/public/limpar-pdf`). Claude's artifact viewer gives no downloads to
viewers without a Claude account, so Arthur's friends could not save there. The website copy is
the same page; saving is a normal download and everything still runs on the device. The artifact
stays as a mirror whose save message links to the website. Deploy: `node
tools/pdf-cleaner/build.mjs <folder with node_modules> --site`, then `firebase deploy --only
hosting` from `site/` (a predeploy check stops it if the MuPDF file is missing).

Friends with BTG or Banco do Brasil accounts can help. They must not send real bank data. They
use a clean-up page, published as a private Claude Artifact that Arthur shares.

How it works (all in the friend's browser; the real PDF is never uploaded):

1. The friend picks the PDF (`<input type=file>`). A locked PDF asks for its password; it is used
   once in memory.
2. pdf.js reads every text piece and its position. It does NOT edit the bank's PDF (bank PDFs
   carry subset fonts, so new digits or letters may have no glyph).
3. The page writes a BRAND-NEW PDF with pdf-lib: same page sizes, each text piece drawn at the
   same place in a standard font. Lines, logos and images are not copied. Nothing of the old
   file comes along: no old text objects, no metadata (Info, XMP), no notes, forms, bookmarks or
   attachments.
4. Before drawing, it replaces:
   - CPF, card numbers, account/agência numbers, CEP, phone, email → random digits / fake text,
     the same fake for the same original (so card sections still match);
   - the words the friend types (name, street, city) → "FULANO", "RUA EXEMPLO", …;
   - every money amount (`1.234,56`), in one of two modes the friend picks:
     - **random** (default, Arthur 2026-12-01: "the total should change according to the values
       scrambled"): each ROW amount gets its own random factor (0.5–2.0). Every amount that is a
       sum of rows is then rebuilt from the new rows, so the file still adds up:
       running balances and "Saldo …" lines = old + one random offset (hides the opening
       balance) + the row changes so far; "Total …" = old + the row changes in its scope (rows
       since the previous total, or every row for a total printed ABOVE the rows) + the offset
       if a "Saldo" line is in that scope; "Total de débitos / créditos" = the same, counting
       only rows of that sign. Limit, minimum payment and other lines get their own random value.
       Every new amount is planned before anything is written, because faturas often print the
       total at the top.
       Limits: what is a row, a total or a balance is decided by the words on the line
       ("Total", "Saldo", a leading date), not by a bank profile; it follows the document order,
       so an extrato printed newest-first gets wrong balances. Self-check: the page recomputes the
       line-by-line balance chain on the original and on the clean text and warns if it held
       before and not after. Totals are not re-checked yet (that needs the §5 reconciler).
     - **scale**: every amount × k, one whole number from 2 to 5. Totals always stay exact, but
       it does NOT hide the amounts: every new amount is a multiple of k, so the common divisor
       gives k back. The page says so, and offers it only as a fallback.
5. **Leak check:** the page reads the NEW PDF back with pdf.js and searches it for every
   original CPF / card / account / long number it replaced and every word the friend typed.
   Any hit blocks saving and lists the hit.
   Limit: it can only find what it replaced. A name the friend did not type in is not replaced,
   so it is not caught. Extratos also carry OTHER people's names (PIX/TED payers and payees).
   So: the page requires at least the friend's own name; it lists every line with a name label
   (Titular, Nome, Favorecido, …) or a PIX/TED/transfer word under "read these lines before
   saving"; and the full clean text is one tap away. A person still has to read it.
6. The friend sees the original and the clean page side by side, then saves the clean PDF
   (Artifact `downloads` capability).

Limits:

- Scanned (image-only) PDFs have no text, so the page cannot clean them. It says so. We make our
  own scanned fixtures (§8.2 item 5).
- Not proven on real bank PDFs yet. A test page (spike) runs first on one of Arthur's own BTG
  PDFs. It reports how pdf.js splits the text (whole words vs single letters) and whether the
  rebuilt page keeps the columns. The full page and its estimate come after that test.
- Whether friends outside Arthur's Claude organization can open the link and save the file is
  not verified. Test with one friend first.

**Version 2: change the bank's PDF in place (spike, 2026-12-01).** Arthur pointed out that
version 1 gives a white page with plain text, so the importer is tested on a file that does not
look like the bank's. Version 2 (`tools/pdf-cleaner/redact-core.mjs`) keeps the original file:
MuPDF (WebAssembly build, npm `mupdf@1.28.6`) reads each character with its box, the same rules
pick the private values, MuPDF REDACTS them (deletes those glyphs from the page content, not a
white box over them), pdf-lib writes the new value in the same place in Helvetica, and the file is
saved in full (no incremental update) without metadata, annotations, forms, bookmarks,
attachments or encryption.
What it removes besides text, because the text rules cannot see inside it:
- **Every image.** A logo is harmless, but a boleto barcode, a Pix QR code, a signature or a
  scanned page is not, and the tool cannot tell them apart. So logos are lost too.
- **Payment-slip pages** (text like "linha digitável", "código de barras", "ficha de
  compensação", "Pix copia e cola", "QR code"): all images AND all vector drawing on that page,
  because boletos often draw the barcode as thin bars. The page's text is still cleaned and kept.
- Per page: `/Thumb` (a picture of the ORIGINAL page), `/Metadata`, `/PieceInfo`, `/Annots`.
- Objects nothing points to any more: pdf-lib keeps them in the file, so a last MuPDF save with
  garbage collection drops them. (The whole-file leak check found the old XMP this way.)
Leak check: page text (pdf.js) AND every decoded stream and string object in the saved file.
Tested on fake files (`test/redact-core.test.mjs`): untouched text keeps its original font; lines
and boxes survive outside payment-slip pages; the private values are replaced and the random
amounts still add up; a logo image, a page thumbnail, page and document XMP and a boleto page
(QR image + 40 barcode bars) all carrying private data leave nothing behind.
Not covered: a QR code or barcode drawn as vectors on a page WITHOUT payment-slip words stays.
Status (2026-12-01): Arthur chose MuPDF. The page (version 4) now cleans in place:
- MuPDF runs in the friend's browser. Its WebAssembly file (10.4 MB) is published WITH the
  artifact and fetched from it. The page's code libraries (mupdf.js, pdf.js, pdf-lib) and fonts
  load from public CDNs (jsDelivr, cdnjs, Google Fonts) at pinned versions, because the artifact
  frame only runs scripts from those hosts. The bank PDF and its text are never sent anywhere.
- The artifact is private until Arthur shares it from the page's Share menu.
- Integrity checks (version 11): all libraries load from jsDelivr at pinned versions with
  SHA-384 fingerprints (pdf-lib on its script tag; pdf.js and MuPDF's loader through an import
  map), and the page checks the MuPDF WebAssembly file's SHA-256 before running it. `build.mjs`
  computes the fingerprints from the package files, which were checked byte for byte against what
  jsDelivr serves (2026-12-02). Tested with tampered copies: a changed pdf.js or pdf-lib is
  blocked and the page says so; a changed MuPDF file is refused and the page falls back to
  version 1, which uses only the checked libraries. A browser too old to read "integrity" in an
  import map runs those modules without that check. Google Fonts CSS has no fingerprint (it
  carries no code).
- If the view cannot run WebAssembly, the page falls back to version 1 (new plain page) and says
  so on screen and in the report ("Modo").
- License: MuPDF is AGPL-3.0, so `tools/pdf-cleaner/` is AGPL-3.0 (`LICENSE.txt`). The page has a
  "Código-fonte e licença" section that shows its own source files (published with it) and links
  MuPDF's source. The Finova app is a separate program and is not covered.
- New values are drawn in Helvetica, so they look slightly different from the bank's font. They
  keep the original text color (Arthur saw white text on a dark band turn black; fixed in v6).
- Verified in a local browser (example bill, MuPDF path and forced fallback). NOT verified inside
  Claude's artifact viewer (WebAssembly, `downloads`) or on a real BTG PDF.

**Version 7 (2026-12-01): names hidden automatically, Finova's look.** Arthur asked that friends
type nothing. `tools/pdf-cleaner/words.mjs` keeps only words on a list of statement vocabulary
(labels like Total/Saldo/Fatura, payment rails like PIX/TED/COMPRA, months, bank and card-brand
names, generic shop types like Supermercado/Posto, street types, small function words). Every
other word becomes a pronounceable fake word of the same length and case: people's names,
streets, cities, merchants, PIX counterparties — including names nobody would think to type.
- The fake word comes from HMAC-SHA-256 with a 128-bit random key that the page keeps in the
  friend's browser. One friend's files stay consistent (the same store has the same fake name
  every month, which the installment matching in §6.3 needs). Whoever gets the file knows at
  least one real/fake pair (the friend's own name), but without the key cannot compute the fake
  for any other name, so names cannot be checked or mapped back. (Version 7 used a 32-bit hash,
  which one known pair could brute-force; replaced in version 8.)
- Cost: merchant names in friends' files are fake, so they cannot test category suggestions;
  an unknown label word becomes fake too (it shows in the preview).
- Known gap: a real word that is ALSO on the vocabulary list stays visible, for example a shop
  type in a merchant name ("POSTO", "LOJA", "SUPERMERCADO"), a bank or brand name that is also a
  common word ("Inter", "Next", "Original", "Express"), or "Mercado Pago". These reveal the kind
  of shop, not who the person is. ("central" was taken off the list in version 8.)
- Letter runs next to digits are replaced too ("MARIA123" → "VOMAJ123", "PAG*JOAO99" →
  "PAG*ZOFU99"); only text inside an email or joined by "_" is skipped (emails are handled by
  their own rule).
- New values are squeezed sideways (Tz, down to 25 %) to fit the width of the text they replace;
  the fallback path shrinks the font size instead (down to 35 %). So a new value usually fits;
  an extreme case past those limits can still touch the next word.
- Leak check for words is word-by-word on the page text and the file's string objects (not font
  programs, where a font named "Times" would match the word "times").
- Typing extra words is now optional and collapsed.
- The page uses Finova's design system (Colors, Lato, 48 px controls, 8/12 px corners), light only
  like the app.
- Fixed on the way: when two rules hit the same spot ("Conta 123456-7": account rule, then the
  long-number rule) the in-place path lost the label and separators; now the whole value is kept.

Code: `tools/pdf-cleaner/` — `clean-core.mjs` (the work), `page.html` (the page), `build.mjs`
(puts both cores into `dist/index.html` and copies the MuPDF .wasm and the source files into `dist/`; run it with the folder that holds `node_modules/mupdf@1.28.6`), `test/clean-core.test.mjs`
(runs on a fake bill: `node tools/pdf-cleaner/test/clean-core.test.mjs <folder with pdfjs-dist@4.10.38
and pdf-lib@1.17.1 in node_modules>`). Published as a private artifact on 2026-12-01:
https://claude.ai/artifact/WeiGjQA1XZUuXpDEihiAQA (version 11, in place with MuPDF, automatic names, integrity checks).

Tests:

- iOS: `FinovaTests` — golden tests per fixture (PDF → expected rows JSON + reconciliation result).
- Android: the parser is plain Kotlin and runs as JVM tests on the extracted line JSON. pdfbox and
  ML Kit parts run as instrumented tests on the existing emulator (no new emulators).
- Both platforms share the same expected-rows JSON files, so they must agree.

## 9. Steps and order

Each step ships to `feature/pdf-import` and is testable alone. The import screen stays hidden
until step 8. iOS and Android are done in the same step so they do not drift.

| # | Step | iOS | Android | Size |
|---|---|---|---|---|
| 0 | **Fix every CSV/Excel importer bug** in the audit list below (B1–B21) | yes | yes | L (about 1.5 weeks) |
| 1 | PDF open + password + text with positions + debug dump. No rows yet | PDFKit | pdfbox-android | M |
| 2 | Line builder + header reader + generic line parser + content fingerprint → `ImportPlan`. Extrato first | yes | yes | L |
| 3 | Reconciler + review banner + new row badges | yes | yes | M |
| 3b | Variant generator (§8.2 item 3): new amounts, more/fewer rows, next month, year turn; expected-rows JSON per variant | shared tool | shared tool | M |
| 4 | Fatura: header, year rule, payment line, card sections (adicional/virtual), card picker, statement routing, same-card dedupe, paid-statement note, apply with card link | yes | yes | L |
| 4c | Per-section card pick (§6.1b, "two DIFFERENT Finova cards"): each card section of one fatura goes on its own Finova card. Moved out of step 4 (Arthur, 2026-12-09): step 4 puts the whole fatura on one card, and only groups the rows by section | yes | yes | M |
| 4b | Multi-month: series create + match (§6.3), scheduled rows, recurring match (§6.4), apply/undo with `import_matched_rows` (§6.5) | yes | yes | L |
| 5 | Bank profiles: BTG (Arthur's own PDFs), then the top banks: Nubank, Itaú, Bradesco, Banco do Brasil, Caixa, Santander, Inter, C6 (PDFs of people Arthur knows, read locally only; committed tests use code-made fakes of each layout, §8.2) | yes | yes | S–M each |
| 6 | OCR fallback for scanned pages | Vision | ML Kit v2 | M |
| 7 | Model jobs (§4.4): rescue, second opinion, find sections + accuracy harness | iOS 26+ | — | L |
| 7b | Same model jobs on Gemini Nano phones, if 7 shows a gain | — | ML Kit GenAI | M |
| 8 | Turn on the import screen, "Open in Finova" from the share sheet, per-bank rules learned on the phone, opt-in match count, the bank list with accuracy (below), copy, release notes | yes | yes | S–M |
| 9 | **Next version, not 2.0.** Opt-in layout-rule sharing (Arthur, 2026-12-09): the user can share a bank rule the phone learned. Before sending, the user sees the exact rule. A rule may hold only column positions, date and number formats, and words from a fixed list of bank labels ("Saldo", "Total desta fatura"…); all other text is dropped. We review each rule before shipping it to all users. Needs its own safety check before it starts | yes | yes | M |

Sizes: S = about 1 day, M = 2–3 days, L = about 1 week, with AI help. The real limit is test PDFs
and Arthur's review time, not code.

Step 8 detail — banks, learning on the phone, and accuracy (Arthur, 2026-12-09). This replaces
the earlier "Help improve this bank → website cleaner" idea: users will not trust sending bank
PDFs, so the app never asks them to.

1. **A general reader for any bank, and it learns on the phone.** The general reader (§4) tries
   any bank's PDF. When the user fixes rows in review (title, category, sign, a skipped or
   unread row), the app saves the fix as a rule for that bank, ON THE PHONE ONLY, and uses it on
   the next PDF from the same bank. Nothing leaves the phone. (Exact rule shape is designed in
   step 8; it extends the merchant rules the CSV import already keeps.)
2. **Top banks covered by us.** Nubank, Itaú, Bradesco, Banco do Brasil, Caixa, Santander, Inter
   and C6 (plus BTG, Arthur's own bank) get profiles from PDFs of people Arthur knows. Those PDFs
   stay outside git in `~/FinovaPrivateFixtures/<bank>/` and are read only on Arthur's Mac.
   Committed tests use code-made fakes of each layout, as §8.2 says.
3. **Accuracy per bank: an opt-in, tiny count.** If the user turns it on, the app sends one
   message per statement with exactly these fields: bank id, kind (extrato or fatura), "matched:
   yes/no", app version. "Matched" is the §5 reconciler's result: yes when its status is Match
   (for an extrato that is the balance chain or the in/out totals the statement prints; for a
   fatura, the bill total), no when it is Mismatch. A statement that prints no total sends
   nothing. No document, no text, no names, no amounts, no dates, no user id. Example:
   `{"bank":"nubank","kind":"fatura","matched":true,"app":"2.0.0"}`. The setting shows this
   exact text before the user turns it on, and says that, like any internet request, the
   phone's IP address goes with it (see below). Default: off.
   - **One count per statement.** The phone keeps the content fingerprints (step 2) of the
     statements it already counted, on the phone only. Importing, undoing and importing the same
     statement again sends nothing the second time.
   - **Where it is sent — DECIDED (Arthur, 2026-12-09): option A.** Option B is kept below only
     as the reason it was not chosen.
     - **Option A (chosen): one small Cloud Function in the repo's existing `functions/`.**
       A plain HTTPS POST. It needs no Firebase SDK call and no login. Firebase App Check (it
       proves the request comes from the real app, with no user id) is required. Arthur approved
       "a per-install limit". An App Check token is NOT an install: it lasts about an hour and
       refreshes by itself, so a limit per token resets every hour. A real per-install limit
       would need a device id, which breaks the no-identifier promise. **Proposal, to confirm
       with Arthur:** (a) App Check limited-use tokens with replay protection: the app gets a
       fresh one-time token for each count, and the function refuses a token it has seen, so a
       copied request cannot be sent again; and (b) caps in the function: at most N counts per
       bank per day across all users (proposal: 500), and a global cap per day. Counts over a cap
       are dropped, not stored. The function rejects unknown bank ids, unknown kinds and app
       versions that do not exist. It adds 1 to an aggregate counter in Firestore,
       `importAccuracy/{bank}_{kind}` (fields: matched, notMatched, and the same two per app
       version), and keeps no row per message. Every request also carries the phone's IP
       address and a User-Agent (OS and app build): that is how the internet works, and under
       LGPD an IP is personal data. The function never reads, logs or stores them; its own logs
       write nothing about the request; and the Cloud Run request log for the function is
       turned off with a Cloud Logging exclusion filter. Google still sees the IP while it
       carries the request, as with any request the app makes today (Auth, Remote Config).
       A scheduled function copies the totals into a Remote Config parameter once a day; both
       apps already read Remote Config. No new SDK beyond App Check.
     - **Option B (not chosen): Firebase Analytics custom event.** Ready dashboards, but it adds the
       Analytics SDK to both apps, and that SDK sends its own fields (an app instance id, device
       model, country) on top of ours, and keeps them. More is sent than the user saw. Not
       chosen.

4. **The in-app bank list stays.** One list, in alphabetical order, every bank with the same
   weight, each with its accuracy figure. No link to a website and no upload. A gentle line under
   the list: "Fix rows in review to help the app learn your bank." Under it: "Bank not here? Try
   your PDF anyway. The general reader works with most bills." Wording so a low number does not
   look broken:
   - Which figure shows — DECIDED (Arthur, 2026-12-09): with 30 or more user counts, the user figure ("18 of 20 bills
     matched the total"). With fewer than 30 user counts, our own test-file score from committed
     fakes and variants (§8.2), labelled as tests ("19 of 20 test bills matched"). With fewer
     than 5 test files and fewer than 30 user counts, no number: "New".
   - Show a count, not a bare percent. A count shows how small the sample is.
   - Never "broken", "poor" or a red colour. The only labels are the ones in the decided rule
     above: the users' number, the test score marked "tests", or "New". (The earlier levels
     "Tested a lot / Tested / Still learning" are dropped.)
   - pt-BR copy is agreed with Arthur before step 8 ships.
   **Where the list shows — DECIDED (Arthur, 2026-12-09):** a "Supported banks" row on the start
   screen of the PDF import. (A "See supported banks" link when a PDF reads no rows is still only
   a proposal.)
5. **2.0 ships counts only — DECIDED (Arthur, 2026-12-09).** Rules the phone learns are never
   shared in 2.0. Sharing them is step 9 below, in the next version.

Step 8 detail — "Open in Finova": bank apps usually SHARE a PDF. iOS: add a PDF document type /
share extension entry. Android: an `ACTION_VIEW` / `ACTION_SEND` intent filter for
`application/pdf`. Both open the same import flow.

### The Excel bug to fix in step 0

Symptom: an Excel cell stored as TEXT, like `"-120,50"`, imports as -12,050.00.

Cause: for any workbook, the engine forces the US number format on the whole amount column:

- iOS `Finova/Sources/Core/Services/Import/CSVImportEngine.swift:112` — `schema.numberFormat = .enUS`
- Android `android/.../domain/importer/CsvImportEngine.kt:39` — `schema.copy(numberFormat = NumberFormatSpec.EnUS)`

That is right for NUMBER cells (the readers write them as `-120.5`). It is wrong for TEXT cells
(shared strings in XLSX, `LABEL`/`LABELSST` in XLS), which keep the bank's own `-120,50`. Under
`.enUS` the comma is read as a thousands separator.

Fix:

1. The workbook readers mark each cell as number or text (`XLSXReader.swift` `t="s"`/`inlineStr`;
   `XLSReader.swift` `labelSST`/`label` vs `number`/`RK`; the same in Android `Spreadsheets.kt`).
2. If every amount cell is a number cell → keep `.enUS` (today's behaviour).
3. If the amount cells are text → infer the format from the text, as the CSV path does.
4. If a column mixes both → convert number cells to text in the inferred format, then infer.
5. Tests: XLSX and XLS with text `-120,50`, `1.234,56`, number `-50.5`, and a mixed column.

This is **B1** in the list below.

### Step 0 audit list (CSV/Excel importer, iOS + Android, 2026-12-01)

How this list was made: two read-only audits traced each code path end to end on
`release/v1.7.0` (tip `90e4f706`). Nothing was run. Each bug has a status:

- **Confirmed** = the audit traced it, and I re-read the key lines myself.
- **Traced** = the audit traced it; I did not re-read it.
- **Not confirmed** = suspected, or one platform was not checked. Step 0 checks it first and
  drops it if it is not real.

Paths: iOS files are under `Finova/Sources/Core/Services/Import/` unless shown in full. Android
files are under `android/app/src/main/java/com/arthurrios/finova/`. Line numbers are on
`90e4f706`.

Every fix gets a unit test on both platforms with the same input file (shared fixtures in the
test folders, all fake data).

#### High: wrong money, lost rows, or doubled rows

**B1. Excel text cell `-120,50` reads as -12,050.00.** Confirmed (above).

**B2. Rows narrower than the usual row width disappear without a trace.**
- Symptom: XLSX `Data | Desc | Débito | Crédito`. Debit rows have no last cell, so they have 3
  cells; credit rows have 4. Only rows with the most common width are kept. All credit rows and
  the header vanish. They are not even listed as "could not be read". With the header gone, the
  debit column can become a plain amount column, and every expense imports as income. Same for a
  CSV row with an unquoted `;` in the description.
- iOS: `Spreadsheet/XLSXReader.swift:298`, `Spreadsheet/XLSReader.swift:350` (rows end at the
  last cell that has a value), `Inference/SchemaInferencer.swift:76` (keeps modal width only).
- Android: `domain/importer/Spreadsheets.kt:217-223` and `:447-451`,
  `domain/importer/SchemaInferencer.kt:65`, `domain/importer/CsvImportEngine.kt:52`.
- Fix: pad workbook rows to the sheet width (header width or widest row). In CSVs, show rows with
  the wrong width as failed rows with `RowError.shortRow` (it exists, but nothing produces it).
- Test: the XLSX above with more debits than credits; a CSV with one broken row.
- Status: Traced (both audits found it independently).

**B3. Debit and credit are swapped when the headers are not recognised.**
- Symptom: no header, or headers like "Out" / "In". The LEFT column becomes credit. Banks almost
  always put debit first, so every sign is inverted. It is scored "proof", so the user is not
  asked, and the mapping screen has no debit/credit picker to fix it.
- iOS: `Inference/SchemaInferencer.swift:339-341`. Android: `domain/importer/SchemaInferencer.kt:262-264`.
- Fix: default to debit first; score the direction `.weak` when no header decides it; add debit
  and credit pickers to the mapping screen (see B10).
- Test: an unlabeled two-column file; "Paid out / Paid in".
- Status: Confirmed (I read both lines).

**B4. A balance column that is filled only on some rows is read as a debit/credit pair.**
- Symptom: transaction rows fill only "Valor"; "SALDO DO DIA" rows fill only "Saldo". Each row
  fills one of the two, so the pair test passes. Saldo becomes debit and Valor becomes credit:
  every daily balance imports as an expense, and every transaction as income.
- Android: `domain/importer/SchemaInferencer.kt:261-271`, `:314-324`.
- iOS: the same pair logic (`Inference/SchemaInferencer.swift:338`). The iOS audit reached the
  same result through B2.
- Fix: a column whose header says balance ("Saldo") or amount ("Valor") never joins a
  debit/credit pair. Lines like "SALDO DO DIA" are skipped as rows.
- Test: a Valor | Saldo file with daily balance rows.
- Status: Traced on Android. Not confirmed on iOS as a separate path.

**B5. Identical twin rows that are already in the ledger: one is imported again.**
- Symptom: the ledger has two identical R$ 8,00 coffees. A new export of an overlapping period
  (new bytes) holds both. Row A is an exact duplicate (left out). Row B is checked against the
  in-file twins FIRST, marked "twin in file", and is included. Result: 3 coffees.
- iOS: `Plan/ImportPlanner.swift:221` runs before the ledger match at `:225`;
  `Matching/DuplicateIndex.swift` keeps one id per key. Android: `domain/importer/ImportPlanner.kt:132-135`.
- Fix: count-aware matching. Each file row uses up one matching ledger row. Only rows beyond the
  ledger count are new.
- Test: ledger with 2 twins, file with 2 twins (0 new); file with 3 twins (1 new).
- Status: Confirmed (I read both).

**B6. A card's next installment is left out as an exact duplicate.**
- Symptom: card files date every installment on the purchase day. Last month "MAGALU 1/10
  -100,00 05/07" was imported. This month's "MAGALU 2/10 -100,00 05/07" cleans to the same title,
  date and amount, so it is excluded by default.
- Android: `domain/importer/Titles.kt:69-78` (strips `n/m`), `domain/importer/ImportPlanner.kt:130-135`.
- iOS: `Normalization/TitleCleaner.swift` (`extractInstallmentHint` strips it) and the same key
  in `Plan/ImportPlanner.swift`.
- Fix: put the `n/m` hint in the exact-match key. For card files, use the series matching from
  §6.3.
- Test: the two lines above.
- Status: Traced on Android. Not confirmed on iOS (same design; not traced line by line).

**B7. iOS re-plan (after every mapping screen) reads the file wrong.**
- Symptom: `replan` re-reads the bytes as CSV text.
  - Workbooks: zip/OLE2 bytes are decoded as Latin-1 garbage. The user gets an "unterminated
    quote" alert, or a review of garbage rows with Apply off. Workbooks reach the mapping screen
    often (any single amount column with no balance).
  - CSVs that needed the delimiter retry in `makePlan` (for example a Google Sheets export
    `15/07/2026,MERCADO,"-120,50"`): `replan` sniffs `;` again, every row is one cell, every row fails.
  - Files that start with `sep=;`: line numbers (and so fingerprints) differ by one between
    `makePlan` and `replan`.
- iOS: `CSVImportEngine.swift:138-143`. Android: not affected (`CsvImportEngine.replan` re-uses
  `readTable`).
- Fix: `makePlan` returns its rows; `replan` re-uses them and never re-reads bytes. This also
  fits the PDF path (§3 item 7).
- Test: XLSX → mapping → review; the Google Sheets CSV → mapping → review.
- Status: Confirmed (I read this code in full when writing §3).

**B8. A failed apply: the error is hidden, and Apply again imports rows twice.**
- Symptom (both): apply writes in chunks (iOS 200, Android 100). A database error in chunk 4
  leaves chunks 1–3 written and the batch marked failed. Apply stays on with the same plan, so a
  retry writes those rows again. Rows of a failed batch do not count as "already imported" later.
- iOS also hides the error: `onError` sets the failed state, then `onPlanUpdated` reloads and
  hides it. More than 1,000 rows (`tooManyRows`) shows nothing at all.
- iOS: `Scenes/DataImport/ImportReview/ImportReviewViewModel.swift:270-271`, `Apply/ImportApplyService.swift`.
- Android: `data/repo/ImportRepository.kt:77-97`, `ui/importer/ImportViewModel.kt:250`,
  fingerprint query in `ImportEntities.kt:84` (counts only `applied` batches).
- Fix: after a failure, remove the rows written so far (the existing undo path), then show the
  error and keep Apply on. Count `failed` batches' rows as imported until removed. Show
  `tooManyRows` with the numbers.
- Test: inject a failure in chunk 2; retry; expect no doubles. 1,001 rows shows the message.
- Status: Confirmed (I read both).

#### Medium: wrong result in some files, or a screen the user cannot fix

**B9. Excel-saved CSVs with a preamble lose header detection.**
- Symptom: Excel pads every line with `;`, so "Extrato;;;;" has the same width as data. The
  header check looks only at the first row (the preamble), finds no header, and the real header
  becomes a failed data row. All header hints are lost (feeds B3, B4). `preambleRows` is computed
  but nothing uses it.
- iOS: `Inference/SchemaInferencer.swift:76-82`. Android: `domain/importer/SchemaInferencer.kt`
  (same design).
- Fix: skip leading rows whose non-empty cells are fewer than half the width; look for the header
  in the first 10 rows by keywords; use `preambleRows`.
- Test: a CSV with 3 padded preamble lines.
- Status: Traced on iOS; I confirmed `preambleRows` has no reader. Not confirmed on Android.

**B10. The mapping screen cannot fix what it asks about.**
- Symptom: there is no picker for debit, credit, D/C flag column, number format or header row.
  Choosing "indicator column" on a file with no flag column makes every row income. "Separate
  debit/credit" on a single-amount file fails every row with a wrong "unparseable amount" message.
  `setColumn(.amount)` does not clear old debit/credit roles. The flag check is not
  accent-folded: "DÉBITO" never equals "DEBITO", so those rows count as income.
- iOS: `Scenes/DataImport/ImportMapping/ImportMappingViewModel.swift:118-130`, `Plan/ImportPlanner.swift:148-158`.
- Android: `ui/importer/ImportScreens.kt:354-445`, `domain/importer/ImportPlanner.kt:88-89`,
  `domain/importer/SchemaInferencer.kt:198-199`.
- Fix: add the missing pickers; only offer sign options the chosen columns support; fold accents
  in the flag check; clear conflicting roles.
- Test: each sign option on each file shape; a "DÉBITO" flag file.
- Status: Traced.

**B11. The number format is marked "confirmed by the user" without being shown.**
- Symptom: amounts like `12.5`, `23`, `1.500` cannot prove the format, so it falls back to the
  phone's locale. On a pt-BR phone `12.5` becomes R$ 125,00; on an English phone `1.500` becomes
  R$ 1,50. The mapping screen has no number-format field, yet `replan` marks it proven and
  removes the `ambiguousNumberFormat` warning.
- iOS: `CSVImportEngine.swift:151`, `Inference/AmountParser.swift:177-180`.
- Android: `domain/importer/ResolvedSchema.kt:67-72`, `domain/importer/AmountParser.kt:125-128`.
- Fix: add a number-format choice with a live preview of 3 amounts; mark it proven only if the
  user saw it.
- Test: both example files on both phone locales.
- Status: Confirmed on iOS line 151 (I read it). Traced on Android.

**B12. A date+description column ignores the chosen date format.**
- Symptom: in a column like "07/15/2026 MERCADO", each row tries dd/MM first, row by row. In an
  MM/dd file, "07/05/2026" becomes 7 May and "07/15/2026" becomes 15 July. The user's choice does
  nothing. On iOS, failed fused rows always say "unparseable date", even when the amount failed.
- iOS: `Plan/ImportPlanner.swift:100-101`, `Inference/DateFieldParser.swift:239-245`, `failureReason` at `:181`.
- Android: `domain/importer/ImportPlanner.kt:53-56`, `domain/importer/DateFieldParser.kt:139-150`.
- Fix: parse the leading date with `schema.dateFormat`; infer that format from all rows first.
- Test: an MM/dd fused file.
- Status: Confirmed (I read the iOS fused path in §3 work). Traced on Android.

**B13. iOS undo can leave rows behind and still say it worked.**
- Symptom: `try? transactionRepo.deleteBatch` hides errors; a throw half way leaves rows live, but
  the batch is set to rolled back, and it cannot be undone again.
- iOS: `Apply/ImportRollbackService.swift:171`. Android: no such bug found.
- Fix: catch the error; keep the batch undoable; report the rows left.
- Test: inject a delete failure half way.
- Status: Confirmed (I read line 171).

**B14. Android review screen is a dead end after the app is killed in the background.**
- Symptom: the import state lives only in memory. The restored review screen draws nothing, and
  back only opens a dialog that is never drawn. The user cannot leave.
- Android: `ui/importer/ImportScreens.kt:489-490`. iOS: not checked.
- Fix: when there is no plan, go back to import history.
- Test: Compose test with an empty state.
- Status: Confirmed (I read the lines). That Android restores this screen is assumed.

**B15. XLS: all sheets mixed into one; formula text results are empty.**
- Symptom: an `.xls` with 2 sheets: cells of sheet 2 overwrite sheet 1 and add rows. A
  description made by a formula is blank (the `STRING` record 0x0207 is not read).
- iOS: `Spreadsheet/XLSReader.swift:215-231` (sheets), `:316` (formula text).
- Android: `domain/importer/Spreadsheets.kt:432-436` (formula text). Sheets: not checked on Android.
- Fix: read only the first sheet with data (as XLSX does); handle `STRING` after `FORMULA`.
- Test: 2-sheet XLS; XLS with a formula description.
- Status: Traced on iOS; formula text traced on Android; Android sheets not confirmed.

**B16. XLSX/XLS date column with some times at exactly midnight cannot be read in full.**
- Symptom: midnight values render as `dd/MM/yyyy`, others as `dd/MM/yyyy HH:mm`. No single
  format fits all, so the file goes to mapping, and either choice fails half the rows. A time like
  23:59:45 can round to `24:00`, which never parses.
- iOS: `Spreadsheet/XLSXReader.swift:282`, `Inference/DateFieldParser.swift:171-174`. Android: not checked.
- Fix: render workbook date cells as date only (`dd/MM/yyyy`); the time is not used.
- Test: a column with midnight and non-midnight values.
- Status: Traced on iOS. Not confirmed on Android.

#### Low

**B17. 1904 date system ignored: dates 4 years and 1 day early.**
- iOS: `Spreadsheet/SpreadsheetReader.swift:68-82`. Android: `domain/importer/Spreadsheets.kt:41-45`.
- Fix: read `workbookPr date1904` (XLSX) and `DATEMODE` 0x0022 (XLS).
- Test: a 1904 workbook.
- Status: Confirmed (no `date1904` or `0x0022` anywhere in either importer).

**B18. iOS orphan sweep would delete rows the user chose to keep; it is never called.**
- Symptom: `sweepRolledBackImportOrphans` deletes every row of a rolled-back batch, including
  rows kept on purpose by `.keepEdited`, with a raw `DELETE` (no notification or statement
  clean-up). `ImportOrphanSweep.runIfNeeded` and `runDeferredRollbacks` have no callers, so a
  batch in `rollbackDeferred` would stay there forever.
- iOS: `Finova/Sources/Core/Database/DBHelper.swift:6080`, `Apply/ImportOrphanSweep.swift`.
- Fix: skip kept rows; delete through the repository; call the sweep and deferred rollbacks at
  launch, or remove them.
- Status: Confirmed that there are no callers (I searched). The delete rule is traced.

**B19. Android undo could delete a row the user turned into a recurring series.**
- Symptom: the undo snapshot leaves out `isRecurring`, `hasInstallments`, `parentTransactionId`,
  so such a row looks unedited and is deleted.
- Android: `domain/importer/ImportBatch.kt:67-68`. iOS uses `updated_at` and keeps it.
- Fix: add those fields to the snapshot.
- Status: Not confirmed (depends on whether conversion keeps the row id).

**B20. A row with both debit and credit filled loses its credit.**
- Symptom: debit wins; credit is dropped. `RowDecision.debitAndCreditBothSet` exists but is
  never produced.
- iOS: `Plan/ImportPlanner.swift` `signedCents`, `.separateDebitCredit` case. Android:
  `domain/importer/ImportPlanner.kt:79-83`.
- Fix: produce `.needsDecision(.debitAndCreditBothSet)`.
- Test: one row with both.
- Status: Confirmed on iOS (I read it). Traced on Android.

**B21. Android review row ignores the user's income/expense choice in its display.**
- Symptom: after the user flips the type, the row still shows the old sign and colour. The saved
  row and the total are right.
- Android: `ui/importer/ImportScreens.kt:697-699`.
- Fix: show the resolved type.
- Status: Traced.

**Also found (not a bug, clean-up):** the "needs a decision" rows and the sign prompt on the
review screen can never appear. Weak date or sign confidence always sends the file to mapping
first, and `replan` marks both as proven. Step 0 either removes this code or makes mapping stop
marking unseen fields as proven (B11), which brings it back to life. Recommended: the second.

**Checked and fine:** RK/MULRK, SST CONTINUE, shared-string rich text, Excel serial dates and the
1900 leap-year bug, trailing minus / D-C suffix / parentheses in amounts, noon anchoring and DST,
2-digit years, overrides keyed by fingerprint, the 1,000-row cap checked before writing, and
`reconcileInterrupted`.

## 10. Decisions (Arthur, 2026-12-01)

- **Q1 Installments:** option B, extended. An import works across past and future months. It
  creates future parcelas, and later faturas match them (§6.3–6.5, step 4b).
- **Q2 Banks:** BTG, Nubank and Banco do Brasil (§8.1, step 5).
- **Q3 CSV/Excel:** fix every importer bug in step 0. Audit list in §9.
- **Q4 AI step:** keep it, to raise accuracy (§4.4, steps 7 and 7b).

## 10b. Decisions (Arthur, 2026-12-09)

- **Fixtures:** no bank PDF is ever committed, cleaned or not, and no PDF from another person.
  Committed fixtures are fakes with made-up values (§8.2).
- **Banks (replaces Q2):** BTG (Arthur's own), then the top banks Nubank, Itaú, Bradesco, Banco
  do Brasil, Caixa, Santander, Inter and C6, from PDFs of people Arthur knows, kept outside git
  (step 5, step 8 item 2). Any other bank: the general reader.
- **Step 4:** one Finova card per fatura; per-section card picking moved to step 4c.
- **No uploads:** the app never asks users to send bank PDFs. Fixes made in review become
  per-bank rules on the phone only (step 8 item 1).
- **Accuracy count:** opt-in, sent to a small Cloud Function with App Check, never logging or
  storing the IP or device details (step 8 item 3).
- **Bank list:** a "Supported banks" row on the PDF import start screen, every bank with the
  same weight (step 8 item 4).
- **Number rule:** 30+ user counts → the users' number; fewer → our test score marked "tests";
  fewer than 5 test files and fewer than 30 user counts → "New".
- **Rule sharing:** 2.0 ships counts only. Opt-in layout-rule sharing is step 9, next version.

Open questions:
- The rate limit for the count: limited-use App Check tokens plus per-bank and global daily
  caps (step 8 item 3). To confirm with Arthur.
- A "See supported banks" link when a PDF reads no rows (step 8 item 4). Proposal only.

## 11. Risks

- **Layouts change.** Banks change PDF layouts without notice. The generic parser and the
  reconciler warning limit the damage: the user sees the mismatch.
- **Two columns on one page** (some faturas print two card holders side by side). The line builder
  must split by x before it joins by y. Covered by fixtures once we have one.
- **pdfbox-android size and speed** on old phones. Measure in step 1. Cap pages (for example 40).
- **OCR misreads** `1` vs `7`, `,` vs `.`. Reconciliation catches most. OCR rows are always marked.
- **A wrong parcela read creates many wrong rows** (10 instead of 1). Guards: the series preview on
  the review screen ("creates parcelas 3–10"), the check against "próximas faturas" (§6.4), and
  one-tap undo of the whole batch.
- **Partial series** (children `1…n-1` missing) are new to Finova. The repair passes must be
  checked first (§6.3 step 3).
- **Card statement totals in Finova** may differ from the bank (Finova rules for credits and
  rollovers, see the statement-credit-rollover decision). Show both numbers; do not force them equal.
