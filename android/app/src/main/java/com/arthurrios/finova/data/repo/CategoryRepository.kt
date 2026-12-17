package com.arthurrios.finova.data.repo

import com.arthurrios.finova.data.db.CategoryEntity
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.model.BuiltInCategory
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.model.CategoryEntry
import com.arthurrios.finova.domain.model.TransactionCategory
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** Why a category write was refused (the name rules are in [CategoryCatalog.validateName]). */
sealed class CategoryWriteException(message: String) : Exception(message) {
    class LimitReached : CategoryWriteException("limit")
    class InUse(val count: Int) : CategoryWriteException("in use: $count")
    class CannotHide : CategoryWriteException("cannot hide")
    class CannotDelete : CategoryWriteException("cannot delete")
    class NotFound : CategoryWriteException("not found")
}

/**
 * The categories table of one account. Port of the iOS CategoryRepository + CategoryCatalog
 * writes. Every write lands in Room; the table's flow publishes the result to [CategoryCatalog],
 * so every screen sees it.
 */
class CategoryRepository(
    private val db: FinovaDatabase,
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
    /** The active space: the catalog follows it (a group shows the built-ins and its own categories). */
    private val spaces: kotlinx.coroutines.flow.StateFlow<com.arthurrios.finova.data.db.DataSpace> =
        kotlinx.coroutines.flow.MutableStateFlow(com.arthurrios.finova.data.db.DataSpace.PERSONAL),
) {
    private val dao get() = db.categories()
    private val space get() = spaces.value

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    val entries: Flow<List<CategoryEntry>> = spaces
        .map { it.groupId }
        .distinctUntilChanged()
        .flatMapLatest { g -> dao.observeAll(g) }
        .map { rows -> rows.map { it.toEntry() } }

    /** Seeds the 27 once and keeps the in-memory catalog in step with the table. */
    fun start(scope: CoroutineScope): Job = scope.launch {
        ensureBuiltIns()
        entries.collect { CategoryCatalog.publish(it) }
    }

    /** `INSERT OR IGNORE`: safe on every launch, never undoes a rename, a hide or a new order. */
    /** A fresh seed gets the oldest sync clock ([SyncFieldClocks.markSeeded]), as on iOS. */
    suspend fun ensureBuiltIns() {
        val stamp = now()
        val rows = BuiltInCategory.entries.mapIndexed { index, builtIn ->
            CategoryEntity(
                key = builtIn.key, uuid = "builtin." + builtIn.key, sortOrder = index,
                createdAt = stamp, updatedAt = stamp,
            )
        }
        val ids = dao.insertIfMissing(rows)
        val seeded = rows.zip(ids).filter { (_, id) -> id != -1L }.map { (row, _) -> row.uuid }
        if (seeded.isNotEmpty()) SyncFieldClocks.markSeeded(db.openHelper.writableDatabase, "categories", seeded)
    }

    /**
     * Makes a new category at the end of the list. [shownName] is what each existing category is
     * called on screen, for the duplicate check. [language] is the language of [name] when it is
     * known for sure; null lets the translation pass work it out. Never pass the phone's language
     * as a guess: a Portuguese name typed on an English phone would then never be translated.
     */
    suspend fun create(
        name: String, iconAsset: String?, colorIndex: Int?, language: String?,
        shownName: (CategoryEntry) -> String,
    ): TransactionCategory {
        val clean = CategoryCatalog.validateName(name, shownName = shownName).getOrThrow()
        val live = dao.getAll(space.groupId).filter { !it.isDeleted }
        if (live.count { BuiltInCategory.of(it.key) == null } >= CategoryCatalog.MAX_CUSTOM) {
            throw CategoryWriteException.LimitReached()
        }
        val uuid = UUID.randomUUID().toString().lowercase()
        val key = TransactionCategory.CUSTOM_PREFIX + uuid
        val stamp = now()
        dao.insert(
            space = space,
            row = CategoryEntity(
                key = key, uuid = uuid, name = clean, nameLanguage = language, iconAsset = iconAsset,
                colorIndex = colorIndex, sortOrder = (live.maxOfOrNull { it.sortOrder } ?: -1) + 1,
                createdAt = stamp, updatedAt = stamp,
            ),
        )
        return TransactionCategory.fromKey(key)
    }

    /**
     * Renames, re-icons and recolours. A blank name, or the built-in's own [defaultName], resets a
     * built-in's name. A custom category's name cannot be blank. [language]: as in [create].
     */
    suspend fun update(
        category: TransactionCategory, name: String?, iconAsset: String?, colorIndex: Int?, language: String?,
        defaultName: String?, shownName: (CategoryEntry) -> String,
    ) {
        val row = find(category)
        var updated = row.copy(iconAsset = iconAsset, colorIndex = colorIndex)
        if (!name.isNullOrBlank()) {
            val clean = CategoryCatalog.validateName(name, editing = category, shownName = shownName).getOrThrow()
            updated = when {
                defaultName != null && CategoryCatalog.fold(clean) == CategoryCatalog.fold(defaultName) ->
                    updated.copy(name = null, nameLanguage = null)
                clean != row.name -> updated.copy(name = clean, nameLanguage = language)
                else -> updated
            }
        } else if (category.isBuiltIn) {
            updated = updated.copy(name = null, nameLanguage = null)
        } else {
            CategoryCatalog.validateName("", shownName = shownName).getOrThrow()
        }
        write(updated)
    }

    suspend fun setHidden(category: TransactionCategory, hidden: Boolean) {
        if (hidden && category in CategoryCatalog.neverHidden) throw CategoryWriteException.CannotHide()
        write(find(category).copy(isHidden = hidden))
    }

    /** Writes a new order. [order] is the full list; only the relative order matters. */
    suspend fun reorder(order: List<TransactionCategory>) {
        val rows = dao.getAll(space.groupId).associateBy { it.key }
        val changed = order.mapIndexedNotNull { index, category ->
            rows[category.key]?.takeIf { it.sortOrder != index }?.let { stamped(it.copy(sortOrder = index)) }
        }
        if (changed.isNotEmpty()) dao.updateAll(changed, space)
    }

    suspend fun usageCount(category: TransactionCategory): Int =
        runCatching { dao.usageCount(category.key, space.groupId) }.getOrDefault(1) // a failed count counts as "in use"

    /**
     * Deletes a user-made category that nothing uses. A used one throws [CategoryWriteException.InUse]
     * (the screen offers Hide). Soft delete: the row stays for a future sync. [onDeleted] drops
     * anything else that points at it (its tag link).
     */
    suspend fun delete(category: TransactionCategory, onDeleted: (TransactionCategory) -> Unit = {}) {
        if (category.isBuiltIn) throw CategoryWriteException.CannotDelete()
        val row = find(category)
        val used = usageCount(category)
        if (used > 0) throw CategoryWriteException.InUse(used)
        write(row.copy(isDeleted = true))
        onDeleted(category)
    }

    /** Debug seed only: a custom category with a fixed key, brought back shown and undeleted. */
    suspend fun upsertSeeded(category: TransactionCategory, name: String, iconAsset: String?, colorIndex: Int?, language: String) {
        val existing = dao.getAll(space.groupId)
        val row = existing.firstOrNull { it.key == category.key }
        if (row != null) {
            write(row.copy(name = name, nameLanguage = language, iconAsset = iconAsset, colorIndex = colorIndex, isHidden = false, isDeleted = false))
        } else {
            val stamp = now()
            dao.insert(
                space = space,
                row = CategoryEntity(
                    key = category.key, uuid = UUID.randomUUID().toString().lowercase(), name = name,
                    nameLanguage = language, iconAsset = iconAsset, colorIndex = colorIndex,
                    sortOrder = (existing.maxOfOrNull { it.sortOrder } ?: -1) + 1, createdAt = stamp, updatedAt = stamp,
                ),
            )
        }
    }

    private suspend fun find(category: TransactionCategory): CategoryEntity =
        dao.getAll(space.groupId).firstOrNull { it.key == category.key && !it.isDeleted } ?: throw CategoryWriteException.NotFound()

    private suspend fun write(row: CategoryEntity) = dao.update(stamped(row), space)

    private fun stamped(row: CategoryEntity) = row.copy(updatedAt = now(), syncStatus = "pending", rev = row.rev + 1)
}

fun CategoryEntity.toEntry(): CategoryEntry = CategoryEntry(
    category = TransactionCategory.fromKey(key), uuid = uuid, customName = name, nameLanguage = nameLanguage,
    iconAsset = iconAsset, colorIndex = colorIndex, sortOrder = sortOrder, isHidden = isHidden, isDeleted = isDeleted,
)
