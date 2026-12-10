package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.ImportError
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

/**
 * Spec steps 1-2, test 6. Reads the private fixture folder at RUN time when it exists and skips
 * otherwise. Prints COUNTS ONLY, by index: never a file name, a description or an amount.
 */
class FixtureMeasurementTest {
    @Test fun measureFixtures() {
        val folder = File(System.getProperty("user.home"), "FinovaPrivateFixtures/nubank")
        val files = folder.listFiles { f -> f.isFile && f.name.lowercase().endsWith(".pdf") }?.sortedBy { it.name }.orEmpty()
        assumeTrue("no fixtures", files.isNotEmpty())
        files.forEachIndexed { index, file ->
            val document = try {
                PdfTextExtractor.extract(file.readBytes())
            } catch (e: ImportError) {
                println("fixture #$index: ${e::class.simpleName}")
                return@forEachIndexed
            }
            val lines = StatementLineBuilder.build(document)
            val info = StatementHeaderReader.read(lines)
            val result = StatementLineParser.parse(lines, info)
            val ins = result.rows.filter { it.signedCents > 0 }
            val outs = result.rows.filter { it.signedCents < 0 }
            val sumIn = ins.sumOf { it.signedCents }
            val sumOut = outs.sumOf { -it.signedCents }
            val checks = mutableListOf<String>()
            if (info.kind == StatementKind.Extrato) {
                info.totalInCents?.let { checks += "in=${check(sumIn - it)}" } ?: run { checks += "in=no-total" }
                info.totalOutCents?.let { checks += "out=${check(sumOut - it)}" } ?: run { checks += "out=no-total" }
                if (info.openingBalanceCents != null && info.closingBalanceCents != null) {
                    checks += "balance=${check(info.openingBalanceCents + sumIn - sumOut - info.closingBalanceCents)}"
                } else {
                    checks += "balance=no-total"
                }
            } else {
                val due = info.totalDueCents
                checks += if (due == null) "due=no-total" else "due=${check((info.previousDueCents ?: 0) + sumOut - sumIn - due)}" +
                    (if (info.previousDueCents == null) " (no previous)" else "")
            }
            println(
                "fixture #$index: kind=${info.kind} bank=${info.bank} pages=${document.pages.size} lines=${lines.size} " +
                    "rows=${result.rows.size} (in ${ins.size}, out ${outs.size}) unread=${result.unreadLines.size} ${checks.joinToString(" ")}",
            )
            // Step 3: the reconciler's verdict, counts only.
            val plan = PdfImportEngine.makePlan(com.arthurrios.finova.domain.importer.CsvImportEngine.Input(file.name, file.readBytes(), emptySet(), emptyList()))
            val rec = plan.reconciliation
            println(
                "reconcile #$index: status=${rec?.status} checks=${rec?.checks?.size} matched=${rec?.checks?.count { it.matches }} " +
                    "interestRows=${plan.rows.count { it.rawCells.last().startsWith("Rendimento +") }} breaks=${rec?.balanceBreaks?.size} billPayments=${plan.statementPaymentRows.size}",
            )
            // Step 4: card sections, counts only (never the digits).
            println(
                "cards #$index: sections=${plan.cardSections.size} withSubtotal=${plan.cardSections.count { it.subtotalCents != null }} " +
                    "sectionChecksMatched=${rec?.sectionChecks?.count { it.matches }}/${rec?.sectionChecks?.size} rowsWithCard=${plan.rowCardLast4.size} " +
                    "onHeaderCard=${plan.rowCardLast4.values.count { it == plan.document?.accountLast4 }} distinct=${plan.rowCardLast4.values.toSet().size}",
            )
        }
    }

    /** "yes" or "no, Δ N cents": the size of a difference, never a balance. */
    private fun check(diff: Long) = if (diff == 0L) "yes" else "no(${if (diff > 0) "+" else "-"}${abs(diff)}c)"
}
