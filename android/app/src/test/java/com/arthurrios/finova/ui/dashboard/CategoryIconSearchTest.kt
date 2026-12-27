package com.arthurrios.finova.ui.dashboard

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The icon picker's search (iOS `CategoryIconLibrary.search`). */
class CategoryIconSearchTest {
    private fun search(text: String) = CategoryIconLibrary.search(text) { if (it.id == "food") "Food & drink" else it.id }
    private fun assets(text: String) = search(text).flatMap { group -> group.icons.map { it.asset } }

    @Test fun emptyTextShowsEveryIcon() = assertEquals(CategoryIconLibrary.icons.size, assets("  ").size)

    @Test fun accentsAndCaseAreIgnored() {
        assertTrue("lucide_iconCoffee" in assets("CAFE"))
        assertTrue("lucide_iconBakery" in assets("pão"))
        assertTrue("lucide_iconBakery" in assets("pao"))
    }

    @Test fun aWordMatchesTheStartOfASearchWordAndEveryWordCounts() {
        assertTrue("lucide_iconMarket" in assets("super"))
        assertFalse("lucide_iconMarket" in assets("market pizza"))
        assertTrue(search("zzzz").isEmpty())
    }

    @Test fun aWholeWordOfTheGroupTitleShowsTheGroup() =
        assertEquals(CategoryIconLibrary.groups.first { it.id == "food" }.icons, search("drink").first { it.id == "food" }.icons)
}
