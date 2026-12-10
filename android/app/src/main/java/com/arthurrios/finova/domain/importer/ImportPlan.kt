package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth
import kotlin.math.abs

data class ImportSource(
    val filename: String,
    val byteCount: Int,
    val sha256: String,
    val encoding: String,
    val dialect: CsvDialect,
    /** The file needed repair to decode. Worth telling the user before rows land. */
    val wasLossy: Boolean,
)

enum class RowWarning {
    /** More than two decimal places, rounded. Money is never rounded silently. */
    AmountRounded,
    /** The decimal separator could only be guessed. */
    AmbiguousNumberFormat,
    DateFarFromOthers,
    /** An `n/m` installment marker: shown, not acted on. */
    InstallmentHintIgnored,
    TitleWasEmpty,
    /** PDF: the printed running balance does not follow from the row before. A row near here is missing or misread. */
    BalanceBreak,
}

sealed interface RowError {
    data class UnparseableDate(val value: String) : RowError
    data class UnparseableAmount(val value: String) : RowError
    data object ZeroAmount : RowError
    data class MissingField(val role: ColumnRole) : RowError
    data object AmountOutOfRange : RowError
    /** The row has a different number of cells than the table (iOS `shortRow(expected:got:)`). */
    data class ShortRow(val expected: Int, val got: Int) : RowError
}

/** What must be decided before a row can go in. */
enum class RowDecision { AmbiguousSign, DebitAndCreditBothSet, AmbiguousDate }

sealed interface Disposition {
    data object Insert : Disposition
    data class DuplicateExact(val existingId: Long) : Disposition
    data class DuplicateLikely(val existingId: Long, val similarity: Double) : Disposition
    /**
     * A twin earlier in this same file. Both are kept: two identical coffees on one day are an
     * ordinary Tuesday, and collapsing them loses one.
     */
    data class DuplicateInFile(val firstRowId: Int) : Disposition
    data object AlreadyImported : Disposition
    /** A balance line ("SALDO DO DIA", "SALDO ANTERIOR"): not a transaction, skipped (iOS `balanceRow`). */
    data object BalanceRow : Disposition
    /**
     * The line that pays a card bill (extrato "Pagamento de fatura", fatura "Pagamento recebido").
     * Shown, left OUT by default: the card purchases already count that money once.
     */
    data object StatementPayment : Disposition
    data class NeedsDecision(val decision: RowDecision) : Disposition
    data class Failed(val error: RowError) : Disposition

    /**
     * Whether the row goes in unless the user says otherwise. A likely duplicate is IN by default and
     * an exact one OUT: a false skip silently loses a real transaction, a visible duplicate costs two taps.
     */
    val isIncludedByDefault: Boolean get() = this is Insert || this is DuplicateInFile || this is DuplicateLikely
    val isFailure: Boolean get() = this is Failed
}

/** The cleaned title with its `n/m` marker put back, as written to the ledger. */
val CleanedTitle.withInstallment: String
    get() = installmentHint?.let { (index, total) -> "$title $index/$total" } ?: title

data class ParsedRow(val date: LocalDate, val signedCents: Long, val title: CleanedTitle, val bankCategory: String?)

data class ImportRow(
    /** The source line: stable across re-inference, and what the UI shows. */
    val id: Int,
    val rawCells: List<String>,
    /** Over (file hash, line, raw cells): survives re-inference, so user overrides survive a new date format. */
    val fingerprint: String,
    val parsed: ParsedRow?,
    val disposition: Disposition,
    val categorySuggestion: CategorySuggestion?,
    val warnings: List<RowWarning>,
)

/** The whole proposed change, computed without touching the database. Port of ImportPlan.swift. */
data class ImportPlan(
    val source: ImportSource,
    val schema: ResolvedSchema,
    val confidence: InferenceConfidence,
    /** EVERY row in file order, failures included: a row that vanishes is one the user cannot reason about. */
    val rows: List<ImportRow>,
    /** What a PDF statement said about itself; null for CSV and Excel. Memory only. */
    val document: com.arthurrios.finova.domain.importer.pdf.StatementDocumentInfo? = null,
    /** PDF only: how the rows compare with the totals the statement prints. */
    val reconciliation: com.arthurrios.finova.domain.importer.pdf.ReconciliationResult? = null,
    /** Fatura only: the card sections (main, adicional, virtual), in print order (plan §6.1b). */
    val cardSections: List<com.arthurrios.finova.domain.importer.pdf.StatementCardSection> = emptyList(),
    /** Fatura only: row id → the last 4 digits of the card section the row is in. */
    val rowCardLast4: Map<Int, String> = emptyMap(),
    /** Fatura only: the Finova card these rows go on. Duplicates were checked against that card's rows only (plan §6.2b). */
    val faturaCard: FaturaCardResolution? = null,
    /** PDF only: what was read from the file, so a new card pick re-plans without reading (or unlocking) the PDF again. */
    val pdfParse: com.arthurrios.finova.domain.importer.pdf.PdfParse? = null,
) {
    val failedRows: List<ImportRow> get() = rows.filter { it.disposition.isFailure }
    val duplicateRows: List<ImportRow>
        get() = rows.filter { it.disposition is Disposition.DuplicateExact || it.disposition is Disposition.DuplicateLikely || it.disposition is Disposition.AlreadyImported }
    val undecidedRows: List<ImportRow> get() = rows.filter { it.disposition is Disposition.NeedsDecision }
    val statementPaymentRows: List<ImportRow> get() = rows.filter { it.disposition is Disposition.StatementPayment }
    val isFatura: Boolean get() = document?.kind == com.arthurrios.finova.domain.importer.pdf.StatementKind.Fatura

    /** Applies the user's overrides and gives the final rows. Pure. */
    fun resolve(overrides: ImportOverrides): ResolvedImport {
        val importable = mutableListOf<ImportableRow>()
        val payments = mutableListOf<ImportBillPayment>()
        var skipped = 0
        var failed = 0
        for (row in rows) {
            if (row.disposition is Disposition.BalanceRow) { skipped++; continue }
            val parsed = row.parsed
            if (parsed == null) { failed++; continue }
            val override = overrides.byFingerprint[row.fingerprint]
            // A bill payment tied to a card pays that card's bill. It is never an expense row.
            val cardId = override?.cardId
            if (row.disposition is Disposition.StatementPayment && cardId != null) {
                payments += ImportBillPayment(cardId, override?.date ?: parsed.date, abs(parsed.signedCents), row.fingerprint, row.id)
                continue
            }
            if (!overrides.isIncluded(row)) { skipped++; continue }
            val type = override?.type ?: if (parsed.signedCents > 0) TransactionType.Income else TransactionType.Expense
            val date = override?.date ?: parsed.date
            // A fatura charge with "3/10", or a row the user put on a card in the "Cartões" step, is
            // saved as "Loja" AND as installment 3 of 10 of a real series. Else the marker stays.
            val installment = if ((isFatura || cardId != null) && type == TransactionType.Expense) parsed.title.installmentHint else null
            importable += ImportableRow(
                transaction = Transaction(
                    // The `n/m` marker stays on the written title: it is what tells next month's
                    // "2/10" apart from this "1/10" when the next statement is imported. A fatura
                    // row is the exception: its marker becomes the series fields (B6 follow-up, R1).
                    title = override?.title ?: if (isFatura || installment != null) parsed.title.title else parsed.title.withInstallment,
                    category = override?.category ?: row.categorySuggestion?.category ?: TransactionCategory.Miscellaneous,
                    type = type,
                    // A POSITIVE magnitude: direction lives in `type`, and every reader applies it.
                    amount = abs(parsed.signedCents),
                    date = date,
                    budgetMonth = YearMonth.from(date),
                    // A fact that already happened keeps its Saturday: no weekend rule.
                    businessDayRule = BusinessDayRule.Exact,
                ),
                fingerprint = row.fingerprint,
                sourceLine = row.id,
                installment = installment,
                cardId = cardId,
            )
        }
        return ResolvedImport(importable, skipped, failed, payments)
    }
}

/** One row's worth of user intent, layered over what the planner decided. */
data class RowOverride(
    val isIncluded: Boolean? = null,
    val category: TransactionCategory? = null,
    val title: String? = null,
    val type: TransactionType? = null,
    val date: LocalDate? = null,
    /** The card the user put this row on, in the "Cartões" step. Null: a fatura's own card, else the account. */
    val cardId: Long? = null,
) {
    val isEmpty: Boolean get() = isIncluded == null && category == null && title == null && type == null && date == null && cardId == null
}

/**
 * The user's edits on the review screen, keyed by FINGERPRINT and never by position: going back to
 * change the date format recomputes the whole plan, and the fingerprint survives that. Overrides for
 * rows absent from the current plan are kept, so going back and forth loses nothing.
 */
data class ImportOverrides(
    val byFingerprint: Map<String, RowOverride> = emptyMap(),
    val includeExactDuplicates: Boolean = false,
    val includeLikelyDuplicates: Boolean = true,
) {
    fun update(fingerprint: String, change: (RowOverride) -> RowOverride): ImportOverrides {
        val next = change(byFingerprint[fingerprint] ?: RowOverride())
        return copy(byFingerprint = if (next.isEmpty) byFingerprint - fingerprint else byFingerprint + (fingerprint to next))
    }

    /** Whether a row goes in. An explicit per-row choice always wins, even forcing a known duplicate in. */
    fun isIncluded(row: ImportRow): Boolean {
        if (row.disposition.isFailure) return false
        val override = byFingerprint[row.fingerprint]
        override?.isIncluded?.let { return it }
        return when (row.disposition) {
            Disposition.Insert, is Disposition.DuplicateInFile -> true
            is Disposition.DuplicateLikely -> includeLikelyDuplicates
            is Disposition.DuplicateExact -> includeExactDuplicates
            Disposition.AlreadyImported -> false
            Disposition.BalanceRow -> false
            Disposition.StatementPayment -> false
            // Settled by stating the row's direction; otherwise it stays out.
            is Disposition.NeedsDecision -> override?.type != null
            is Disposition.Failed -> false
        }
    }
}

/** A row that survived review, ready to be written. */
data class ImportableRow(
    val transaction: Transaction,
    val fingerprint: String,
    val sourceLine: Int,
    /** The row's `n/m` marker: a fatura charge or a row put on a card becomes a series. Else null. */
    val installment: Pair<Int, Int>? = null,
    /**
     * The card the user put this row on. It goes on the statement its own date routes to (the card's
     * closing day decides), as a purchase added by hand. Null: the fatura's card, else no card.
     */
    val cardId: Long? = null,
)

data class ResolvedImport(
    val rows: List<ImportableRow>,
    val skippedCount: Int,
    val failedCount: Int,
    /**
     * Card bill payments the user tied to a card: each marks that card's bill paid, and is not
     * written as an expense (the purchases are already on the card; both would count it twice).
     */
    val billPayments: List<ImportBillPayment> = emptyList(),
)

/** One "Pagamento de fatura" row the user tied to a card in the "Cartões" step. */
data class ImportBillPayment(
    val cardId: Long,
    val date: LocalDate,
    /** Positive: what was paid. */
    val cents: Long,
    val fingerprint: String,
    val sourceLine: Int,
) {
    companion object {
        /** How far from a due date a payment still counts for that bill: people pay early, or a little late. */
        const val WINDOW_DAYS = 25L

        /**
         * The bill a payment on [date] settles: the statement whose due date is nearest, within
         * [WINDOW_DAYS] either side. Null when none is that close.
         */
        fun billPaid(date: LocalDate, statements: List<com.arthurrios.finova.domain.model.CreditCardStatement>) =
            statements.map { it to abs(java.time.temporal.ChronoUnit.DAYS.between(date, it.dueDate)) }
                .filter { it.second <= WINDOW_DAYS }
                .minWithOrNull(compareBy<Pair<com.arthurrios.finova.domain.model.CreditCardStatement, Long>> { it.second }.thenBy { it.first.id })
                ?.first
    }
}

/** What the user picked on the card row of a fatura review (plan §6.1). */
sealed interface FaturaCardChoice {
    /** Match the printed last 4 digits against the user's cards. */
    data object Automatic : FaturaCardChoice
    data class Card(val id: Long) : FaturaCardChoice
    /** Import as plain expenses, on no card. */
    data object None : FaturaCardChoice
}

/** The card a fatura's rows go on. [cardId] null: no card (plain expenses). */
data class FaturaCardResolution(val cardId: Long?, val matchedLast4: String?, val choice: FaturaCardChoice) {
    /**
     * What apply gets. "No card" only when the user picked it: an automatic match that found nothing
     * stays automatic, so a card created after the file was read is still found at apply (B6, plan §6.1).
     */
    val applyChoice: FaturaCardChoice
        get() = if (choice == FaturaCardChoice.Automatic) cardId?.let { FaturaCardChoice.Card(it) } ?: FaturaCardChoice.Automatic else choice

    override fun toString() = "FaturaCardResolution(card=${cardId != null}, choice=$choice)"
}
