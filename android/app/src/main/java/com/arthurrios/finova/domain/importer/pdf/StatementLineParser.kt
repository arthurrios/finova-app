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
) {
    /** Never prints the description or the raw line. */
    override fun toString() = "StatementRow(page=$page)"
}

/**
 * The generic, deterministic line parser (spec step 2, Revision 2; iOS `StatementLineParser`). Every
 * date and amount is read from the text; nothing is guessed. Bank profiles add rules later.
 */
object StatementLineParser {
    class Result(val rows: List<StatementRow>, val unreadLines: List<String>) {
        override fun toString() = "StatementLineParser.Result(rows=${rows.size}, unreadLines=${unreadLines.size})"
    }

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

        for (line in lines) {
            var words = line.words
            var texts = words.map { it.text }

            val dated = StatementText.leadingDate(texts)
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
            if (descriptionWords.isNotEmpty() && isCardMask(descriptionWords[0].text)) {
                descriptionWords = descriptionWords.drop(1)
                val next = descriptionWords.firstOrNull()?.text
                if (next != null && next.length == 4 && next.all(Char::isDigit)) descriptionWords = descriptionWords.drop(1)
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
            )
            lastRow = LastRow(rows.size - 1, line.page, descriptionWords.firstOrNull()?.x ?: line.x, line.y + line.height, line.height)
        }
        return Result(rows, unread)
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
