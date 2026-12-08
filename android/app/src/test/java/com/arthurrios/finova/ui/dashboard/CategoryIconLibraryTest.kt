package com.arthurrios.finova.ui.dashboard

import com.arthurrios.finova.R
import com.arthurrios.finova.domain.model.BuiltInCategory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The category icon library (2.0): the same 180 Lucide icons and 16 groups as iOS, generated from
 * tools/category-icons/icons.json. Rows store the iOS asset name, so the names must never change.
 */
class CategoryIconLibraryTest {
    private val originalAssets = listOf(
        "BankSlip", "Clothing", "Communication", "CreditCard", "Dollar", "Donations", "Education",
        "Entertainment", "Fitness", "Gifts", "Groceries", "Healthcare", "HomeMaintenance", "Insurance",
        "Investments", "Loans", "Market", "Meals", "PersonalCare", "Salary", "Savings", "Subscriptions",
        "Taxes", "Transportation", "Travel", "Utilities",
    ).map { "lucide_icon$it" }

    private val reservedAssets = listOf(
        "Pets", "Kids", "Car", "Home", "Coffee", "Games", "Music", "Books", "Phone", "Gym", "Beauty", "Bar",
        "Bike", "Plant", "Tools", "Baby", "GiftCard", "Parking", "Fuel", "Laundry", "Streaming", "Ticket",
        "Medicine", "Work",
    ).map { "lucide_icon$it" }

    private val assets = CategoryIconLibrary.icons.map { it.first }

    @Test
    fun hasTheSame180IconsIn16GroupsAsIos() {
        assertEquals(180, CategoryIconLibrary.icons.size)
        assertEquals(16, CategoryIconLibrary.groups.size)
        assertEquals(
            listOf(
                "food", "shopping", "home", "bills", "transport", "travel", "health", "fitness", "care",
                "pets", "kids", "education", "work", "money", "fun", "other",
            ),
            CategoryIconLibrary.groups.map { it.id },
        )
    }

    @Test
    fun noAssetOrDrawableIsListedTwice() {
        assertEquals(assets.size, assets.toSet().size)
        val drawables = CategoryIconLibrary.icons.map { it.second }
        assertEquals(drawables.size, drawables.toSet().size)
    }

    @Test
    fun everyAssetUsesTheIosNaming() {
        assets.forEach { assertTrue(it, it.matches(Regex("lucide_icon[A-Z][A-Za-z0-9]*"))) }
    }

    @Test
    fun originalIconsKeepTheirNamesAndDrawables() {
        originalAssets.forEach { assertTrue("$it was renamed or removed", it in assets) }
        assertEquals(R.drawable.ic_lucide_icon_credit_card, CategoryIconLibrary.drawable("lucide_iconCreditCard"))
        assertEquals(R.drawable.ic_lucide_icon_home_maintenance, CategoryIconLibrary.drawable("lucide_iconHomeMaintenance"))
    }

    @Test
    fun reservedNamesAreAllUsed() {
        reservedAssets.forEach { assertTrue("reserved name $it has no icon", it in assets) }
    }

    @Test
    fun everyIconHasSearchWords() {
        CategoryIconLibrary.groups.flatMap { it.icons }.forEach { icon ->
            assertTrue(icon.asset, icon.keywords.split(' ').size >= 2)
        }
    }

    @Test
    fun builtInDefaultIconsDoNotChange() {
        // The new names must not capture a built-in key: each default stays one of the original icons.
        BuiltInCategory.entries.forEach { builtIn ->
            assertTrue(builtIn.key, CategoryIconLibrary.defaultAsset(builtIn) in originalAssets)
        }
        assertEquals("lucide_iconDollar", CategoryIconLibrary.defaultAsset(BuiltInCategory.Miscellaneous))
        assertEquals("lucide_iconCreditCard", CategoryIconLibrary.defaultAsset(BuiltInCategory.CreditCard))
    }

    @Test
    fun unknownAssetHasNoDrawable() {
        assertNull(CategoryIconLibrary.drawable("lucide_iconFromAFutureVersion"))
        assertNull(CategoryIconLibrary.drawable(null))
        assertNotNull(CategoryIconLibrary.drawable("lucide_iconPets"))
    }
}
