package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.ColumnRole
import com.arthurrios.finova.domain.importer.CsvDialect
import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.DateFormatSpec
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.importer.ImportError
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.importer.ImportPlanner
import com.arthurrios.finova.domain.importer.ImportSource
import com.arthurrios.finova.domain.importer.InferenceConfidence
import com.arthurrios.finova.domain.importer.NumberFormatSpec
import com.arthurrios.finova.domain.importer.ResolvedSchema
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
        val header = StatementHeaderReader.read(lines)
        val parsed = StatementLineParser.parse(lines, header, today)
        val info = header.copy(unreadLines = parsed.unreadLines)
        if (parsed.rows.isEmpty()) throw ImportError.PdfNoTransactions

        val rows = tableRows(parsed.rows, info.kind)
        val fingerprints = contentFingerprints(parsed.rows, info)
        val source = ImportSource(
            filename = input.filename,
            byteCount = input.data.size,
            sha256 = DeterministicIdentity.sha256(input.data),
            encoding = "pdf-text",
            dialect = CsvDialect('\t'),
            wasLossy = false,
        )
        val planner = ImportPlanner(input.existing, input.alreadyImported, input.rules, input.categoryNames, input.untitled)
        return planner.plan(rows, schema(info.kind), confidence, source, COLUMNS, { fingerprints[it.line - 1] }, info.kind).copy(document = info)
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
            val key = "${row.date.format(IsoDay)}|${row.signedCents}|$title"
            val n = (seen[key] ?: 0) + 1
            seen[key] = n
            DeterministicIdentity.v5("pdfimport|${info.bank}|${info.accountLast4 ?: ""}|$key|$n")
        }
    }
}
