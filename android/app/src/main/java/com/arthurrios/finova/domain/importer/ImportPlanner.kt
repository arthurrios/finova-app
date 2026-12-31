package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.abs

/**
 * Rows plus a schema plus the ledger in; the reviewable plan out. Port of ImportPlanner.swift. The
 * ledger arrives as a SNAPSHOT list, so all of parsing, inference, categorization and dedupe is a
 * pure function, tested without a database.
 */
class ImportPlanner(
    existing: List<Transaction>,
    private val alreadyImported: Set<String> = emptySet(),
    rules: MerchantRuleSet = MerchantRuleSet(),
    categoryNames: Map<TransactionCategory, String> = emptyMap(),
    private val untitled: String = "Untitled transaction",
    /** The one title every card bill payment row gets ("Pagamento de fatura"). */
    private val billPaymentTitle: String = "Card bill payment",
) {
    private val duplicates = DuplicateIndex(existing)
    private val categorizer = DeterministicCategorizer(existing, rules, categoryNames)

    /**
     * @param columnCount the table's width: a row of another width is a failed [RowError.ShortRow]
     *   (an unquoted delimiter, a cut line), shown rather than dropped. Null skips the check.
     * @param fingerprintOf a row's identity when it is not the file-hash one: a PDF row is keyed by
     *   its content, since a statement downloaded again has other bytes.
     */
    fun plan(
        rows: List<SourceRow>,
        schema: ResolvedSchema,
        confidence: InferenceConfidence,
        source: ImportSource,
        columnCount: Int? = null,
        fingerprintOf: ((SourceRow) -> String)? = null,
        /** A PDF's kind: a fatura's installment rows lose their marker, and payment lines are found per kind. */
        kind: com.arthurrios.finova.domain.importer.pdf.StatementKind? = null,
    ): ImportPlan {
        val isFatura = kind == com.arthurrios.finova.domain.importer.pdf.StatementKind.Fatura
        // The first of identical rows wins the slot; the rest are flagged but still imported.
        val seenInFile = HashMap<DuplicateIndex.Key, Int>()
        // How many ledger rows of each key earlier file rows have already matched.
        val consumed = HashMap<DuplicateIndex.Key, Int>()
        val numberUnproven = confidence.numberFormat.score < 0.9
        val signUnproven = confidence.signConvention.score < 0.6
        val dateUnproven = confidence.dateFormat.score < 0.6

        val planned = rows.map { row ->
            val fingerprint = fingerprintOf?.invoke(row) ?: fingerprint(source.sha256, row.line, row.cells)
            val warnings = mutableListOf<RowWarning>()
            if (columnCount != null && row.cells.size != columnCount) {
                return@map ImportRow(row.line, row.cells, fingerprint, null, Disposition.Failed(RowError.ShortRow(columnCount, row.cells.size)), null, warnings)
            }
            if (isBalanceLine(row, schema)) return@map ImportRow(row.line, row.cells, fingerprint, null, Disposition.BalanceRow, null, warnings)
            val parsed = parse(row, schema, warnings, isFatura)
                ?: return@map ImportRow(row.line, row.cells, fingerprint, null, Disposition.Failed(failureReason(row, schema)), null, warnings)
            if (numberUnproven) warnings += RowWarning.AmbiguousNumberFormat
            val type = if (parsed.signedCents > 0) TransactionType.Income else TransactionType.Expense
            // A fatura's charge with a marker becomes installments; everywhere else the marker is only shown.
            if (parsed.title.installmentHint != null && !(isFatura && type == TransactionType.Expense)) warnings += RowWarning.InstallmentHintIgnored
            var suggestion = categorizer.categorize(parsed.title, type, parsed.bankCategory)
            var disposition = classify(parsed, fingerprint, row.line, seenInFile, consumed, signUnproven, dateUnproven, debitAndCreditBothSet(row, schema))
            // A card-bill payment that would go in is left out by default (R7). Rows already out stay as they are.
            // As on iOS, any money out filed as Credit Card is one ("Pagamento Fatura de Fulano"); the
            // phrase list is an extra signal, and the only one for a fatura's payment credit.
            val creditCardOut = type == TransactionType.Expense && suggestion.category == com.arthurrios.finova.domain.model.TransactionCategory.CreditCard
            if (disposition.isIncludedByDefault && (creditCardOut || CardBillPayment.isStatementPayment(parsed.title, type, isFatura))) {
                disposition = Disposition.StatementPayment
                if (isFatura) suggestion = CardBillPayment.faturaCategory(suggestion)
            }
            // One plain title, whatever the bank prints ("Pagamento em 12 SET"). The raw text stays.
            val shown = if (disposition == Disposition.StatementPayment) parsed.copy(title = parsed.title.copy(title = billPaymentTitle)) else parsed
            ImportRow(row.line, row.cells, fingerprint, shown, disposition, suggestion, warnings)
        }
        return ImportPlan(source, schema, confidence, planned)
    }

    // ---- Parsing one row -----------------------------------------------------------------------

    private fun parse(row: SourceRow, schema: ResolvedSchema, warnings: MutableList<RowWarning>, isFatura: Boolean = false): ParsedRow? {
        val rawDate = schema.column(ColumnRole.Date)?.let { row.cells.getOrNull(it) } ?: return null
        // A fused column carries the date and the description; the date is consumed, the rest kept.
        var fusedRemainder: String? = null
        val date = if (schema.dateColumnCarriesDescription) {
            val leading = DateFieldParser.parseLeadingDate(rawDate, schema.dateFormat) ?: return null
            fusedRemainder = leading.remainder
            leading.date
        } else {
            DateFieldParser.parse(rawDate, schema.dateFormat) ?: return null
        }
        val cents = signedCents(row, schema, warnings) ?: return null
        if (cents == 0L) return null
        // A real description column still wins; the fused remainder is the fallback.
        val rawTitle = schema.column(ColumnRole.Description)?.let { row.cells.getOrNull(it) }?.takeIf { it.isNotEmpty() }
            ?: fusedRemainder ?: ""
        var cleaned = TitleCleaner.clean(rawTitle, untitled)
        // R1: a fatura installment's title is the purchase alone ("Loja - Parcela 3/10" → "Loja").
        if (isFatura && cleaned.installmentHint != null) {
            InstallmentTitles.stripMarker(cleaned.title).takeIf { it.isNotEmpty() }?.let { cleaned = cleaned.copy(title = it) }
        }
        if (cleaned.title.isEmpty()) warnings += RowWarning.TitleWasEmpty
        val bankCategory = schema.column(ColumnRole.Category)?.let { row.cells.getOrNull(it) }?.takeIf { it.isNotEmpty() }
        return ParsedRow(date, cents, cleaned, bankCategory)
    }

    /**
     * A running-balance line ("SALDO DO DIA", "SALDO ANTERIOR"): the description starts with "saldo".
     * With no description column, any text cell that does.
     */
    private fun isBalanceLine(row: SourceRow, schema: ResolvedSchema): Boolean {
        fun saysBalance(text: String?) = text?.normalizedForSearch()?.trim()?.let { it == "saldo" || it.startsWith("saldo ") } == true
        val description = cell(row, schema, ColumnRole.Description)
        if (description != null) return saysBalance(description)
        if (schema.dateColumnCarriesDescription) {
            return saysBalance(cell(row, schema, ColumnRole.Date)?.let { DateFieldParser.parseLeadingDate(it, schema.dateFormat)?.remainder })
        }
        return row.cells.any { saysBalance(it) }
    }

    private fun debitAndCreditBothSet(row: SourceRow, schema: ResolvedSchema): Boolean {
        if (schema.signConvention != SignConvention.SeparateDebitCredit) return false
        fun filled(role: ColumnRole) = (cell(row, schema, role)?.let { AmountParser.parseOrNull(it, schema.numberFormat) }?.cents ?: 0L) != 0L
        return filled(ColumnRole.Debit) && filled(ColumnRole.Credit)
    }

    private fun cell(row: SourceRow, schema: ResolvedSchema, role: ColumnRole) = schema.column(role)?.let { row.cells.getOrNull(it) }

    private fun signedCents(row: SourceRow, schema: ResolvedSchema, warnings: MutableList<RowWarning>): Long? {
        fun amount(role: ColumnRole) = cell(row, schema, role)?.let { AmountParser.parseOrNull(it, schema.numberFormat) }
        return when (schema.signConvention) {
            SignConvention.SeparateDebitCredit -> {
                val debit = amount(ColumnRole.Debit)
                val credit = amount(ColumnRole.Credit)
                when {
                    // Both filled: the net movement, and the row waits for the user to say which it is.
                    debit != null && debit.cents != 0L && credit != null && credit.cents != 0L ->
                        (abs(credit.cents) - abs(debit.cents)).takeIf { it != 0L } ?: -abs(debit.cents)
                    debit != null && debit.cents != 0L -> { if (debit.wasRounded) warnings += RowWarning.AmountRounded; -abs(debit.cents) }
                    credit != null && credit.cents != 0L -> { if (credit.wasRounded) warnings += RowWarning.AmountRounded; abs(credit.cents) }
                    else -> null
                }
            }
            SignConvention.IndicatorColumn -> {
                val parsed = amount(ColumnRole.Amount) ?: return null
                if (parsed.wasRounded) warnings += RowWarning.AmountRounded
                if (DirectionFlags.isDebit(cell(row, schema, ColumnRole.DirectionFlag))) -abs(parsed.cents) else abs(parsed.cents)
            }
            SignConvention.NegativeIsExpense -> amount(ColumnRole.Amount)?.also { if (it.wasRounded) warnings += RowWarning.AmountRounded }?.cents
            SignConvention.PositiveIsExpense -> amount(ColumnRole.Amount)?.also { if (it.wasRounded) warnings += RowWarning.AmountRounded }?.let { -it.cents }
        }
    }

    private fun failureReason(row: SourceRow, schema: ResolvedSchema): RowError {
        val rawDate = cell(row, schema, ColumnRole.Date) ?: return RowError.MissingField(ColumnRole.Date)
        val dateReads = if (schema.dateColumnCarriesDescription) DateFieldParser.parseLeadingDate(rawDate, schema.dateFormat) != null
            else DateFieldParser.parse(rawDate, schema.dateFormat) != null
        if (!dateReads) return RowError.UnparseableDate(rawDate)
        // The amount cell this row was read from, whichever shape the file has.
        val raw = cell(row, schema, ColumnRole.Amount)
            ?: listOfNotNull(cell(row, schema, ColumnRole.Debit), cell(row, schema, ColumnRole.Credit)).firstOrNull { it.isNotBlank() }
            ?: return if (schema.signConvention == SignConvention.SeparateDebitCredit) RowError.ZeroAmount else RowError.MissingField(ColumnRole.Amount)
        return try {
            if (AmountParser.parse(raw, schema.numberFormat).cents == 0L) RowError.ZeroAmount else RowError.UnparseableAmount(raw)
        } catch (_: AmountParser.Failure.OutOfRange) {
            RowError.AmountOutOfRange
        } catch (_: AmountParser.Failure) {
            RowError.UnparseableAmount(raw)
        }
    }

    // ---- Classification ------------------------------------------------------------------------

    private fun classify(
        parsed: ParsedRow,
        fingerprint: String,
        line: Int,
        seenInFile: HashMap<DuplicateIndex.Key, Int>,
        consumed: HashMap<DuplicateIndex.Key, Int>,
        signUnproven: Boolean,
        dateUnproven: Boolean,
        bothSet: Boolean = false,
    ): Disposition {
        // Tier 0: this exact row came in before.
        if (fingerprint in alreadyImported) return Disposition.AlreadyImported
        // A row with money in both columns: which one it is cannot be guessed.
        if (bothSet) return Disposition.NeedsDecision(RowDecision.DebitAndCreditBothSet)
        // Open file-level questions outrank dedupe: a duplicate badge means nothing on an inverted sign.
        if (dateUnproven) return Disposition.NeedsDecision(RowDecision.AmbiguousDate)
        if (signUnproven) return Disposition.NeedsDecision(RowDecision.AmbiguousSign)

        val key = DuplicateIndex.Key(parsed.date, parsed.signedCents, parsed.title.title.normalizedForSearch(), DuplicateIndex.installmentKey(parsed.title.installmentHint))
        // Tier 1: an exact match in the ledger, COUNT-aware and BEFORE the in-file twin check. Each
        // file row uses up one matching ledger row: two coffees in the ledger and the same two in
        // a new export are both duplicates, and only a third is new.
        val ledgerMatches = duplicates.exactMatches(key)
        val used = consumed[key] ?: 0
        if (used < ledgerMatches.size) {
            consumed[key] = used + 1
            return Disposition.DuplicateExact(ledgerMatches[used])
        }
        // Past the ledger's count: a real new row, so the fuzzy pass (which would find the same
        // ledger twins) is skipped.
        if (ledgerMatches.isNotEmpty()) {
            seenInFile.putIfAbsent(key, line)
            return Disposition.Insert
        }
        // Tier 3: a twin earlier in the file.
        seenInFile[key]?.let { return Disposition.DuplicateInFile(it) }
        seenInFile[key] = line
        // Tier 2: same amount, a few days apart, similar title.
        duplicates.fuzzyMatch(parsed.date, parsed.signedCents, parsed.title.title)?.let { return Disposition.DuplicateLikely(it.first, it.second) }
        return Disposition.Insert
    }

    companion object {
        /**
         * Stable across re-imports of the same file and re-inference of the same import. Over the RAW
         * cells, so better title cleaning later does not make every imported row look new.
         */
        fun fingerprint(fileHash: String, line: Int, cells: List<String>): String =
            DeterministicIdentity.v5("csvimport|$fileHash|$line|${cells.joinToString("\u001F")}")
    }
}

/** RFC 4122 name-based UUIDs (v5, SHA-1), over the same namespace as iOS DeterministicIdentity. */
object DeterministicIdentity {
    private val Namespace = UUID.fromString("6E9C1B7A-4F3D-4A21-9E62-8D5C0A17B3F4")

    fun v5(name: String): String {
        val digest = MessageDigest.getInstance("SHA-1")
        digest.update(java.nio.ByteBuffer.allocate(16).putLong(Namespace.mostSignificantBits).putLong(Namespace.leastSignificantBits).array())
        digest.update(name.toByteArray(Charsets.UTF_8))
        val bytes = digest.digest().copyOf(16)
        bytes[6] = ((bytes[6].toInt() and 0x0F) or 0x50).toByte()
        bytes[8] = ((bytes[8].toInt() and 0x3F) or 0x80).toByte()
        val hex = bytes.joinToString("") { "%02X".format(it) }
        return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}"
    }

    // ---- Generated rows and rows with a natural key (sync plan step 3d) -------------------------
    // The same names as iOS DeterministicIdentity, so both apps derive the same uuid for the same
    // logical row. A month in a name is `yyyymm`, never a time-zone-dependent anchor.

    fun monthKey(month: java.time.YearMonth): Int = month.year * 100 + month.monthValue

    /** One row per (repeat, day of the repeat, date). [day] is yyyymmdd. See `RepeatRule`. */
    fun repeatInstance(group: String, lane: String, day: String): String = v5("txrepeat|$group|$lane|$day")

    /** One recurring month per (series, month). */
    fun recurringInstance(parentUuid: String, slot: java.time.YearMonth): String =
        v5("txinstance|$parentUuid|${monthKey(slot)}")

    /** One installment per (purchase, number). */
    fun installment(parentUuid: String, number: Int): String = v5("installment|$parentUuid|$number")

    /** One allocation month per (series, month). */
    fun allocationInstance(parentUuid: String, month: java.time.YearMonth): String =
        v5("allocinstance|$parentUuid|${monthKey(month)}")

    /** One allocation month per (repeat, month). See `AllocationRepeats`. */
    fun allocationRepeat(group: String, month: java.time.YearMonth): String = v5("allocrepeat|$group|${monthKey(month)}")

    /** One statement per (card, closing month). */
    fun statement(cardUuid: String, closingMonth: java.time.YearMonth): String =
        v5("statement|$cardUuid|${monthKey(closingMonth)}")

    /** One budget per (account, shared group, month). Android has no groups: the group is "". */
    fun budget(accountId: String, sharedGroupId: String, month: java.time.YearMonth): String =
        v5("budget|$accountId|$sharedGroupId|${monthKey(month)}")

    /** One wallet-currency budget per (account, currency, month); in a group the account is "group:<id>". */
    fun currencyBudget(accountId: String, currency: String, month: java.time.YearMonth): String =
        v5("currencybudget|$accountId|$currency|${monthKey(month)}")

    fun sha256(data: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
}
