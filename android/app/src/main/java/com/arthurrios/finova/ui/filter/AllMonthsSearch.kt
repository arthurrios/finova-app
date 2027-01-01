package com.arthurrios.finova.ui.filter

import android.content.Context
import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.dashboard.TransactionRowUi
import java.time.LocalDate

/*
 * A search looks in every month, not only the one on screen (Arthur, 2027-01-01). The same rules on
 * iPhone (AllMonthsSearch.swift), Android and web: "Coming up" has what is after today, the soonest
 * first, with only the next one of each repeat; "Until today" has everything else, the newest first.
 */

/** A part of a list, with its heading. A month's own list is one part without one. */
data class RowPart(@StringRes val heading: Int?, val rows: List<TransactionRowUi>)

data class SearchResult(
    /** After today, the soonest first. A series has only its next one. */
    val next: List<TransactionRowUi>,
    /** Today and before, the newest first. */
    val done: List<TransactionRowUi>,
) {
    /** The parts that have rows. */
    val parts: List<RowPart> =
        listOf(RowPart(R.string.search_part_next, next), RowPart(R.string.search_part_done, done)).filter { it.rows.isNotEmpty() }
}

/** The rows of every month with their titles ready to compare. Made once per list, not per letter. */
class SearchIndex(rows: List<TransactionRowUi>, title: (TransactionRowUi) -> String = { it.title }) {
    /** Newest first; rows of one day stay in the order given. */
    private val entries = rows.sortedByDescending { it.date }.map { TransactionFilters.normalizeForSearch(title(it)) to it }

    fun search(text: String, filters: TransactionFilters, today: LocalDate): SearchResult {
        val needle = TransactionFilters.normalizeForSearch(text.trim())
        if (needle.isEmpty()) return SearchResult(emptyList(), emptyList())
        // The day range belongs to the month on screen, so a search in every month leaves it out.
        val kept = filters.withoutDayFilter()
        val (next, done) = entries.filter { (title, row) -> title.contains(needle) && kept.matches(row) }
            .map { it.second }.partition { it.date > today }
        return SearchResult(next.asReversed().distinctBy { it.series }, done)
    }
}

/** The title as the list shows it: a statement's row holds only its card's name. */
fun TransactionRowUi.shownTitle(context: Context): String =
    if (statementTransactionCount != null) context.getString(R.string.credit_card_statement_title, title) else title

/** What is typed in Home's search field. One for the whole screen: another month starts without it. */
class HomeSearch(text: String = "") {
    var text by mutableStateOf(text)
    val isOn: Boolean get() = text.isNotBlank()

    companion object {
        val Saver = Saver<HomeSearch, String>({ it.text }, { HomeSearch(it) })
    }
}

/** What the search finds in [rows], every month's. Null: nothing is typed, or the rows are still being read. */
@Composable
fun rememberSearchResult(search: HomeSearch, rows: List<TransactionRowUi>?, filters: TransactionFilters): SearchResult? {
    val context = LocalContext.current
    val isOn = search.isOn
    val index = remember(rows, isOn, context) { if (isOn && rows != null) SearchIndex(rows) { it.shownTitle(context) } else null }
    return remember(index, search.text, filters) { index?.search(search.text, filters, LocalDate.now()) }
}
