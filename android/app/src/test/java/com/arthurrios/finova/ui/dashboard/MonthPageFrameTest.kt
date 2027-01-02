package com.arthurrios.finova.ui.dashboard

import org.junit.Assert.assertEquals
import org.junit.Test

class MonthPageFrameTest {
    @Test fun `a normal screen keeps the card in place and gives the list the rest`() =
        assertEquals(260, listRoom(page = 600, card = 340, least = 212))

    @Test fun `a small screen gives the list the whole page, so its rows can be reached`() {
        assertEquals(380, listRoom(page = 380, card = 340, least = 212))
        // The card alone is taller than the page.
        assertEquals(300, listRoom(page = 300, card = 340, least = 212))
    }

    @Test fun `large text needs more room for the same rows`() =
        assertEquals(600, listRoom(page = 600, card = 340, least = 424))
}
