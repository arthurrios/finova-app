package com.arthurrios.finova.ui.dashboard

import androidx.compose.material.icons.automirrored.outlined.CallSplit
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedIconButton
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.layout.layoutId
import com.arthurrios.finova.ui.filter.HomeSearch
import com.arthurrios.finova.ui.filter.RowPart
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.layout
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.format.Money
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.ui.format.HiddenValue
import com.arthurrios.finova.ui.fx.FxBadge
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.groups.GroupAvatar
import com.arthurrios.finova.ui.groups.GroupFace
import com.arthurrios.finova.ui.groups.LocalGroupFaces
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.format.DateTimeFormatter

private val TopCorners = RoundedCornerShape(topStart = CornerRadius.ExtraLarge, topEnd = CornerRadius.ExtraLarge)
private val BottomCorners = RoundedCornerShape(bottomStart = CornerRadius.ExtraLarge, bottomEnd = CornerRadius.ExtraLarge)

/** The search field and the round filter button under the month card. */
@Composable
fun TransactionSearchBar(
    query: String,
    onQueryChange: (String) -> Unit,
    onFilter: () -> Unit,
    filterActive: Boolean = false,
) {
    Row(Modifier.coachMarkTarget(CoachMarkTarget.DashboardSearch), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            FinovaTextField(
                value = query,
                onValueChange = onQueryChange,
                placeholder = stringResource(R.string.transactions_search_placeholder),
                imeAction = ImeAction.Search,
                leadingIcon = R.drawable.ic_search,
                containerColor = FinovaColors.Gray100,
                clearable = true,
            )
        }
        Spacer(Modifier.width(Spacing.S2))
        OutlinedIconButton(
            onClick = onFilter,
            // Magenta and filled while a filter is on, like updateFilterButtonAppearance on iOS.
            border = if (filterActive) null else BorderStroke(1.dp, FinovaColors.Gray300),
            colors = androidx.compose.material3.IconButtonDefaults.outlinedIconButtonColors(
                containerColor = if (filterActive) FinovaColors.AccentFill else FinovaColors.Gray100,
                contentColor = if (filterActive) FinovaColors.TextOnColor else FinovaColors.Gray600,
            ),
            modifier = Modifier.size(Spacing.InputHeight),
        ) {
            Icon(painterResource(R.drawable.ic_filter), contentDescription = stringResource(R.string.transactions_filter))
        }
    }
}

/** "TRANSACTIONS" with the count pill: the rounded top of the list card. */
@Composable
fun TransactionListHeader(count: Int, order: ListOrder? = null) =
    CardHeader(stringResource(R.string.transactions_header_title), count, trailingEnd = Spacing.S1) { order?.let { ListOrderButton(it) } }

/**
 * Port of CardHeader.swift: the rounded top of a card, an uppercase title and an optional count
 * pill. The card body below it has the rounded bottom.
 */
@Composable
fun CardHeader(
    title: String, count: Int? = null,
    /** Room after [trailing]: less for a button that has its own. */
    trailingEnd: androidx.compose.ui.unit.Dp = Spacing.S4,
    trailing: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 44.dp)
            .clip(TopCorners)
            .background(FinovaColors.Gray100)
            .border(1.dp, FinovaColors.Gray300, TopCorners)
            .padding(start = Spacing.S5, end = if (trailing != null) trailingEnd else Spacing.S4),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        // With trailing actions the count sits beside the title, as in the iOS allocations header.
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
            Text(
                text = title.uppercase(),
                style = FinovaType.Title2XS,
                color = FinovaColors.Gray500,
            )
            if (count != null && trailing != null) CountPill(count)
        }
        if (trailing != null) {
            Row(
                Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Spacing.S3, Alignment.End),
            ) { trailing() }
        } else if (count != null) {
            CountPill(count)
        }
    }
}

@Composable
private fun CountPill(count: Int) {
    Box(
        modifier = Modifier
            .heightIn(min = 18.dp)
            .clip(CircleShape)
            .background(FinovaColors.Gray300)
            .padding(horizontal = Spacing.S2),
        contentAlignment = Alignment.Center,
    ) {
        Text(count.toString(), style = FinovaType.TitleXS, color = FinovaColors.Gray600)
    }
}

/** The rounded bottom half of a card, under a [CardHeader]. */
@Composable
fun CardBody(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(BottomCorners)
            .background(FinovaColors.Gray100)
            .border(1.dp, FinovaColors.Gray300, BottomCorners)
            .padding(Spacing.S4),
        verticalArrangement = Arrangement.spacedBy(Spacing.S3),
    ) { content() }
}

/** The rounded box the rows scroll inside: the bottom half of the list card. */
@Composable
fun TransactionListBox(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(
        modifier = modifier
            .fillMaxWidth()
            .clip(BottomCorners)
            .background(FinovaColors.Gray100)
            .border(1.dp, FinovaColors.Gray300, BottomCorners),
    ) { content() }
}

/** Shown in place of the rows when the month has none. */
@Composable
fun TransactionEmptyState(message: String = stringResource(R.string.transactions_empty_state_description)) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 68.dp)
            .clip(BottomCorners)
            .background(FinovaColors.Gray100)
            .border(1.dp, FinovaColors.Gray300, BottomCorners)
            .padding(horizontal = Spacing.S5),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            painterResource(R.drawable.ic_icon_bank_slip),
            contentDescription = null,
            tint = FinovaColors.Gray400,
            modifier = Modifier.size(Spacing.S8),
        )
        Spacer(Modifier.width(Spacing.S5))
        Text(
            message,
            style = FinovaType.TextXS,
            color = FinovaColors.Gray500,
        )
    }
}

/**
 * The rows under the list's header: a month's, or a search's in its two parts. Like iOS, the box is as
 * tall as its rows, up to the rest of the page. It does not stretch to the bottom under a short list.
 */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun androidx.compose.foundation.layout.ColumnScope.TransactionListBody(
    parts: List<RowPart>,
    search: HomeSearch,
    /** False while a search's rows are still being read. */
    isReady: Boolean,
    modifier: Modifier = Modifier,
    /** The place in the first part after which an ad goes. */
    adAfterRow: Int? = null,
    /** A month's order: another one starts at the top. */
    order: ListOrder? = null,
    /** The day [order] counts from. */
    today: java.time.LocalDate? = null,
    row: @Composable (TransactionRowUi) -> Unit,
) {
    if (parts.all { it.rows.isEmpty() }) {
        if (isReady) Box(modifier) {
            TransactionEmptyState(stringResource(if (search.isOn) R.string.search_nothing_found else R.string.transactions_empty_state_description))
        }
        return
    }
    // A search and the month have each their own place.
    androidx.compose.runtime.key(search.isOn, order) {
        val listState = androidx.compose.foundation.lazy.rememberLazyListState()
        // Each letter makes a new list, and it starts at its top. Coming back to the same search does not.
        var textAtTop by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableStateOf(search.text) }
        androidx.compose.runtime.LaunchedEffect(search.text) {
            if (textAtTop != search.text) {
                textAtTop = search.text
                listState.scrollToItem(0)
            }
        }
        TransactionListBox(modifier = Modifier.weight(1f, fill = false).then(modifier)) {
            androidx.compose.foundation.lazy.LazyColumn(
                state = listState,
                contentPadding = addButtonClearance(listState),
                modifier = Modifier.fillMaxWidth(),
            ) {
                val past = if (order == null || today == null || search.isOn) null else pastStart(parts.first().rows, order, today)
                parts.forEachIndexed { place, part ->
                    part.heading?.let { heading -> stickyHeader(key = "heading-$heading") { PartHeading(stringResource(heading)) } }
                    itemsIndexed(part.rows, key = { _, it -> it.id }) { index, it ->
                        if (index > 0 || part.heading != null) HorizontalDivider(color = FinovaColors.Gray300)
                        if (place == 0 && index == past) PastGap()
                        row(it)
                        // Ads (1.7.0): one native ad under the third row, part of that row's item so
                        // the row keys and the swipe-to-delete stay as they were.
                        if (place == 0 && index == adAfterRow) {
                            com.arthurrios.finova.ads.NativeAdSlot(com.arthurrios.finova.ads.AdPlacement.DASHBOARD, dividerAbove = true)
                        }
                    }
                }
            }
        }
    }
}

/** "Coming up" or "Until today" over its rows. */
@Composable
private fun PartHeading(text: String) {
    Text(
        text, style = FinovaType.TitleXS, color = FinovaColors.Gray600,
        modifier = Modifier.fillMaxWidth().background(FinovaColors.Gray100)
            .padding(horizontal = Spacing.S5, vertical = Spacing.S2)
            .semantics { heading() },
    )
}

/**
 * One transaction. Port of TransactionCell.swift. Swiping left deletes, as on iOS; the trash icon
 * does the same.
 */
@Composable
fun TransactionRow(
    row: TransactionRowUi,
    currencyCode: String,
    valuesHidden: Boolean,
    onClick: () -> Unit,
    onDelete: () -> Unit,
    /**
     * The dashboard shows the month and year above the list, so its rows show only the day. Other
     * lists keep the full date, because a statement or an allocation can cross months.
     */
    showsFullDate: Boolean = true,
    /** A search lists every month: a statement says the day it is due before its count. */
    showsStatementDue: Boolean = false,
) {
    // Half the row, not Material's 56dp default, and the row never stays dismissed: a swipe only
    // asks the dashboard to confirm, then springs back, as the iOS delete action does.
    val currentOnDelete by rememberUpdatedState(onDelete)
    @Suppress("DEPRECATION")
    val dismissState = rememberSwipeToDismissBoxState(
        confirmValueChange = { value ->
            if (value == SwipeToDismissBoxValue.EndToStart) currentOnDelete()
            false
        },
        positionalThreshold = { width -> width * 0.5f },
    )
    val canDelete = row.statementTransactionCount == null
    Column {
        SwipeToDismissBox(
            state = dismissState,
            enableDismissFromStartToEnd = false,
            enableDismissFromEndToStart = canDelete,
            backgroundContent = { DeleteBackground() },
        ) {
            RowContent(row, currencyCode, valuesHidden, canDelete, showsFullDate, showsStatementDue, onClick, onDelete)
        }
    }
}

@Composable
private fun RowContent(
    row: TransactionRowUi,
    currencyCode: String,
    valuesHidden: Boolean,
    canDelete: Boolean,
    showsFullDate: Boolean,
    showsStatementDue: Boolean,
    onClick: () -> Unit,
    onDelete: () -> Unit,
) {
    val isStatement = row.statementTransactionCount != null
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(FinovaColors.Gray100)
            .clickable(onClick = onClick)
            .alpha(if (row.isSettledEarly) 0.45f else 1f)
            .padding(start = Spacing.S5, end = Spacing.S3, top = Spacing.S4, bottom = Spacing.S4),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(Spacing.S8)
                .clip(RoundedCornerShape(CornerRadius.Medium))
                .background(FinovaColors.Gray200)
                .border(1.dp, FinovaColors.Gray300, RoundedCornerShape(CornerRadius.Medium)),
            contentAlignment = Alignment.Center,
        ) {
            // The category's own colour, as the picker shows it; a whole statement stays magenta.
            val tint = if (isStatement) FinovaColors.IconAccent else row.category.tint
            Icon(painterResource(row.icon), contentDescription = null, tint = tint, modifier = Modifier.size(Spacing.S5))
        }
        Spacer(Modifier.width(Spacing.S4))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.S1)) {
            Text(
                if (isStatement) stringResource(R.string.credit_card_statement_title, row.title) else row.title,
                style = if (isStatement) FinovaType.TextSM else FinovaType.TextSMBold,
                color = FinovaColors.Gray700,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            // Family groups: the photo of who added it, before the date. No name (Arthur, 2026-12-31):
            // TalkBack says it. A statement is many people's purchases, so it has no one.
            val face = LocalGroupFaces.current.listFace(row.addedByUid).takeUnless { isStatement }
            SecondLine {
                if (face != null) {
                    MemberPhoto(face)
                    Spacer(Modifier.width(Spacing.S1))
                }
                val count = row.statementTransactionCount?.let {
                    stringResource(if (it == 1) R.string.credit_card_statement_subtitle_singular else R.string.credit_card_statement_subtitle, it)
                }
                val day = when {
                    isStatement && showsStatementDue -> stringResource(R.string.search_statement_due, row.date.format(DateFormatter))
                    showsFullDate -> row.date.format(DateFormatter).takeUnless { isStatement }
                    else -> row.date.format(DayFormatter)
                }
                // A number alone says little to who only hears it.
                val spokenDay = if (showsFullDate) day else com.arthurrios.finova.ui.format.LocaleDates.shortDay(row.date)
                if (day != null) Text(
                    day, style = FinovaType.TextXS, color = FinovaColors.Gray500, maxLines = 1,
                    modifier = Modifier.semantics { contentDescription = spokenDay.orEmpty() },
                )
                val dot = if (day != null) " · " else ""
                row.account?.let { account ->
                    Text(
                        "$dot$account", style = FinovaType.TextXS, color = FinovaColors.Gray500, maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        // A statement's own words are long: there they give way, not the account's name.
                        modifier = if (isStatement) Modifier.widthIn(max = 120.dp) else Modifier.layoutId(LinePart(gives = true)),
                    )
                }
                if (count != null) {
                    val before = if (row.account != null) " · " else dot
                    // "Tap to view" is the first to go.
                    listOf(count, count.substringBeforeLast(" · ")).forEach {
                        Text(
                            "$before$it", style = FinovaType.TextXS, color = FinovaColors.Gray500, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.layoutId(LinePart(gives = true, isOneOf = true)),
                        )
                    }
                }
                row.foreign?.let { fx ->
                    // `· US$ 5,000.00`: the first thing to cut on a narrow row. Hidden values hide
                    // it too; the badge is a percent, so it stays.
                    val shown = if (valuesHidden) "${FxFormat.symbol(fx.currency)} $HiddenValue" else FxFormat.amount(fx.amount, fx.currency)
                    Text(
                        " · $shown",
                        style = FinovaType.TextXS,
                        color = FinovaColors.Gray500,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.layoutId(LinePart(gives = true)).then(if (face != null) WholeOrNothing else Modifier),
                    )
                }
                if (row.isSplit) {
                    // Same place and look as iOS (TransactionCell.splitIndicator: 14pt, gray500).
                    Spacer(Modifier.width(Spacing.S1))
                    Icon(
                        androidx.compose.material.icons.Icons.AutoMirrored.Outlined.CallSplit,
                        contentDescription = stringResource(R.string.wallet_split_row_mark),
                        tint = FinovaColors.Gray500,
                        modifier = Modifier.size(14.dp),
                    )
                }
                if (row.isCreditCard && !isStatement) {
                    Spacer(Modifier.width(Spacing.S1))
                    Icon(
                        painterResource(R.drawable.ic_lucide_icon_credit_card),
                        contentDescription = null,
                        tint = FinovaColors.IconAccent,
                        modifier = Modifier.size(16.dp),
                    )
                }
            }
        }
        Spacer(Modifier.width(Spacing.S2))
        if (row.mode == TransactionModeUi.Recurring) {
            Icon(painterResource(R.drawable.ic_reload), contentDescription = null, tint = FinovaColors.Gray500, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(Spacing.S1))
        }
        Column(horizontalAlignment = Alignment.End) {
            Text(
                Money.annotated(row.amount, row.currencyCode ?: currencyCode, FinovaType.TextXS, valuesHidden),
                style = FinovaType.TitleMD,
                color = if (row.isMove) FinovaColors.Gray500 else FinovaColors.Gray700,
            )
            if (row.mode == TransactionModeUi.Installments && row.installmentNumber != null) {
                Text("(${row.installmentNumber}/${row.totalInstallments})", style = FinovaType.TextXS, color = FinovaColors.Gray500)
            } else if (row.mode == TransactionModeUi.Installments && row.totalInstallments != null) {
                // The whole purchase on its purchase day (MonthList): how many installments it has.
                Text("${row.totalInstallments}x", style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }
            row.foreign?.let { fx ->
                // `+8.0%` under the value, Stocks-style.
                val service = LocalContext.current.appContainer.fx
                val version by service.quotesVersion.collectAsState()
                val tenths = remember(fx, version) { fx.changeTenths(service.cachedLatestMicros(fx.currency)) }
                if (tenths != null) FxBadge(tenths, isIncome = row.isIncome, isLocked = fx.isLocked)
            }
        }
        Spacer(Modifier.width(Spacing.S1))
        if (row.isMove) Icon(
            androidx.compose.material.icons.Icons.Filled.SwapHoriz,
            contentDescription = null,
            tint = FinovaColors.Gray500,
            modifier = Modifier.size(14.dp),
        ) else Icon(
            painterResource(if (row.isIncome) R.drawable.ic_arrow_up else R.drawable.ic_arrow_down),
            contentDescription = null,
            tint = if (row.isIncome) FinovaColors.MainGreen else FinovaColors.MainRed,
            modifier = Modifier.size(14.dp),
        )
        if (canDelete) {
            IconButton(onClick = onDelete, modifier = Modifier.size(40.dp)) {
                Icon(
                    painterResource(R.drawable.ic_trash),
                    contentDescription = stringResource(R.string.delete_action_label),
                    tint = FinovaColors.IconAccent,
                    modifier = Modifier.size(Spacing.S4),
                )
            }
        } else {
            Spacer(Modifier.width(40.dp))
        }
    }
}

@Composable
internal fun DeleteBackground() {
    Row(
        modifier = Modifier.fillMaxSize().background(FinovaColors.AccentFill).padding(end = Spacing.S5),
        horizontalArrangement = Arrangement.End,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(R.drawable.ic_trash), contentDescription = null, tint = FinovaColors.TextOnColor, modifier = Modifier.size(Spacing.S4))
        Spacer(Modifier.width(Spacing.S2))
        Text(stringResource(R.string.delete_action_label), style = FinovaType.ButtonSM, color = FinovaColors.TextOnColor)
    }
}

/** iOS `DateFormatter.fullDateFormatter`: always dd/MM/yyyy, whatever the language. */
// Display only, in the user's own order (en_US 12/20/2026, pt_BR 20/12/2026).
private val DateFormatter: DateTimeFormatter get() = com.arthurrios.finova.ui.format.LocaleDates.numericDate()

/** iOS `DateFormatter.dayFormatter`: the day only ("26"), for the dashboard list. */
private val DayFormatter: DateTimeFormatter = DateTimeFormatter.ofPattern("dd")

/**
 * Room under the last row so it can scroll clear of the add button, as iOS adds it. Only a list
 * that already scrolls gets it: a short list keeps its box as tall as its rows. Adding the room
 * never makes a scrolling list stop scrolling, so this cannot flip back and forth.
 */
@Composable
fun addButtonClearance(state: androidx.compose.foundation.lazy.LazyListState): androidx.compose.foundation.layout.PaddingValues {
    val scrolls by androidx.compose.runtime.remember(state) {
        androidx.compose.runtime.derivedStateOf { state.canScrollForward || state.canScrollBackward }
    }
    return androidx.compose.foundation.layout.PaddingValues(bottom = if (scrolls) 72.dp else 0.dp)
}

@Composable
private fun MemberPhoto(face: GroupFace) {
    val spoken = stringResource(R.string.groups_history_addedBy, face.name ?: stringResource(R.string.groups_member_former))
    Box(Modifier.clearAndSetSemantics { contentDescription = spoken }) {
        GroupAvatar(face.initials, faded = face.isFormer, photo = face.photo, size = 18.dp)
    }
}

/** A part of a row's second line: one that [gives] is cut when there is no room, and one of several texts for the same thing: only one shows. */
private data class LinePart(val gives: Boolean = false, val isOneOf: Boolean = false)

private val LeastPart = 32.dp

/**
 * The second line of a row. Of a statement's texts it shows the first one with which everything fits,
 * else the last one; the parts that give way then share what is left.
 */
@Composable
private fun SecondLine(content: @Composable () -> Unit) = androidx.compose.ui.layout.Layout(content) { all, constraints ->
    val (texts, others) = all.partition { (it.layoutId as? LinePart)?.isOneOf == true }
    val room = constraints.maxWidth
    val height = constraints.maxHeight
    val rest = others.sumOf { it.maxIntrinsicWidth(height) }
    val text = texts.firstOrNull { rest + it.maxIntrinsicWidth(height) <= room } ?: texts.lastOrNull()
    val line = all.filter { it === text || it !in texts }
    val loose = constraints.copy(minWidth = 0, minHeight = 0)
    var left = room
    val placed = arrayOfNulls<androidx.compose.ui.layout.Placeable>(line.size)
    val giving = line.indices.filter { (line[it].layoutId as? LinePart)?.gives == true }
    line.indices.filter { it !in giving }.forEach { i ->
        placed[i] = line[i].measure(loose.copy(maxWidth = left)).also { left -= it.width }
    }
    // The shortest first, so that a long one gets all the room the others don't need.
    giving.sortedBy { line[it].maxIntrinsicWidth(height) }.forEachIndexed { n, i ->
        val share = left / (giving.size - n)
        // Cut to a letter or only dots, a part says nothing: it is left out.
        if (line[i].maxIntrinsicWidth(height) <= share || share >= LeastPart.roundToPx() || line[i] === text) {
            placed[i] = line[i].measure(loose.copy(maxWidth = share)).also { left -= it.width }
        }
    }
    val tallest = placed.maxOfOrNull { it?.height ?: 0 } ?: 0
    layout((room - left).coerceAtLeast(constraints.minWidth), tallest.coerceAtLeast(constraints.minHeight)) {
        var x = 0
        placed.forEach { p -> p?.placeRelative(x, (tallest - p.height) / 2); x += p?.width ?: 0 }
    }
}

/** A foreign amount cut to "·…" says nothing: without room for all of it, the row leaves it out. */
internal val WholeOrNothing = Modifier.layout { measurable, constraints ->
    if (measurable.maxIntrinsicWidth(constraints.maxHeight) > constraints.maxWidth) {
        layout(0, 0) {}
    } else {
        val placeable = measurable.measure(constraints)
        layout(placeable.width, placeable.height) { placeable.placeRelative(0, 0) }
    }
}
