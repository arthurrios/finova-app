package com.arthurrios.finova.domain.importer.pdf

import java.time.LocalDate
import kotlin.math.abs

enum class StatementKind { Extrato, Fatura }

/**
 * What a statement says about itself (spec step 2). [bank] is a [StatementBank] id or "unknown". [unreadLines] are the texts of lines with an amount that were
 * not read as rows: memory only, for the review screen, never logged or stored.
 */
data class StatementDocumentInfo(
    val kind: StatementKind = StatementKind.Extrato,
    val bank: String = "unknown",
    /** Last 4 digits of the account (extrato) or card (fatura). Part of the content fingerprint. */
    val accountLast4: String? = null,
    val periodStart: LocalDate? = null,
    val periodEnd: LocalDate? = null,
    val dueDate: LocalDate? = null,
    val openingBalanceCents: Long? = null,
    val closingBalanceCents: Long? = null,
    val totalInCents: Long? = null,
    val totalOutCents: Long? = null,
    val totalDueCents: Long? = null,
    /** "Fatura anterior", signed as printed (Revision 3). */
    val previousDueCents: Long? = null,
    val unreadLines: List<String> = emptyList(),
    /**
     * Extrato: interest printed in the header summary only ("Rendimento"), with no row of its own.
     * The engine imports it as one income row.
     */
    val interestCents: Long? = null,
) {
    /** The date the line parser takes a missing year from. */
    val yearAnchor: LocalDate? get() = periodEnd ?: dueDate

    /** Counts only: the unread texts and the account digits never reach a log. */
    override fun toString() = "StatementDocumentInfo(kind=$kind, bank=$bank, unreadLines=${unreadLines.size})"
}

object StatementHeaderReader {
    private val Account = Regex("""conta[:\s]+([\d.\-]{4,})""")
    private val CardMask = Regex("""(?:•|\*){2,}\s*(\d{4})""")
    private val Joiner = Regex("""\s(a|ate)\s""")

    /** A line that prints the bill's total. Folded text. */
    val FaturaTotalPrefixes = listOf("total desta fatura", "total da fatura", "total da sua fatura")

    /** A title that names a card bill. Read in the header part only: an extrato's rows say "Pagamento Fatura de …" too. */
    private val FaturaTitles = listOf("fatura do cartao", "fatura de cartao", "fatura do seu cartao")

    /**
     * Whether the statement is a card bill. Any bank: "fatura" with "vencimento" anywhere, or a strong
     * marker (a "Total desta fatura" line, a "Fatura do cartão" title before the first row). "fatura"
     * alone is never enough: a bill payment row in an extrato says it.
     */
    fun isFatura(lines: List<StatementLine>, folded: List<String>): Boolean {
        val all = folded.joinToString("\n")
        if ("fatura" in all && "vencimento" in all) return true
        if (folded.any { text -> FaturaTotalPrefixes.any { text.startsWith(it) } }) return true
        return folded.take(firstDatedIndex(lines)).any { text -> FaturaTitles.any { it in text } }
    }

    /** Index of the first line that starts with a date: every line before it is the header part. */
    fun firstDatedIndex(lines: List<StatementLine>): Int =
        lines.indexOfFirst { line -> StatementText.leadingDate(line.words.map { it.text }) != null }.let { if (it < 0) lines.size else it }

    /**
     * @param pageOne page one's lines with its repeated header kept ([StatementLineBuilder.group]).
     *   Used for the bank and, when [lines] print none, the period.
     */
    private val OneMonthPeriod = Regex("""\b(\d{1,2}) a (\d{1,2})/(\d{1,2})/(\d{4})\b""")
    private val MonthPeriod = Regex("""^(?:mes|mes de referencia)\s*:\s*([a-z]+)\s*/\s*(\d{4})\b""")

    /**
     * A period printed with one month: "Período: 01 a 31/05/2023" (Banco do Brasil) or
     * "Mês: Dezembro/2025" (Caixa, the whole month). Folded text.
     */
    fun shortPeriod(text: String): Pair<LocalDate, LocalDate>? {
        OneMonthPeriod.find(text)?.groupValues?.let { g ->
            val start = StatementText.date(g[4].toInt(), g[3].toInt(), g[1].toInt())
            val end = StatementText.date(g[4].toInt(), g[3].toInt(), g[2].toInt())
            if (start != null && end != null) return start to end
        }
        MonthPeriod.find(text)?.groupValues?.let { g ->
            val month = StatementText.month(g[1]) ?: return null
            val start = StatementText.date(g[2].toInt(), month, 1) ?: return null
            return start to start.withDayOfMonth(start.lengthOfMonth())
        }
        return null
    }

    fun read(lines: List<StatementLine>, pageOne: List<StatementLine> = emptyList()): StatementDocumentInfo {
        val folded = lines.map { StatementText.fold(it.text) }
        val all = folded.joinToString("\n")
        val kind = if (isFatura(lines, folded)) StatementKind.Fatura else StatementKind.Extrato
        val bank = StatementBankDetector.detect(lines, pageOne)

        val account = Account.find(all)?.groupValues?.get(1)?.filter(Char::isDigit)?.takeIf { it.length >= 4 }?.takeLast(4)
        val last4 = if (kind == StatementKind.Fatura) CardMask.find(all)?.groupValues?.get(1) ?: account else account

        var periodStart: LocalDate? = null
        var periodEnd: LocalDate? = null
        var dueDate: LocalDate? = null
        for (text in folded) {
            val dates = StatementText.dates(text)
            if (periodStart == null && dates.size >= 2 && Joiner.containsMatchIn(text)) {
                periodStart = dates[0]
                periodEnd = dates[1]
            }
            if (dueDate == null && "vencimento" in text && dates.isNotEmpty()) dueDate = dates[0]
        }
        if (periodStart == null) {
            val headerPart = folded.take(firstDatedIndex(lines)) +
                pageOne.takeWhile { StatementText.leadingDate(it.words.map { w -> w.text }) == null }.map { StatementText.fold(it.text) }
            headerPart.firstNotNullOfOrNull { shortPeriod(it) }?.let { periodStart = it.first; periodEnd = it.second }
        }

        // Totals come from the header part only: inside the list, "Total de entradas" is a section.
        var opening: Long? = null
        var closing: Long? = null
        var totalIn: Long? = null
        var totalOut: Long? = null
        var totalDue: Long? = null
        var previousDue: Long? = null
        var interest: Long? = null
        for (index in 0 until firstDatedIndex(lines)) {
            val text = folded[index]
            // Exactly one amount: two on a line is a table (a fatura's installment offer prints
            // "Total a pagar" once per plan), not the statement's total.
            val amount = StatementText.trailingAmounts(lines[index].words).singleOrNull()?.cents ?: continue
            when {
                opening == null && (text.startsWith("saldo inicial") || text.startsWith("saldo anterior")) -> opening = amount
                closing == null && text.startsWith("saldo final") -> closing = amount
                totalIn == null && text.startsWith("total de entradas") -> totalIn = abs(amount)
                totalOut == null && text.startsWith("total de saidas") -> totalOut = abs(amount)
                totalDue == null && text.startsWith("total a pagar") -> totalDue = abs(amount)
                previousDue == null && text.startsWith("fatura anterior") -> previousDue = amount
                interest == null && text.startsWith("rendimento") -> interest = amount
            }
        }
        // With no "Total a pagar" in the header, a fatura may print its total below the rows
        // ("Total desta fatura R$ 1.234,56").
        if (kind == StatementKind.Fatura && totalDue == null) {
            totalDue = folded.indices
                .filter { i -> FaturaTotalPrefixes.any { folded[i].startsWith(it) } }
                .firstNotNullOfOrNull { i -> StatementText.trailingAmounts(lines[i].words).singleOrNull()?.cents?.let { abs(it) } }
        }
        return StatementDocumentInfo(
            kind, bank, last4, periodStart, periodEnd, dueDate, opening, closing, totalIn, totalOut, totalDue, previousDue,
            interestCents = interest,
        )
    }
}
