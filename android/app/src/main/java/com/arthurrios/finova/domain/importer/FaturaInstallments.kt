package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.card.CardCycle
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.series.SeriesRules
import java.time.LocalDate
import java.time.YearMonth
import java.time.temporal.ChronoUnit
import kotlin.math.abs

/**
 * Titles of installment rows (B6 follow-up, R1): "Loja - Parcela 3/10" is the purchase "Loja".
 */
object InstallmentTitles {
    private val Marker = Regex("""(?:^|\s+)(\d{1,2})\s*/\s*(\d{1,2})\s*$""")
    private const val Leftovers = " -–—·:|"
    private val ParcelaWords = setOf("parcela", "parc", "parc.")
    private val Spaces = Regex("""\s+""")

    /**
     * The title without a trailing `n/m` marker and what the marker leaves behind: spaces, dashes,
     * `·`, `:`, `|` and a trailing word "parcela" / "parc" / "parc." (any case, any accents).
     */
    fun stripMarker(title: String): String {
        var text = title.trim()
        Marker.find(text)?.let { text = text.removeRange(it.range) }
        while (true) {
            val before = text
            text = text.trimEnd { it in Leftovers || it.isWhitespace() }
            val lastSpace = text.lastIndexOf(' ')
            if (text.substring(lastSpace + 1).normalizedForSearch() in ParcelaWords) text = text.substring(0, maxOf(lastSpace, 0))
            if (text == before) break
        }
        return text
    }

    /** Lowercase, no accents, collapsed spaces, without " - Installment Parent" and the n/m marker. */
    fun fold(title: String): String {
        var text = title.normalizedForSearch().replace(Spaces, " ").trim()
        val suffix = SeriesRules.INSTALLMENT_PARENT_SUFFIX.lowercase()
        if (text.endsWith(suffix)) text = text.dropLast(suffix.length)
        return stripMarker(text).replace(Spaces, " ").trim()
    }

    /** "Same title" for series matching: equal when folded, or as similar as the fuzzy duplicate tier needs at 0.8. */
    fun sameTitle(a: String, b: String): Boolean {
        val first = fold(a)
        val second = fold(b)
        if (first == second) return true
        return TitleSimilarity.score(first, second) >= SIMILAR
    }

    const val SIMILAR = 0.8
}

/**
 * The line that pays a card bill (R7). The fatura rows (or the purchases typed by hand) already
 * count each purchase, so the payment would count the same money twice: shown, left out by default.
 */
object CardBillPayment {
    /** The categorizer's card-bill-payment rule ("faturacartao"). */
    private val ExtratoPatterns: List<String> = MerchantRuleData.PtBR.first { it.id == "faturacartao" }.patterns
    private val FaturaPatterns = listOf("pagamento recebido", "pagamento de fatura", "pagamento fatura", "pagto fatura")

    /** Nubank prints each bill payment as "Pagamento em 12 SET". */
    private val FaturaDated = Regex("""^pagamento em \d{1,2}( de)? [a-z]{3}""")

    /**
     * A fatura bill payment is filed as Credit Card, as an extrato's bill payment is. Only a weak guess
     * (payment rail or fallback) is replaced: the user's own past category (history) and the bank's
     * column stay, as in the categorizer.
     */
    fun faturaCategory(current: CategorySuggestion?): CategorySuggestion =
        if (current != null && current.source != CategorySource.Rail && current.source != CategorySource.Fallback) current
        else CategorySuggestion(com.arthurrios.finova.domain.model.TransactionCategory.CreditCard, CategorySource.Rules, 0.9)

    /** Whether a fatura credit's folded text names a payment of the card bill. */
    fun isFaturaPaymentText(folded: String): Boolean = FaturaPatterns.any { it in folded } || FaturaDated.containsMatchIn(folded)

    /**
     * Read on the RAW description as well as the cleaned title: the title cleaner drops the leading
     * "Pagamento" as a rail, so "Pagamento de fatura" is cleaned to "Fatura".
     */
    fun isStatementPayment(title: CleanedTitle, type: TransactionType, isFatura: Boolean): Boolean {
        val texts = listOf(InstallmentTitles.fold(title.raw), InstallmentTitles.fold(title.title))
        return if (isFatura) {
            type == TransactionType.Income && texts.any(::isFaturaPaymentText)
        } else {
            type == TransactionType.Expense && texts.any { text -> ExtratoPatterns.any { it in text } }
        }
    }
}

/** Bill payments tied to a card in the "Cartões" step: which bill each one marks paid. */
object ImportBillPayments {
    /**
     * Each payment's bill: its card's statement with the nearest due date ([ImportBillPayment.billPaid]).
     * A bill already paid is left alone (undo must never reopen a bill the user settled), and a bill
     * is marked once.
     */
    fun bills(payments: List<ImportBillPayment>, statements: List<CreditCardStatement>): List<Pair<ImportBillPayment, CreditCardStatement>> {
        val taken = mutableSetOf<Long>()
        return payments.mapNotNull { payment ->
            val bill = ImportBillPayment.billPaid(payment.date, statements.filter { it.creditCardId == payment.cardId }) ?: return@mapNotNull null
            if (bill.isPaid || !taken.add(bill.id)) null else payment to bill
        }
    }
}

/** What the fatura's header says about where it belongs. */
data class FaturaInfo(
    val accountLast4: String?,
    val dueDate: LocalDate?,
    val periodEnd: LocalDate?,
    /** The card row on the review screen. [FaturaCardChoice.Automatic] matches [accountLast4]. */
    val cardChoice: FaturaCardChoice = FaturaCardChoice.Automatic,
)

/** A row to insert. [tempId] is negative; rows and series children point at it until it is written. */
data class NewRow(val tempId: Long, val transaction: Transaction, val fingerprint: String, val sourceLine: Int)

/** One unit of an import, written atomically with its batch records. */
sealed interface ImportWrite {
    /** The rows this unit inserts, parents first. */
    val inserts: List<NewRow>

    /**
     * True when this unit adds one of the file's rows, as the review screen counts them. A new
     * series counts once (not its parent or future months); a match adds nothing.
     */
    val addsFileRow: Boolean get() = this !is Match

    data class Plain(val row: NewRow) : ImportWrite {
        override val inserts get() = listOf(row)
    }

    /** A new series from parcela n/m: the hidden parent and children 1…m. */
    data class NewSeries(val parent: NewRow, val children: List<NewRow>) : ImportWrite {
        override val inserts get() = listOf(parent) + children
    }

    /** An existing child n took the bank's amount and its place on this statement. No new row. */
    data class Match(
        val before: Transaction,
        val after: Transaction,
        /** The import that created [before]; null for a row typed by hand. */
        val ownerBatch: String?,
        val fingerprint: String,
        val sourceLine: Int,
    ) : ImportWrite {
        override val inserts get() = emptyList<NewRow>()
    }

    /** Child n added to an existing series that had no child n. */
    data class Join(val child: NewRow, val ownerBatch: String?) : ImportWrite {
        override val inserts get() = listOf(child)
    }
}

/** Everything an apply writes. Statement and row ids below zero are placeholders. */
data class ImportWritePlan(
    val writes: List<ImportWrite>,
    /** Statements to create before any row, with negative placeholder ids. */
    val newStatements: List<CreditCardStatement> = emptyList(),
    val card: CreditCard? = null,
    /** The fatura's statement S. */
    val statement: CreditCardStatement? = null,
) {
    /** Every row written, parents and future children included: what the batch cap counts. */
    val rowsWritten: Int get() = writes.sumOf { it.inserts.size }
    /** The file's rows this plan adds: the number the user sees ([ImportWrite.addsFileRow]). */
    val rowsAdded: Int get() = writes.count { it.addsFileRow }
    val matched: Int get() = writes.count { it is ImportWrite.Match }
    val joined: Int get() = writes.count { it is ImportWrite.Join }
    val seriesCreated: Int get() = writes.count { it is ImportWrite.NewSeries }

    companion object {
        /** A CSV or extrato import: every row as written. Never a series. */
        fun plain(rows: List<ImportableRow>): ImportWritePlan =
            ImportWritePlan(rows.mapIndexed { index, row -> ImportWrite.Plain(NewRow(-(index + 1L), row.transaction, row.fingerprint, row.sourceLine)) })
    }
}

/**
 * How a fatura's rows go into the ledger (B6 follow-up, R2–R4; plan §6.1–§6.3). Pure: the ledger,
 * the cards and the statements come in as snapshots, the writes go out.
 */
object FaturaApplyPlanner {

    /** R2: the live card with these last 4 digits; several → the default, else the lowest id. */
    fun pickCard(cards: List<CreditCard>, last4: String?): CreditCard? {
        if (last4.isNullOrBlank()) return null
        val matches = cards.filter { !it.isDeleted && it.lastFourDigits == last4 }
        return matches.firstOrNull { it.isDefault } ?: matches.minByOrNull { it.id }
    }

    /** R3: the due date, else the period end, else the latest row. */
    fun dueDate(info: FaturaInfo, rows: List<ImportableRow>): LocalDate =
        info.dueDate ?: info.periodEnd ?: rows.maxOfOrNull { it.transaction.date } ?: LocalDate.now()

    /** R3: the month the fatura closed in. */
    fun closingMonth(card: CreditCard, dueMonth: YearMonth): YearMonth =
        if (card.dueDay > card.closingDay) dueMonth else dueMonth.minusMonths(1)

    /**
     * @param info the fatura's header, or null for a bank file (CSV, Excel, extrato). Rows the user
     *   put on a card ([ImportableRow.cardId]) go on the statement their own date routes to, in
     *   either case; an "n/m" one becomes a series there.
     */
    fun plan(
        rows: List<ImportableRow>,
        info: FaturaInfo?,
        cards: List<CreditCard>,
        statements: List<CreditCardStatement>,
        ledger: List<Transaction>,
        /** Transaction id → the uuid of the import (still in force) that created it. */
        owners: Map<Long, String>,
        rule: BusinessDayRule,
    ): ImportWritePlan {
        val faturaCard = info?.let {
            when (val choice = it.cardChoice) {
                FaturaCardChoice.Automatic -> pickCard(cards, it.accountLast4)
                FaturaCardChoice.None -> null
                is FaturaCardChoice.Card -> cards.firstOrNull { c -> c.id == choice.id && !c.isDeleted }
            }
        }
        val faturaDue = info?.let { dueDate(it, rows) }
        var nextStatementId = -1L
        var nextRowId = -1L
        val working = statements.toMutableList()
        val created = mutableListOf<CreditCardStatement>()
        fun materialize(s: CreditCardStatement): CreditCardStatement =
            if (s.id != 0L) s else s.copy(id = nextStatementId--).also { working += it; created += it }
        val statementById = statements.associateBy { it.id }

        /** Child (n + offset)'s date, budget month and statement. */
        data class Placement(val date: LocalDate, val statementId: Long?) {
            val month: YearMonth get() = YearMonth.from(date)
        }

        /**
         * Where one group of rows goes: a card and its statement S, or no card and a due date.
         * [byHand] is false for a row the user put on a card: it follows its own date, like a
         * purchase typed by hand, so it is not flagged as placed on purpose.
         */
        class Link(val card: CreditCard?, val s: CreditCardStatement?, val due: LocalDate, val byHand: Boolean) {
            // chain[i] is S shifted by i cycles, along the same "next statement" chain the add screen uses.
            private val chain = mutableListOf<CreditCardStatement>().apply { s?.let(::add) }
            private val before = mutableMapOf<Int, CreditCardStatement>()

            fun shifted(offset: Int): CreditCardStatement {
                if (offset < 0) {
                    // A past bill: the cycle that closes |offset| months before S.
                    return before.getOrPut(offset) {
                        materialize(StatementBook.route(working, card!!, CardCycle.routingDate(YearMonth.from(s!!.closingDate).plusMonths(offset.toLong())), rule))
                    }
                }
                while (chain.size <= offset) chain += materialize(StatementBook.next(working, card!!, chain.last(), rule))
                return chain[offset]
            }

            fun placement(offset: Int): Placement =
                if (card != null) shifted(offset).let { Placement(it.dueDate, it.id) }
                else Placement(due.plusMonths(offset.toLong()), null)

            /** How many months [row] sits from where child (n + offset) belongs. */
            fun distance(row: Transaction, offset: Int): Long? = if (card != null) {
                val own = row.statementId?.let { statementById[it] }
                if (own == null) null
                else abs(ChronoUnit.MONTHS.between(YearMonth.from(s!!.closingDate).plusMonths(offset.toLong()), YearMonth.from(own.closingDate)))
            } else {
                abs(ChronoUnit.MONTHS.between(YearMonth.from(due).plusMonths(offset.toLong()), YearMonth.from(row.date)))
            }
        }

        val faturaS = faturaCard?.let { materialize(StatementBook.route(working, it, CardCycle.routingDate(closingMonth(it, YearMonth.from(faturaDue!!))), rule)) }
        val fileLink = if (info != null) Link(faturaCard, faturaS, faturaDue!!, byHand = true) else null
        /** The link for a row the user put on a card: the statement its own date routes to. */
        fun linkFor(row: ImportableRow): Link? {
            val id = row.cardId ?: return fileLink
            val own = cards.firstOrNull { it.id == id && !it.isDeleted } ?: return fileLink
            val statement = materialize(StatementBook.route(working, own, row.transaction.date, rule))
            return Link(own, statement, statement.dueDate, byHand = false)
        }

        val parents = ledger.filter { it.hasInstallments && (it.parentTransactionId == null || it.parentTransactionId == it.id) }
        val parentIds = parents.map { it.id }.toSet()
        val childrenOf = ledger
            .filter { it.parentTransactionId != null && it.parentTransactionId != it.id && it.installmentNumber != null && it.totalInstallments != null }
            .groupBy { it.parentTransactionId!! }
        val used = mutableSetOf<Long>()
        val addedNumbers = mutableMapOf<Long, MutableSet<Int>>()

        val writes = rows.map { row ->
            val t = row.transaction
            val hint = row.installment
            val link = linkFor(row)
            if (link == null || hint == null || t.type != TransactionType.Expense || t.amount <= 0 || hint.second < 2 || hint.first !in 1..hint.second) {
                // A one-off (or money in): its own date and month. A fatura's row goes on the fatura's
                // statement, flagged as placed on purpose, so a card-cycle change never re-routes it by
                // its date. A row the user put on a card goes on the statement its date routes to.
                val linkCard = link?.card
                val placed = if (linkCard != null) t.copy(creditCardId = linkCard.id, statementId = link!!.s!!.id, isStatementOverridden = link.byHand) else t
                return@map ImportWrite.Plain(NewRow(nextRowId--, placed, row.fingerprint, row.sourceLine))
            }
            val linkCard = link.card
            val (n, m) = hint
            val amount = t.amount
            val title = t.title
            fun amountClose(other: Long) = abs(other - amount).toDouble() <= maxOf(100.0, amount * 0.05)
            fun sameCard(cardId: Long?) = cardId == linkCard?.id

            // a. MATCH an existing child n.
            val match = ledger.asSequence()
                .filter { it.installmentNumber == n && it.totalInstallments == m && it.parentTransactionId in parentIds && it.parentTransactionId != it.id }
                .filter { it.id !in used && sameCard(it.creditCardId) && InstallmentTitles.sameTitle(it.title, title) && amountClose(it.amount) }
                .mapNotNull { child -> link.distance(child, 0)?.takeIf { it <= 1 }?.let { child to it } }
                .minWithOrNull(compareBy<Pair<Transaction, Long>> { it.second }.thenBy { it.first.id })
                ?.first
            if (match != null) {
                used += match.id
                val place = link.placement(0)
                var after = match.copy(amount = amount)
                if (linkCard != null) {
                    if (after.statementId != place.statementId || after.date != place.date || after.budgetMonth != place.month) {
                        after = after.copy(statementId = place.statementId, date = place.date, budgetMonth = place.month)
                    }
                } else if (after.date != place.date || after.budgetMonth != place.month) {
                    after = after.copy(date = place.date, budgetMonth = place.month)
                }
                return@map ImportWrite.Match(match, after, owners[match.id], row.fingerprint, row.sourceLine)
            }

            fun child(k: Int, parentId: Long, originalAmount: Long, fingerprint: String): NewRow {
                val place = link.placement(k - n)
                return NewRow(
                    nextRowId--,
                    t.copy(
                        id = 0,
                        title = title,
                        amount = amount,
                        date = place.date,
                        budgetMonth = place.month,
                        parentTransactionId = parentId,
                        installmentNumber = k,
                        totalInstallments = m,
                        originalAmount = originalAmount,
                        creditCardId = linkCard?.id,
                        statementId = place.statementId,
                        isStatementOverridden = false,
                        unadjustedDate = place.date,
                        seriesPeriod = place.month,
                    ),
                    fingerprint,
                    row.sourceLine,
                )
            }

            // b. JOIN a series with no child n.
            val join = parents.asSequence()
                .filter { it.totalInstallments == m && InstallmentTitles.sameTitle(it.title, title) }
                .mapNotNull { parent ->
                    val kids = childrenOf[parent.id].orEmpty()
                    if (kids.any { it.installmentNumber == n } || n in addedNumbers[parent.id].orEmpty()) return@mapNotNull null
                    if (kids.isEmpty() || !sameCard(kids.firstNotNullOfOrNull { it.creditCardId })) return@mapNotNull null
                    kids.filter { it.installmentNumber != n && it.totalInstallments == m && amountClose(it.amount) }
                        .mapNotNull { kid -> link.distance(kid, kid.installmentNumber!! - n)?.takeIf { it <= 1 } }
                        .minOrNull()?.let { parent to it }
                }
                .minWithOrNull(compareBy<Pair<Transaction, Long>> { it.second }.thenBy { it.first.id })
                ?.first
            if (join != null) {
                addedNumbers.getOrPut(join.id) { mutableSetOf() } += n
                return@map ImportWrite.Join(child(n, join.id, join.originalAmount ?: (amount * m), row.fingerprint), owners[join.id])
            }

            // c. CREATE: the parent and children 1…m. The past ones (1…n−1) go on the past bills, so
            // old bill totals change. Arthur's call, 2026-12-09 ("All, 1 to 10"): the card's history
            // is complete from one import. The parent's date is a virtual purchase start,
            // placement(n) − (n − 1) months.
            val start = link.placement(0).date.minusMonths(n - 1L)
            val parent = NewRow(
                nextRowId--,
                Transaction(
                    title = title + SeriesRules.INSTALLMENT_PARENT_SUFFIX,
                    category = t.category,
                    type = TransactionType.Expense,
                    amount = 0,
                    date = start,
                    budgetMonth = YearMonth.from(start),
                    hasInstallments = true,
                    originalAmount = amount * m,
                    totalInstallments = m,
                ),
                "${row.fingerprint}#parent",
                row.sourceLine,
            )
            // Child n carries the file line's own fingerprint; the others are derived.
            val children = (1..m).map { k -> child(k, parent.tempId, amount * m, if (k == n) row.fingerprint else "${row.fingerprint}#$k") }
            ImportWrite.NewSeries(parent, children)
        }
        return ImportWritePlan(writes, created, faturaCard, faturaS)
    }
}

/** Which kind of change a batch made to a row it did not create. */
enum class MatchKind(val key: String) {
    Matched("matched"),
    Joined("joined"),
    /**
     * A bill payment row marked a card's statement paid. The record's transaction id is the
     * STATEMENT id. Undo reopens it.
     */
    PaidStatement("paidStatement");

    companion object {
        fun fromKey(key: String) = entries.firstOrNull { it.key == key } ?: Matched
    }
}

/**
 * What a matched row was before the match: the fields a match may change. [statementClosing] and
 * [statementDue] let an undo bring back a statement that emptied and was removed meanwhile.
 */
data class MatchedBefore(
    val amount: Long,
    val date: LocalDate,
    val budgetMonth: YearMonth,
    val statementId: Long?,
    val creditCardId: Long?,
    val statementClosing: LocalDate? = null,
    val statementDue: LocalDate? = null,
) {
    fun toJson(): String = buildString {
        append("{\"amount\":").append(amount)
        append(",\"date\":\"").append(date).append('"')
        append(",\"budgetMonth\":\"").append(budgetMonth).append('"')
        append(",\"statementId\":").append(statementId ?: "null")
        append(",\"creditCardId\":").append(creditCardId ?: "null")
        append(",\"statementClosing\":").append(statementClosing?.let { "\"$it\"" } ?: "null")
        append(",\"statementDue\":").append(statementDue?.let { "\"$it\"" } ?: "null")
        append('}')
    }

    fun restore(row: Transaction): Transaction =
        row.copy(amount = amount, date = date, budgetMonth = budgetMonth, statementId = statementId, creditCardId = creditCardId)

    companion object {
        fun of(row: Transaction, statement: CreditCardStatement?) =
            MatchedBefore(row.amount, row.date, row.budgetMonth, row.statementId, row.creditCardId, statement?.closingDate, statement?.dueDate)

        private val Field = Regex(""""(\w+)":("([^"]*)"|null|-?\d+)""")

        fun fromJson(json: String): MatchedBefore {
            val fields = Field.findAll(json).associate { match ->
                match.groupValues[1] to if (match.groupValues[2] == "null") null else match.groupValues[3].ifEmpty { match.groupValues[2] }
            }
            return MatchedBefore(
                amount = fields.getValue("amount")!!.toLong(),
                date = LocalDate.parse(fields.getValue("date")),
                budgetMonth = YearMonth.parse(fields.getValue("budgetMonth")),
                statementId = fields["statementId"]?.toLong(),
                creditCardId = fields["creditCardId"]?.toLong(),
                statementClosing = fields["statementClosing"]?.let(LocalDate::parse),
                statementDue = fields["statementDue"]?.let(LocalDate::parse),
            )
        }
    }
}

/** A row a batch matched or joined (table `import_matched_rows`). */
data class MatchedRow(
    val batchUuid: String,
    val transactionId: Long,
    val kind: MatchKind,
    /** Null for a joined child: it is the batch's own row, removed by the normal undo. */
    val before: MatchedBefore?,
    /** The row as the match left it: an undo restores [before] only over an untouched row. */
    val afterSnapshot: String,
    val ownerBatchUuid: String?,
    val fingerprint: String,
    val matchedAt: Long,
    val restoredAt: Long? = null,
)

/** The undo side of matching (R5). */
object MatchedRollback {
    /** Rows to write back, and how many matched rows stayed because the user edited them, or were gone. */
    data class Restore(val rows: List<Transaction>, val editedKept: Int, val gone: Int)

    /**
     * Each matched row back to its before-image, unless the user changed it after the match
     * (keep-edited). Android rows carry no edit stamp, so "changed" means it no longer equals the
     * row the match wrote, the same test imported rows get.
     */
    fun restore(records: List<MatchedRow>, current: Map<Long, Transaction>): Restore {
        val rows = mutableListOf<Transaction>()
        var edited = 0
        var gone = 0
        for (record in records) {
            if (record.kind != MatchKind.Matched || record.restoredAt != null) continue
            val before = record.before ?: continue
            val row = current[record.transactionId]
            when {
                row == null -> gone++
                ImportRollback.snapshot(row) == record.afterSnapshot -> rows += before.restore(row)
                else -> edited++
            }
        }
        return Restore(rows, edited, gone)
    }

    /**
     * The batches that block undoing [uuid]: any other import still in force that matched or joined
     * a row [uuid] created. Undo goes newest first.
     */
    fun blockers(uuid: String, records: List<MatchedRow>, liveBatches: Set<String>): List<String> =
        records.filter { it.ownerBatchUuid == uuid && it.batchUuid != uuid && it.batchUuid in liveBatches }.map { it.batchUuid }.distinct()

    /**
     * An undo deletes a series parent only when none of its children stays behind: a child the user
     * edited (kept) must not lose its parent.
     */
    fun keepParentsInUse(doomed: List<Long>, rows: List<Transaction>): List<Long> {
        val doomedSet = doomed.toSet()
        val inUse = rows.filter { it.id !in doomedSet && it.parentTransactionId != null && it.parentTransactionId != it.id }
            .mapNotNull { it.parentTransactionId }.toSet()
        return doomed.filterNot { id -> id in inUse && rows.any { it.id == id && it.hasInstallments } }
    }
}
