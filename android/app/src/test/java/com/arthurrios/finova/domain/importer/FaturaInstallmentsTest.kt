package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.card.Installments
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.importer.pdf.PdfImportEngine
import com.arthurrios.finova.domain.importer.pdf.StatementKind
import com.arthurrios.finova.domain.importer.pdf.StatementRow
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.notifications.NotificationPlanner
import com.arthurrios.finova.domain.notifications.NotificationPreferences
import com.arthurrios.finova.domain.notifications.PlannedNotification
import com.arthurrios.finova.domain.series.SeriesKind
import com.arthurrios.finova.domain.series.SeriesRules
import com.arthurrios.finova.domain.series.TransactionDraft
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/**
 * B6 follow-up: installments from a fatura (shared spec tests 1–8 plus the Android guards). Every
 * value is made up. [FakeLedger] writes a plan the way `ImportRepository` does, over the same pure
 * planners, so a whole Dec → Jan → undo story runs without a database.
 */
class FaturaInstallmentsTest {
    private val card = CreditCard(id = 7, name = "Cartao Teste", lastFourDigits = "4321", closingDay = 3, dueDay = 10)
    private val decDue = LocalDate.of(2026, 12, 10)
    private val janDue = LocalDate.of(2027, 1, 10)
    private val novDue = LocalDate.of(2026, 11, 10)

    // ---- Building plans -------------------------------------------------------------------------

    /** A charge is negative, money in positive, as the PDF line parser gives them. */
    private fun line(description: String, cents: Long, date: LocalDate = LocalDate.of(2026, 9, 15)) =
        StatementRow(date, description, cents, null, description, 1, 0.0)

    private fun plan(kind: StatementKind, file: String, existing: List<Transaction>, vararg lines: StatementRow, already: Set<String> = emptySet()): ImportPlan {
        val source = ImportSource("$file.pdf", 1, file, "pdf-text", CsvDialect('\t'), false)
        return ImportPlanner(existing, already).plan(
            PdfImportEngine.tableRows(lines.toList(), kind), PdfImportEngine.schema(kind), PdfImportEngine.confidence, source, 5, null, kind,
        ).copy(document = com.arthurrios.finova.domain.importer.pdf.StatementDocumentInfo(kind = kind))
    }

    private fun fatura(ledger: FakeLedger, file: String, due: LocalDate, vararg lines: StatementRow, last4: String = "4321"): Pair<String, ImportWritePlan> {
        val rows = plan(StatementKind.Fatura, file, ledger.rows.values.toList(), *lines).resolve(ImportOverrides()).rows
        return ledger.apply(rows, FaturaInfo(last4, due, null))
    }

    // ---- 1. Title ---------------------------------------------------------------------------------

    @Test fun t1_theMarkerAndWhatItLeavesAreStripped() {
        assertEquals("Loja", InstallmentTitles.stripMarker("Loja 3/10"))
        assertEquals("Loja", InstallmentTitles.stripMarker("Loja - Parcela 3/10"))
        assertEquals("LOJA", InstallmentTitles.stripMarker("LOJA PARC 03/10"))
        assertEquals("Loja", InstallmentTitles.stripMarker("Loja · Parc. 3/10"))
        assertEquals("Loja Centro", InstallmentTitles.stripMarker("Loja Centro"))
    }

    @Test fun t1_aFaturaRowIsSavedWithTheBaseTitleAndTheHint() {
        val plan = plan(StatementKind.Fatura, "f", emptyList(), line("Loja 3/10", -10_000), line("Loja - Parcela 3/10", -10_000), line("LOJA PARC 03/10", -10_000))
        val rows = plan.resolve(ImportOverrides()).rows
        // The cleaner re-cases an all-caps title, as it does for every row.
        assertEquals(listOf("Loja", "Loja", "Loja"), rows.map { it.transaction.title })
        assertTrue(rows.all { it.installment == (3 to 10) })
        assertTrue(plan.rows.none { RowWarning.InstallmentHintIgnored in it.warnings })
    }

    @Test fun t1_anExtratoRowKeepsTheMarkerAndMakesNoSeries() {
        val plan = plan(StatementKind.Extrato, "e", emptyList(), line("Loja 3/10", -10_000))
        val rows = plan.resolve(ImportOverrides()).rows
        assertEquals("Loja 3/10", rows.single().transaction.title)
        val ledger = FakeLedger(listOf(card))
        ledger.apply(rows, null)
        assertEquals(1, ledger.rows.size)
        assertTrue(ledger.rows.values.none { it.hasInstallments || it.installmentNumber != null })
    }

    // ---- 2. Create --------------------------------------------------------------------------------

    @Test fun t2_aFaturaWithCardCreatesParcelasThreeToTen() {
        val ledger = FakeLedger(listOf(card))
        val (_, written) = fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        assertEquals(9, written.rowsWritten)
        val parent = ledger.rows.values.single { it.hasInstallments }
        val children = ledger.rows.values.filter { it.parentTransactionId == parent.id }.sortedBy { it.installmentNumber }
        assertEquals((3..10).toList(), children.map { it.installmentNumber })
        assertTrue(children.all { it.amount == 10_000L && it.totalInstallments == 10 && it.creditCardId == 7L })
        assertEquals(100_000L, parent.originalAmount)
        assertEquals("Loja - Installment Parent", parent.title)
        assertEquals(0L, parent.amount)
        assertNull(parent.creditCardId)
        val s = ledger.statements.getValue(children[0].statementId!!)
        assertEquals(LocalDate.of(2026, 12, 3), s.closingDate)
        assertEquals(decDue, children[0].date)
        assertEquals(YearMonth.of(2026, 12), children[0].budgetMonth)
        assertEquals(LocalDate.of(2027, 1, 3), ledger.statements.getValue(children[1].statementId!!).closingDate)
        assertEquals(janDue, children[1].date)
        assertEquals(LocalDate.of(2027, 7, 3), ledger.statements.getValue(children[7].statementId!!).closingDate)
        // The virtual start: child n's place − (n − 1) months.
        assertEquals(LocalDate.of(2026, 10, 10), parent.date)
        assertEquals(10_000L, s.totalAmount)
    }

    @Test fun t2_oneOffFaturaRowsGoOnTheFaturasStatementWithTheirOwnDate() {
        val ledger = FakeLedger(listOf(card))
        val bought = LocalDate.of(2026, 11, 20)
        fatura(ledger, "dec", decDue, line("Padaria Teste", -2_500, bought))
        val row = ledger.rows.values.single()
        assertEquals(7L, row.creditCardId)
        assertEquals(bought, row.date)
        assertEquals(YearMonth.of(2026, 11), row.budgetMonth)
        assertEquals(LocalDate.of(2026, 12, 3), ledger.statements.getValue(row.statementId!!).closingDate)
        assertTrue(row.isStatementOverridden)
    }

    @Test fun t2_twoIdenticalLinesAreTwoPurchases() {
        val ledger = FakeLedger(listOf(card))
        fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000), line("Loja 3/10", -10_000))
        assertEquals(2, ledger.rows.values.count { it.hasInstallments })
        assertEquals(16, ledger.rows.values.count { it.installmentNumber != null })
    }

    @Test fun t2_moneyInWithAMarkerIsAPlainRow() {
        val ledger = FakeLedger(listOf(card))
        fatura(ledger, "dec", decDue, line("Estorno Loja 3/10", 10_000))
        val row = ledger.rows.values.single()
        assertEquals(TransactionType.Income, row.type)
        assertNull(row.installmentNumber)
    }

    @Test fun t2_theBatchCapCountsFutureParcelasAndParents() {
        val rows = plan(StatementKind.Fatura, "dec", emptyList(), line("Loja 1/12", -1_000), line("Mercado 2/6", -2_000)).resolve(ImportOverrides()).rows
        val written = FaturaApplyPlanner.plan(rows, FaturaInfo("4321", decDue, null), listOf(card), emptyList(), emptyList(), emptyMap(), BusinessDayRule.Exact)
        assertEquals((1 + 12) + (1 + 5), written.rowsWritten)
    }

    // ---- 3. Match next month ----------------------------------------------------------------------

    @Test fun t3_nextMonthsFaturaMatchesChildFour() {
        val ledger = FakeLedger(listOf(card))
        fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        val before = ledger.rows.size
        val (_, jan) = fatura(ledger, "jan", janDue, line("Loja 4/10", -10_050))
        assertEquals(1, jan.matched)
        assertEquals(0, jan.rowsWritten)
        assertEquals(before, ledger.rows.size)
        assertEquals(1, ledger.rows.values.count { it.hasInstallments })
        assertEquals(10_050L, ledger.rows.values.single { it.installmentNumber == 4 }.amount)
    }

    /** The done message, the history and the "already imported" warning show the file's rows added. */
    @Test fun t3_theShownCountIsTheFileRowsAddedNotTheDatabaseRows() {
        val ledger = FakeLedger(listOf(card))
        val (_, dec) = fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000), line("Padaria", -1_234))
        assertEquals(1 + 1 + 8, dec.rowsWritten)
        assertEquals(2, dec.rowsAdded)
        // January: 4/10 matches December's row, a new 1/3 series, and a one-off.
        val (_, jan) = fatura(ledger, "jan", janDue, line("Loja 4/10", -10_000), line("Outra Loja 1/3", -3_000), line("Mercado", -4_500))
        assertEquals(1, jan.matched)
        assertEquals(1 + 1 + 3, jan.rowsWritten)
        assertEquals("the matched row adds nothing; not min(3, 5) = 3", 2, jan.rowsAdded)
    }

    @Test fun t3_aBatchWithNoStoredCountFallsBack() {
        val old = ImportBatch(uuid = "u", createdAt = 0, sourceFilename = "old.pdf", fileHash = "h", fileByteCount = 0, columnMapping = "{}",
            rowsInFile = 35, rowsSelected = 35, rowsInserted = 37, rowsSkipped = 0, rowsFailed = 0, amountTotal = 0,
            dateMin = null, dateMax = null, status = ImportBatchStatus.Applied)
        assertEquals(35, old.rowsAddedFromFile)
        assertEquals(2, old.copy(rowsAdded = 2).rowsAddedFromFile)
        assertEquals("all matched: nothing added", 0, old.copy(rowsInserted = 0).rowsAddedFromFile)
    }

    @Test fun t3_anAmountFarOffIsNotAMatch() {
        val ledger = FakeLedger(listOf(card))
        fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        val (_, jan) = fatura(ledger, "jan", janDue, line("Loja 4/10", -20_000))
        assertEquals(0, jan.matched)
        assertEquals(2, ledger.rows.values.count { it.hasInstallments })
    }

    // ---- 4. Hand-made series ----------------------------------------------------------------------

    @Test fun t4_aHandMadeSeriesIsMatched() {
        val ledger = FakeLedger(listOf(card))
        ledger.addInstallmentsByHand(TransactionDraft("Loja", TransactionCategory.Miscellaneous, TransactionType.Expense, 100_000, LocalDate.of(2026, 10, 1), creditCardId = 7), 10)
        val child3 = ledger.rows.values.single { it.installmentNumber == 3 }
        assertEquals(LocalDate.of(2026, 12, 3), ledger.statements.getValue(child3.statementId!!).closingDate)
        val count = ledger.rows.size
        val (_, dec) = fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        assertEquals(1, dec.matched)
        assertEquals(count, ledger.rows.size)
        assertNull((dec.writes.single() as ImportWrite.Match).ownerBatch)
    }

    // ---- 5. Join ----------------------------------------------------------------------------------

    @Test fun t5_anOlderFaturaJoinsTheSeriesTheNewerOneMade() {
        val ledger = FakeLedger(listOf(card))
        val (decUuid, _) = fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        val (_, nov) = fatura(ledger, "nov", novDue, line("Loja 2/10", -10_000))
        assertEquals(1, nov.joined)
        val join = nov.writes.single() as ImportWrite.Join
        assertEquals(decUuid, join.ownerBatch)
        val parent = ledger.rows.values.single { it.hasInstallments }
        val child2 = ledger.rows.values.single { it.installmentNumber == 2 }
        assertEquals(parent.id, child2.parentTransactionId)
        assertEquals(LocalDate.of(2026, 11, 3), ledger.statements.getValue(child2.statementId!!).closingDate)
        assertEquals((2..10).toList(), ledger.rows.values.filter { it.parentTransactionId == parent.id }.mapNotNull { it.installmentNumber }.sorted())
    }

    // ---- 6. Undo ----------------------------------------------------------------------------------

    @Test fun t6_undoGoesNewestFirstAndPutsEverythingBack() {
        val ledger = FakeLedger(listOf(card))
        // A purchase typed by hand on December's statement before any import.
        ledger.addByHand(Transaction(title = "Cafe Teste", category = TransactionCategory.Meals, type = TransactionType.Expense, amount = 1_500,
            date = LocalDate.of(2026, 11, 25), budgetMonth = YearMonth.of(2026, 11), creditCardId = 7))
        val totalsBefore = ledger.totals()
        val rowsBefore = ledger.rows.toMap()

        val (dec, _) = fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        val (jan, _) = fatura(ledger, "jan", janDue, line("Loja 4/10", -10_050))
        val afterJan = ledger.rows.toMap()

        val blocked = ledger.rollback(dec)
        assertEquals(jan, blocked.blockedBy)
        assertEquals(afterJan, ledger.rows)
        assertEquals("applied", ledger.batches[dec])

        val undoJan = ledger.rollback(jan)
        assertEquals(1, undoJan.restored)
        assertEquals(10_000L, ledger.rows.values.single { it.installmentNumber == 4 }.amount)

        val undoDec = ledger.rollback(dec)
        assertNull(undoDec.blockedBy)
        assertEquals(9, undoDec.removed)
        assertEquals(0, undoDec.editedKept)
        assertEquals(rowsBefore, ledger.rows)
        assertEquals(totalsBefore, ledger.totals())
    }

    @Test fun t6_aJoinBlocksTheSeriesOwner() {
        val ledger = FakeLedger(listOf(card))
        val (dec, _) = fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        val (nov, _) = fatura(ledger, "nov", novDue, line("Loja 2/10", -10_000))
        assertEquals(nov, ledger.rollback(dec).blockedBy)
        assertEquals(1, ledger.rollback(nov).removed)
        assertEquals(9, ledger.rollback(dec).removed)
        assertTrue(ledger.rows.isEmpty())
        assertTrue(ledger.statements.isEmpty())
    }

    @Test fun t6_aMatchedRowEditedAfterTheMatchIsKept() {
        val ledger = FakeLedger(listOf(card))
        fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        val (jan, _) = fatura(ledger, "jan", janDue, line("Loja 4/10", -10_050))
        val child4 = ledger.rows.values.single { it.installmentNumber == 4 }
        ledger.rows[child4.id] = child4.copy(amount = 9_999)
        val report = ledger.rollback(jan)
        assertEquals(0, report.restored)
        assertEquals(1, report.editedKept)
        assertEquals(9_999L, ledger.rows.getValue(child4.id).amount)
    }

    @Test fun t6_theBeforeImageSurvivesItsJsonRoundTrip() {
        val before = MatchedBefore(10_000, decDue, YearMonth.of(2026, 12), 5, 7, LocalDate.of(2026, 12, 3), decDue)
        assertEquals(before, MatchedBefore.fromJson(before.toJson()))
        val bare = MatchedBefore(1, decDue, YearMonth.of(2026, 12), null, null)
        assertEquals(bare, MatchedBefore.fromJson(bare.toJson()))
    }

    // ---- 7. No card -------------------------------------------------------------------------------

    @Test fun t7_withoutACardParcelasFollowTheDueDateMonths() {
        val ledger = FakeLedger(listOf(card))
        val (_, dec) = fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000), last4 = "0000")
        assertNull(dec.card)
        val children = ledger.rows.values.filter { it.installmentNumber != null }.sortedBy { it.installmentNumber }
        assertEquals((0L..7L).map { decDue.plusMonths(it) }, children.map { it.date })
        assertEquals((0L..7L).map { YearMonth.of(2026, 12).plusMonths(it) }, children.map { it.budgetMonth })
        assertTrue(children.all { it.creditCardId == null && it.statementId == null })
        assertEquals(LocalDate.of(2026, 10, 10), ledger.rows.values.single { it.hasInstallments }.date)
        // And next month matches by date month.
        val (_, jan) = fatura(ledger, "jan", janDue, line("Loja 4/10", -10_000), last4 = "0000")
        assertEquals(1, jan.matched)
    }

    @Test fun t7_cardPickByLastFour() {
        val other = card.copy(id = 3, isDefault = false)
        val default = card.copy(id = 9, isDefault = true)
        assertEquals(9L, FaturaApplyPlanner.pickCard(listOf(card, other, default), "4321")?.id)
        assertEquals(3L, FaturaApplyPlanner.pickCard(listOf(card, other), "4321")?.id)
        assertNull(FaturaApplyPlanner.pickCard(listOf(card.copy(isDeleted = true)), "4321"))
        assertNull(FaturaApplyPlanner.pickCard(listOf(card), null))
        // Due on the 5th, closing on the 25th: the fatura closed the month before.
        assertEquals(YearMonth.of(2026, 11), FaturaApplyPlanner.closingMonth(card.copy(closingDay = 25, dueDay = 5), YearMonth.of(2026, 12)))
    }

    // ---- 8. Card bill payments ---------------------------------------------------------------------

    @Test fun t8_extratoBillPaymentIsShownButLeftOut() {
        val plan = plan(StatementKind.Extrato, "e", emptyList(), line("Pagamento de fatura", -50_000), line("Mercado Teste", -2_000))
        assertEquals(Disposition.StatementPayment, plan.rows[0].disposition)
        assertEquals(listOf("Mercado Teste"), plan.resolve(ImportOverrides()).rows.map { it.transaction.title })
        val forced = ImportOverrides().update(plan.rows[0].fingerprint) { it.copy(isIncluded = true) }
        assertEquals(2, plan.resolve(forced).rows.size)
    }

    @Test fun t8_faturaPaymentReceivedIsShownButLeftOut() {
        val plan = plan(StatementKind.Fatura, "f", emptyList(), line("Pagamento recebido", 80_000), line("Loja Teste", -2_000))
        assertEquals(Disposition.StatementPayment, plan.rows[0].disposition)
        assertEquals(1, plan.resolve(ImportOverrides()).rows.size)
        // A fatura charge saying "pagamento" is not money in, so it stays a purchase.
        assertEquals(Disposition.Insert, plan(StatementKind.Fatura, "g", emptyList(), line("Pagamento recebido", -1_000)).rows[0].disposition)
    }

    // ---- Guards for a partial series ---------------------------------------------------------------

    @Test fun aPartialSeriesKeepsOnlyItsOwnChildren() {
        val ledger = FakeLedger(listOf(card))
        fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000), line("Loja 3/10", -10_000))
        val rows = ledger.rows.values.toList()
        // The second purchase: without the guard its parcelas were swapped for the first one's (lower ids).
        val second = rows.filter { it.installmentNumber != null }.maxBy { it.id }
        val series = Installments.children(second, rows)
        assertEquals((3..10).toList(), series.map { it.installmentNumber })
        assertTrue(series.all { it.parentTransactionId == second.parentTransactionId })
    }

    @Test fun remindersCountEveryLiveParcelaOfTheMonth() {
        val ledger = FakeLedger(listOf(card))
        fatura(ledger, "dec", decDue, line("Loja 3/10", -10_000))
        ledger.addInstallmentsByHand(TransactionDraft("Mercado", TransactionCategory.Groceries, TransactionType.Expense, 6_000, LocalDate.of(2026, 11, 20), creditCardId = 7), 3)
        val planned = NotificationPlanner.plan(decDue, ledger.rows.values.toList(), emptyList(), emptyList(), 0, NotificationPreferences())
        val month = planned.filterIsInstance<PlannedNotification.SeriesMonth>().single { it.kind == SeriesKind.Installments }
        assertEquals("installment_month_2026-12", month.id)
        assertEquals(2, month.count)
        assertEquals(12_000L, month.total)
    }
}

/** The import writes, in memory, as `ImportRepository` makes them. */
private class FakeLedger(private val cards: List<CreditCard>) {
    val rows = linkedMapOf<Long, Transaction>()
    val statements = linkedMapOf<Long, CreditCardStatement>()
    val batches = linkedMapOf<String, String>()
    private val members = mutableListOf<Triple<String, Long, String>>()
    private val matched = mutableListOf<MatchedRow>()
    private var nextRow = 1L
    private var nextStatement = 1L
    private var nextBatch = 1

    fun totals() = statements.values.associate { it.closingDate to it.totalAmount }

    fun addByHand(t: Transaction) {
        val c = cards.first { it.id == t.creditCardId }
        val s = store(StatementBook.route(statements.values.toList(), c, t.date, BusinessDayRule.Exact))
        val id = nextRow++
        rows[id] = t.copy(id = id, statementId = s.id)
        settle()
    }

    /** `FinanceRepository.addInstallments`. */
    fun addInstallmentsByHand(draft: TransactionDraft, count: Int) {
        val (parent, children) = SeriesRules.installmentSeries(draft, count)
        val parentId = nextRow++
        rows[parentId] = parent.copy(id = parentId)
        val c = cards.first { it.id == draft.creditCardId }
        var previous: CreditCardStatement? = null
        for (child in children) {
            val wanted = previous?.let { StatementBook.next(statements.values.toList(), c, it, BusinessDayRule.Exact) }
                ?: StatementBook.route(statements.values.toList(), c, child.unadjusted, BusinessDayRule.Exact)
            val s = store(wanted)
            previous = s
            val id = nextRow++
            rows[id] = child.copy(id = id, parentTransactionId = parentId, date = s.dueDate, budgetMonth = YearMonth.from(s.dueDate), statementId = s.id)
        }
        settle()
    }

    private fun store(s: CreditCardStatement): CreditCardStatement {
        if (s.id != 0L) return s
        val id = nextStatement++
        return s.copy(id = id).also { statements[id] = it }
    }

    fun apply(importable: List<ImportableRow>, info: FaturaInfo?): Pair<String, ImportWritePlan> {
        val plan = if (info == null) ImportWritePlan.plain(importable) else FaturaApplyPlanner.plan(
            importable, info, cards, statements.values.toList(), rows.values.toList(),
            members.filter { batches[it.first] != "rolledBack" }.associate { it.second to it.first }, BusinessDayRule.Exact,
        )
        val uuid = "B${nextBatch++}"
        batches[uuid] = "applied"
        val statementIds = plan.newStatements.associate { it.id to store(it.copy(id = 0)).id }
        val rowIds = HashMap<Long, Long>()
        fun resolve(t: Transaction) = t.copy(
            statementId = t.statementId?.let { if (it < 0) statementIds.getValue(it) else it },
            parentTransactionId = t.parentTransactionId?.let { if (it < 0) rowIds.getValue(it) else it },
        )
        for (write in plan.writes) {
            for (row in write.inserts) {
                val id = nextRow++
                val t = resolve(row.transaction).copy(id = id)
                rows[id] = t
                rowIds[row.tempId] = id
                members += Triple(uuid, id, ImportRollback.snapshot(t))
                if (write is ImportWrite.Join) matched += MatchedRow(uuid, id, MatchKind.Joined, null, ImportRollback.snapshot(t), write.ownerBatch, row.fingerprint, 0)
            }
            if (write is ImportWrite.Match) {
                val after = resolve(write.after)
                rows[after.id] = after
                val before = MatchedBefore.of(write.before, write.before.statementId?.let { statements[it] })
                matched += MatchedRow(uuid, after.id, MatchKind.Matched, before, ImportRollback.snapshot(after), write.ownerBatch, write.fingerprint, 0)
            }
        }
        settle()
        return uuid to plan
    }

    fun rollback(uuid: String): ImportRollbackReport {
        val live = batches.filterValues { it != "rolledBack" }.keys
        MatchedRollback.blockers(uuid, matched, live).firstOrNull()?.let { return ImportRollbackReport(blockedBy = it) }
        val mine = matched.filter { it.batchUuid == uuid }
        val restore = MatchedRollback.restore(mine, rows)
        for (row in restore.rows) {
            val before = mine.first { it.transactionId == row.id }.before!!
            var r = row
            if (r.statementId != null && r.statementId !in statements) {
                r = r.copy(statementId = store(CreditCardStatement(creditCardId = r.creditCardId!!, closingDate = before.statementClosing!!, dueDate = before.statementDue!!)).id)
            }
            rows[r.id] = r
        }
        val written = members.filter { it.first == uuid }.associate { it.second to it.third }
        val (planned, report) = ImportRollback.plan(written, rows.filterKeys { it in written })
        val doomed = MatchedRollback.keepParentsInUse(planned, rows.values.toList())
        doomed.forEach { rows.remove(it) }
        batches[uuid] = "rolledBack"
        settle()
        return report.copy(removed = doomed.size, editedKept = report.editedKept + restore.editedKept + planned.size - doomed.size, restored = restore.rows.size)
    }

    /** `FinanceRepository.settleCardRows`: totals up to date, empty statements gone. */
    private fun settle() {
        val all = rows.values.toList()
        for (s in statements.values.toList()) {
            if (StatementBook.members(s.id, all).isEmpty()) statements.remove(s.id)
            else statements[s.id] = s.copy(totalAmount = StatementBook.total(s.id, all))
        }
    }
}
