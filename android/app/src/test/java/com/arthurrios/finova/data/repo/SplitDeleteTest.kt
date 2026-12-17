package com.arthurrios.finova.data.repo

import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import java.time.LocalDate
import java.time.YearMonth
import org.junit.Assert.assertEquals
import org.junit.Test

/** A deleted split income takes its parts (iOS `deleteBatch`), and nothing else goes. */
class SplitDeleteTest {
    private fun row(id: Long, transfer: String? = null, title: String = "Row") = Transaction(
        id = id, title = title, category = TransactionCategory.Market, type = TransactionType.Expense, amount = 100,
        date = LocalDate.of(2027, 7, 15), budgetMonth = YearMonth.of(2027, 7), walletTransferUuid = transfer,
    )

    @Test fun aSeriesDeleteTakesEveryDeletedMonthsPartsAndNothingElse() {
        // July and August incomes (1, 2) each sent a part to BTG; September (3) is not deleted.
        val rows = listOf(
            row(1), row(2), row(3),
            row(11, "t-jul", "To BTG Internacional"), row(12, "t-aug", "To BTG Internacional"),
            row(13, "t-sep", "To BTG Internacional"),
            row(20, "t-plain", "To Nomad"),            // a plain transfer the user made
            row(21, null, "To BTG Internacional"),     // a plain expense named like a part
        )
        val entries = listOf(
            SplitDelete.Part(1, "t-jul", false), SplitDelete.Part(2, "t-aug", false), SplitDelete.Part(3, "t-sep", false),
            SplitDelete.Part(null, "t-plain", false),
        )
        assertEquals(setOf(11L, 12L), SplitDelete.partLegIds(setOf(1, 2), entries, rows))
    }

    @Test fun theLogOnlyCheckFindsOnlyPartsOfAGoneIncome() {
        // Income 1 is live, income 2 is gone. Leg 13 lost its wallet side. 20 is a plain transfer.
        val rows = listOf(row(1), row(11, "t-live"), row(12, "t-dead"), row(13, "t-noside"), row(20, "t-plain"), row(21))
        val entries = listOf(
            SplitDelete.Part(1, "t-live", false), SplitDelete.Part(2, "t-dead", false),
            SplitDelete.Part(1, "t-noside", true), SplitDelete.Part(null, "t-plain", false),
        )
        assertEquals(setOf(12L, 13L), SplitDelete.orphanLegIds(entries, rows, rows.map { it.id }.toSet()))
    }

    @Test fun partsTheUserKeptOrThatAreAlreadyGoneStay() {
        val rows = listOf(row(1), row(11, "t-kept"), row(12, "t-gone"))
        // "Delete the income only" unlinked t-kept first; t-gone's wallet side is already deleted.
        val entries = listOf(SplitDelete.Part(null, "t-kept", false), SplitDelete.Part(1, "t-gone", true))
        assertEquals(emptySet<Long>(), SplitDelete.partLegIds(setOf(1), entries, rows))
    }
}
