package com.arthurrios.finova.ui.categories

import androidx.compose.runtime.saveable.SaverScope
import com.arthurrios.finova.domain.model.TransactionCategory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TransactionCategorySaverTest {
    // Only what a Bundle can hold may leave the saver; a String always can.
    private val scope = SaverScope { it is String }

    private fun roundTrip(category: TransactionCategory?): TransactionCategory? {
        val saved = with(TransactionCategorySaver) { scope.save(category) } ?: return null
        assertTrue(scope.canBeSaved(saved))
        return TransactionCategorySaver.restore(saved)
    }

    @Test
    fun builtInSurvivesAsItsKey() {
        val saved = with(TransactionCategorySaver) { scope.save(TransactionCategory.Salary) }
        assertEquals("salary", saved)
        assertEquals(TransactionCategory.Salary, roundTrip(TransactionCategory.Salary))
    }

    @Test
    fun customKeySurvivesEvenWhenTheCatalogDoesNotKnowIt() {
        val custom = TransactionCategory.fromKey("custom_1234-abcd")
        val restored = roundTrip(custom)
        assertEquals("custom_1234-abcd", restored?.key)
        assertEquals(custom, restored)
    }

    @Test
    fun noCategoryStaysNone() {
        assertNull(roundTrip(null))
    }
}
