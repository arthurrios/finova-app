# PDF import plan — Finova 1.8.0

Status: draft for Arthur's approval. Nothing is built yet.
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

The deterministic parser is the product. Every user gets it. The model is a small extra on iOS 26+.
We can cut the model step without losing the feature.

What users get:

- **iOS 17.6–25 and most Android phones:** full PDF import. Text PDFs and scanned PDFs (OCR).
  Lines the parser cannot read are listed on the review screen as "not read", with the raw text,
  so the user knows they exist.
- **iOS 26+ with Apple Intelligence:** the same, plus the model tries to rescue those "not read"
  lines. Rescued rows get a "found by AI — check" badge.
- **Android with Gemini Nano:** nothing extra in 1.8.0. Few phones have it, and the ML Kit GenAI
  Prompt API is still early. We look again after 1.8.0.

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

Same rules as `FoundationModelsCategorizer`: check availability at call time, small batches,
a fixed time budget (about 8 s), and never block the review screen.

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

### 6.3 Installments ("parcela 3/10")

`TitleCleaner` already finds the `n/m` hint. Today it is only a warning
(`.installmentHintIgnored`).

Plan for 1.8.0:

- Each installment line imports as ONE card charge on this statement, with the hint kept in the
  title ("Loja X 3/10").
- Duplicate check: if Finova already has a series for this card with the same total count, same
  amount, and installment `n` on this statement, mark the row as an exact duplicate (excluded by
  default). This is the common case: the user added the purchase in Finova on the day.
- We do NOT create the other 7 future installments in 1.8.0. See open question Q1.

### 6.4 Apply changes

`ImportApplyRequest` gets an optional `cardLink { creditCardId, statementId }`.
`ImportApplyService` sets `creditCardId` / `statementId` on each row model, then recalculates the
statement total. iOS and Android both. The undo service already deletes by batch, so undo works.
After undo, recalculate the statement total again.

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

For each bank we want to support (start with the ones Arthur and people close to him use):

- 2 faturas from different months (one with installments, one with an international purchase or
  a refund if possible).
- 2 extratos (one with a running balance, if the bank prints it).
- 1 locked PDF if the bank locks them (Inter).
- 1 photo/scan PDF of any statement (for OCR).

Priority banks: Nubank, Itaú, Inter first. Then Bradesco, Banco do Brasil, Caixa, Santander, BTG.

Where: a private folder OUTSIDE the repo, e.g. `~/FinovaPrivateFixtures/<bank>/`. Never in git.

### 8.2 How we build safe fixtures

1. A local tool `tools/pdf-fixtures/dump` reads a real PDF and writes its text layer with
   positions to JSON. This runs on Arthur's Mac only. Its output is still private.
2. A redaction step replaces names, CPF, card numbers, addresses, account/agency numbers, and
   merchant names with fakes. It scales amounts by a fixed random factor and recomputes totals
   and balances, so reconciliation stays true.
3. A generator writes a new PDF from the redacted JSON with the same layout (same x/y positions,
   similar font). These generated PDFs are the committed fixtures.
4. Locked fixtures: encrypt a generated PDF with `qpdf --encrypt` and a fake password.
5. Scanned fixture: render a generated PDF to an image, add noise, wrap it back as a PDF.
6. A check script (run in tests and before commit) fails if any fixture text matches a CPF
   pattern (`\d{3}\.?\d{3}\.?\d{3}-?\d{2}`), a 16-digit card number, or words from a local
   deny-list of Arthur's real names.

Arthur reviews each generated fixture once before it is committed.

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
| 0 | **Fix the Excel text-cell bug** (below) + any other CSV bugs Arthur names | yes | yes | S |
| 1 | PDF open + password + text with positions + debug dump. No rows yet | PDFKit | pdfbox-android | M |
| 2 | Line builder + header reader + generic line parser + content fingerprint → `ImportPlan`. Extrato first | yes | yes | L |
| 3 | Reconciler + review banner + new row badges | yes | yes | M |
| 4 | Fatura: header, year rule, payment line, card sections (adicional/virtual), card picker, statement routing, same-card dedupe, paid-statement note, apply with card link | yes | yes | L |
| 5 | Bank profiles for the banks we have PDFs for (one PR per bank) | yes | yes | S each |
| 6 | OCR fallback for scanned pages | Vision | ML Kit v2 | M |
| 7 | (Optional) Model rescue of "not read" lines | iOS 26+ only | — | M |
| 8 | Turn on the import screen, "Open in Finova" from the share sheet, copy, release notes | yes | yes | S |

Sizes: S = about 1 day, M = 2–3 days, L = about 1 week, with AI help. The real limit is test PDFs
and Arthur's review time, not code.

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

## 10. Open questions for Arthur

**Q1. Installments on a fatura.** A line says "Loja X 3/10".

- A. Import only this month's charge (one row). Recommended. Safe and simple. Future months come
  with future faturas.
- B. Import it and also create the 7 future installments. More useful, but future faturas then
  hit duplicate checks, and a wrong read creates 7 wrong rows.

I recommend A for 1.8.0.

**Q2. Which PDFs can you get?** Which banks can you (or people close to you, with their OK)
export both a fatura and an extrato from? This sets the order of step 5.

**Q3. What else was broken in the CSV/Excel importer** in 1.6.0, besides the Excel amount bug? It
all goes in step 0.

**Q4. Model step (step 7).**

- A. Keep it as an optional last step; cut it if time is short. Recommended.
- B. Skip it in 1.8.0.

I recommend A.

## 11. Risks

- **Layouts change.** Banks change PDF layouts without notice. The generic parser and the
  reconciler warning limit the damage: the user sees the mismatch.
- **Two columns on one page** (some faturas print two card holders side by side). The line builder
  must split by x before it joins by y. Covered by fixtures once we have one.
- **pdfbox-android size and speed** on old phones. Measure in step 1. Cap pages (for example 40).
- **OCR misreads** `1` vs `7`, `,` vs `.`. Reconciliation catches most. OCR rows are always marked.
- **Card statement totals in Finova** may differ from the bank (Finova rules for credits and
  rollovers, see the statement-credit-rollover decision). Show both numbers; do not force them equal.
