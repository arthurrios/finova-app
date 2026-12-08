package com.arthurrios.finova.domain.model

import com.arthurrios.finova.domain.tags.AllocationTag
import com.arthurrios.finova.domain.tags.AllocationTagBook
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Port of the iOS CustomCategoriesTests rules that live outside the database. */
class CustomCategoriesTest {

    private val pets = TransactionCategory.fromKey("custom_0d5d0b9e-pets")

    private fun publishWithPets(hidden: Boolean = false) {
        CategoryCatalog.publish(
            CategoryCatalog.defaults() + CategoryEntry(
                pets, uuid = "0d5d0b9e-pets", customName = "Pets", nameLanguage = "en",
                sortOrder = 99, isHidden = hidden,
            ),
        )
    }

    private val shownName: (CategoryEntry) -> String = { it.customName ?: it.category.key }

    @After
    fun tearDown() = CategoryCatalog.reset()

    @Test
    fun anUnknownKeyIsKeptNeverReplaced() {
        assertEquals("custom_0d5d0b9e-pets", pets.key)
        assertFalse(pets.isBuiltIn)
        assertEquals(TransactionCategory.Miscellaneous, TransactionCategory.fromKey(""))
        assertEquals(TransactionCategory.Market, TransactionCategory.fromKey("market"))
    }

    @Test
    fun lookupOnlyReturnsKnownKeys() {
        assertNull(TransactionCategory.lookup(pets.key))
        publishWithPets()
        assertEquals(pets, TransactionCategory.lookup(pets.key))
        assertNull(TransactionCategory.lookup("nonexistent-category"))
    }

    @Test
    fun pickersLeaveOutSystemAndHiddenCategoriesButKeepTheCurrentValue() {
        publishWithPets(hidden = true)
        val pickable = CategoryCatalog.pickable()
        assertFalse(TransactionCategory.CreditCard in pickable)
        assertFalse(TransactionCategory.Transfer in pickable)
        assertFalse(pets in pickable)
        assertTrue(pets in CategoryCatalog.pickable(including = pets))
        assertFalse(pets in TransactionCategory.entries)
    }

    @Test
    fun namesAreTrimmedAndLimited() {
        assertEquals("Pets", CategoryCatalog.validateName("  Pets ", shownName = shownName).getOrThrow())
        val empty = CategoryCatalog.validateName("   ", shownName = shownName).exceptionOrNull()
        assertEquals(CategoryNameError.Empty, (empty as CategoryCatalog.NameException).error)
        val long = CategoryCatalog.validateName("x".repeat(25), shownName = shownName).exceptionOrNull()
        assertEquals(CategoryNameError.TooLong, (long as CategoryCatalog.NameException).error)
    }

    @Test
    fun duplicatesIgnoreCaseAndAccentsAndNameTheHiddenTwin() {
        publishWithPets(hidden = true)
        val error = CategoryCatalog.validateName("PÉTS", shownName = shownName).exceptionOrNull()
        assertEquals(CategoryNameError.Duplicate(pets, isHidden = true), (error as CategoryCatalog.NameException).error)
        // Renaming a category to its own name is not a duplicate.
        assertTrue(CategoryCatalog.validateName("Pets", editing = pets, shownName = shownName).isSuccess)
    }

    @Test
    fun aTagLinkToACustomCategorySurvivesCleanUp() {
        val tag = AllocationTag(id = "t1", name = "Home", colorIndex = 0, sortOrder = 0)
        val book = AllocationTagBook(listOf(tag), mapOf(pets.key to "t1", "market" to "t1", "bogus" to "t1"))
        val clean = book.sanitized().categoryTagIds
        assertEquals("t1", clean[pets.key])
        assertEquals("t1", clean["market"])
        assertNull(clean["bogus"])
    }
}
