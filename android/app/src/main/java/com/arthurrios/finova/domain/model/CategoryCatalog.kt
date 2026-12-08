package com.arthurrios.finova.domain.model

import java.text.Normalizer
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/** One row of the categories table, as the app uses it. Port of iOS CategoryEntry. */
data class CategoryEntry(
    val category: TransactionCategory,
    val uuid: String,
    /** A rename of a built-in, or the name of a user-made category. Null = the built-in's own name. */
    val customName: String? = null,
    /** The language [customName] was typed in (BCP 47). Feeds name translation. */
    val nameLanguage: String? = null,
    /** iOS-style asset name ("lucide_iconMarket"), so a synced row means the same icon on both. Null = default. */
    val iconAsset: String? = null,
    /** Index into the tag palette. Null = the app's magenta. */
    val colorIndex: Int? = null,
    val sortOrder: Int,
    val isHidden: Boolean = false,
    val isDeleted: Boolean = false,
) {
    val builtIn: BuiltInCategory? get() = category.builtIn
    val isBuiltIn: Boolean get() = builtIn != null
}

/** Why a name was refused. */
sealed interface CategoryNameError {
    data object Empty : CategoryNameError
    data object TooLong : CategoryNameError
    data class Duplicate(val existing: TransactionCategory, val isHidden: Boolean) : CategoryNameError
}

/**
 * The user's categories, in memory, for every screen and for the domain code. Port of the iOS
 * CategoryCatalog's read side; writes go through `CategoryRepository`, which publishes here.
 *
 * Until a database publishes, it holds the 27 defaults in their default order, so pure domain code
 * (and its unit tests) behaves exactly as before custom categories.
 */
object CategoryCatalog {
    const val MAX_NAME_LENGTH = 24
    const val MAX_CUSTOM = 100

    /** Written by the app itself (card statements, wallet transfers); never offered in pickers. */
    val systemOnly: Set<TransactionCategory> = setOf(TransactionCategory.CreditCard, TransactionCategory.Transfer)
    /** Can be renamed and re-iconed, but never hidden: the app falls back to them or writes them. */
    val neverHidden: Set<TransactionCategory> =
        setOf(TransactionCategory.CreditCard, TransactionCategory.Transfer, TransactionCategory.Miscellaneous)

    fun defaults(): List<CategoryEntry> = BuiltInCategory.entries.mapIndexed { index, builtIn ->
        CategoryEntry(TransactionCategory.of(builtIn), uuid = "builtin." + builtIn.key, sortOrder = index)
    }

    private val state = MutableStateFlow(defaults())

    /** Every row, deleted ones included, in the user's order. */
    val flow: StateFlow<List<CategoryEntry>> = state

    /** Live rows (hidden ones included), in the user's order. */
    val all: List<CategoryEntry> get() = state.value.filter { !it.isDeleted }

    /** What lists show: live and not hidden. */
    val visible: List<TransactionCategory> get() = all.filter { !it.isHidden }.map { it.category }

    /** Replaces the in-memory list. An empty list (no database yet) means the defaults. */
    fun publish(rows: List<CategoryEntry>) {
        state.value = if (rows.isEmpty()) defaults() else rows.sortedWith(compareBy({ it.sortOrder }, { it.category.key }))
    }

    /** Back to the defaults (sign-out, tests). */
    fun reset() = publish(emptyList())

    fun entry(category: TransactionCategory): CategoryEntry? = state.value.firstOrNull { it.category == category }

    /**
     * What a picker offers. [including] keeps the current value of an edited row in the list even
     * when it is hidden, so saving does not change it.
     */
    fun pickable(
        excluding: Set<TransactionCategory> = systemOnly,
        including: TransactionCategory? = null,
    ): List<TransactionCategory> = all.filter { entry ->
        entry.category == including || (!entry.isHidden && entry.category !in excluding)
    }.map { it.category }

    /** Case- and accent-insensitive form, for duplicate checks and search. */
    fun fold(text: String): String =
        Normalizer.normalize(text.trim(), Normalizer.Form.NFD).replace(Regex("\\p{Mn}+"), "").lowercase()

    /**
     * Trims, checks length and duplicates. Duplicates compare the name shown in the phone's
     * language ([shownName]), against every live category, hidden ones too.
     */
    fun validateName(
        raw: String,
        editing: TransactionCategory? = null,
        shownName: (CategoryEntry) -> String,
    ): Result<String> {
        val name = raw.trim()
        if (name.isEmpty()) return Result.failure(NameException(CategoryNameError.Empty))
        if (name.length > MAX_NAME_LENGTH) return Result.failure(NameException(CategoryNameError.TooLong))
        val folded = fold(name)
        for (entry in all) {
            if (entry.category == editing) continue
            if (fold(shownName(entry)) == folded) {
                return Result.failure(NameException(CategoryNameError.Duplicate(entry.category, entry.isHidden)))
            }
        }
        return Result.success(name)
    }

    class NameException(val error: CategoryNameError) : Exception(error.toString())
}
