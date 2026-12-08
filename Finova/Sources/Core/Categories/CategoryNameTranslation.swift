//
//  CategoryNameTranslation.swift
//  Finova
//
//  Category names in the phone's language (plan §3.4). Reuses the tag machinery as it is:
//  the same device-local `TagTranslationCache`, the same resolution tiers and memo, the same
//  lifecycle pass. Categories get their own id space in that cache, `category:<key>`, so no tag
//  entry is moved or renamed and no tag override (user-typed, not regenerable) can be lost.
//

import Foundation

/// One name the translation pass may work on.
struct TranslatableName: Equatable {
    /// The id the cache stores it under. A tag's id, or `category:<key>`.
    let id: String
    /// The text as typed (or the shipped default name).
    let name: String
    /// The language `name` is in, when it is known for sure. `nil` lets the pass guess, as for tags.
    let sourceLanguage: String?
}

enum CategoryNameTranslation {

    static let idPrefix = "category:"

    static func cacheId(_ category: TransactionCategory) -> String { idPrefix + category.key }

    static func isCategoryId(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// The language the shipped default names are in on this phone: "en" or "pt-BR". On a phone in
    /// any other language iOS falls back to the development language, English.
    static var shippedLanguage: String {
        Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en").minimalIdentifier
    }

    /// The untranslated text a category shows and the language it is in. A rename wins over the
    /// default; the default is in `shippedLanguage`.
    static func source(of entry: CategoryEntry) -> (text: String, language: String?)? {
        if let typed = entry.customName, !typed.isEmpty { return (typed, entry.nameLanguage) }
        guard let builtIn = entry.builtIn else { return nil }
        return (builtIn.localizedName, shippedLanguage)
    }

    /// Every live category's name, for the pass. Hidden ones are included: they are still listed in
    /// Settings → Categories.
    static func translatableNames(catalog: CategoryCatalog = .shared) -> [TranslatableName] {
        catalog.allEntries.compactMap { entry in
            guard let source = source(of: entry) else { return nil }
            return TranslatableName(id: cacheId(entry.category), name: source.text, sourceLanguage: source.language)
        }
    }

    /// The name to show: the user's fix for this language, then a cached machine translation (if
    /// the switch is on), then the text itself. Synchronous and from memory: it runs per cell.
    static func displayName(
        for entry: CategoryEntry, text: String,
        in language: Locale.Language = Locale.current.language,
        cache: TagTranslationCache = .shared,
        isEnabled: Bool = UserDefaultsManager.isTagNameTranslationEnabled(),
        ignoringOverride: Bool = false
    ) -> String {
        let id = cacheId(entry.category)
        // Known to be in the phone's language already: nothing to translate, and nothing to look up.
        // This is the common case (every default on an en or pt phone), so it skips the cache.
        if let known = source(of: entry)?.language, known.split(separator: "-").first
            == language.languageCode?.identifier[...],
            cache.override(forTagId: id, language: language.minimalIdentifier) == nil {
            return text
        }
        // A machine translation comes back cased like the default names (`machineDisplayName`).
        if ignoringOverride {
            guard isEnabled else { return text }
            return AllocationTag.machineDisplayName(id: id, name: text, in: language, cache: cache)
        }
        guard cache === TagTranslationCache.shared else {
            return AllocationTag.resolveDisplayName(id: id, name: text, in: language, cache: cache, isEnabled: isEnabled)
        }
        return TagDisplayNameResolver.shared.displayName(
            id: id, name: text, in: language, cache: cache, isEnabled: isEnabled)
    }

    /// True when the edit screen should offer the "Name in <language>" fix: the switch is on, the
    /// device can translate, and the name is not already in the phone's language.
    static func offersOverride(for entry: CategoryEntry, in language: Locale.Language = Locale.current.language) -> Bool {
        guard #available(iOS 26.0, *), UserDefaultsManager.isTagNameTranslationEnabled() else { return false }
        guard let source = source(of: entry) else { return false }
        if let known = source.language {
            return Locale.Language(identifier: known).languageCode != language.languageCode
        }
        if let recorded = TagTranslationCache.shared.sourceLanguage(forTagId: cacheId(entry.category), name: source.text) {
            return Locale.Language(identifier: recorded).languageCode != language.languageCode
        }
        return true
    }

    /// Hooks the catalog up to the translations. Call once at launch.
    static func install(on catalog: CategoryCatalog = .shared) {
        catalog.nameResolver = { entry, text in displayName(for: entry, text: text) }
        catalog.afterReload = { catalog in repairNameLanguagesOnce(catalog: catalog) }
    }

    // MARK: - Data fix (2.0 builds before the fix)

    static let repairDoneKeyPrefix = "categoryNameLanguageRepair_v1_"

    /// Early 2.0 builds saved every typed name with the phone's language, so a Portuguese name on
    /// an English phone counted as English and was never translated. Once per user, this works the
    /// language out again from the text (nil when unsure, so the pass guesses) and drops the
    /// language the pass had recorded for it. Only the name-language column changes.
    static func repairNameLanguagesOnce(
        catalog: CategoryCatalog,
        cache: TagTranslationCache = .shared,
        defaults: UserDefaults = .standard,
        detect: (String) -> String? = { CategoryCatalog.detectNameLanguage($0) }
    ) {
        guard let user = catalog.repositoryUser, !user.isEmpty else { return }
        let doneKey = repairDoneKeyPrefix + user
        guard !defaults.bool(forKey: doneKey) else { return }
        // Set first: the reload below runs this hook again.
        defaults.set(true, forKey: doneKey)

        var changed = false
        for entry in catalog.allEntries {
            guard let typed = entry.customName, !typed.isEmpty else { continue }
            let detected = detect(typed)
            guard detected != entry.nameLanguage else { continue }
            if catalog.repairNameLanguage(detected, for: entry.category) {
                cache.removeSourceLanguage(forTagId: cacheId(entry.category), name: typed)
                changed = true
            }
        }
        if changed { catalog.reload() }
    }

    /// Drops a deleted category's translations and override, so a reused key starts clean.
    static func forget(_ category: TransactionCategory, cache: TagTranslationCache = .shared) {
        cache.forget(tagId: cacheId(category))
    }
}
