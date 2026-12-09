package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.normalizedForSearch
import java.time.LocalDate

/**
 * The small readers the header reader and the line parser share (spec step 2; iOS
 * `StatementTokens`): folded text, Portuguese months, a leading date and trailing amounts. Dates
 * and amounts are read over the line's WORDS, so a match knows which word the description starts at.
 */
object StatementText {
    private val Spaces = Regex("""\s+""")

    /** Lowercase, accents removed, spaces collapsed. */
    fun fold(text: String): String = text.normalizedForSearch().trim().replace(Spaces, " ")

    private val Months = listOf("jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez")
    private val FullMonths = listOf("janeiro", "fevereiro", "marco", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro")

    /** "nov", "NOV.", "novembro" → 11. A longer word must still be the month's name, not any "nov…". */
    fun month(word: String): Int? {
        val letters = fold(word).filter(Char::isLetter)
        if (letters.length < 3) return null
        val index = Months.indexOf(letters.take(3))
        if (index < 0) return null
        return if (letters.length == 3 || FullMonths[index].startsWith(letters)) index + 1 else null
    }

    /** A day and month, with the year when the line printed one. */
    data class DayMonth(val day: Int, val month: Int, val year: Int?)

    /** A date at the start of [words] (`dd/MM`, `dd/MM/yy`, `dd/MM/yyyy`, `dd MMM`, `dd MMM yyyy`) and how many words it used. */
    fun leadingDate(words: List<String>): Pair<DayMonth, Int>? {
        val first = words.firstOrNull() ?: return null
        val slash = first.split('/')
        if ((slash.size == 2 || slash.size == 3) && slash.all { it.isNotEmpty() && it.all(Char::isDigit) } &&
            slash[0].length <= 2 && slash[1].length <= 2
        ) {
            val day = slash[0].toInt(); val month = slash[1].toInt()
            if (valid(day, month)) {
                var year: Int? = null
                if (slash.size == 3) {
                    if (slash[2].length != 2 && slash[2].length != 4) return null
                    year = if (slash[2].length == 2) 2000 + slash[2].toInt() else slash[2].toInt()
                }
                return DayMonth(day, month, year) to 1
            }
        }
        if (first.length > 2 || !first.all(Char::isDigit) || words.size < 2) return null
        val day = first.toInt()
        val month = month(words[1]) ?: return null
        if (!valid(day, month)) return null
        if (words.size >= 3 && words[2].length == 4 && words[2].all(Char::isDigit)) return DayMonth(day, month, words[2].toInt()) to 3
        return DayMonth(day, month, null) to 2
    }

    private fun valid(day: Int, month: Int) = day in 1..31 && month in 1..12

    fun date(year: Int, month: Int, day: Int): LocalDate? = runCatching { LocalDate.of(year, month, day) }.getOrNull()

    /** Every full date on a FOLDED line, in order: `dd de <mes> de yyyy`, `dd/MM/yyyy`, `dd <mes> yyyy`. */
    fun dates(folded: String): List<LocalDate> {
        val patterns = listOf(
            Regex("""(\d{1,2}) de ([a-z]+) de (\d{4})"""),
            Regex("""(\d{1,2})/(\d{1,2})/(\d{4})"""),
            Regex("""(\d{1,2}) ([a-z]{3,9})\.? (\d{4})"""),
        )
        val found = sortedMapOf<Int, LocalDate>()
        for (pattern in patterns) for (m in pattern.findAll(folded)) {
            val day = m.groupValues[1].toInt()
            val month = m.groupValues[2].toIntOrNull() ?: month(m.groupValues[2]) ?: continue
            val date = date(m.groupValues[3].toInt(), month, day) ?: continue
            found.putIfAbsent(m.range.first, date)
        }
        return found.values.toList()
    }

    /**
     * One amount token. [cents] is signed as printed (negative only when the text says so);
     * [explicitSign] is -1/+1 when the text carried a sign (`-`, `−`, `+`, `(…)`, trailing D/C);
     * [start] is the index of the first word it used.
     */
    data class Amount(val cents: Long, val explicitSign: Int?, val start: Int)

    private val Core = Regex("""^[-−+]?(?:R\$)?[-−+]?\(?(?:\d{1,3}(?:\.\d{3})+|\d+),\d{2}\)?[-−]?$""")
    private val Suffixes = setOf("D", "C", "(+)", "(-)")
    private val SignWords = setOf("-", "−", "+", "-R$", "−R$", "+R$")

    /**
     * The amount ending at `words[end - 1]`: `1.234,56`, `-1.234,56`, `1.234,56-`, `R$ 1.234,56`,
     * `- R$ 12,00`, `(12,00)`, `1.234,56 D`. A separate sign, `R$` or D/C word joins the number only
     * when it sits right next to it (gap ≤ max(6 pt, text height), Revision 3): a hyphen ending a
     * description ("LTDA. -") is far left of the amount column and is not a minus sign.
     */
    fun trailingAmount(words: List<PdfWord>, end: Int): Amount? {
        var index = end - 1
        if (index < 0) return null
        fun close(left: Int, right: Int): Boolean =
            words[right].x - (words[left].x + words[left].width) <= maxOf(6.0, words[left].height, words[right].height)
        val texts = words.map { it.text }
        // A trailing D/C or (+)/(-) is the sign. Statements print it in its own column (Caixa
        // "946,90      C", Banco do Brasil "556,87 (-)"), so it may sit a column gap away.
        fun suffixClose(left: Int, right: Int): Boolean =
            words[right].x - (words[left].x + words[left].width) <= maxOf(48.0, 4 * maxOf(words[left].height, words[right].height))
        var suffix: String? = null
        if (texts[index] in Suffixes && index >= 1 && Core.matches(texts[index - 1]) && suffixClose(index - 1, index)) {
            suffix = texts[index]
            index -= 1
        }
        if (!Core.matches(texts[index])) return null
        var start = index
        if (start >= 1 && texts[start - 1] == "R$" && close(start - 1, start)) start -= 1
        if (start >= 1 && texts[start - 1] in SignWords && close(start - 1, start)) start -= 1

        val text = texts.subList(start, index + 1).joinToString("")
        val magnitude = texts[index].filter(Char::isDigit).toLongOrNull() ?: return null
        val sign = when {
            text.contains('-') || text.contains('−') || text.contains('(') || suffix == "D" || suffix == "(-)" -> -1
            text.contains('+') || suffix == "C" || suffix == "(+)" -> 1
            else -> null
        }
        return Amount(if (sign == -1) -magnitude else magnitude, sign, start)
    }

    /** Up to two trailing amounts, left one first: `[amount]` or `[amount, balance]`. */
    fun trailingAmounts(words: List<PdfWord>): List<Amount> {
        val last = trailingAmount(words, words.size) ?: return emptyList()
        val before = trailingAmount(words, last.start) ?: return listOf(last)
        return listOf(before, last)
    }
}
