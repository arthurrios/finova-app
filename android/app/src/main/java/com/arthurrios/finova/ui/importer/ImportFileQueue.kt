package com.arthurrios.finova.ui.importer

import java.time.LocalDate

/**
 * Files picked together, still to review. One at a time: each file is read only when its turn
 * comes, so it is checked against the rows the files before it added. Kept apart from the view
 * model so it can be tested. Port of ImportFileQueue on iOS.
 */
class ImportFileQueue<T> {
    private val items = ArrayDeque<T>()
    private var total = 0

    /** "2 of 4" for the file under review. Null for a single file. */
    var position: Pair<Int, Int>? = null
        private set

    /** The newest added row over all files of this pick. The dashboard opens on its month. */
    var newestAddedDate: LocalDate? = null
        private set

    val hasMore: Boolean get() = items.isNotEmpty()

    /** Replaces the queue with a new pick. Call [next] to get the first file. */
    fun start(files: List<T>) {
        items.clear()
        items.addAll(files)
        total = files.size
        position = null
        newestAddedDate = null
    }

    /** The next file, or null when none is left. */
    fun next(): T? {
        val item = items.removeFirstOrNull()
        position = if (item != null && total > 1) (total - items.size) to total else null
        return item
    }

    fun noteAdded(newest: LocalDate?) {
        if (newest == null) return
        newestAddedDate = newestAddedDate?.let { maxOf(it, newest) } ?: newest
    }
}
