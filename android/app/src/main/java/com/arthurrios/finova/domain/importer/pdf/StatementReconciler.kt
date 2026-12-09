package com.arthurrios.finova.domain.importer.pdf

/**
 * How the rows compare with what the statement prints (plan §5, step 3; iOS `ReconciliationResult`).
 * [checks] run primary first; [shown] is the one the review banner names. [balanceBreaks] are
 * 0-based indexes in parsed-row order.
 */
data class ReconciliationResult(
    val status: Status,
    val checks: List<Check>,
    val balanceBreaks: List<Int>,
    /**
     * Fatura: one check per card section that prints its own subtotal (plan §6.1b). A section that
     * does not match marks that section only; [status] is the whole bill's.
     */
    val sectionChecks: List<SectionCheck> = emptyList(),
) {
    data class SectionCheck(val last4: String, val computedCents: Long, val printedCents: Long) {
        val matches: Boolean get() = computedCents == printedCents
        override fun toString() = "SectionCheck(matches=$matches)"
    }

    enum class Status {
        /** Every printed figure we found agrees with the rows, to the cent. */
        Match,

        /** At least one printed figure disagrees. */
        Mismatch,

        /** The statement prints nothing we can check against. */
        NoTotal,
    }

    enum class CheckKind {
        /** Extrato: opening balance + rows = closing balance. */
        ClosingBalance,
        TotalOut,
        TotalIn,

        /** Fatura: previous bill + charges − credits = amount due. */
        TotalDue,
    }

    data class Check(val kind: CheckKind, val computedCents: Long, val printedCents: Long) {
        val matches: Boolean get() = computedCents == printedCents
    }

    /** The first check that failed, else the primary one. */
    val shown: Check? get() = checks.firstOrNull { !it.matches } ?: checks.firstOrNull()

    val differenceCents: Long get() = shown?.let { it.computedCents - it.printedCents } ?: 0
}

/**
 * PDF import, step 3: compares what we read with what the bank printed, and never fixes a
 * difference. Every parsed row counts, whatever its disposition: a card bill payment in an extrato
 * is left out of the import, but it is real money out of the account, so the totals include it.
 * Port of StatementReconciler.swift.
 */
object StatementReconciler {

    /**
     * [paymentRows]: indexes of the fatura rows that pay the card bill; used only when no previous bill
     * is printed. [headerRows]: rows made from the header, not the movement list (the interest row):
     * they count in the balance, but not in the printed "Total de entradas / saídas".
     */
    fun reconcile(
        rows: List<StatementRow>,
        info: StatementDocumentInfo,
        paymentRows: Set<Int> = emptySet(),
        headerRows: Set<Int> = emptySet(),
        sections: List<StatementCardSection> = emptyList(),
    ): ReconciliationResult {
        val moneyIn = rows.filter { it.signedCents > 0 }.sumOf { it.signedCents }
        val moneyOut = -rows.filter { it.signedCents < 0 }.sumOf { it.signedCents }
        val checks = mutableListOf<ReconciliationResult.Check>()

        when (info.kind) {
            StatementKind.Extrato -> {
                val open = info.openingBalanceCents
                val close = info.closingBalanceCents
                if (open != null && close != null) {
                    checks += ReconciliationResult.Check(ReconciliationResult.CheckKind.ClosingBalance, open + moneyIn - moneyOut, close)
                }
                val listed = rows.filterIndexed { index, _ -> index !in headerRows }
                info.totalOutCents?.let { out ->
                    checks += ReconciliationResult.Check(ReconciliationResult.CheckKind.TotalOut, -listed.filter { it.signedCents < 0 }.sumOf { it.signedCents }, out)
                }
                info.totalInCents?.let { total ->
                    checks += ReconciliationResult.Check(ReconciliationResult.CheckKind.TotalIn, listed.filter { it.signedCents > 0 }.sumOf { it.signedCents }, total)
                }
            }
            StatementKind.Fatura -> info.totalDueCents?.let { due ->
                val previous = info.previousDueCents
                checks += if (previous != null) {
                    ReconciliationResult.Check(ReconciliationResult.CheckKind.TotalDue, previous + moneyOut - moneyIn, due)
                } else {
                    // No previous bill printed: the payment of that bill is not part of this total.
                    val payments = paymentRows.sumOf { index -> rows.getOrNull(index)?.signedCents?.takeIf { it > 0 } ?: 0L }
                    ReconciliationResult.Check(ReconciliationResult.CheckKind.TotalDue, moneyOut - (moneyIn - payments), due)
                }
            }
        }

        val status = when {
            checks.isEmpty() -> ReconciliationResult.Status.NoTotal
            checks.all { it.matches } -> ReconciliationResult.Status.Match
            else -> ReconciliationResult.Status.Mismatch
        }
        return ReconciliationResult(status, checks, balanceBreaks(rows, info.openingBalanceCents), sectionChecks(rows, sections, paymentRows))
    }

    /**
     * Each printed section subtotal against the section's own rows: charges minus credits. A bill
     * payment is not part of any card's spending, so it is left out.
     */
    fun sectionChecks(rows: List<StatementRow>, sections: List<StatementCardSection>, paymentRows: Set<Int>): List<ReconciliationResult.SectionCheck> =
        sections.mapNotNull { section ->
            val printed = section.subtotalCents ?: return@mapNotNull null
            val spent = rows.indices.filter { rows[it].cardLast4 == section.last4 && it !in paymentRows }.sumOf { -rows[it].signedCents }
            ReconciliationResult.SectionCheck(section.last4, spent, printed)
        }

    /**
     * Rows whose printed balance does not follow from the balance before it. Banks list rows oldest
     * first or newest first, so both orders are tried and the one that breaks least wins. If both
     * break on most checked rows, the layout is not understood and nothing is marked.
     */
    fun balanceBreaks(rows: List<StatementRow>, opening: Long?): List<Int> {
        if (rows.none { it.balanceCents != null }) return emptyList()
        val forward = breaks(rows.indices.toList(), rows, opening)
        val backward = breaks(rows.indices.reversed().toList(), rows, null)
        val checked = rows.count { it.balanceCents != null }
        val best = if (forward.size <= backward.size) forward else backward
        if (best.size * 2 > checked) return emptyList()
        return best.sorted()
    }

    /**
     * Walks the rows in [order]. Each row moves the running balance by its amount; a row that prints
     * a balance must land on it. After a break the printed balance is the new start, so one misread
     * row marks one row, not every row after it.
     */
    private fun breaks(order: List<Int>, rows: List<StatementRow>, start: Long?): List<Int> {
        var running = start
        val found = mutableListOf<Int>()
        for (index in order) {
            val row = rows[index]
            running = running?.plus(row.signedCents)
            val printed = row.balanceCents ?: continue
            if (running != null && running != printed) found += index
            running = printed
        }
        return found
    }
}
