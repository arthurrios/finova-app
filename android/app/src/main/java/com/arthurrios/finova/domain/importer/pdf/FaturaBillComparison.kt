package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.card.CardCycle
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.FaturaApplyPlanner
import com.arthurrios.finova.domain.importer.ImportPlan
import com.arthurrios.finova.domain.importer.ImportableRow
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth
import kotlin.math.abs

/**
 * PDF import, step 4 (plan §6.2b): the fatura against the Finova statement it goes on. Pure: the
 * statement and its rows come in, the review screen's notes go out. Nothing here writes. Port of
 * iOS `FaturaBillComparison`.
 *
 * - "In Finova, not on the bank bill": rows already on statement S that no PDF row covers. Shown
 *   read-only. Never deleted.
 * - The paid-bill note: S is marked paid. Import is allowed and never changes `isPaid`, `paidDate`
 *   or `paidAmount`; the note says what the total becomes.
 */
object FaturaBillComparison {

    data class PaidNote(
        /** What the user marked as paid. */
        val paidCents: Long,
        /** S's total after this import. */
        val totalAfterCents: Long,
        /** The PDF total equals the paid amount, and S was lower before. */
        val matchesPaid: Boolean,
    ) {
        /** The part of the total the payment does not cover (0 when it covers all of it). */
        val stillOpenCents: Long get() = maxOf(0, totalAfterCents - paidCents)
    }

    /** Statement S as it is now, for the review screen. Null: S does not exist yet. Never creates one. */
    fun existingStatement(statements: List<CreditCardStatement>, card: CreditCard, due: LocalDate, rule: BusinessDayRule): CreditCardStatement? {
        val own = statements.filter { it.creditCardId == card.id }
        val routed = StatementBook.route(own, card, CardCycle.routingDate(FaturaApplyPlanner.closingMonth(card, YearMonth.from(due))), rule)
        return routed.takeIf { it.id != 0L }
    }

    /** Ids of rows on S that a PDF row covers: a duplicate match, or the installment child a fatura "n/m" row matches at apply. */
    fun coveredIds(plan: ImportPlan, statementRows: List<Transaction>): Set<Long> {
        val covered = mutableSetOf<Long>()
        for (row in plan.rows) {
            when (val d = row.disposition) {
                is Disposition.DuplicateExact -> covered += d.existingId
                is Disposition.DuplicateLikely -> covered += d.existingId
                else -> Unit
            }
            val parsed = row.parsed ?: continue
            val (n, m) = parsed.title.installmentHint ?: continue
            child(statementRows, n, m, abs(parsed.signedCents), covered)?.let { covered += it }
        }
        return covered
    }

    /** Rows on S that no PDF row covers, oldest first. Bill payments and series parents are not purchases. */
    fun notOnBill(plan: ImportPlan, statementRows: List<Transaction>): List<Transaction> {
        val covered = coveredIds(plan, statementRows)
        return statementRows
            .filter { it.id !in covered && !it.isStatementPayment && !it.isCreditCardStatement && !it.hasInstallments }
            .sortedWith(compareBy({ it.date }, { it.id }))
    }

    /** The note for a statement marked paid. Null when S is not paid. */
    fun paidNote(statement: CreditCardStatement, included: List<ImportableRow>, statementRows: List<Transaction>, pdfTotalCents: Long?): PaidNote? {
        if (!statement.isPaid) return null
        val paid = statement.paidAmount ?: statement.totalAmount
        val used = mutableSetOf<Long>()
        var added = 0L
        for (row in included) {
            val cents = row.transaction.amount
            val hint = row.installment
            val child = hint?.let { child(statementRows, it.first, it.second, cents, used) }
            if (child != null) { used += child; continue }
            added += if (row.transaction.type == TransactionType.Income) -cents else cents
        }
        return PaidNote(paid, statement.totalAmount + added, pdfTotalCents == paid && statement.totalAmount < paid)
    }

    private fun child(rows: List<Transaction>, n: Int, m: Int, cents: Long, excluding: Set<Long>): Long? =
        rows.firstOrNull {
            it.id !in excluding && it.installmentNumber == n && it.totalInstallments == m &&
                abs(it.amount - cents).toDouble() <= maxOf(100.0, cents * 0.05)
        }?.id
}
