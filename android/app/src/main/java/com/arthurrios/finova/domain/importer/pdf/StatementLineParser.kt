package com.arthurrios.finova.domain.importer.pdf

import java.time.LocalDate
import kotlin.math.abs
import kotlin.math.max

/** One transaction read from a statement. [signedCents] is as the user sees it: money out negative, extrato and fatura alike. */
data class StatementRow(
    val date: LocalDate,
    val description: String,
    val signedCents: Long,
    val balanceCents: Long?,
    val raw: String,
    val page: Int,
    val y: Double,
    /** Fatura only: the last 4 digits of the card section this row is in (main, adicional or virtual). */
    val cardLast4: String? = null,
) {
    /** Never prints the description or the raw line. */
    override fun toString() = "StatementRow(page=$page)"
}

/** Fatura only: one card's part of the bill (plan §6.1b). All sections pay ONE bank bill. */
data class StatementCardSection(
    val last4: String,
    /** The header line as printed ("Cartão virtual final 9876"), for the review screen. */
    val label: String,
    /** The section's own printed subtotal ("Total do cartão final 9876"), when there is one. */
    val subtotalCents: Long? = null,
) {
    override fun toString() = "StatementCardSection(subtotal=${subtotalCents != null})"
}

/**
 * The generic, deterministic line parser (spec step 2, Revision 2; iOS `StatementLineParser`). Every
 * date and amount is read from the text; nothing is guessed. Bank profiles add rules later.
 */
object StatementLineParser {
    class Result(val rows: List<StatementRow>, val unreadLines: List<String>, val sections: List<StatementCardSection> = emptyList()) {
        override fun toString() = "StatementLineParser.Result(rows=${rows.size}, unreadLines=${unreadLines.size})"
    }

    /** A card named by its last 4 digits: "final 1234", "•••• 1234", "**** 1234". Folded text. */
    private val CardNumber = Regex("""(?:\bfinal|(?:•|\*){2,})\s*(\d{4})\b""")
    /** A subtotal line for one card section. Folded text. */
    private val SectionTotalWords = listOf("subtotal", "total do cartao", "total cartao", "total final", "total parcial")
    /** Words that make a line a section header even before the first dated row. */
    private val SectionHeaderWords = listOf("final", "virtual", "adicional", "cartao")

    fun cardLast4(folded: String): String? = CardNumber.find(folded)?.groupValues?.get(1)

    private val SectionIn = listOf("total de entradas", "entradas", "creditos")
    private val SectionOut = listOf("total de saidas", "saidas", "debitos")
    private val SkipPrefixes = listOf("saldo", "total", "subtotal", "continua", "pagamento minimo", "limite")
    private val FaturaCreditWords = listOf("estorno", "credito", "pagamento recebido")

    private class LastRow(val index: Int, val page: Int, val descriptionX: Double, var bottom: Double, val height: Double, val mid: Double)

    /** The movement table's column header ("Data … Histórico … Valor"): where a row's date and description start. */
    data class TableHeader(val dateX: Double, val descriptionX: Double)

    private val DateHeaderWords = setOf("data", "dia")
    private val DescriptionHeaderWords = listOf("historico", "descricao", "lancamento")
    /** How far a word may sit left of its column header and still be in that column. */
    private const val COLUMN_SLACK = 8.0

    /** A column-header line: a date word, a description word and "valor", and no amount. */
    fun tableHeader(line: StatementLine): TableHeader? {
        val folded = line.words.map { StatementText.fold(it.text) }
        if (folded.size > 14 || "valor" !in folded) return null
        val dateIndex = folded.indexOfFirst { it in DateHeaderWords }
        val descriptionIndex = folded.indexOfFirst { word -> DescriptionHeaderWords.any { word.startsWith(it) } }
        if (dateIndex < 0 || descriptionIndex < 0 || dateIndex >= descriptionIndex) return null
        if (StatementText.trailingAmounts(line.words).isNotEmpty()) return null
        return TableHeader(line.words[dateIndex].x, line.words[descriptionIndex].x)
    }

    /** The column header that starts at `lines[index]`, and how many lines it uses. C6 prints it on two lines. */
    fun tableHeader(lines: List<StatementLine>, index: Int): Pair<TableHeader, Int>? {
        tableHeader(lines[index])?.let { return it to 1 }
        val line = lines[index]
        val next = lines.getOrNull(index + 1) ?: return null
        if (next.page != line.page || next.y - (line.y + line.height) > max(line.height, next.height)) return null
        if (StatementText.trailingAmounts(line.words).isNotEmpty()) return null
        val joined = StatementLine(line.page, line.y, (line.words + next.words).sortedBy { it.x })
        return tableHeader(joined)?.let { it to 2 }
    }

    /** A line that is a row of this table: a date in the date column and an amount. */
    private fun isTableRow(line: StatementLine, table: TableHeader): Boolean {
        val first = line.words.firstOrNull() ?: return false
        if (abs(first.x - table.dateX) > 3 * COLUMN_SLACK) return false
        if (StatementText.leadingDate(line.words.map { it.text }) == null) return false
        return StatementText.trailingAmounts(line.words).isNotEmpty()
    }

    fun parse(lines: List<StatementLine>, info: StatementDocumentInfo, today: LocalDate = LocalDate.now()): Result {
        val rows = mutableListOf<StatementRow>()
        val unread = mutableListOf<String>()
        var currentDate: StatementText.DayMonth? = null
        var section: Int? = null
        var seenFirstDate = false
        var lastRow: LastRow? = null
        val sections = mutableListOf<StatementCardSection>()
        // Fatura: the card section the next rows belong to.
        var currentCard: String? = null
        // With a column header, nothing before the first one is a row (a period line such as
        // "09/11/2026 a 09/12/2026 R$ …" is not), and the header's columns place each row.
        val firstHeader = lines.indices.firstOrNull { tableHeader(lines, it) != null }
        var table: TableHeader? = null
        var skipThrough = -1
        // Table only: description lines printed ABOVE their row's date line (Banco do Brasil
        // "Pagamento de Boleto" over "11/05/2023 … FULANO LTDA 146,40 (-)").
        var pendingPrefix: Pair<String, String>? = null

        for ((lineIndex, line) in lines.withIndex()) {
            if (firstHeader != null && lineIndex < firstHeader) continue
            if (lineIndex <= skipThrough) continue
            val header = tableHeader(lines, lineIndex)
            if (header != null) {
                table = header.first
                skipThrough = lineIndex + header.second - 1
                lastRow = null
                continue
            }
            val heldPrefix = pendingPrefix
            pendingPrefix = null
            var words = line.words
            var texts = words.map { it.text }

            var dated = StatementText.leadingDate(texts)
            // A date that is not in the date column is part of a description ("02/05 14:51 Fulano"
            // under a Banco do Brasil Pix).
            val first = words.firstOrNull()
            if (table != null && dated != null && first != null &&
                abs(first.x - table.dateX) > 3 * COLUMN_SLACK && first.x > table.descriptionX - COLUMN_SLACK
            ) {
                dated = null
            }
            if (info.kind == StatementKind.Fatura && dated == null) {
                val opened = sectionLine(line, seenFirstDate, currentCard, sections)
                if (opened != null) { currentCard = opened; lastRow = null; continue }
            }
            if (dated != null) {
                currentDate = dated.first
                seenFirstDate = true
                words = words.drop(dated.second)
                texts = texts.drop(dated.second)
            }
            // Before the first dated line it is the header part: never a row, never unread.
            if (!seenFirstDate) continue

            val remainder = StatementText.fold(texts.joinToString(" "))
            // In a table, what the description column says ("137180 SALDO DIA" is a balance line).
            if (table != null) {
                // Spaces out: Banco do Brasil spaces the letters of its last line ("S A L D O").
                val columnText = StatementText.fold(words.filter { it.x >= table.descriptionX - COLUMN_SLACK }.joinToString("") { it.text })
                if (SkipPrefixes.any { columnText.startsWith(it.replace(" ", "")) }) { lastRow = null; continue }
            }
            if (SectionIn.any { remainder.startsWith(it) }) { section = 1; lastRow = null; continue }
            if (SectionOut.any { remainder.startsWith(it) }) { section = -1; lastRow = null; continue }
            if (SkipPrefixes.any { remainder.startsWith(it) }) { lastRow = null; continue }

            val amounts = StatementText.trailingAmounts(words)
            val amount = amounts.firstOrNull()
            if (amount == null) {
                // In a table, a description line closer to the NEXT row's date line than to the last
                // row's is the first line of the next row.
                val next = lines.getOrNull(lineIndex + 1)
                if (table != null && dated == null && texts.isNotEmpty() && abs(line.x - table.descriptionX) <= COLUMN_SLACK &&
                    next != null && next.page == line.page && isTableRow(next, table)
                ) {
                    val mid = line.y + line.height / 2
                    val toNext = next.y + next.height / 2 - mid
                    val toLast = lastRow?.takeIf { it.page == line.page }?.let { mid - it.mid } ?: Double.POSITIVE_INFINITY
                    if (toNext < toLast) {
                        pendingPrefix = listOfNotNull(heldPrefix?.first, texts.joinToString(" ")).joinToString(" ") to
                            listOfNotNull(heldPrefix?.second, line.text).joinToString(" ")
                        continue
                    }
                }
                // No amount: maybe the second line of the row above.
                val last = lastRow
                if (dated == null && last != null && last.page == line.page && texts.isNotEmpty() &&
                    line.y - last.bottom <= 2.2 * max(max(last.height, line.height), 1.0) &&
                    abs(line.x - last.descriptionX) <= 4
                ) {
                    val row = rows[last.index]
                    rows[last.index] = row.copy(description = row.description + " " + texts.joinToString(" "), raw = row.raw + " " + line.text)
                    last.bottom = line.y + line.height
                }
                continue
            }

            // In a table, a line with no date in the date column is a row only when its text starts in
            // the description column. A month heading ("Novembro 2026 … Entradas: R$ …") or a box
            // after the table starts at the left edge.
            if (table != null && dated == null && (words.firstOrNull()?.x ?: 0.0) < table.descriptionX - COLUMN_SLACK) {
                lastRow = null
                continue
            }
            // A fatura's undated amount line is a card subtotal, never a row; an extrato groups rows under a day header.
            val day = currentDate
            val date = if (dated != null || info.kind == StatementKind.Extrato) day?.let { resolve(it, info, today) } else null
            if (date == null) {
                unread += line.text
                lastRow = null
                continue
            }

            var descriptionWords = words.subList(0, amount.start)
            // In a table, only the description column: no document number, no second date, no "type" column.
            // The title may be only the line above (Banco do Brasil "Pix - Enviado").
            if (table != null) descriptionWords = descriptionWords.filter { it.x >= table.descriptionX - COLUMN_SLACK }
            // A fatura line names the card first ("•••• 1234"); that is not the description.
            var rowCard = currentCard
            if (descriptionWords.isNotEmpty() && isCardMask(descriptionWords[0].text)) {
                val inWord = descriptionWords[0].text.dropWhile { it == '•' || it == '*' }
                if (inWord.length == 4) rowCard = inWord
                descriptionWords = descriptionWords.drop(1)
                val next = descriptionWords.firstOrNull()?.text
                if (next != null && next.length == 4 && next.all(Char::isDigit)) {
                    rowCard = next
                    descriptionWords = descriptionWords.drop(1)
                }
            }
            val description = (listOfNotNull(heldPrefix?.first) + descriptionWords.map { it.text }).joinToString(" ").trim().split(Regex("""\s+""")).filter { it.isNotEmpty() }.joinToString(" ")
            if (description.isEmpty()) {
                unread += line.text
                lastRow = null
                continue
            }

            rows += StatementRow(
                date = date,
                description = description,
                signedCents = signedCents(amount, description, section, info),
                balanceCents = if (amounts.size == 2) amounts[1].cents else null,
                raw = listOfNotNull(heldPrefix?.second, line.text).joinToString(" "),
                page = line.page,
                y = line.y,
                cardLast4 = if (info.kind == StatementKind.Fatura) rowCard else null,
            )
            lastRow = LastRow(rows.size - 1, line.page, descriptionWords.firstOrNull()?.x ?: table?.descriptionX ?: line.x, line.y + line.height, line.height, line.y + line.height / 2)
        }
        return Result(rows, unread, sections)
    }

    /**
     * A fatura line with no date that opens a card section ("Cartão virtual final 9876", "MARIA •••• 1234")
     * or prints a section's subtotal ("Total do cartão final 9876 1.234,56"). Returns the section the
     * next rows belong to, or null when the line is neither.
     */
    private fun sectionLine(line: StatementLine, seenFirstDate: Boolean, current: String?, sections: MutableList<StatementCardSection>): String? {
        val folded = StatementText.fold(line.text)
        val amounts = StatementText.trailingAmounts(line.words)
        val named = cardLast4(folded)
        if (amounts.size == 1 && SectionTotalWords.any { folded.startsWith(it) }) {
            val last4 = named ?: current ?: return null
            val index = sections.indexOfFirst { it.last4 == last4 }
            if (index < 0) return null
            sections[index] = sections[index].copy(subtotalCents = abs(amounts[0].cents))
            return current
        }
        if (amounts.isNotEmpty() || named == null) return null
        // Before the first row only a line that says what it is opens a section; the summary part
        // prints the main card's number too.
        if (!seenFirstDate && SectionHeaderWords.none { it in folded }) return null
        if (sections.none { it.last4 == named }) {
            sections += StatementCardSection(named, line.text.trim().split(Regex("""\s+""")).joinToString(" "))
        }
        return named
    }

    /**
     * An explicit sign wins; then the section (Nubank "Total de entradas / saídas"); then as printed.
     * A fatura (same as iOS): a charge is money out unless the text is signed negative or the line
     * says it is a credit ("estorno", "credito", "pagamento recebido").
     */
    fun signedCents(amount: StatementText.Amount, description: String, section: Int?, info: StatementDocumentInfo): Long {
        val magnitude = abs(amount.cents)
        if (info.kind == StatementKind.Fatura) {
            if (amount.explicitSign == -1) return magnitude
            val folded = StatementText.fold(description)
            if (FaturaCreditWords.any { it in folded }) return magnitude
            return -magnitude
        }
        amount.explicitSign?.let { return it * magnitude }
        section?.let { return it * magnitude }
        return amount.cents
    }

    /** A line without a year takes it from the statement; a month past the statement's end month is the year before. */
    fun resolve(day: StatementText.DayMonth, info: StatementDocumentInfo, today: LocalDate): LocalDate? {
        day.year?.let { return StatementText.date(it, day.month, day.day) }
        val anchor = info.yearAnchor ?: today
        val year = if (day.month > anchor.monthValue) anchor.year - 1 else anchor.year
        return StatementText.date(year, day.month, day.day)
    }

    private fun isCardMask(word: String): Boolean {
        val marks = word.takeWhile { it == '•' || it == '*' }
        if (marks.length < 2) return false
        val rest = word.drop(marks.length)
        return rest.isEmpty() || (rest.length == 4 && rest.all(Char::isDigit))
    }
}
