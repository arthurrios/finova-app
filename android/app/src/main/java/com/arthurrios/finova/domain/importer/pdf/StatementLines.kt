package com.arthurrios.finova.domain.importer.pdf

import kotlin.math.abs
import kotlin.math.max

/** One visual line of a statement page. [x] is its first word's x; [y] its top. */
data class StatementLine(val page: Int, val y: Double, val words: List<PdfWord>) {
    val text: String = words.joinToString(" ") { it.text }
    val x: Double get() = words.firstOrNull()?.x ?: 0.0
    /** The median word height: the line's height for the continuation rule. */
    val height: Double get() = words.map { it.height }.sorted().let { if (it.isEmpty()) 0.0 else it[it.size / 2] }
}

/** Words into lines, minus repeated page headers/footers and page numbers (spec step 2). */
object StatementLineBuilder {
    private val PageNumber = listOf(
        Regex("""^\d+\s+de\s+\d+$""", RegexOption.IGNORE_CASE),
        Regex("""^p[aá]gina\s+\d+(\s+de\s+\d+)?$""", RegexOption.IGNORE_CASE),
    )
    private const val EDGE = 0.12

    fun build(doc: PdfTextDocument): List<StatementLine> {
        val perPage = doc.pages.map { page -> page to group(page) }
        val pageCount = doc.pages.size
        // On how many pages each line key appears AT THE EDGE (iOS `repeatedKeys`). Counting a key
        // anywhere on the page dropped real rows near a page edge: "12/05/2023 09689 01850 2.201,27 (-)"
        // has the same digit shape as rows on other pages.
        val pagesWithKey = HashMap<String, MutableSet<Int>>()
        for ((page, lines) in perPage) for (line in lines) {
            if (atEdge(line, page)) pagesWithKey.getOrPut(key(line.text)) { mutableSetOf() } += page.index
        }

        return perPage.flatMap { (page, lines) ->
            lines.filterNot { line ->
                val text = line.text.trim()
                if (PageNumber.any { it.matches(text) }) return@filterNot true
                val repeats = pagesWithKey[key(line.text)]?.size ?: 0
                atEdge(line, page) && repeats >= 2 && repeats * 2 >= pageCount
            }
        }
    }

    private fun atEdge(line: StatementLine, page: PdfPageText): Boolean =
        line.y < page.height * EDGE || line.y > page.height * (1 - EDGE)

    /** Lowercased, digits as `#`, spaces collapsed: "Página 2 de 5" and "Página 3 de 5" share a key. */
    fun key(text: String): String = text.lowercase().replace(Regex("\\d"), "#").replace(Regex("\\s+"), " ").trim()

    /** One page's lines, nothing dropped. The header reader reads page one's repeated header from these. */
    fun group(page: PdfPageText): List<StatementLine> {
        if (page.words.isEmpty()) return emptyList()
        val heights = page.words.map { it.height }.sorted()
        val tolerance = max(2.0, 0.4 * heights[heights.size / 2])
        val lines = mutableListOf<MutableList<PdfWord>>()
        var center = 0.0
        for (word in page.words.sortedBy { it.centerY }) {
            val current = lines.lastOrNull()
            if (current != null && abs(word.centerY - center) <= tolerance) {
                current += word
                center = current.sumOf { it.centerY } / current.size
            } else {
                lines += mutableListOf(word)
                center = word.centerY
            }
        }
        return lines.map { words -> StatementLine(page.index, words.minOf { it.y }, words.sortedBy { it.x }) }
    }
}
