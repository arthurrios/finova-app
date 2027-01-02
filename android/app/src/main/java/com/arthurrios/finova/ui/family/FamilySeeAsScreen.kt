package com.arthurrios.finova.ui.family

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.HourglassEmpty
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.groups.FamilyCard
import com.arthurrios.finova.domain.groups.FamilyMemberView
import com.arthurrios.finova.domain.groups.FamilyPerson
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.ui.budget.AllocationRowView
import com.arthurrios.finova.ui.budget.BudgetCard
import com.arthurrios.finova.ui.budget.FamilyRowView
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.MonthCard
import com.arthurrios.finova.ui.dashboard.MonthPageUi
import com.arthurrios.finova.ui.dashboard.TransactionRow
import com.arthurrios.finova.ui.dashboard.toRowUi
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.time.YearMonth
import java.time.format.DateTimeFormatter

/** One month of the group as [person] gets it, with the choices on the access screen (saved or not). */
fun GroupFamilyStore.page(person: FamilyPerson, month: YearMonth, rows: List<Transaction> = this.rows): MonthPageUi {
    val ledger = ledger(month)
    val view = FamilyMemberView.make(person, ledger)
    val seen = view.entries.map { it.id }.toSet()
    val now = YearMonth.now()
    return MonthPageUi(
        month = month, isCurrentMonth = month == now, isPastMonth = month < now, usedValue = 0, budgetLimit = null, finalBalance = null, currentBalance = null,
        transactions = rows.filter { it.uuid in seen }.sortedWith(compareByDescending<Transaction> { it.date }.thenByDescending { it.id }).map { it.toRowUi() },
    ).limited(view, FamilyCard.make(person, view, ledger.allocations), ledger.allocations.takeIf { person.seesEverything })
}

/** "See the group as Ana": the same cards and lists as on their phone. It only looks. */
@Composable
fun FamilySeeAsScreen(store: GroupFamilyStore, personId: String, onBack: () -> Unit) {
    val person = store.person(personId) ?: return
    var offset by rememberSaveable { mutableIntStateOf(0) }
    var showsAllocations by rememberSaveable { mutableStateOf(false) }
    var hidden by rememberSaveable { mutableStateOf(false) }
    val month = YearMonth.now().plusMonths(offset.toLong())
    val page = remember(store, person, month) { store.page(person, month) }
    val order = com.arthurrios.finova.ui.dashboard.rememberListOrder()
    val today = com.arthurrios.finova.ui.dashboard.rememberToday()
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = stringResource(R.string.family_see_as_title, person.firstName), subtitle = store.groupName, onBack = onBack)
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).navigationBarsPadding().padding(Spacing.S4),
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
        ) {
            FamilyNote(stringResource(R.string.family_see_as_note), Icons.Outlined.Visibility)
            if (person.access == null && !person.isOwner) {
                FamilyNote(stringResource(R.string.family_dash_waiting, store.owner?.firstName.orEmpty()), Icons.Outlined.HourglassEmpty, warning = true)
                return@Column
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { offset-- }, enabled = offset > -2) { Icon(Icons.AutoMirrored.Outlined.KeyboardArrowLeft, contentDescription = stringResource(R.string.month_previous)) }
                Text(
                    month.format(DateTimeFormatter.ofPattern("LLLL yyyy")).replaceFirstChar { it.titlecase() }, style = FinovaType.TextSMBold, color = FinovaColors.Gray700,
                    textAlign = TextAlign.Center, modifier = Modifier.weight(1f),
                )
                IconButton(onClick = { offset++ }, enabled = offset < 2) { Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, contentDescription = stringResource(R.string.month_next)) }
            }
            val family = page.family ?: return@Column
            if (showsAllocations && !family.isEmpty) {
                BudgetCard(page, store.currency, hidden, onFlipBack = { showsAllocations = false }, onSettings = {}, onDefineBudget = {}, onOpenCategory = {}, onHistory = null)
                FamilyCardOf(
                    page.allocations.map { allocation -> @Composable { AllocationRowView(allocation, store.currency, hidden) {} } } +
                        family.rows.map { row -> @Composable { FamilyRowView(row) {} } },
                )
            } else {
                MonthCard(
                    page, store.currency, hidden, balanceForDay = family::balance, onToggleValues = { hidden = !hidden }, onAdjustBalance = {},
                    onBudgetView = { if (!family.isEmpty) showsAllocations = true }, onSettings = {}, onDefineBudget = {}, canAdjustBalance = false,
                )
                val rows = com.arthurrios.finova.ui.dashboard.monthRows(page.transactions, order, today)
                if (rows.isNotEmpty()) FamilyCardOf(gapOver = com.arthurrios.finova.ui.dashboard.pastStart(rows, order, today), rows = rows.map { row -> @Composable { TransactionRow(row, store.currency, hidden, onClick = {}, onDelete = {}, showsFullDate = false) } })
            }
        }
    }
}
