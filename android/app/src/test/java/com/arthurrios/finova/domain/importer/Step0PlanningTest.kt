package com.arthurrios.finova.domain.importer

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.LocalDate
import java.time.YearMonth

/** Step 0 (docs/pdf-import-plan.md §9): inference, planning and dedupe bugs. All data fake. */
class Step0PlanningTest {
    private lateinit var originalYear: () -> Int

    @Before fun pinYear() {
        originalYear = DateFieldParser.currentYear
        DateFieldParser.currentYear = { 2026 }
    }

    @After fun restoreYear() {
        DateFieldParser.currentYear = originalYear
    }

    private fun plan(text: String, existing: List<Transaction> = emptyList()): ImportPlan =
        CsvImportEngine.makePlan(CsvImportEngine.Input("extrato.csv", text.toByteArray(Charsets.UTF_8), emptySet(), existing))

    private fun ledger(id: Long, title: String, cents: Long, day: LocalDate) = Transaction(
        id = id, title = title, category = TransactionCategory.Miscellaneous,
        type = if (cents > 0) TransactionType.Income else TransactionType.Expense,
        amount = kotlin.math.abs(cents), date = day, budgetMonth = YearMonth.from(day),
    )

    // ---- B2 ----

    /** An unquoted `;` in a description makes a wider row: it is shown as failed, not dropped. */
    @Test fun b2_csvRowOfAnotherWidthIsAFailedRow() {
        val result = plan(
            """
            Data;Descrição;Valor
            01/07/2026;MERCADO FAKE;-10,00
            02/07/2026;PADARIA; FAKE;-20,00
            03/07/2026;LOJA FAKE;-30,00
            04/07/2026;FARMACIA FAKE;-40,00
            """.trimIndent(),
        )
        assertEquals(4, result.rows.size)
        val failed = result.failedRows.single()
        assertEquals(3, failed.id)
        assertEquals(Disposition.Failed(RowError.ShortRow(expected = 3, got = 4)), failed.disposition)
    }

    // ---- B9 ----

    /** Excel pads every line with `;`, so the preamble has the data's width. The header is still found. */
    @Test fun b9_paddedPreambleIsSkippedAndTheHeaderFound() {
        val result = plan(
            """
            Extrato de conta corrente;;;
            Cliente FULANO FAKE;;;
            ;;;
            Data;Descrição;Débito;Crédito
            01/07/2026;MERCADO FAKE;10,00;
            02/07/2026;PADARIA FAKE;20,00;
            03/07/2026;SALARIO FAKE;;500,00
            04/07/2026;LOJA FAKE;30,00;
            """.trimIndent(),
        )
        assertTrue(result.schema.hasHeaderRow)
        assertEquals(3, result.schema.preambleRows)
        assertTrue(result.failedRows.isEmpty())
        assertEquals(4, result.rows.size)
        assertEquals(ColumnRole.Debit, result.schema.roles[2])
        assertEquals(ColumnRole.Credit, result.schema.roles[3])
        assertEquals(listOf(-1_000L, -2_000L, 50_000L, -3_000L), result.rows.map { it.parsed?.signedCents })
    }

    // ---- B3 ----

    private fun pairRows(header: List<String>?) = listOfNotNull(header?.let { SourceRow(1, it) }) + listOf(
        SourceRow(2, listOf("01/07/2026", "MERCADO FAKE", "10,00", "")),
        SourceRow(3, listOf("02/07/2026", "PADARIA FAKE", "20,00", "")),
        SourceRow(4, listOf("03/07/2026", "SALARIO FAKE", "", "500,00")),
        SourceRow(5, listOf("04/07/2026", "LOJA FAKE", "30,00", "")),
        SourceRow(6, listOf("05/07/2026", "FARMACIA FAKE", "40,00", "")),
    )

    @Test fun b3_unlabeledPairDefaultsToDebitFirstAndWeak() {
        for (header in listOf(null, listOf("Date", "Memo", "Out", "In"))) {
            val result = SchemaInferencer.infer(pairRows(header))!!
            assertEquals(ColumnRole.Debit, result.schema.roles[2])
            assertEquals(ColumnRole.Credit, result.schema.roles[3])
            assertTrue(result.confidence.signConvention.score < 0.6)
        }
    }

    @Test fun b3_headersDecideThePair() {
        val named = SchemaInferencer.infer(pairRows(listOf("Date", "Memo", "Paid out", "Paid in")))!!
        assertEquals(ColumnRole.Debit, named.schema.roles[2])
        assertEquals(1.0, named.confidence.signConvention.score, 0.0)
        val reversed = SchemaInferencer.infer(pairRows(listOf("Date", "Memo", "Paid in", "Paid out")))!!
        assertEquals(ColumnRole.Credit, reversed.schema.roles[2])
        assertEquals(ColumnRole.Debit, reversed.schema.roles[3])
        assertEquals(1.0, reversed.confidence.signConvention.score, 0.0)
    }

    // ---- B4 ----

    /** Transaction rows fill only Valor; daily balance rows fill only Saldo. Not a debit/credit pair. */
    @Test fun b4_balanceColumnNeverJoinsAPair() {
        val result = plan(
            """
            Data;Histórico;Valor;Saldo
            01/07/2026;MERCADO FAKE;-10,00;
            01/07/2026;SALDO DO DIA;;990,00
            02/07/2026;PADARIA FAKE;-20,00;
            02/07/2026;SALDO DO DIA;;970,00
            03/07/2026;SALARIO FAKE;500,00;
            03/07/2026;SALDO DO DIA;;1.470,00
            """.trimIndent(),
        )
        assertEquals(ColumnRole.Amount, result.schema.roles[2])
        assertEquals(ColumnRole.Balance, result.schema.roles[3])
        assertTrue(result.failedRows.isEmpty())
        assertEquals(3, result.rows.count { it.disposition == Disposition.BalanceRow })
        assertEquals(listOf(-1_000L, -2_000L, 50_000L), result.rows.mapNotNull { it.parsed?.signedCents })
        // Balance lines are skipped, never failed, and never written even when every row is forced in.
        val forced = ImportOverrides(byFingerprint = result.rows.associate { it.fingerprint to RowOverride(isIncluded = true, type = TransactionType.Expense) })
        val resolved = result.resolve(forced)
        assertEquals(0, resolved.failedCount)
        assertEquals(3, resolved.skippedCount)
        assertEquals(3, resolved.rows.size)
    }

    // ---- B12 ----

    /** An MM/dd file with the date fused into the description: 07/05 is 5 July, not 7 May. */
    @Test fun b12_fusedDateUsesTheFilesFormat() {
        val result = plan(
            """
            Lançamento;Valor
            07/05/2026 MERCADO FAKE;-10,00
            07/15/2026 PADARIA FAKE;-20,00
            07/20/2026 LOJA FAKE;-30,00
            """.trimIndent(),
        )
        assertTrue(result.schema.dateColumnCarriesDescription)
        assertEquals("MM/dd/yyyy", result.schema.dateFormat.pattern)
        assertEquals(
            listOf(LocalDate.of(2026, 7, 5), LocalDate.of(2026, 7, 15), LocalDate.of(2026, 7, 20)),
            result.rows.map { it.parsed?.date },
        )
    }

    /** The user's choice on the mapping screen now applies to a fused column too. */
    @Test fun b12_fusedDateFollowsTheChosenFormat() {
        val text = "Lançamento;Valor\n03/04/2026 MERCADO FAKE;-10,00\n05/06/2026 PADARIA FAKE;-20,00\n"
        val input = CsvImportEngine.Input("extrato.csv", text.toByteArray(Charsets.UTF_8), emptySet(), emptyList())
        val first = CsvImportEngine.makePlan(input)
        val replanned = CsvImportEngine.replan(input, first.schema.copy(dateFormat = DateFormatSpec.MonthFirst), first)
        assertEquals(listOf(LocalDate.of(2026, 3, 4), LocalDate.of(2026, 5, 6)), replanned.rows.map { it.parsed?.date })
    }

    // ---- B20 ----

    @Test fun b20_bothDebitAndCreditFilledNeedsADecision() {
        val result = plan(
            """
            Data;Descrição;Débito;Crédito
            13/07/2026;MERCADO FAKE;10,00;
            14/07/2026;ESTORNO FAKE;20,00;50,00
            15/07/2026;SALARIO FAKE;;500,00
            16/07/2026;LOJA FAKE;30,00;
            17/07/2026;FARMACIA FAKE;40,00;
            18/07/2026;BANCA FAKE;5,00;
            19/07/2026;POSTO FAKE;60,00;
            20/07/2026;CINEMA FAKE;25,00;
            21/07/2026;PIX FAKE;;80,00
            22/07/2026;BAR FAKE;15,00;
            """.trimIndent(),
        )
        val row = result.rows.single { it.id == 3 }
        assertEquals(Disposition.NeedsDecision(RowDecision.DebitAndCreditBothSet), row.disposition)
        // Out until the user states the direction; then the net amount goes in that way.
        assertTrue(result.resolve(ImportOverrides()).rows.none { it.sourceLine == 3 })
        val decided = result.resolve(ImportOverrides().update(row.fingerprint) { it.copy(type = TransactionType.Income) })
        val written = decided.rows.single { it.sourceLine == 3 }.transaction
        assertEquals(TransactionType.Income, written.type)
        assertEquals(3_000L, written.amount)
    }

    // ---- B5 ----

    /** Planned with every aspect proven, so only dedupe decides. Columns: date, description, amount. */
    private fun planDirect(lines: List<String>, existing: List<Transaction> = emptyList()): ImportPlan {
        val schema = ResolvedSchema(
            roles = mapOf(0 to ColumnRole.Date, 1 to ColumnRole.Description, 2 to ColumnRole.Amount),
            hasHeaderRow = false, preambleRows = 0, dateFormat = DateFormatSpec.DayFirst,
            numberFormat = NumberFormatSpec.PtBR, signConvention = SignConvention.NegativeIsExpense,
        )
        val proof = SubConfidence.proof("test")
        val confidence = InferenceConfidence(proof, proof, proof, proof, proof, proof)
        val source = ImportSource("extrato.csv", 0, "hash", "utf-8", CsvDialect.Semicolon, false)
        val rows = lines.mapIndexed { i, line -> SourceRow(i + 1, line.split(';')) }
        return ImportPlanner(existing).plan(rows, schema, confidence, source)
    }

    private fun coffeeFile(count: Int) = List(count) { "15/07/2026;CAFE FAKE;-8,00" }

    private val twoCoffeesInLedger = listOf(
        ledger(1, "Cafe Fake", -800, LocalDate.of(2026, 7, 15)),
        ledger(2, "Cafe Fake", -800, LocalDate.of(2026, 7, 15)),
    )

    @Test fun b5_twinsAlreadyInTheLedgerAreNotImportedAgain() {
        val result = planDirect(coffeeFile(2), twoCoffeesInLedger)
        val coffeeRows = result.rows.filter { it.parsed?.title?.title == "Cafe Fake" }
        assertEquals(listOf(Disposition.DuplicateExact(1), Disposition.DuplicateExact(2)), coffeeRows.map { it.disposition })
    }

    @Test fun b5_onlyTwinsBeyondTheLedgerCountAreNew() {
        val result = planDirect(coffeeFile(3), twoCoffeesInLedger)
        val coffeeRows = result.rows.filter { it.parsed?.title?.title == "Cafe Fake" }
        assertEquals(1, coffeeRows.count { it.disposition.isIncludedByDefault })
        assertEquals(2, coffeeRows.count { it.disposition is Disposition.DuplicateExact })
    }

    @Test fun b5_twinsWithNoLedgerMatchAreBothKept() {
        val result = planDirect(coffeeFile(2))
        val coffeeRows = result.rows.filter { it.parsed?.title?.title == "Cafe Fake" }
        assertTrue(coffeeRows.all { it.disposition.isIncludedByDefault })
    }

    // ---- B6 ----

    /** Last month's 1/10 went in; this month's 2/10 has the same title, date and amount. */
    @Test fun b6_nextInstallmentIsNotAnExactDuplicate() {
        val first = planDirect(listOf("05/07/2026;MAGALU FAKE 1/10;-100,00"))
        val written = first.resolve(ImportOverrides()).rows.single().transaction
        assertEquals("Magalu Fake 1/10", written.title)
        val ledgerRow = written.copy(id = 7)

        val next = planDirect(listOf("05/07/2026;MAGALU FAKE 2/10;-100,00"), listOf(ledgerRow))
        assertTrue(next.rows.single().disposition !is Disposition.DuplicateExact)
        assertTrue(next.rows.single().disposition.isIncludedByDefault)
        // The same installment from a new export still is one.
        val again = planDirect(listOf("05/07/2026;MAGALU FAKE 1/10;-100,00"), listOf(ledgerRow))
        assertEquals(Disposition.DuplicateExact(7), again.rows.single().disposition)
    }

    /** A real card installment row carries its number in fields, not the title. */
    @Test fun b6_seriesFieldsAreTheLedgerHint() {
        val series = ledger(9, "Magalu Fake", -10_000, LocalDate.of(2026, 7, 5)).copy(installmentNumber = 3, totalInstallments = 10)
        assertEquals(Disposition.DuplicateExact(9), planDirect(listOf("05/07/2026;MAGALU FAKE 3/10;-100,00"), listOf(series)).rows.single().disposition)
        assertTrue(planDirect(listOf("05/07/2026;MAGALU FAKE 4/10;-100,00"), listOf(series)).rows.single().disposition !is Disposition.DuplicateExact)
    }

    // ---- B10 ----

    private val baseSchema = ResolvedSchema(
        roles = mapOf(0 to ColumnRole.Date, 1 to ColumnRole.Description, 2 to ColumnRole.Amount, 3 to ColumnRole.Ignored),
        hasHeaderRow = true, preambleRows = 0, dateFormat = DateFormatSpec.DayFirst,
        numberFormat = NumberFormatSpec.PtBR, signConvention = SignConvention.NegativeIsExpense,
    )

    @Test fun b10_onlySignOptionsTheColumnsSupportAreOffered() {
        assertEquals(listOf(SignConvention.NegativeIsExpense, SignConvention.PositiveIsExpense), baseSchema.supportedSignConventions)
        val flagged = baseSchema.withColumn(3, ColumnRole.DirectionFlag)
        assertEquals(SignConvention.IndicatorColumn, flagged.signConvention)
        assertTrue(SignConvention.IndicatorColumn in flagged.supportedSignConventions)
        val split = baseSchema.withColumn(2, ColumnRole.Debit).withColumn(3, ColumnRole.Credit)
        assertEquals(listOf(SignConvention.SeparateDebitCredit), split.supportedSignConventions)
        assertTrue(!baseSchema.copy(signConvention = SignConvention.SeparateDebitCredit).isConsistent)
    }

    @Test fun b10_amountAndDebitCreditClearEachOther() {
        val split = baseSchema.withColumn(2, ColumnRole.Debit).withColumn(3, ColumnRole.Credit)
        assertEquals(null, split.column(ColumnRole.Amount))
        assertEquals(SignConvention.SeparateDebitCredit, split.signConvention)
        val back = split.withColumn(3, ColumnRole.Amount)
        assertEquals(null, back.column(ColumnRole.Debit))
        assertEquals(null, back.column(ColumnRole.Credit))
        assertEquals(3, back.column(ColumnRole.Amount))
        assertEquals(SignConvention.NegativeIsExpense, back.signConvention)
        val cleared = baseSchema.withColumn(3, ColumnRole.DirectionFlag).withoutRole(ColumnRole.DirectionFlag)
        assertEquals(SignConvention.NegativeIsExpense, cleared.signConvention)
    }

    /** "DÉBITO" is a debit: the flag check folds accents. */
    @Test fun b10_accentedFlagReadsAsDebit() {
        val result = plan(
            """
            Data;Descrição;Valor;Tipo
            13/07/2026;MERCADO FAKE;10,00;DÉBITO
            14/07/2026;SALARIO FAKE;500,00;CRÉDITO
            15/07/2026;LOJA FAKE;30,00;Débito
            16/07/2026;PIX FAKE;80,00;crédito
            """.trimIndent(),
        )
        assertEquals(SignConvention.IndicatorColumn, result.schema.signConvention)
        assertEquals(listOf(-1_000L, 50_000L, -3_000L, 8_000L), result.rows.map { it.parsed?.signedCents })
    }

    // ---- B11 ----

    private val ambiguousAmounts = """
        Data;Descrição;Valor
        13/07/2026;MERCADO FAKE;-12.5
        14/07/2026;PADARIA FAKE;-23
        15/07/2026;LOJA FAKE;-1.500
    """.trimIndent()

    @Test fun b11_untouchedNumberFormatStaysUnproven() {
        val input = CsvImportEngine.Input("extrato.csv", ambiguousAmounts.toByteArray(Charsets.UTF_8), emptySet(), emptyList())
        val first = CsvImportEngine.makePlan(input)
        assertTrue(first.confidence.numberFormat.score < 0.9)

        val untouched = CsvImportEngine.replan(input, first.schema, first, confirmed = emptySet())
        assertTrue(untouched.confidence.numberFormat.score < 0.9)
        assertTrue(untouched.rows.all { RowWarning.AmbiguousNumberFormat in it.warnings })
        // The sign was not picked either, so the review still asks.
        assertTrue(untouched.undecidedRows.isNotEmpty())

        val picked = CsvImportEngine.replan(input, first.schema.copy(numberFormat = NumberFormatSpec.EnUS), first, confirmed = setOf(MappingAspect.NumberFormat, MappingAspect.Sign))
        assertEquals(1.0, picked.confidence.numberFormat.score, 0.0)
        assertTrue(picked.rows.none { RowWarning.AmbiguousNumberFormat in it.warnings })
        assertEquals(listOf(-1_250L, -2_300L, -150L), picked.rows.map { it.parsed?.signedCents })
        assertTrue(picked.undecidedRows.isEmpty())
    }

    @Test fun b11_previewShowsTheFirstThreeAmountsUnderEachFormat() {
        val rows = listOf(listOf("x", "y", "-12.5"), listOf("x", "y", "1.500"), listOf("x", "y", ""), listOf("x", "y", "23"), listOf("x", "y", "9"))
        val schema = ResolvedSchema(mapOf(0 to ColumnRole.Date, 2 to ColumnRole.Amount), false, 0, DateFormatSpec.DayFirst, NumberFormatSpec.PtBR, SignConvention.NegativeIsExpense)
        assertEquals(listOf(-12_500L, 150_000L, 2_300L), NumberFormatPreview.amounts(rows, schema, NumberFormatSpec.PtBR))
        assertEquals(listOf(-1_250L, 150L, 2_300L), NumberFormatPreview.amounts(rows, schema, NumberFormatSpec.EnUS))
    }
}
