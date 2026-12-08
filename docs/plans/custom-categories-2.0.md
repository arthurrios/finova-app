# Custom categories (Finova 2.0): plan, iOS + Android

Status: plan only. Arthur answered the questions on 2026-12-08 (§5). No app code changed. Written 2026-12-08 on `claude/custom-categories-plan-6c67a6`,
which sits on top of `feature/usd-wallet` (8a08ddb3). Line numbers are from that commit.

Arthur's decision (option A): a user can create categories (name, icon, colour) and can rename, hide and
reorder the 27 default ones. The defaults stay as the starting set, so a new user still gets a ready
budget. Budgets, allocations, charts, tags and filters treat a custom category exactly like a default.
Tags stay the only way to group categories.

---

## 0. The idea in one paragraph

Today a category is a Swift/Kotlin `enum`. The database already stores a **plain text key** per row
(`"market"`, `"meals"` …), not the enum. So the plan is: add a `Categories` table whose stable id **is
that same text key**. The 27 defaults are seeded with their current keys, so every existing transaction,
allocation, tag link and wallet entry keeps pointing at the right row without one byte of data changing.
A new category gets a new key (`"custom_<uuid>"`). The code stops asking the enum "which categories
exist?" and asks one `CategoryCatalog` instead. The enum stays, renamed `BuiltInCategory`, only for the
few defaults that have special meaning (credit card, transfer, salary, miscellaneous).

---

## 1. What the code says today

### 1.1 The stored value is the key, not the raw value

| Fact | Where |
|---|---|
| `enum TransactionCategory: String, CaseIterable, Codable`, 27 cases. `rawValue` is the **localization key** (`"category.market"`); `key` is the **case name** (`"market"`), and `key` is what the DB stores. | iOS `Finova/Sources/Core/Repositories/TransactionRepository/TransactionModel.swift:350-460` |
| DB read is lenient: empty → miscellaneous; then match `key`; then `rawValue`; then case-insensitive; then strip `category.`; **else silently miscellaneous**. | `TransactionModel.swift:282-313` (`UITransactionData.init(from:)`) |
| The `Codable` path is strict: an unknown key **throws**. | `TransactionModel.swift:118-126` |
| Android mirrors it: `enum class TransactionCategory(val key: String)`, same 27 keys, same lenient `fromKey` with miscellaneous fallback. | `android/app/src/main/java/com/arthurrios/finova/domain/model/Enums.kt:26-75` |

So the brief's "fixed IDs that equal today's raw values" must mean **today's stored key** (`"market"`),
not the Swift `rawValue` (`"category.market"`). Old rows that hold `"category.market"` or wrong case
can exist; the lenient read already handles them and must keep doing so.

> **The one dangerous line.** The silent "unknown → miscellaneous" fallback is fine today because no
> unknown key can exist. With custom categories it becomes a data-loss path: a row whose key the
> catalog does not know yet (sync race, hidden-then-restored, a bug) would be *shown* as Miscellaneous,
> and the first edit-and-save would *write* `"miscellaneous"` over the real key. Rule for the whole
> plan: **a transaction keeps its raw key string end to end. Only display resolves it.** An unknown
> key shows a neutral "Unknown category" row and is never rewritten.

### 1.2 Where a category key is stored

| Store | Column / field | Where |
|---|---|---|
| `Transactions` | `category TEXT NOT NULL` + index `idx_tx_category` | iOS `Finova/Sources/Core/Database/DBHelper.swift:379-403`, writes at :534, :1173, :1257, :4182, :4262, :5726; `updateTransactionDescriptors` :785 |
| `BudgetAllocations` | `category_key TEXT NOT NULL` | `DBHelper.swift:3781-3800`, writes :4646, reads :4690-4941 |
| `WalletEntries` (2.0, usd-wallet) | `category TEXT` (nullable) | `DBHelper.swift:6323-6338` |
| `CurrencyBudgetAllocations` (2.0, usd-wallet) | `category_key TEXT NOT NULL` | `DBHelper.swift:6351-6360` |
| `ImportBatchRows` | category per staged row | `DBHelper.swift:5632`, :5699-5726 |
| Tag book (UserDefaults blob per uid) | `categoryTagIds: [categoryKey: tagId]` | `Finova/Sources/Core/Models/AllocationTag.swift:82-121`, `Core/Services/AllocationTagStore.swift:37`, `Core/Services/AllocationTagService.swift:58,127,133` |
| Merchant rules (JSON in code) | `"category": "salary"` … | `Core/Services/Import/Categorization/MerchantRuleData.swift` |
| Android Room `transactions.category`, `budget_allocations.category` | `String` = key | `android/.../data/db/Entities.kt:18,33,153`; mapping `data/repo/Mappers.kt:15,58` |
| Android tag book (SharedPreferences `allocation_tags`) | `categoryTagIds` + tag `iconCategory` (a **category key** used as the tag's icon) | `android/.../data/repo/TagRepository.kt:19,38-41,75-98` |

Good news: every store already holds a free-text key. **No column changes type.**

### 1.3 Every reader of the category list (iOS, 45 non-test files)

Grouped by what they need. "List" = they iterate `allCases`; "Lookup" = they turn a key back into a
category; "Special" = they test for one named default.

| Area | Files | Needs |
|---|---|---|
| Model + decode | `Core/Repositories/TransactionRepository/TransactionModel.swift`, `TransactionRepository.swift`, `TransactionRepositoryProtocol.swift` | Lookup. `Transaction.category` type changes (§2.3). |
| Allocations | `Core/Repositories/BudgetAllocationRepository/BudgetAllocationModel.swift:90,115,135,150,197`, `Core/Services/BudgetAllocationService.swift` | Lookup (key → category). Usage-by-category already groups by key. |
| Balance projection | `Core/Models/AllocationBalanceProjection.swift:64` | Special: `.creditCard` allocation absorbs statements due. |
| History / forecast | `Core/Models/BudgetHistory.swift`, `BudgetHistoryForecast.swift:72`, `Scenes/BudgetHistory/*`, `Scenes/ProjectionExplainer/ProjectionExplainerViewModel.swift:132` | Lookup + sort by key (sort must move to `sortOrder`). |
| Tags | `Core/Models/AllocationTag.swift`, `AllocationTag+DisplayName.swift`, `AllocationTagBreakdown.swift`, `Scenes/AllocationTagCategories/AllocationTagCategoriesViewController.swift:26` (`allCases.filter { != .salary }`), `AllocationTagCategoryCell.swift`, `Scenes/AllocationTags/AllocationTagEditView.swift:17` (tag **icon list is built from `allCases.iconName`**) | List + Special(salary). Tag icon list must stop depending on categories (§3.3). |
| Charts | `SwiftUI/Charts/BudgetDonutChartView.swift:23,106-136` (segments keyed by `category.key`; colour = magenta ramp by size, **not** the category colour), `Scenes/Dashboard/.../MonthCarouselCell.swift:711-714,1329`, `Scenes/Wallet/WalletScreens.swift:1154-1157` | Lookup by key. No colour change needed. |
| Transaction list | `Scenes/Dashboard/.../TransactionsTable/TransactionCell.swift:446` (`iconName(for:)`; tint is always `Colors.mainMagenta`) | Lookup (icon + name). |
| Filters | `Scenes/Dashboard/TransactionFilter/TransactionFilterModalView.swift:20,170,302` (chips for `allCases`), `TransactionFilters.categories: Set<TransactionCategory>` in `MonthCarouselCell.swift:16-17` | List. Set element type changes to key. |
| Pickers / forms | `Core/Components/Input.swift:55,581,604,726,748`, `Scenes/AddTransaction/AddTransactionModalView.swift:14,314,1279,1308,1902` (`allCases` minus `.creditCard`; defaults salary/miscellaneous), `AddTransactionModalViewModel.swift` (≈15 `allCases.first { $0.key == … }`), `AddTransactionModalViewController.swift:283-428`, `Scenes/AddAllocation/AddAllocationModalView.swift`, `AddAllocationModalViewController.swift:132,159`, `Scenes/Wallet/WalletForms.swift:730,772,781,808` (matches by **localized description** — fragile once names are user text), `WalletUI.swift:58-62`, `WalletScreens.swift:1110,1309` | List + Lookup + Special. |
| Navigation | `Finova/AppFlowController.swift:401,769,817`, `Scenes/Dashboard/DashboardFlowDelegate.swift`, `Scenes/BudgetAllocationDetails/*`, `Scenes/Dashboard/.../MonthCardFlipDelegate.swift` | Parameter type only. |
| Card flows | `Core/Services/StatementPaymentService.swift:110,128`, `EarlyPaymentService.swift:115`, `InstallmentCancellationService.swift:106` | Special: write `creditCard`. |
| Wallet (2.0) | `Core/Wallet/WalletService.swift:342` (transfer leg = `transfer`), `Core/Wallet/WalletBudgets.swift` | Special(transfer) + Lookup. |
| Statement import (hidden today, PDF import is the 2.0 headline) | `Core/Services/Import/Categorization/DeterministicCategorizer.swift:59,139-150` (rails: salary, bankSlip), `FoundationModelsCategorizer.swift:27-42` (**`@Generable enum GenerableCategory`, compile-time**), :101-125, :200-228 (learns from the user's past transactions), `MerchantRule.swift`, `MerchantRuleData.swift`, `TransactionCategorizing.swift`, `Normalization/RowNormalizer.swift`, `Plan/ImportPlan.swift`, `Scenes/DataImport/ImportReview/ImportReviewViewController.swift:169`, `ImportReviewViewModel.swift:143,165`, `ImportRowCell.swift:139` (the **only** place `category.color` is shown) | List + Lookup + Special. |
| Notifications | `Core/Utils/InstallmentNotificationManager.swift:54`, `RecurringNotificationManager.swift:54`, `MonthlyNotificationManager.swift:372` | Only pass `category.key` into the series model. No category **name** in any notification text. |
| Coach marks | `Core/CoachMarks/*` | No category list. Not affected. |
| Demo seed | `Core/Utils/DemoSeedDatasets.swift`, `DemoSeedGenerator.swift:225,262,331-351,479,531` | Built-in cases only. Keeps working. |
| Localization | `Finova/Resources/Localizable.xcstrings`: 29 `category.*` keys, `en` + `pt-BR` | Built-in names stay here. User-typed names are machine-translated on device, like tag names (§3.4). |
| Widgets | none (no widget target in the repo) | — |
| Search | no free-text search on category names (filters are chips) | — |

Colour today: `TransactionCategory.color` exists but the UI shows it **only** in the import review row.
Every other category surface is magenta (`Colors.mainMagenta`, the donut ramp). Tags own colour
(`Core/Models/AllocationTagPalette.swift`, 8 fixed entries, comment explains the magenta-vs-tag rule).
This shapes how colour ships (§3.3, Q1): colour is in scope (Arthur's decision), shown as the icon
tint, never on the donut ring.

### 1.4 Android counterparts (43 main files)

| Area | Files |
|---|---|
| Model | `domain/model/Enums.kt`, `domain/model/Transaction.kt`, `data/db/Entities.kt`, `data/repo/Mappers.kt` |
| Allocations / ledger | `domain/allocation/Allocations.kt`, `domain/allocation/CategorySpendHistory.kt`, `data/repo/AllocationRepository.kt` |
| Cards | `domain/card/Installments.kt`, `StatementBook.kt`, `StatementPayments.kt` |
| History | `domain/history/BudgetHistory.kt`, `BudgetHistoryForecast.kt`, `BudgetHistoryReader.kt` |
| Series | `domain/series/SeriesRules.kt:50,96,123,137` |
| Tags | `domain/tags/AllocationTag.kt`, `AllocationTagBreakdown.kt`, `data/repo/TagRepository.kt`, `ui/tags/AllocationTagCategoriesScreen.kt`, `AllocationTagEditScreen.kt`, `TagsViewModel.kt` |
| UI lookups | `ui/dashboard/CategoryIcons.kt` (`when` over all 27 → drawable), `CategoryNames.kt`, `DashboardModels.kt`, `DashboardScreen.kt`, `DashboardViewModel.kt`, `ui/budget/AllocationList.kt`, `AllocationSheet.kt`, `BudgetCard.kt`, `ProjectionExplainerSheet.kt`, `ui/allocation/AllocationDetailsViewModel.kt`, `ui/addtransaction/AddTransactionSheet.kt`, `ui/navigation/FinovaNavHost.kt` |
| Filters | `ui/filter/TransactionFilterSheet.kt`, `TransactionFilters.kt` |
| Import | `domain/importer/Categorizer.kt`, `CsvImportEngine.kt`, `ImportPlan.kt`, `ImportPlanner.kt`, `ui/importer/ImportScreens.kt`, `ImportViewModel.kt` |
| Coach marks | `domain/coachmarks/CoachMarkGuides.kt`, `CoachMarkModels.kt` (budget suggestion uses categories) |
| Debug seed | `debug/DebugSeeder.kt` |
| DB | `data/db/FinovaDatabase.kt` (Room **version 5**, `exportSchema = true`, AutoMigrations 1→5), `app/schemas/.../1..5.json`, `UserDatabaseProvider.kt` (one DB per user) |
| Strings | `res/values/strings.xml` + `res/values-pt-rBR/strings.xml`, 27 `category_*` names |

Android has no wallet yet, so it has two fewer stores than iOS.

### 1.5 Sync (not on this branch)

Sync lives on `release/v1.6.0-sync-family` (`Finova/Sources/Core/CloudKit/*`: `SyncEngine.swift`,
`ConflictResolver.swift`, `Models/CK*Adapter.swift`, `AllocationTagBookSync.swift`). Nothing here
merges into it. §2.6 lists what it will need.

Firestore / Cloud Functions: checked. `firestore.rules`, `firestore.indexes.json`, `firebase.json`
and `functions/` (`index.js`, `src/index.ts`) contain no category data, and no iOS Swift file uses
Firestore for categories. Categories live only on the device (and in CloudKit once sync ships).

---

## 2. Data model

### 2.1 The table (iOS SQLite; Android Room entity with the same columns)

New migration `migrateCategoriesTable()` in `DBHelper.initializeDatabase()` right after
`migrateWalletTables()` (`DBHelper.swift:101`). `CREATE TABLE IF NOT EXISTS` + seed with
`INSERT OR IGNORE`: idempotent, additive, safe to run on every launch.

`Categories`

| column | type | note |
|---|---|---|
| id | INTEGER PK AUTOINCREMENT | local only |
| key | TEXT UNIQUE NOT NULL | **the stable id**. Built-in: today's key (`"market"`). Custom: `"custom_" + lowercase UUID`. Never changes, never reused. |
| uuid | TEXT UNIQUE NOT NULL | Built-in: deterministic `"builtin.<key>"` (same on every device, so sync can never create two "Market" rows). Custom: the same UUID as in the key. |
| is_builtin | INTEGER NOT NULL DEFAULT 0 | |
| name | TEXT | `NULL` = use the localized default name. Set = user's name (built-in rename or custom). |
| icon_asset | TEXT | `NULL` = built-in default icon. Else an asset name from the icon library (§3.3). |
| color_index | INTEGER | Index into `AllocationTagPalette.entries` (8 colours). `NULL` = magenta, today's look. Built-ins seed `NULL`, so nobody's screen changes until they pick a colour. |
| name_language | TEXT | BCP-47 code of the language `name` was typed in (the phone's language at save time, e.g. `pt-BR`). `NULL` when `name` is `NULL`. Synced with the row: it is a fact about the text. Used as the translation source (§3.4). |
| sort_order | INTEGER NOT NULL | seeded 0…26 in today's enum order |
| is_hidden | INTEGER NOT NULL DEFAULT 0 | |
| + the wallet tables' sync block | | `user_id, created_at, updated_at, is_deleted, ck_record_id, ck_modified_at, ck_system_fields, sync_status, rev, rev_device` (copy the `sync` string from `migrateWalletTables`, `DBHelper.swift:6306-6310`) |

Seeding writes 27 rows with `name = NULL, icon_asset = NULL, is_hidden = 0`. Result: **a current user
sees exactly what they see today**, in the same order, in their language. Nothing in `Transactions`,
`BudgetAllocations`, wallet tables or the tag book is touched.

Why seed rows instead of storing only overrides: reorder needs a `sort_order` for every row, and one
read path (always a row) is simpler than "row or enum fallback" in 45 files.

Android: `CategoryEntity` + `CategoryDao`, Room **version 6**, `AutoMigration(from = 5, to = 6)` for the
table, commit `app/schemas/.../6.json`. AutoMigration cannot insert rows, so seed in a
`CategoryRepository.ensureBuiltIns()` (`INSERT OR IGNORE`, 27 rows) called where the per-user database
opens (`UserDatabaseProvider.kt`). Same keys, same deterministic uuids.

### 2.2 Special built-ins (code depends on them)

`enum BuiltInCategory: String` keeps the 27 cases (renamed from `TransactionCategory`) for default
icon, default localized name and these rules:

| Built-in | Why it is special | Rule |
|---|---|---|
| `creditCard` | statement payments, early payment, installment cancel write it; its allocation absorbs statements due (`AllocationBalanceProjection.swift:64`); already hidden from the add-transaction picker | Can be renamed and get a new icon. **Cannot be hidden** (it is not in pickers anyway). Never deleted. |
| `transfer` | wallet transfer legs (`WalletService.swift:342`); hidden from wallet picker | Same as `creditCard`. |
| `miscellaneous` | the read fallback for empty keys; default expense | Rename/icon OK. **Cannot be hidden.** |
| `salary` | default income; left out of tag assignment; import income rail | Rename/icon/hide OK. If hidden, still used as the default income category for blank input (no picker change for the user). |
| other 23 | none | Rename, icon, hide, reorder. Never deleted (only hidden). |

### 2.3 Swift / Kotlin types

```swift
/// Stable stored key. "market" or "custom_<uuid>".
struct CategoryKey: Hashable, Codable, RawRepresentable { let rawValue: String }

struct Category: Equatable, Identifiable {
    let key: CategoryKey
    let builtIn: BuiltInCategory?     // nil for custom
    let name: String                  // resolved: user name ?? localized default
    let iconAssetName: String         // resolved: icon_asset ?? builtIn default ?? lucide_iconDollar
    let colorIndex: Int?
    let sortOrder: Int
    let isHidden: Bool
    func iconName(for type: TransactionType) -> String   // keeps the transfer up/down rule
}

final class CategoryCatalog {               // one instance, in-memory cache, reloads on change
    func all(includeHidden: Bool) -> [Category]       // sorted by sortOrder
    func pickable(for: PickerContext) -> [Category]   // hides hidden + creditCard/transfer as today
    func category(for key: String) -> Category        // never nil: unknown → .unknown(key) placeholder
    // writes: create, rename, setIcon, setHidden, move, delete(ifUnused)
    // posts .categoriesDidChange
}
```

- `UITransactionData.category` becomes `CategoryKey` (raw string kept). `Transaction.category` returns
  the resolved `Category` from the catalog for display; save paths write `categoryKey.rawValue`.
- `BudgetAllocation.category` becomes `CategoryKey` + resolved `Category`.
- `TransactionFilters.categories` becomes `Set<CategoryKey>`.
- The lenient read (`TransactionModel.swift:282-313`) changes to: normalize legacy forms
  (`category.market`, wrong case) to a built-in key; **anything else is kept as is** (no misc fallback);
  empty stays miscellaneous.
- The strict `Codable` init (:118-126) must accept any key (keep the string).

Android: `@JvmInline value class CategoryKey(val raw: String)`, `data class Category(...)`,
`CategoryCatalog` exposed as a `StateFlow<List<Category>>` from `CategoryRepository`.

### 2.4 Hide, delete, reassign

| Action | Built-in | Custom, never used | Custom, in use |
|---|---|---|---|
| Hide | yes (not creditCard/transfer/miscellaneous) | yes | yes |
| Delete | no | yes (soft: `is_deleted = 1`) | **no in v1**; app offers Hide (see Q2 for "move then delete") |

"In use" = any non-deleted row in `Transactions`, `BudgetAllocations`, `WalletEntries`,
`CurrencyBudgetAllocations`, or `ImportBatchRows` of an open batch with that key. One `EXISTS` query per
table; cheap with `idx_tx_category`. Add `idx_alloc_category` on `BudgetAllocations(category_key)`.

What "hidden" means everywhere:
- Gone from: add/edit transaction picker, new-allocation picker, wallet picker, import review picker,
  tag-assignment list, filter chips (unless that month has rows in it).
- Still shown and counted: existing transactions, existing allocations (budget card, donut, history,
  forecast, projection), tag totals, filters for months that have rows. A hidden category is still real
  money; it must never vanish from a total.
- A recurring allocation series of a hidden category keeps generating. The user deletes the allocation
  if they want it gone (existing flow).
- Editing an old transaction whose category is hidden: the picker shows that one hidden category as the
  current value (so saving does not change it).

Delete of an unused custom category also removes its key from the tag book `categoryTagIds`.

### 2.5 Invariants (put them in code comments and tests)

1. A category key never changes and is never reused. Rename changes `name` only.
2. No path writes `"miscellaneous"` because a key was unknown.
3. No category row is ever hard-deleted (soft delete only; sync needs the tombstone).
4. Seeding never overwrites a row (`INSERT OR IGNORE`), so a rename or hide survives every launch.
5. Totals never drop a category because it is hidden.

### 2.6 What sync will need (branch `release/v1.6.0-sync-family`, later)

- `CKCategoryAdapter` + record type `Category`; add `Categories` to `SyncEngine` push/pull and to
  `ConflictResolver.storeSystemFields`. Row-level last-writer-wins on `updated_at`/`rev`, like other tables.
- Built-in record names deterministic (`category.builtin.market`). Record names are **per zone**
  (memory: cloudkit-record-names-are-per-zone): match by zone + name, never by name alone.
- Hydration rule (memory: sync-safety-invariants): never treat "row missing locally" as "delete";
  never delete before a verified full pull.
- A transaction can arrive before its custom category. Invariant 2 makes this safe: it shows
  "Unknown category" until the category row lands.
- Family groups: a member's allocation in a shared group can use a custom key the owner does not have.
  The member's category rows must be pushed into the group zone too (same `RecordDestination` rule as
  `GroupMember`). Until then the owner sees "Unknown category" with the right amount.
- `AllocationTagBookSync` already syncs `categoryTagIds` as a blob; custom keys inside it need no change.

---

## 3. UX

Goal: native, small, no new patterns. Reuse the tag screens, which already have a list with reorder,
an edit screen with an icon grid and a colour row, and a creation prompt.

### 3.1 Where

1. **Settings → Categories** (new row in `Scenes/Settings/SettingsView.swift`, next to the tag rows;
   Android `ui/settings/`). Opens the Categories list.
2. **From any category picker**: last row "New category…" opens the same create screen as a sheet and,
   on save, selects the new category in the picker.
3. **From Tags → assign categories** (`AllocationTagCategoriesViewController`): same "New category…" row.

### 3.2 Categories list

- iOS: `UITableView` `.insetGrouped`, like `AllocationTagsViewController`. Two sections:
  **Shown** (drag handles always visible, like the tag list's `isReorderable`) and **Hidden**.
- Row: icon (tinted with the category colour, magenta by default) + name + chevron. Built-ins renamed by the user show the default
  name small under it ("Default: Market") so they can find it again.
- Swipe actions: **Hide/Show**; **Delete** only on custom rows (§2.4). Built-in rows have no delete.
- Nav bar "+" adds a category.
- Android: `LazyColumn` with `ListItem`, drag-to-reorder (same component the tag list uses),
  `SwipeToDismissBox` for hide; Material 3 `TopAppBar` action "+" (memory: android-native-components).

### 3.3 Create / edit screen

Copy of `AllocationTagEditView` layout (header, name field, icon grid, optional colour row, Save):

- **Name**: 1–24 characters after trimming. Counter shows from 20. Save is disabled while empty.
- **Duplicates**: compare case- and accent-insensitive (`folding(options: [.caseInsensitive,
  .diacriticInsensitive])`) against every non-deleted category's **shown** name, built-ins included in
  the phone's language. If the match is a hidden category, the error offers "Show it again" instead.
- **Icon**: grid from a new static `CategoryIconLibrary.assetNames` (iOS) / `CategoryIconLibrary.kt`
  (Android). It replaces the `allCases.map(\.iconName)` list at `AllocationTagEditView.swift:17`, so the
  tag icon list stops depending on the category list. Built-in edit has "Reset to default" for name and
  icon. Q3 = A: the library adds about 24 Lucide icons (pets, kids, car, home, coffee, games, music,
  books, phone, gym, beauty, bar, bike, plant, tools, baby, gift card, parking, fuel, laundry,
  streaming, ticket, medicine, work) as iOS imagesets and Android vector drawables. Tags get them too.
- **Colour** (in scope, Arthur's decision): a row of 9 swatches: "Magenta (default)" + the 8
  `AllocationTagPalette` colours, same control as the tag edit screen. Shown as the icon tint (the
  `ink` tone on light surfaces) in the transaction list, pickers, Categories list, allocation rows and
  filter chips. The donut keeps its magenta ramp and the tag ring keeps tag colours (Q1). The import
  row keeps using `BuiltInCategory.color` for defaults with no colour set.
- Built-in rows: rename + icon + reset. No delete.
- Max 100 custom categories (keeps pickers usable; error text if reached).

### 3.4 Names in every language (Q5 = B)

Arthur's decision: a user-typed name (custom category, or a renamed default) is shown translated into
the phone's language, with the same on-device model that already translates tag names.

What exists today (iOS only):
- `Core/Services/Translation/`: `TagNameTranslating` (protocol), `AppleTagNameTranslator` (Apple
  Translation framework, iOS 26, on device), `AllocationTagTranslationCoordinator` (runs a pass when the
  tag set changes or the app comes forward; never on render; never shows the download sheet by itself),
  `TagLanguageDownloadPresenter`, `TranslationPair`.
- `Core/Services/TagTranslationCache.swift`: device-local cache of translations, source languages and
  per-language **overrides** (a name the user typed by hand to fix a bad translation). Deliberately not
  synced.
- `Core/Models/AllocationTag+DisplayName.swift`: synchronous `displayName` = override ?? cached
  translation ?? typed name. Settings has the "Translate tag names" switch and a language download row
  (`Scenes/Settings/SettingsView.swift:104-124`).
- Android: **not ported** (`ui/settings/SettingsViewModel.kt:29` says "tag translation is iOS 26 only
  and not ported").

Plan for categories:
1. Generalize, do not copy. Rename `TagTranslationCache` → `NameTranslationCache` with a namespace in
   the key (`tag|…`, `category|…`); keep the old tag keys readable (one-time key migration on load,
   or keep the tag prefix as is and add a category prefix). Rename the coordinator to
   `NameTranslationCoordinator`; its work list = tags + categories. Same triggers: tag set changed,
   `.categoriesDidChange`, app came forward.
2. Source language: `Categories.name_language` (stored at save). Better than guessing: a short word
   like "Pets" is a weak input for the language recognizer. The tag code's recognizer stays as the
   fallback for rows with no `name_language`.
3. `Category.name` resolution becomes: user override for this language ?? cached machine translation
   (if the switch is on and `name_language` ≠ phone language) ?? typed name ?? localized default.
   Synchronous, from memory, same as tags (it is on the cell layout path).
4. Built-in names with no rename: the app ships only `en` and `pt-BR`. In any other phone language,
   translate the English default name with the same pass (source `en`). This is what makes "works in
   any language" true for the defaults too.
5. Edit screen: like the tag edit screen, the name field shows the machine result as placeholder and
   lets the user type an override for the current language ("Name in English", etc.).
6. One switch for both: rename the Settings row to "Translate names" (tags and categories); the
   download row covers both.
7. Duplicate check (§3.3) compares **shown** names in the current language, so a translated custom
   name cannot collide with a default.
8. Translation changes only what is shown. The stored key never changes, so budgets, tags and sync are
   untouched.
9. Older iOS (before 26) or switch off: the typed name shows as typed. Nothing breaks.

Android: port the same design with ML Kit on-device translation (`com.google.mlkit:translate`, models
download per language, about 30 MB each, Wi-Fi by default). Port tags and categories together, so
both platforms behave the same. New dependency → note it in the Play data-safety form (on-device
only, no data leaves the phone).

### 3.5 States

| State | What the user sees |
|---|---|
| No custom categories | The list shows the 27 defaults; a footer line: "Add your own categories with +." |
| All non-locked categories hidden | Not possible to hit an empty picker: `miscellaneous` cannot be hidden. |
| Duplicate name | Inline error under the field; Save disabled. |
| Name too long | Field stops accepting input at 24. |
| Delete a used category | Alert: "This category has N transactions. Hide it instead?" [Hide] [Cancel]. |
| DB write fails | Standard error toast the app already uses; no partial state (single SQL transaction). |
| Unknown key on a row | Grey dollar icon + "Unknown category". Editing it lets the user pick a real one. |

### 3.6 Copy (both languages, new `.xcstrings` / `strings.xml` keys)

`categories.title`, `categories.new`, `categories.section.shown`, `categories.section.hidden`,
`categories.edit.name`, `categories.edit.icon`, `categories.edit.reset`, `categories.error.duplicate`,
`categories.error.duplicateHidden`, `categories.error.limit`, `categories.delete.inUse.title/body`,
`categories.unknown`, `categories.footer.empty`, `settings.categories.title`,
`categories.edit.nameInLanguage.format`, `settings.translateNames.title` (replaces
`settings.translateTags.title`).

---

## 4. Steps (small shippable commits; iOS first, then Android)

Every step ends green on the full `FinovaTests` run diffed against the base branch (memory:
running-tests, test-suite-order-dependence), and installed on Arthur's phone as soon as it builds
(memory: feedback-install-before-tests). Build `Finova.xcworkspace` only. Steps 1–5 change no
visible behaviour.

### iOS

| # | Commit | Tests | Risk |
|---|---|---|---|
| 1 | `CategoryKey` + `BuiltInCategory` (rename of the enum, all case logic kept) + legacy-key normalizer. Read path keeps the raw key; no misc fallback for non-empty unknown keys. | Unit: every legacy form (`category.market`, `MARKET`, empty) maps as before; unknown `custom_x` round-trips read → save unchanged. | **High (silent data change).** Mechanical rename across 45 files; compile catches most. Guard with a round-trip test over every write path in `DBHelper`. |
| 2 | `Categories` table with **every** §2.1 column (incl. `color_index`, `name_language`, so no later migration is needed) + seed migration + `CategoryRepository` (CRUD, soft delete, `isInUse`). Not used by UI yet. | DB tests on a temp file: fresh install seeds 27; second launch seeds nothing; a renamed/hidden row survives relaunch; old DB without the table migrates. | Low. Additive table. |
| 3 | `CategoryCatalog` (cache + `.categoriesDidChange`) and switch all **lookups** (key → name/icon) to it: `TransactionCell`, donut, budget card, history, explainer, import row, wallet UI. | Snapshot tests for budget card / donut unchanged (`BudgetCardSnapshotTests`, `AllocationTagStripSnapshotTests`). | Medium. Snapshot diffs show any drift. Watch performance: lookup is on cell layout path, so the catalog must be a dictionary read, no DB hit. |
| 4 | Switch all **lists** to the catalog: add-transaction picker (`AddTransactionModalView`, `Input.swift`), add-allocation, wallet forms (also fix the match-by-localized-name at `WalletForms.swift:772,781` to match by key), filters, tag-assign list, import review picker. `TransactionFilters.categories` → `Set<CategoryKey>`. | Existing filter, allocation and import tests; new test that `pickable` drops creditCard/transfer as today. | Medium. Many screens; behaviour must be identical. |
| 5 | `CategoryIconLibrary` static list + the ~24 new Lucide icons (Q3 = A); tag edit screen uses it. | `AllocationTagScenesSnapshotTests` updated for the larger grid; every asset name in the library loads (`UIImage(named:) != nil`). | Low. |
| 6 | Settings → Categories list: rename, icon, hide/show, reorder, colour for **built-ins only** (no create yet). | VM tests: reorder writes `sort_order`; hide removes from `pickable` but not from totals (budget + history with a hidden category). Snapshot of the list. | Medium. First visible change. Hidden-still-counts test is the key one. |
| 7 | Create custom category (Settings + "New category…" in pickers), name rules, duplicates, limit. Delete when unused; hide-only when used. | VM tests for every rule in §3.3/§3.5; end-to-end: create → add transaction → allocation → tag → donut segment → filter → history. | Medium. |
| 7b | Translation (§3.4): generalize cache + coordinator, `name_language`, override field, built-in names for unshipped languages, one Settings switch. | Existing tag translation tests still green; new: category name resolves override → translation → typed; rename re-queues; switch off shows typed name; tags keep their cached translations after the cache rename. | Medium. The tag cache rename must not drop users' tag overrides (they are not regenerable). |
| 8 | Import: rails and merchant rules stay on built-ins; history matcher (`FoundationModelsCategorizer.swift:200`) and deterministic history already return keys, so custom categories learned from past choices flow through. `GenerableCategory` stays built-in only (see note below). | `ImportPlanningTests` with a custom-category history row. | Low (import is hidden in 1.6.0; tell the PDF-import session). |
| 9 | Demo seed: one custom category ("Pets", paw icon) for store screenshots. | Demo build seeds and shows it. | Low. |

Note on the on-device model: `@Generable enum GenerableCategory` is compile-time, so custom
categories cannot be in it. A `DynamicGenerationSchema` with an `anyOf` of current keys could do it
later. Not needed for 2.0: the user's own history already maps merchants to their custom categories.

### Android (after iOS step 7 is on Arthur's phone)

| # | Commit | Tests | Risk |
|---|---|---|---|
| A1 | `CategoryKey` + `BuiltInCategory` rename; `Mappers.kt` keeps raw key; no misc fallback for unknown. | `LedgerCalculatorTest`, `TransactionFiltersTest` + new round-trip test. | High (same as iOS 1). |
| A2 | `CategoryEntity` with every §2.1 column (incl. `color_index`, `name_language`), `CategoryDao`, Room v6 AutoMigration 5→6, `6.json`, `ensureBuiltIns()` seed. | Room `MigrationTestHelper` 5→6; seed idempotent. | Medium. Room schema export must be committed or the build fails. |
| A3 | `CategoryRepository` + catalog `StateFlow`; `CategoryIcons.kt` / `CategoryNames.kt` become catalog lookups. | Existing domain tests unchanged. | Medium. |
| A4 | Lists: add-transaction sheet, allocation sheet, filters, tag assignment, import. Tag `iconCategory` stays a built-in key (it is an icon pointer, not a category link). | `AllocationsTest`, `AllocationTagsTest`, `ImportPlanningTest`. | Medium. |
| A5 | Settings → Categories (list, reorder, hide, rename, icon). | Compose UI test + emulator screenshots per screen (memory: android-native-components). | Medium. |
| A6 | Create / delete-unused / hide-used. | Same rules as iOS 7. | Medium. |
| A7 | Debug seed adds "Pets". | — | Low. |
| A8 | Port name translation (§3.4) with ML Kit: tags and categories, Settings switch + download row. | Unit tests with a fake translator (same cases as iOS 7b); emulator screenshots in a third language. | Medium. New dependency and model downloads. |

### Cross-cutting

- Wallet (`feature/usd-wallet`, other session): wallet entries and `CurrencyBudgetAllocations` already
  store keys, so this plan only needs the wallet pickers on the catalog (iOS step 4). Land this work
  **after** the wallet branch merges into the 2.0 line, or rebase step 4 on it. Do not touch that
  worktree.
- PDF import (2.0 headline, other plan): its category step must take `CategoryCatalog.pickable`, not
  `allCases`.

---

## 4a. iOS as built (2026-12-08): where the code differs from this plan

- **Type.** No separate `CategoryKey`. `TransactionCategory` became a struct that holds the key, with a
  static member per built-in (`.market`, `.salary`, …). Most of the 45 files compile unchanged.
  `BuiltInCategory` is the old enum (rawValue = key). `TransactionCategory.stored(_:)` keeps any
  non-empty key (stored rows); `TransactionCategory.lookup(_:)` returns only known keys (import, rules,
  the on-device model).
- **Picker.** The wheel is gone for category fields. A sheet (`CategoryPickerViewController`) shows
  "New category…" first, then "Your categories", then "Default categories", with search (Arthur's ask:
  find custom ones without scrolling the wheel). Used by add transaction, new allocation, wallet forms
  and import review.
- **Translation (§3.4).** No cache rename. Categories reuse `TagTranslationCache` and the tag coordinator
  as they are, under the id `category:<key>`. Tag entries and tag fixes are not moved, so none can be
  lost. The coordinator's work list is tags + category names; it re-runs on `.categoriesDidChange`.
  The edit screen fills the name field with the **typed** name (never the translation) and shows a
  "Name in <language>" fix field when the name is in another language. The Settings switch text is now
  "Translate names" (same key, same setting).
- **Demo seed.** "Pet" (pt-BR ledger) / "Pets" (US ledger), fixed key `custom_demo_pets`, with a monthly
  food row and a yearly vet row. Paw icon when the Lucide asset exists, else the heart.
- **Form check.** The add/edit transaction view model checks the key with `lookup` (known keys only),
  so a made-up key is still refused (`testInvalidCategory`). Edits also accept the row's own key when the
  catalog does not know it (a category that arrives by sync after its rows):
  `testEditKeepsTheRowsOwnUnknownCategoryButRefusesANewOne`.
- **Not done yet:** the 24 extra Lucide icons (download needs Arthur's OK; missing names are skipped).

## 4b. Android as built (2026-12-08)

- **A1.** Same shape as iOS: `BuiltInCategory` is the old enum; `TransactionCategory` is a class that
  holds the key, with a companion member per built-in (`TransactionCategory.Market`). `fromKey` keeps
  any key; `lookup` returns only built-ins and live catalog keys. `TransactionCategory.entries` now
  means "shown categories, in the user's order"; `builtIns` is the fixed 27. Tests import
  `TransactionCategory.Companion.X` (a star import from a companion is not allowed).
- **A2–A3.** `CategoryEntity` (all §2.1 columns), `CategoryDao`, Room v6 with AutoMigration 5→6 and
  `6.json` committed. `CategoryRepository` seeds the 27 with `INSERT OR IGNORE` and publishes the
  table to `CategoryCatalog` (a `StateFlow`). Until a database publishes, the catalog holds the
  defaults, so pure domain tests behave as before. Icons are stored with the iOS asset name
  (`lucide_iconMarket`) so a synced row means the same icon on both; `CategoryIconLibrary` maps it to
  the drawable. `displayName()` (Compose) recomposes on renames.
- **A4.** One `CategoryPickerField` + `CategoryPickerSheet` (New category…, Your categories, Default
  categories, search) replaces the dropdowns in add transaction and new allocation. Tag links to
  `custom_` keys survive `sanitized()`. Merchant rules use `lookup`.
- **A5–A6.** Settings → Categories (`CategoriesScreen`): yours, defaults, hidden. Tap edits
  (`CategoryEditSheet`: name, icon grid, colour). The row menu moves up/down, hides, shows, deletes;
  a used category offers Hide instead (Q2). Material has no labelled swipe actions, so the menu stands
  in for the iOS swipe and Edit mode. **Not checked on screen yet:** the emulator needs a signed-in
  account, so these screens compile and the rules are unit-tested, but nobody has seen them run.
- **Room 5→6.** The schema diff adds the `categories` table only; no other table changes. No
  `MigrationTestHelper` test yet (the project has no instrumented-test setup).
- **A7.** `DebugSeeder` adds "Pets" (`custom_demo_pets`, heart icon, colour 2) with a monthly row.
- **A8 not done.** Android has no name translation at all yet (not for tags either). The resolver hook
  is in place (`CategoryNameResolver.resolve`), identity for now. Porting needs ML Kit Translate and
  Language ID: a new dependency and model downloads.

## 5. Decisions (Arthur, 2026-12-08)

| Q | Answer | Effect on the plan |
|---|---|---|
| Q1 colour | A: icon tint only, donut stays magenta | §3.3 as written |
| Q2 delete in use | A: not allowed, offer Hide | the optional "move then delete" step is removed |
| Q3 icons | A: add ~24 Lucide icons | step 5 |
| Q4 income/expense | A: no type per category | no change |
| Q5 names | B, via the on-device translation model already used for tag names | §3.4, steps 7b and A8 |

## 5a. The questions as asked

**Q1. Where a category colour shows.** Colour is in scope (your decision). Today every category icon
and the donut are magenta, and the tag ring uses tag colours.
- A) Icon tint only: transaction list, pickers, Categories list, allocation rows, filter chips. The donut
  stays magenta. **My pick:** the budget ring already has tag colours on it; category colours there too
  would make two colour systems fight on one ring.
- B) Also colour each category's donut segment.

**Q2. Deleting a category that has transactions.**
- A) Not allowed; offer Hide. **My pick:** safe, small, no money rows move.
- B) Offer "Move them to another category, then delete" (step 10; touches transactions, allocations,
  recurring series and notifications).

**Q3. More icons.** The picker has about 25 icons today (the category set).
- A) Add about 24 Lucide icons (pets, kids, car, home, coffee, games, music, books, phone, gym, beauty,
  bar, bike, plant, tools, baby, gift card, parking, fuel, laundry, streaming, ticket, medicine, work)
  on iOS and Android. **My pick:** custom categories exist for things the defaults miss, and those
  need icons the defaults do not have. Same icon family; no new style.
- B) Reuse only the current icons.

**Q4. Income vs expense categories.** Today every category shows for both types.
- A) Keep it that way. **My pick:** no change to pickers or budgets; smallest change.
- B) Add a type (expense / income / both) per category and filter pickers by it.

**Q5. Renamed default names and language.** A renamed default shows the user's text in every
language.
- A) Yes, the user's text always wins; "Reset to default" brings the translated name back.
  **My pick:** simple and expected.
- B) Store one name per language.
