package com.arthurrios.finova.ui.dashboard

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.ui.theme.Spacing

/** The list's header and about three rows, at the normal text size. */
private val LeastList = 212.dp

/** How tall the list may be: what the card leaves, or the whole page when that is less than [least]. */
internal fun listRoom(page: Int, card: Int, least: Int): Int = (page - card).let { if (it >= least) it else page }

/**
 * A month on Home: [top] (the card and the search bar) stays, and the [list] scrolls in what is left.
 * When fewer than about three rows are left (a small screen, large text), the whole page scrolls
 * instead: the card goes up first, then the rows, and the list can take the whole page.
 */
@Composable
internal fun MonthPageFrame(top: @Composable ColumnScope.() -> Unit, list: @Composable ColumnScope.() -> Unit) {
    val scroll = rememberScrollState()
    val cardFirst = remember(scroll) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset =
                if (available.y < 0) Offset(0f, -scroll.dispatchRawDelta(-available.y)) else Offset.Zero
        }
    }
    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .padding(start = Spacing.S4, end = Spacing.S4, top = Spacing.S4)
            .navigationBarsPadding()
            .padding(bottom = Spacing.S2),
    ) {
        val page = constraints.maxHeight
        val least = with(LocalDensity.current) { (LeastList * fontScale.coerceAtLeast(1f)).roundToPx() }
        Layout(
            contents = listOf({ Column(content = top) }, { Column(content = list) }),
            // With nothing to scroll, a pull goes to the refresh above, as before.
            modifier = Modifier.nestedScroll(cardFirst).verticalScroll(scroll, enabled = scroll.maxValue in 1 until Int.MAX_VALUE),
        ) { (tops, lists), constraints ->
            val width = constraints.maxWidth
            val card = tops.single().measure(Constraints(minWidth = width, maxWidth = width))
            val rows = lists.single().measure(Constraints(minWidth = width, maxWidth = width, maxHeight = listRoom(page, card.height, least)))
            layout(width, card.height + rows.height) {
                card.placeRelative(0, 0)
                rows.placeRelative(0, card.height)
            }
        }
    }
}
