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

    private class LastRow(val index: Int, val page: Int, val descriptionX: Double, var bottom: Double, val height: Double)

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

        for (line in lines) {
            var words = line.words
            var texts = words.map { it.text }

            val dated = StatementText.leadingDate(texts)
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
            if (SectionIn.any { remainder.startsWith(it) }) { section = 1; lastRow = null; continue }
            if (SectionOut.any { remainder.startsWith(it) }) { section = -1; lastRow = null; continue }
            if (SkipPrefixes.any { remainder.startsWith(it) }) { lastRow = null; continue }

            val amounts = StatementText.trailingAmounts(words)
            val amount = amounts.firstOrNull()
            if (amount == null) {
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

            // A fatura's undated amount line is a card subtotal, never a row; an extrato groups rows under a day header.
            val day = currentDate
            val date = if (dated != null || info.kind == StatementKind.Extrato) day?.let { resolve(it, info, today) } else null
            if (date == null) {
                unread += line.text
                lastRow = null
                continue
            }

            var descriptionWords = words.subList(0, amount.start)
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
            val description = descriptionWords.joinToString(" ") { it.text }.trim().split(Regex("""\s+""")).filter { it.isNotEmpty() }.joinToString(" ")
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
                raw = line.text,
                page = line.page,
                y = line.y,
                cardLast4 = if (info.kind == StatementKind.Fatura) rowCard else null,
            )
            lastRow = LastRow(rows.size - 1, line.page, descriptionWords.firstOrNull()?.x ?: line.x, line.y + line.height, line.height)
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
