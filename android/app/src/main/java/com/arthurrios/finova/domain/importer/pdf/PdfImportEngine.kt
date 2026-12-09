package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.ColumnRole
import com.arthurrios.finova.domain.importer.CsvDialect
import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.DateFormatSpec
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.importer.FaturaApplyPlanner
import com.arthurrios.finova.domain.importer.FaturaCardChoice
import com.arthurrios.finova.domain.importer.FaturaCardResolution
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.ImportError
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.importer.ImportPlanner
import com.arthurrios.finova.domain.importer.ImportRow
import com.arthurrios.finova.domain.importer.ImportSource
import com.arthurrios.finova.domain.importer.InferenceConfidence
import com.arthurrios.finova.domain.importer.NumberFormatSpec
import com.arthurrios.finova.domain.importer.ResolvedSchema
import com.arthurrios.finova.domain.importer.RowWarning
import com.arthurrios.finova.domain.importer.SignConvention
import com.arthurrios.finova.domain.importer.SourceRow
import com.arthurrios.finova.domain.importer.SubConfidence
import com.arthurrios.finova.domain.importer.TitleCleaner
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import kotlin.math.abs

/**
 * PDF import, step 2: the glue (spec step 2; iOS `PDFImportEngine`). PDF → words → lines → header
 * and rows → the SAME [ImportPlan] the CSV path makes, so review, duplicates, apply and undo are
 * reused. Each row is a fixed five-cell row `[dd/MM/yyyy, description, amount, balance, raw]` read
 * by a fixed schema, and its identity is its CONTENT (bank, account, day, amount, title, n), not the
 * file hash: a statement downloaded again has other bytes, and two extratos can overlap.
 */
object PdfImportEngine {
    fun schema(kind: StatementKind) = ResolvedSchema(
        roles = mapOf(0 to ColumnRole.Date, 1 to ColumnRole.Description, 2 to ColumnRole.Amount, 3 to ColumnRole.Balance, 4 to ColumnRole.Ignored),
        hasHeaderRow = false,
        preambleRows = 0,
        dateFormat = DateFormatSpec("dd/MM/yyyy"),
        numberFormat = NumberFormatSpec.PtBR,
        signConvention = if (kind == StatementKind.Fatura) SignConvention.PositiveIsExpense else SignConvention.NegativeIsExpense,
    )

    val confidence = InferenceConfidence(
        header = SubConfidence.proof("pdf: fixed layout"),
        dateFormat = SubConfidence.proof("pdf: dates read by the statement parser"),
        numberFormat = SubConfidence.proof("pdf: pt-BR amounts"),
        amountShape = SubConfidence.proof("pdf: one signed amount"),
        signConvention = SubConfidence.proof("pdf: sign set by the statement parser"),
        columnRoles = SubConfidence.proof("pdf: fixed columns"),
    )

    private const val COLUMNS = 5
    private val DayFormat = DateTimeFormatter.ofPattern("dd/MM/yyyy")
    private val IsoDay = DateTimeFormatter.ISO_LOCAL_DATE

    /**
     * Throws [ImportError.PdfPasswordRequired] / [ImportError.PdfPasswordWrong] for a locked PDF. The
     * password is used for the unlock only: never kept, logged, or put in the plan.
     */
    fun makePlan(input: CsvImportEngine.Input, password: String? = null, today: LocalDate = LocalDate.now()): ImportPlan {
        if (input.data.isEmpty()) throw ImportError.EmptyFile
        if (input.data.size > CsvImportEngine.MAX_FILE_BYTES) throw ImportError.FileTooLarge(input.data.size, CsvImportEngine.MAX_FILE_BYTES)
        val document = PdfTextExtractor.extract(input.data, password)
        val lines = StatementLineBuilder.build(document)
        val header = StatementHeaderReader.read(lines, document.pages.firstOrNull()?.let(StatementLineBuilder::group).orEmpty())
        val parsed = StatementLineParser.parse(lines, header, today)
        val info = header.copy(unreadLines = parsed.unreadLines)
        if (parsed.rows.isEmpty()) throw ImportError.PdfNoTransactions
        val source = ImportSource(
            filename = input.filename,
            byteCount = input.data.size,
            sha256 = DeterministicIdentity.sha256(input.data),
            encoding = "pdf-text",
            dialect = CsvDialect('\t'),
            wasLossy = false,
        )
        return plan(PdfParse(withInterestRow(parsed.rows, info), info, parsed.sections, parsed.rows.size, source), input)
    }

    /**
     * Plans a PDF already read. A new card pick on the review screen calls this again with the same
     * parse: duplicates are checked against the new card's rows. [CsvImportEngine.Input.data] is not used.
     */
    fun plan(parse: PdfParse, input: CsvImportEngine.Input): ImportPlan {
        val statementRows = parse.statementRows
        // The bank picked on the review screen wins over the detected one. It is part of each row's
        // identity, so the fingerprints follow it.
        val info = input.bankChoice?.let { parse.info.copy(bank = it) } ?: parse.info
        val source = parse.source
        val sections = parse.sections
        val rows = tableRows(statementRows, info.kind)
        val fingerprints = contentFingerprints(statementRows, info)
        val card = if (info.kind == StatementKind.Fatura) resolveCard(input, info, sections) else null
        val existing = if (card != null) sameCard(input.existing, card.cardId) else input.existing
        val planner = ImportPlanner(existing, input.alreadyImported, input.rules, input.categoryNames, input.untitled, input.billPaymentTitle)
        val plan = planner.plan(rows, schema(info.kind), confidence, source, COLUMNS, { fingerprints[it.line - 1] }, info.kind)
        // Plan rows are the parsed rows, one for one, in order (row id = index + 1).
        val payments = plan.rows.indices.filter { plan.rows[it].disposition is Disposition.StatementPayment }.toSet()
        val reconciliation = StatementReconciler.reconcile(
            statementRows, info, payments,
            headerRows = if (statementRows.size > parse.listedRowCount) setOf(statementRows.size - 1) else emptySet(),
            sections = sections,
        )
        val marked = markBalanceBreaks(plan.rows, reconciliation.balanceBreaks)
        if (info.kind != StatementKind.Fatura) return plan.copy(document = info, reconciliation = reconciliation, rows = marked, pdfParse = parse)
        val rowCards = statementRows.withIndex().mapNotNull { (index, row) -> row.cardLast4?.let { index + 1 to it } }.toMap()
        return plan.copy(
            document = info, reconciliation = reconciliation, rows = notRepeatsAcrossCards(marked, rowCards),
            cardSections = sections, rowCardLast4 = rowCards, faturaCard = card, pdfParse = parse,
        )
    }

    // ---- Card (plan §6.1, §6.2b) ----------------------------------------------------------------

    /**
     * The card a fatura goes on. A pick on the review screen wins. Else the printed last 4 digits are
     * tried in order: the header's (the main card) first, then each section's.
     */
    fun resolveCard(input: CsvImportEngine.Input, info: StatementDocumentInfo, sections: List<StatementCardSection>): FaturaCardResolution =
        when (val choice = input.cardChoice) {
            is FaturaCardChoice.Card -> FaturaCardResolution(choice.id, null, choice)
            FaturaCardChoice.None -> FaturaCardResolution(null, null, choice)
            FaturaCardChoice.Automatic -> {
                val printed = (listOfNotNull(info.accountLast4) + sections.map { it.last4 }).distinct()
                printed.firstNotNullOfOrNull { last4 -> FaturaApplyPlanner.pickCard(input.cards, last4)?.let { FaturaCardResolution(it.id, last4, choice) } }
                    ?: FaturaCardResolution(null, null, choice)
            }
        }

    /** The ledger rows a fatura's rows can duplicate: the same card's only. No card: rows on no card. */
    fun sameCard(existing: List<Transaction>, cardId: Long?): List<Transaction> = existing.filter { it.creditCardId == cardId }

    /** The same amount on the same day on the main card and on an adicional is two purchases, not a repeat in the file (§6.1b). */
    fun notRepeatsAcrossCards(rows: List<ImportRow>, cards: Map<Int, String>): List<ImportRow> = rows.map { row ->
        val d = row.disposition
        if (d is Disposition.DuplicateInFile && cards[d.firstRowId] != cards[row.id]) row.copy(disposition = Disposition.Insert) else row
    }

    /**
     * Interest printed only in the extrato header ("Rendimento", Nubank) becomes one income row, dated
     * the last day of the period, so it is imported (ticked by default) and the balance counts it like
     * any row (Arthur, 2026-12-09). The categorizer files it under investments. No row is added when
     * the interest is zero, or when a row with the same title and amount is already listed.
     */
    fun withInterestRow(rows: List<StatementRow>, info: StatementDocumentInfo): List<StatementRow> {
        val interest = info.interestCents ?: return rows
        if (info.kind != StatementKind.Extrato || interest <= 0) return rows
        val date = info.periodEnd ?: rows.maxOfOrNull { it.date } ?: return rows
        if (rows.any { it.signedCents == interest && "rendimento" in StatementText.fold(it.description) }) return rows
        val text = "Rendimento"
        val last = rows.lastOrNull()
        return rows + StatementRow(date, text, interest, null, "$text +${ptBR(interest)}", last?.page ?: 0, last?.y ?: 0.0)
    }

    /** Adds [RowWarning.BalanceBreak] to the rows where the printed running balance breaks. */
    fun markBalanceBreaks(rows: List<ImportRow>, breaks: List<Int>): List<ImportRow> {
        if (breaks.isEmpty()) return rows
        val marked = breaks.toSet()
        return rows.mapIndexed { index, row ->
            if (index in marked && RowWarning.BalanceBreak !in row.warnings) row.copy(warnings = row.warnings + RowWarning.BalanceBreak) else row
        }
    }

    fun tableRows(rows: List<StatementRow>, kind: StatementKind): List<SourceRow> = rows.mapIndexed { index, row ->
        // The schema's sign: an extrato reads negative as money out, a fatura positive.
        val cellCents = if (kind == StatementKind.Fatura) -row.signedCents else row.signedCents
        SourceRow(index + 1, listOf(row.date.format(DayFormat), row.description, ptBR(cellCents), row.balanceCents?.let(::ptBR) ?: "", row.raw))
    }

    /** `-1.234,56`. */
    fun ptBR(cents: Long): String {
        val magnitude = abs(cents)
        val units = (magnitude / 100).toString().reversed().chunked(3).joinToString(".").reversed()
        return (if (cents < 0) "-" else "") + units + "," + "%02d".format(magnitude % 100)
    }

    /**
     * v5 over `pdfimport|bank|last4|day|signed cents|normalized title|n`. `n` counts repeats of the
     * same (day, amount, title) in this statement, so two R$ 8,00 coffees on one day stay two rows
     * and still match themselves in a second download.
     */
    fun contentFingerprints(rows: List<StatementRow>, info: StatementDocumentInfo): List<String> {
        val seen = HashMap<String, Int>()
        return rows.map { row ->
            val title = StatementText.fold(TitleCleaner.clean(row.description).title)
            // Another card's section is another purchase: its last 4 joins the key (plan §6.1b). The main card keeps its key.
            val section = row.cardLast4?.takeIf { it != info.accountLast4 }?.let { "|c$it" } ?: ""
            val key = "${row.date.format(IsoDay)}|${row.signedCents}|$title$section"
            val n = (seen[key] ?: 0) + 1
            seen[key] = n
            DeterministicIdentity.v5("pdfimport|${info.bank}|${info.accountLast4 ?: ""}|$key|$n")
        }
    }
}

/** A PDF as read, before planning: the rows, the header and the card sections. Port of iOS `PDFParse`. */
data class PdfParse(
    val statementRows: List<StatementRow>,
    val info: StatementDocumentInfo,
    val sections: List<StatementCardSection>,
    /** Rows the list printed; more statement rows means a header row (interest) was added. */
    val listedRowCount: Int,
    val source: ImportSource,
)
