package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory

/**
 * The whole read path: bytes in, [ImportPlan] out. Port of CSVImportEngine.swift. Synchronous and
 * free of side effects; the caller picks the thread, which keeps every decision testable with a
 * string and a list.
 */
object CsvImportEngine {
    /** Two orders of magnitude past any real bank export. */
    const val MAX_FILE_BYTES = 10 * 1_048_576

    class Input(
        val filename: String,
        val data: ByteArray,
        /** Fingerprints this user already imported, for the "imported before" tier. */
        val alreadyImported: Set<String>,
        /** The ledger, injected rather than fetched. */
        val existing: List<Transaction>,
        val categoryNames: Map<TransactionCategory, String> = emptyMap(),
        val untitled: String = "Untitled transaction",
        val billPaymentTitle: String = "Card bill payment",
        val rules: MerchantRuleSet = MerchantRuleSet(),
        /** Fatura only: the user's cards, to match the printed last 4 digits (plan §6.1). */
        val cards: List<com.arthurrios.finova.domain.model.CreditCard> = emptyList(),
        /** Fatura only: the card the user picked on the review screen. */
        val cardChoice: FaturaCardChoice = FaturaCardChoice.Automatic,
        /** PDF only: the bank the user picked on the review screen (a StatementBank id). Null keeps the detected bank. */
        val bankChoice: String? = null,
    )

    /** The rows a file holds, how it was decoded, and whether it was a workbook. */
    private class Table(val rows: List<SourceRow>, val dialect: CsvDialect, val encoding: String, val wasLossy: Boolean, val decodedText: String?, val isWorkbook: Boolean)

    fun makePlan(input: Input): ImportPlan {
        // A PDF statement has its own reader. No password here, so a locked one asks for it.
        if (input.data.isNotEmpty() && FileFormatSniffer.detect(input.data) == DetectedFileFormat.Pdf) {
            return com.arthurrios.finova.domain.importer.pdf.PdfImportEngine.makePlan(input)
        }
        val table = readTable(input.data)
        // A file that IS a table but whose columns could not be identified comes back with an unusable
        // schema and zero confidence: a file the user maps by hand, not an error.
        var inferred = SchemaInferencer.infer(table.rows, if (table.isWorkbook) NumberFormatSpec.EnUS else NumberFormatSpec.PtBR) ?: throw ImportError.NotTabular(diagnostics(table))
        var schema = inferred.schema
        var confidence = inferred.confidence
        if (table.isWorkbook) {
            when (val detected = workbookTextFormat(inferred)) {
                // Every amount is a NUMBER cell: the readers wrote it with a POSIX point and no
                // grouping, so the format is KNOWN. Inferring it fails: `-50.5` matches neither
                // pattern, and pt-BR would read the dot as thousands.
                null -> {
                    schema = schema.copy(numberFormat = NumberFormatSpec.EnUS)
                    confidence = confidence.copy(numberFormat = SubConfidence.proof("the amounts are number cells"))
                }
                // Some amounts are TEXT (`-120,50`) in the bank's own format: read it from the text,
                // render the number cells in that format too, and infer like a CSV.
                else -> {
                    val (format, proven) = detected
                    val rendered = SpreadsheetCell.renderNumbers(table.rows, format)
                    inferred = SchemaInferencer.infer(rendered, format) ?: throw ImportError.NotTabular(diagnostics(table))
                    schema = inferred.schema.copy(numberFormat = format)
                    confidence = inferred.confidence.copy(
                        numberFormat = if (proven) SubConfidence.proof("a text amount carries both separators, or only decimal-shaped ones")
                        else SubConfidence.weak("no text amount proves the decimal mark"),
                    )
                }
            }
        }
        val rows = (inferred.dataRows + inferred.malformedRows).sortedBy { it.line }
        return planner(input).plan(rows, schema, confidence, source(input, table), inferred.columnCount)
    }

    /**
     * The same file again under a schema the user corrected. A full recompute, since a new date
     * format changes which rows parse and which are duplicates. Overrides survive: they are keyed by
     * fingerprint, not by position. Reads the rows the same way [makePlan] did, so a workbook works
     * here too (iOS re-decodes the bytes as CSV text, which a workbook is not).
     */
    fun replan(input: Input, schema: ResolvedSchema, previous: ImportPlan, confirmed: Set<MappingAspect> = MappingAspect.entries.toSet()): ImportPlan {
        // A PDF plan has a fixed schema: there is nothing to map again.
        if (previous.document != null) return previous
        val table = readTable(input.data)
        // A workbook whose amounts are text was read with its number cells re-rendered; again here.
        val source = if (table.isWorkbook) SpreadsheetCell.renderNumbers(table.rows, schema.numberFormat) else table.rows
        val width = SchemaInferencer.tableWidth(source)
        val layout = SchemaInferencer.split(source, width, schema.preambleRows, schema.hasHeaderRow)
        val rows = (layout.dataRows + layout.malformedRows).sortedBy { it.line }
        // The user settled whatever inference was unsure about.
        return planner(input).plan(rows, schema, previous.confidence.confirmedByUser(confirmed), previous.source, width)
    }

    /**
     * The format of a workbook's TEXT amount cells, or null when every amount cell is a number cell.
     * Text amounts keep the bank's own spelling (`-120,50`), which en-US would read as -12,050.00.
     */
    private fun workbookTextFormat(inferred: SchemaInferencer.Result): Pair<NumberFormatSpec, Boolean>? {
        val moneyColumns = inferred.schema.roles.filterValues { it == ColumnRole.Amount || it == ColumnRole.Debit || it == ColumnRole.Credit }.keys
        val text = inferred.dataRows.flatMap { row ->
            moneyColumns.filter { it !in row.numberCells }.mapNotNull { row.cells.getOrNull(it) }.filter { cell -> cell.any(Char::isDigit) }
        }
        if (text.isEmpty()) return null
        return AmountParser.detectFormat(text)
    }

    private fun planner(input: Input) =
        ImportPlanner(input.existing, input.alreadyImported, input.rules, input.categoryNames, input.untitled, input.billPaymentTitle)

    private fun source(input: Input, table: Table) = ImportSource(
        filename = input.filename,
        byteCount = input.data.size,
        sha256 = DeterministicIdentity.sha256(input.data),
        encoding = table.encoding,
        dialect = table.dialect,
        wasLossy = table.wasLossy,
    )

    private fun readTable(data: ByteArray): Table {
        if (data.isEmpty()) throw ImportError.EmptyFile
        if (data.size > MAX_FILE_BYTES) throw ImportError.FileTooLarge(data.size, MAX_FILE_BYTES)

        // A workbook becomes the same rows a CSV does, so everything downstream is shared.
        if (SpreadsheetImporter.canRead(data)) {
            val rows = try {
                SpreadsheetImporter.read(data)
            } catch (e: SpreadsheetError) {
                throw when (e) {
                    SpreadsheetError.EmptyWorkbook -> ImportError.EmptyFile
                    SpreadsheetError.Encrypted -> ImportError.WrongFileFormat(DetectedFileFormat.Ole2Document, encrypted = true)
                    // The answer is the same either way (export a CSV instead), so name the format.
                    else -> ImportError.WrongFileFormat(FileFormatSniffer.detect(data))
                }
            } catch (e: Exception) {
                throw ImportError.WrongFileFormat(FileFormatSniffer.detect(data))
            }
            if (rows.isEmpty()) throw ImportError.EmptyFile
            return Table(rows, CsvDialect('\t'), "workbook", false, null, true)
        }

        // Checked before decoding: a PDF through a text decoder is line noise, and every later error
        // would describe a symptom instead of the cause.
        val format = FileFormatSniffer.detect(data)
        if (format != DetectedFileFormat.Text) throw ImportError.WrongFileFormat(format)
        val decoded = EncodingSniffer.decode(data) ?: throw ImportError.NotTextual
        if (decoded.text.isBlank()) throw ImportError.EmptyFile

        val detection = DelimiterSniffer.sniff(decoded.text)
        val body = if (detection.skipLeadingLines > 0) decoded.text.split('\n').drop(detection.skipLeadingLines).joinToString("\n") else decoded.text
        var dialect = detection.dialect
        var rows = CsvTokenizer.tokenize(body, dialect)
        if (rows.isEmpty()) throw ImportError.EmptyFile

        // A wrong delimiter pick collapses the file into one column. Cheap insurance: try the others.
        if (CsvTokenizer.modalFieldCount(rows).first < 2) {
            for (candidate in CsvDialect.CandidateDelimiters) {
                if (candidate == dialect.delimiter) continue
                val retry = runCatching { CsvTokenizer.tokenize(body, CsvDialect(candidate)) }.getOrNull() ?: continue
                if (CsvTokenizer.modalFieldCount(retry).first < 2) continue
                dialect = CsvDialect(candidate)
                rows = retry
                break
            }
        }
        return Table(rows, dialect, decoded.encoding, decoded.wasLossy, decoded.text, false)
    }

    /**
     * What the engine saw in a file it could not make a table of: the encoding, separator, shape and
     * first line. Control characters show as `·`, the tell of a binary renamed to .csv.
     */
    private fun diagnostics(table: Table): String {
        val firstLine = table.decodedText?.lineSequence()?.firstOrNull { it.isNotEmpty() }?.take(80).orEmpty()
        val readable = firstLine.map { if (it.isISOControl() && it != '\t') '·' else it }.joinToString("")
        return "${table.encoding} · ${table.dialect.displayName} · ${CsvTokenizer.modalFieldCount(table.rows).first} col · ${table.rows.size} rows\n“$readable”"
    }
}
