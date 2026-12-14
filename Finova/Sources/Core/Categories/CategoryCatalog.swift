//
//  CategoryCatalog.swift
//  Finova
//
//  The one place that knows which categories exist, what they are called, how they look and in
//  which order they come. Every list, picker, chart and cell asks here; nothing iterates
//  `BuiltInCategory` to build a list any more.
//

import Foundation
import NaturalLanguage
import UIKit

extension Notification.Name {
    /// A category was created, renamed, re-iconed, recoloured, hidden, shown, moved or deleted.
    static let categoriesDidChange = Notification.Name("categoriesDidChange")
}

/// One row of the `Categories` table, as the user sees it.
struct CategoryEntry: Equatable {
    let category: TransactionCategory
    let uuid: String
    /// The name the user typed (a custom category, or a renamed default). Nil = the default name.
    var customName: String?
    /// BCP-47 code of the language `customName` was typed in.
    var nameLanguage: String?
    /// Nil = the default icon.
    var iconAsset: String?
    /// Index into `AllocationTagPalette.entries`. Nil = magenta.
    var colorIndex: Int?
    var sortOrder: Int
    var isHidden: Bool
    var isDeleted: Bool
    /// Family groups: the group this row is a copy for, nil for a personal row. Only custom
    /// categories have group rows (built-ins are on every phone already).
    var groupId: String? = nil
    /// Family groups: the member who made the group row.
    var createdBy: String? = nil

    var builtIn: BuiltInCategory? { category.builtIn }
    var isBuiltIn: Bool { category.isBuiltIn }
}

enum CategoryError: Error, Equatable {
    case emptyName
    case nameTooLong
    case duplicateName(existing: TransactionCategory, isHidden: Bool)
    case limitReached
    case inUse(count: Int)
    case cannotHide
    case cannotDelete
    case writeFailed
    /// A family group's rules do not allow this here (`GroupRules`). Nothing was written.
    case groupDenied(GroupWriteDenied)
}

/// Reads and writes the `Categories` table for the current user, in the active space.
///
/// Personal space: this user's rows with no group. A family group: this user's built-ins (how the
/// user sees the defaults) plus the GROUP's custom categories, whoever made them. A member's own
/// personal custom categories are not offered in a group; a group row that uses one gets a group
/// copy (`GroupCategoryCopies`), so every member sees its name.
final class CategoryRepository {

    let db: DBHelper
    private let userProvider: () -> String?
    private let groupProvider: () -> String?
    private let now: () -> Date

    /// `group` nil = the active space (`ActiveSpace`) on the app's database, personal on any other.
    init(
        db: DBHelper = .shared,
        user: @escaping () -> String? = { UIDUserDefaultsManager.shared.currentUserUID },
        group: (() -> String?)? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.db = db
        self.userProvider = user
        self.groupProvider = group ?? (db === DBHelper.shared ? { ActiveSpace.shared.groupId } : { nil })
        self.now = now
    }

    var user: String? { userProvider() }
    /// The family group the catalog reads, nil for personal.
    var groupId: String? { groupProvider() }
    private var nowEpoch: Int { Int(now().timeIntervalSince1970) }

    /// Seeds the 27 defaults for this user. `INSERT OR IGNORE` on (user, key): a row that already
    /// exists, renamed or hidden, is never touched. Safe on every launch.
    ///
    /// A freshly seeded default gets the oldest sync clock there is (as settings do): it is not an
    /// edit, so a newer device's seed must never beat a "hide" or a rename made on another device
    /// before it joined. A seed with no user (before login) is a local template and never syncs.
    func ensureBuiltIns() {
        let seedClock = HybridLogicalClock(millis: 0, counter: 0, device: db.syncDeviceId).description
        for (index, builtIn) in BuiltInCategory.allCases.enumerated() {
            let uuid = "builtin." + builtIn.rawValue
            db.runStatement("""
                INSERT OR IGNORE INTO Categories
                    (key, uuid, is_builtin, sort_order, user_id, created_at, updated_at)
                VALUES (?, ?, 1, ?, ?, ?, ?);
                """, [builtIn.rawValue, uuid, index, user, nowEpoch, nowEpoch])
            guard db.lastChangeCount > 0 else { continue }
            // The oldest clock, and marked as sent: every device seeds the same rows with the same
            // fixed uuids, so a seed carries nothing new. Sent, it put 27 more records in the cloud
            // from every new install. A rename or a hide stamps a real clock and goes out.
            db.runStatement("""
                UPDATE SyncFieldState SET clock = ?, dirty = 0
                 WHERE tbl = 'categories' AND uuid = ? AND field = ?;
                """, [seedClock, uuid, SyncFieldClocks.allFieldsMarker])
        }
    }

    func entries() -> [CategoryEntry] {
        entries(groupId: groupId)
    }

    func entries(groupId: String?) -> [CategoryEntry] {
        guard let groupId else {
            return db.queryRows("""
                SELECT * FROM Categories WHERE user_id IS ? AND shared_group_id IS NULL ORDER BY sort_order, id;
                """, [user]).compactMap(Self.entry(from:))
        }
        // The group's own categories come after the defaults, in the order they were made.
        return db.queryRows("""
            SELECT * FROM Categories
             WHERE (user_id IS ? AND shared_group_id IS NULL AND is_builtin = 1)
                OR (shared_group_id = ? AND is_builtin = 0)
             ORDER BY is_builtin DESC, CASE WHEN is_builtin = 1 THEN sort_order ELSE 0 END, created_at, id;
            """, [user, groupId]).compactMap(Self.entry(from:))
    }

    /// The row a stored key names when the active space has none: a group copy or another space
    /// of this phone. Read only, for names and looks (a row of another space is never written).
    func anyEntry(forKey key: String) -> CategoryEntry? {
        db.queryRows("""
            SELECT * FROM Categories WHERE key = ? AND is_deleted = 0
             ORDER BY CASE WHEN user_id IS ? AND shared_group_id IS NULL THEN 0 ELSE 1 END, id LIMIT 1;
            """, [key, user]).first.flatMap(Self.entry(from:))
    }

    static func entry(from row: [String: Any]) -> CategoryEntry? {
        guard let key = row["key"] as? String, let uuid = row["uuid"] as? String else { return nil }
        return CategoryEntry(
            category: TransactionCategory(key: key),
            uuid: uuid,
            customName: row["name"] as? String,
            nameLanguage: row["name_language"] as? String,
            iconAsset: row["icon_asset"] as? String,
            colorIndex: row["color_index"] as? Int,
            sortOrder: row["sort_order"] as? Int ?? 0,
            isHidden: (row["is_hidden"] as? Int ?? 0) != 0,
            isDeleted: (row["is_deleted"] as? Int ?? 0) != 0,
            groupId: row["shared_group_id"] as? String,
            createdBy: row["created_by_uid"] as? String)
    }

    /// A new custom category: personal, or a group row (`entry.groupId`) made by this user.
    @discardableResult
    func insert(_ entry: CategoryEntry) -> Bool {
        db.runStatement("""
            INSERT INTO Categories (key, uuid, is_builtin, name, name_language, icon_asset, color_index,
                                    sort_order, is_hidden, user_id, created_at, updated_at,
                                    shared_group_id, created_by_uid)
            VALUES (?, ?, 0, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?);
            """, [entry.category.key, entry.uuid, entry.customName, entry.nameLanguage, entry.iconAsset,
                  entry.colorIndex, entry.sortOrder, user, nowEpoch, nowEpoch,
                  entry.groupId, entry.groupId == nil ? nil : user])
    }

    /// Writes the editable fields of one row and marks it for sync. A personal row is found by key
    /// (never a group copy of it); a group row by uuid inside its group.
    @discardableResult
    func update(_ entry: CategoryEntry) -> Bool {
        let fields: [Any?] = [entry.customName, entry.nameLanguage, entry.iconAsset, entry.colorIndex,
                              entry.sortOrder, entry.isHidden, entry.isDeleted, nowEpoch]
        let set = """
            UPDATE Categories
               SET name = ?, name_language = ?, icon_asset = ?, color_index = ?, sort_order = ?,
                   is_hidden = ?, is_deleted = ?, updated_at = ?, sync_status = 'pending', rev = rev + 1
            """
        if let groupId = entry.groupId {
            return db.runStatement(set + " WHERE uuid = ? AND shared_group_id = ?;", fields + [entry.uuid, groupId])
        }
        return db.runStatement(set + " WHERE key = ? AND user_id IS ? AND shared_group_id IS NULL;",
                               fields + [entry.category.key, user])
    }

    /// Data fix only: writes the name's language and nothing else. Not marked for sync and no new
    /// `updated_at`: the language is a local guess, not a user edit. Personal rows only: a group
    /// row belongs to the group, and a local guess must not travel there.
    @discardableResult
    func setNameLanguage(_ language: String?, for category: TransactionCategory) -> Bool {
        db.runStatement("""
            UPDATE Categories SET name_language = ?
             WHERE key = ? AND user_id IS ? AND shared_group_id IS NULL AND name IS NOT NULL;
            """, [language, category.key, user])
    }

    /// How many live rows point at this key, across every table that stores a category. Rows of
    /// other users do not count, and neither do soft-deleted rows.
    func usageCount(of category: TransactionCategory) -> Int {
        let key = category.key
        if let groupId {
            // In a group: the group's rows, every member's.
            let queries = [
                "SELECT COUNT(*) AS n FROM Transactions WHERE category = ? AND shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0);",
                "SELECT COUNT(*) AS n FROM BudgetAllocations WHERE category_key = ? AND shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0);",
                "SELECT COUNT(*) AS n FROM WalletEntries WHERE category = ? AND shared_group_id = ? AND is_deleted = 0;",
                "SELECT COUNT(*) AS n FROM CurrencyBudgetAllocations WHERE category_key = ? AND shared_group_id = ? AND is_deleted = 0;",
            ]
            return queries.reduce(0) { total, sql in
                total + (db.queryRows(sql, [key, groupId]).first?["n"] as? Int ?? 1)
            }
        }
        let queries = [
            "SELECT COUNT(*) AS n FROM Transactions WHERE category = ? AND user_id IS ? AND (is_deleted IS NULL OR is_deleted = 0);",
            "SELECT COUNT(*) AS n FROM BudgetAllocations WHERE category_key = ? AND user_id IS ? AND (is_deleted IS NULL OR is_deleted = 0);",
            "SELECT COUNT(*) AS n FROM WalletEntries WHERE category = ? AND user_id IS ? AND is_deleted = 0;",
            "SELECT COUNT(*) AS n FROM CurrencyBudgetAllocations WHERE category_key = ? AND user_id IS ? AND is_deleted = 0;",
        ]
        // A query that fails counts as "in use": a wrong zero would let a used category be deleted.
        return queries.reduce(0) { total, sql in
            total + (db.queryRows(sql, [key, user]).first?["n"] as? Int ?? 1)
        }
    }
}

/// In-memory view of the current user's categories. Reads are synchronous dictionary lookups (they
/// run on the cell layout path); writes go to the repository, reload, and post `.categoriesDidChange`.
final class CategoryCatalog {

    static let shared = CategoryCatalog()

    static let maxNameLength = 24
    static let maxCustomCategories = 100

    /// Never offered in a picker: the app writes these itself (statement payments, wallet transfers).
    static let systemOnly: Set<TransactionCategory> = [.creditCard, .transfer]
    /// Can be renamed and re-iconed, but never hidden: the app falls back to them or writes them.
    static let neverHidden: Set<TransactionCategory> = [.creditCard, .transfer, .miscellaneous]

    private let repository: CategoryRepository
    private let lock = NSLock()
    /// User and space the lists were read for ("user|group").
    private var loadedKey: String?
    private var ordered: [CategoryEntry] = []
    private var byKey: [String: CategoryEntry] = [:]
    /// Keys the active space has no row for, read from any space of this phone (nil = none).
    private var elsewhere: [String: CategoryEntry?] = [:]

    /// Turns a typed name into the name shown in the phone's language (machine translation or the
    /// user's own fix). Set by `CategoryNameTranslation.install()` at launch; identity until then,
    /// which keeps test catalogs hermetic.
    var nameResolver: (CategoryEntry, String) -> String = { _, name in name }

    /// Runs after each `reload()`. Set by `CategoryNameTranslation.install()` for the one-time
    /// name-language repair; nil in tests.
    var afterReload: ((CategoryCatalog) -> Void)?

    init(repository: CategoryRepository = CategoryRepository()) {
        self.repository = repository
    }

    // MARK: - Loading

    private var currentKey: String { "\(repository.user ?? "-")|\(repository.groupId ?? "-")" }

    private func loadIfNeeded() {
        let key = currentKey
        lock.lock()
        let fresh = loadedKey == key
        lock.unlock()
        if !fresh { reload() }
    }

    /// Re-reads the table. Seeds the defaults first, so a new user (or a database the seed has
    /// not reached yet) always has the 27.
    func reload() {
        let key = currentKey
        repository.ensureBuiltIns()
        var rows = repository.entries()
        if rows.isEmpty {
            // The database is not open (tests without a DB, or before init finished): fall back to
            // the defaults in their default order. Nothing is written.
            rows = BuiltInCategory.allCases.enumerated().map { index, builtIn in
                CategoryEntry(category: TransactionCategory(builtIn), uuid: "builtin." + builtIn.rawValue,
                              sortOrder: index, isHidden: false, isDeleted: false)
            }
        }
        lock.lock()
        ordered = rows
        byKey = Dictionary(rows.map { ($0.category.key, $0) }, uniquingKeysWith: { first, _ in first })
        elsewhere = [:]
        loadedKey = key
        lock.unlock()
        afterReload?(self)
    }

    // MARK: - Reads

    /// Every live category (hidden ones included), in the user's order.
    var allEntries: [CategoryEntry] {
        loadIfNeeded()
        lock.lock(); defer { lock.unlock() }
        return ordered.filter { !$0.isDeleted }
    }

    /// Categories the user can pick, in order: not hidden, not deleted.
    var visibleCategories: [TransactionCategory] {
        allEntries.filter { !$0.isHidden }.map(\.category)
    }

    /// What a picker offers. `including` keeps the current value of an edited row in the list even
    /// when it is hidden, so saving does not change it.
    func pickable(excluding excluded: Set<TransactionCategory> = systemOnly,
                  including current: TransactionCategory? = nil) -> [TransactionCategory] {
        allEntries.filter { entry in
            if entry.category == current { return true }
            return !entry.isHidden && !excluded.contains(entry.category)
        }.map(\.category)
    }

    /// The row of the ACTIVE space (what writes change). Nil when the space has none.
    func entry(for category: TransactionCategory) -> CategoryEntry? {
        loadIfNeeded()
        lock.lock(); defer { lock.unlock() }
        return byKey[category.key]
    }

    /// How a stored key looks: the active space's row, else the same key from another space of
    /// this phone (a group copy, a published row). A group row never shows "unknown" while any
    /// copy of its category is on the phone.
    func lookEntry(for category: TransactionCategory) -> CategoryEntry? {
        if let own = entry(for: category), !own.isDeleted { return own }
        guard !category.isBuiltIn else { return entry(for: category) }
        lock.lock()
        if let cached = elsewhere[category.key] { lock.unlock(); return cached }
        lock.unlock()
        let found = repository.anyEntry(forKey: category.key)
        lock.lock()
        elsewhere[category.key] = .some(found)
        lock.unlock()
        return found ?? entry(for: category)
    }

    func displayName(for category: TransactionCategory) -> String {
        guard let entry = lookEntry(for: category), !entry.isDeleted else {
            return category.builtIn?.localizedName ?? "categories.unknown".localized
        }
        if let typed = entry.customName, !typed.isEmpty {
            return nameResolver(entry, typed)
        }
        if let builtIn = entry.builtIn { return nameResolver(entry, builtIn.localizedName) }
        return "categories.unknown".localized
    }

    /// The default name of a built-in, in the phone's language, ignoring a rename.
    func defaultName(for category: TransactionCategory) -> String? {
        category.builtIn?.localizedName
    }

    func iconName(for category: TransactionCategory) -> String {
        if let asset = lookEntry(for: category)?.iconAsset, UIImage(named: asset) != nil { return asset }
        return category.builtIn?.defaultIconName ?? "lucide_iconDollar"
    }

    func color(for category: TransactionCategory) -> UIColor {
        guard let index = lookEntry(for: category)?.colorIndex,
              AllocationTagPalette.entries.indices.contains(index) else { return Colors.iconAccent }
        return AllocationTagPalette.entries[index].icon
    }

    /// True when the user picked a colour for this category.
    func hasCustomColor(_ category: TransactionCategory) -> Bool {
        lookEntry(for: category)?.colorIndex != nil
    }

    // MARK: - Validation

    /// Trims, checks length and duplicates. Duplicates compare the name shown in the phone's
    /// language, ignoring case and accents, against every live category (hidden ones too).
    func validateName(_ raw: String, editing: TransactionCategory? = nil) -> Result<String, CategoryError> {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.emptyName) }
        guard name.count <= Self.maxNameLength else { return .failure(.nameTooLong) }
        let folded = Self.fold(name)
        for entry in allEntries where entry.category != editing {
            if Self.fold(displayName(for: entry.category)) == folded {
                return .failure(.duplicateName(existing: entry.category, isHidden: entry.isHidden))
            }
        }
        return .success(name)
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The user the catalog reads for.
    var repositoryUser: String? { repository.user }

    /// Data fix only (see `CategoryNameTranslation.repairNameLanguagesOnce`). Does not reload.
    func repairNameLanguage(_ language: String?, for category: TransactionCategory) -> Bool {
        repository.setNameLanguage(language, for: category)
    }

    // MARK: - Name language

    /// The language a typed name is in, or nil when the text does not say so clearly.
    ///
    /// Never "the phone's language" by default: a Portuguese name typed on an English phone would
    /// then count as English and never be translated. The recognizer is limited to the phone's
    /// language and the few others this user plausibly types in, which makes it reliable on short
    /// names ("Mercado", "Gym"). Nil lets the translation pass guess, as it does for tags.
    static func detectNameLanguage(
        _ name: String,
        phone: Locale.Language = Locale.current.language,
        others: [String] = Locale.preferredLanguages + Bundle.main.localizations
    ) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, let phoneCode = phone.languageCode?.identifier else { return nil }
        var seen = Set<String>()
        let candidates = ([phoneCode] + others.filter { $0 != "Base" }.map(TagLanguageDetector.normalized))
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        // One language only: nothing to compare against. Too many: the constraint stops helping.
        guard candidates.count >= 2 else { return nil }

        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = candidates.prefix(4).map { NLLanguage($0) }
        recognizer.processString(trimmed)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1)
                .max(by: { $0.value < $1.value }),
              confidence >= TagLanguageDetector.constrainedConfidenceFloor,
              language != .undetermined else { return nil }
        let code = TagLanguageDetector.normalized(language.rawValue)
        // Same language as the phone: keep the phone's region ("pt-BR", not "pt").
        return code == phoneCode ? phone.minimalIdentifier : code
    }

    // MARK: - Writes

    /// Makes a new category at the end of the list. `language` nil = work it out from the text.
    @discardableResult
    func create(name raw: String, iconAsset: String?, colorIndex: Int?,
                language: String? = nil) throws -> TransactionCategory {
        let name = try validateName(raw).get()
        // In a family group the new category is the group's: every member sees it.
        let groupId = repository.groupId
        if let groupId { try requireGroup(.create(.transactions), groupId: groupId) }
        let language = language ?? Self.detectNameLanguage(name)
        let customCount = allEntries.filter { !$0.isBuiltIn }.count
        guard customCount < Self.maxCustomCategories else { throw CategoryError.limitReached }
        let uuid = UUID().uuidString.lowercased()
        let category = TransactionCategory(key: "custom_" + uuid)
        let nextOrder = (allEntries.map(\.sortOrder).max() ?? -1) + 1
        let entry = CategoryEntry(category: category, uuid: uuid, customName: name, nameLanguage: language,
                                  iconAsset: iconAsset, colorIndex: colorIndex, sortOrder: nextOrder,
                                  isHidden: false, isDeleted: false, groupId: groupId,
                                  createdBy: groupId == nil ? nil : repository.user)
        guard repository.insert(entry) else { throw CategoryError.writeFailed }
        didChange()
        return category
    }

    /// Demo seed only: a custom category with a fixed key, so a static dataset can point at it.
    /// Upserts: a reseed brings it back shown, undeleted, with the dataset's name and look. Skips
    /// the duplicate check on purpose (the seed owns this name).
    @discardableResult
    func upsertSeeded(_ category: TransactionCategory, name: String, iconAsset: String?, colorIndex: Int?,
                      language: String) -> Bool {
        if var entry = entry(for: category) {
            entry.customName = name
            entry.nameLanguage = language
            entry.iconAsset = iconAsset
            entry.colorIndex = colorIndex
            entry.isHidden = false
            entry.isDeleted = false
            return (try? write(entry)) != nil
        }
        let nextOrder = (allEntries.map(\.sortOrder).max() ?? -1) + 1
        let entry = CategoryEntry(category: category, uuid: UUID().uuidString.lowercased(), customName: name,
                                  nameLanguage: language, iconAsset: iconAsset, colorIndex: colorIndex,
                                  sortOrder: nextOrder, isHidden: false, isDeleted: false)
        guard repository.insert(entry) else { return false }
        didChange()
        return true
    }

    /// Renames (nil or the default name resets a built-in), re-icons and recolours. `language` nil =
    /// work it out from the text.
    func update(_ category: TransactionCategory, name raw: String?, iconAsset: String?, colorIndex: Int?,
                language: String? = nil) throws {
        guard var entry = entry(for: category), !entry.isDeleted else { throw CategoryError.writeFailed }
        try requireGroupEdit(entry, delete: false)
        if let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let name = try validateName(raw, editing: category).get()
            if let builtIn = entry.builtIn, Self.fold(name) == Self.fold(builtIn.localizedName) {
                entry.customName = nil
                entry.nameLanguage = nil
            } else if name != entry.customName {
                entry.customName = name
                entry.nameLanguage = language ?? Self.detectNameLanguage(name)
            }
        } else if entry.isBuiltIn {
            entry.customName = nil
            entry.nameLanguage = nil
        } else {
            throw CategoryError.emptyName
        }
        entry.iconAsset = iconAsset
        entry.colorIndex = colorIndex
        try write(entry)
    }

    func setHidden(_ category: TransactionCategory, _ hidden: Bool) throws {
        guard var entry = entry(for: category) else { throw CategoryError.writeFailed }
        if hidden && Self.neverHidden.contains(category) { throw CategoryError.cannotHide }
        try requireGroupEdit(entry, delete: false)
        entry.isHidden = hidden
        try write(entry)
    }

    /// Writes a new order. `categories` is the full list in its new order (hidden ones may be
    /// anywhere; only the relative order matters).
    func reorder(_ categories: [TransactionCategory]) throws {
        let current = allEntries
        var changed = false
        for (index, category) in categories.enumerated() {
            // A group's own categories keep the order they were made in (one order for every member).
            guard var entry = current.first(where: { $0.category == category }), entry.groupId == nil,
                  entry.sortOrder != index else { continue }
            entry.sortOrder = index
            guard repository.update(entry) else { throw CategoryError.writeFailed }
            changed = true
        }
        if changed { didChange() }
    }

    func usageCount(of category: TransactionCategory) -> Int {
        repository.usageCount(of: category)
    }

    /// Deletes a custom category that nothing uses. A used one throws `.inUse` (the UI offers Hide).
    /// Soft delete only, and its tag link is removed.
    func delete(_ category: TransactionCategory) throws {
        guard var entry = entry(for: category), !entry.isBuiltIn else { throw CategoryError.cannotDelete }
        try requireGroupEdit(entry, delete: true)
        let used = usageCount(of: category)
        guard used == 0 else { throw CategoryError.inUse(count: used) }
        entry.isDeleted = true
        try write(entry)
        // A group copy shares its key with the maker's personal row: the personal tag link and
        // translations stay.
        guard entry.groupId == nil else { return }
        AllocationTagService.shared.unassign(categoryKey: category.key)
        CategoryNameTranslation.forget(category)
    }

    // MARK: - Family groups

    /// A group's rules for a change to one of its categories (`GroupRules`, the transactions
    /// switches). Built-ins and personal rows are this user's own: always allowed.
    private func requireGroupEdit(_ entry: CategoryEntry, delete: Bool) throws {
        guard let groupId = entry.groupId else { return }
        try requireGroup(delete ? .delete(.transactions, createdBy: entry.createdBy)
                                : .edit(.transactions, createdBy: entry.createdBy), groupId: groupId)
    }

    private func requireGroup(_ action: GroupAction, groupId: String) throws {
        if case .denied(let denial) = GroupWriteGate.decide(action, groupId: groupId) {
            throw CategoryError.groupDenied(GroupWriteDenied(action: action, denial: denial, groupId: groupId))
        }
    }

    private func write(_ entry: CategoryEntry) throws {
        guard repository.update(entry) else { throw CategoryError.writeFailed }
        didChange()
    }

    private func didChange() {
        reload()
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .categoriesDidChange, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .categoriesDidChange, object: nil)
            }
        }
    }
}
