package com.arthurrios.finova.ui.family

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.db.DataSpace
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.domain.groups.FamilyCardUse
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.FamilyPartView
import com.arthurrios.finova.domain.groups.FamilyShared
import com.arthurrios.finova.domain.groups.FamilyTogether
import com.arthurrios.finova.domain.groups.FamilyTransfer
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.groups.GroupAvatar
import com.arthurrios.finova.ui.groups.GroupFaces
import com.arthurrios.finova.ui.groups.GroupText
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import com.arthurrios.finova.ui.wallets.KeyValue
import com.arthurrios.finova.ui.wallets.WalletCaption
import com.arthurrios.finova.ui.wallets.WalletCard
import com.arthurrios.finova.ui.wallets.WalletGhostButton
import com.arthurrios.finova.ui.wallets.WalletListCard
import com.arthurrios.finova.ui.wallets.WalletRow
import com.arthurrios.finova.ui.wallets.WalletText
import java.time.LocalDate
import java.time.YearMonth
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

/*
 * What adults of the group share of their own money, for the owner only (port of iOS
 * `FamilyLinkedMoneyViewControllers.swift`), and a limited person's own purchases on a shared card.
 */

internal fun monthTitle(month: YearMonth): String =
    month.format(DateTimeFormatter.ofPattern("LLLL yyyy", Locale.getDefault())).replaceFirstChar { it.titlecase(Locale.getDefault()) }

private fun fullDate(date: LocalDate): String = date.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))

/** Everything the three screens read. Null while it loads, or when nobody shares with this login. */
private class Linked(
    val group: FamilyGroup, val people: List<Pair<GroupMember, FamilyShared>>, val faces: GroupFaces, val mayTake: Boolean,
    val moved: Map<String, List<Pair<FamilyTransfer, Boolean>>>, val groupBalance: Long,
)

@Composable
private fun rememberLinked(groupId: String?, onGone: () -> Unit = {}): Linked? {
    val container = LocalContext.current.appContainer
    val version by container.groups.changes.collectAsStateWithLifecycle()
    val linked by produceState<Linked?>(null, groupId, version) {
        val read = withContext(Dispatchers.IO) {
            val account = container.groups.account()
            if (groupId == null || account == null) return@withContext null
            val group = container.groups.local(account).load(groupId)?.takeIf { it.isOwner(account) } ?: return@withContext null
            val money = container.groups.money(account)
            val people = money.sharedWithMe(groupId).ifEmpty { return@withContext null }
            val finance = container.financeRepository(DataSpace(groupId, account))
            Linked(
                group, people, container.groups.faces(groupId), money.mayTake(groupId),
                people.associate { (person, _) -> person.uid to money.moved(person.uid, groupId).take(12).map { it to money.isWaiting(it.link) } },
                LedgerCalculator.balanceOn(finance.ledgerRows.first(), finance.balanceOffset.first(), LocalDate.now()),
            )
        }
        value = read
        // They stopped sharing, or left.
        if (read == null) onGone()
    }
    return linked
}

/** "Linked accounts" in the Wallets tab. Nothing when nobody shares, and for everyone but the owner. Never in the total above it. */
@Composable
fun FamilyLinkedCard(hidden: Boolean, onOpen: (groupId: String, uid: String) -> Unit, onTogether: (groupId: String) -> Unit) {
    val container = LocalContext.current.appContainer
    val linked = rememberLinked(container.spaceNow().groupId) ?: return
    Column(Modifier.coachMarkTarget(CoachMarkTarget.WalletsLinked), verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
        WalletListCard(stringResource(R.string.family_linked_title), linked.people.size) {
            linked.people.forEach { (person, shared) ->
                PersonRow(person, shared, linked.faces, hidden, stringResource(R.string.family_linked_not_in_total)) { onOpen(linked.group.id, person.uid) }
            }
            WalletRow(title = stringResource(R.string.family_linked_together), subtitle = null, amount = null, chevron = true, onClick = { onTogether(linked.group.id) })
        }
        Text(stringResource(R.string.family_linked_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}

@Composable
private fun PersonRow(person: GroupMember, shared: FamilyShared, faces: GroupFaces, hidden: Boolean, note: String? = null, onClick: (() -> Unit)? = null) {
    Column {
        HorizontalDivider(color = FinovaColors.Gray200)
        Row(
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
            modifier = Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier).padding(horizontal = Spacing.S4, vertical = Spacing.S3),
        ) {
            GroupAvatar(GroupText.initials(person.name), faded = false, photo = faces.photo(person.uid), size = Spacing.S10)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(person.name, style = FinovaType.TextSMBold, color = FinovaColors.Gray700, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val shares = stringResource(if (shared.level == FamilyShared.Level.EVERYTHING) R.string.family_linked_everything else R.string.family_linked_totals)
                Text(listOfNotNull(shares, note).joinToString(" · "), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }
            // Nothing from this month yet: no number, not a zero.
            shared.months?.get(FamilyPartView.monthKey(YearMonth.now()))?.let {
                Text(WalletText.money(it.balance, shared.currency ?: LocalContext.current.appContainer.settings.currencyCode, hidden), style = FinovaType.TextSMBold, color = FinovaColors.Gray700, maxLines = 1)
            }
            if (onClick != null) Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = FinovaColors.Gray400, modifier = Modifier.size(12.dp))
        }
    }
}

@Composable
private fun LinkedPage(title: String, subtitle: String, onBack: () -> Unit, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = title, subtitle = subtitle, onBack = onBack)
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).navigationBarsPadding().padding(Spacing.S4),
            verticalArrangement = Arrangement.spacedBy(Spacing.S4),
        ) { content() }
    }
}

/** One adult's own money, as far as they share it. */
@Composable
fun FamilyLinkedAccountScreen(groupId: String, uid: String, onBack: () -> Unit) {
    val container = LocalContext.current.appContainer
    val hidden = container.settings.hideValues
    val linked = rememberLinked(groupId, onGone = onBack)
    var sends by remember { mutableStateOf(false) }
    val found = linked?.people?.firstOrNull { it.first.uid == uid }
    if (linked != null && found == null) LaunchedEffect(Unit) { onBack() }
    val (person, shared) = found ?: return LinkedPage("", "", onBack) {}
    val group = linked.group
    val currency = shared.currency ?: group.currency
    fun money(amount: Long) = WalletText.money(amount, currency, hidden)
    LinkedPage(person.name, stringResource(R.string.family_linked_subtitle, monthTitle(YearMonth.now())), onBack) {
        val month = shared.months?.get(FamilyPartView.monthKey(YearMonth.now()))
        WalletCard {
            if (month == null) Text(stringResource(R.string.family_linked_old, person.name), style = FinovaType.TextSM, color = FinovaColors.Gray500)
            else {
                WalletCaption(stringResource(R.string.family_linked_balance))
                Text(money(month.balance), style = FinovaType.TitleLG, color = FinovaColors.Gray700)
                HorizontalDivider(color = FinovaColors.Gray300)
                KeyValue(stringResource(R.string.family_linked_income), money(month.income))
                KeyValue(stringResource(R.string.family_linked_expenses), money(month.expenses))
                KeyValue(stringResource(R.string.family_linked_left), money(month.income - month.expenses))
            }
        }
        val moved = linked.moved[uid].orEmpty()
        if (moved.isNotEmpty()) WalletListCard(stringResource(R.string.family_linked_with, group.name), moved.size) {
            moved.forEach { (transfer, waits) ->
                val sent = transfer.link.to == null
                WalletRow(
                    title = stringResource(if (sent) R.string.family_linked_sent else R.string.family_linked_received, group.name),
                    subtitle = listOfNotNull(fullDate(transfer.date), transfer.link.note, if (waits) stringResource(R.string.family_linked_waiting) else null).joinToString(" · "),
                    amount = WalletText.money(transfer.amount, group.currency, hidden), iconRes = if (sent) R.drawable.ic_arrow_down else R.drawable.ic_arrow_up,
                )
            }
        }
        val entries = month?.entries
        if (entries != null) WalletListCard(stringResource(R.string.family_linked_entries), entries.size) {
            entries.forEach { entry ->
                WalletRow(
                    title = entry.title, subtitle = fullDate(entry.date), amount = WalletText.signed(if (entry.isIncome) entry.amount else -entry.amount, currency, hidden),
                    iconRes = TransactionCategory.fromKey(entry.categoryKey ?: "other").icon(if (entry.isIncome) TransactionType.Income else TransactionType.Expense),
                    amountColor = if (entry.isIncome) FinovaColors.MainGreen else FinovaColors.Gray700,
                )
            }
        } else if (shared.level == FamilyShared.Level.TOTALS) {
            Text(stringResource(R.string.family_linked_totals_only, person.name), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        if (linked.mayTake) WalletGhostButton(stringResource(R.string.family_transfer_send), { sends = true })
    }
    if (sends) FamilyTransferSheet(groupId, person = uid) { sends = false }
}

/** The group and everyone who shares, added up. Says that it is not an account. */
@Composable
fun FamilyTogetherScreen(groupId: String, onBack: () -> Unit) {
    val container = LocalContext.current.appContainer
    val hidden = container.settings.hideValues
    val now = YearMonth.now()
    val linked = rememberLinked(groupId, onGone = onBack) ?: return LinkedPage(stringResource(R.string.family_together_title), monthTitle(now), onBack) {}
    val group = linked.group
    fun money(amount: Long) = WalletText.money(amount, group.currency, hidden)
    val sum = FamilyTogether.make(linked.groupBalance, group.currency, linked.people.map { it.first.uid to it.second }, FamilyPartView.monthKey(now))
    val counted = sum.parts.mapNotNull { it.personId }.toSet()
    LinkedPage(stringResource(R.string.family_together_title), monthTitle(now), onBack) {
        WalletCard {
            WalletCaption(stringResource(R.string.family_together_everyone))
            Text(money(sum.total), style = FinovaType.TitleLG, color = FinovaColors.Gray700)
            Text(stringResource(R.string.family_together_note, group.name, money(linked.groupBalance)), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        WalletListCard(stringResource(R.string.family_together_parts), counted.size + 1) {
            WalletRow(title = group.name, subtitle = stringResource(R.string.family_together_group), amount = money(linked.groupBalance), iconText = FxFormat.symbol(group.currency))
            linked.people.filter { it.first.uid in counted }.forEach { (person, shared) -> PersonRow(person, shared, linked.faces, hidden) }
        }
        val left = linked.people.filter { it.first.uid !in counted }.joinToString { it.first.name }
        if (left.isNotEmpty()) Text(stringResource(R.string.family_together_left, left), style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}

/** A card the owner shared, on a limited person's phone: only what they bought with it. */
@Composable
fun FamilyCardScreen(cardId: Long, onOpen: (Long) -> Unit, onBack: () -> Unit) {
    val container = LocalContext.current.appContainer
    val hidden = container.settings.hideValues
    val now = YearMonth.now()
    val finance = remember { container.financeRepository() }
    val rows by finance.ledgerRows.collectAsStateWithLifecycle(emptyList())
    val cards by finance.allCards.collectAsStateWithLifecycle(emptyList<CreditCard>())
    val use = remember(rows, cardId) { FamilyCardUse.make(rows, cardId, container.groups.account().orEmpty(), now) }
    val currency by produceState(container.settings.currencyCode) {
        value = withContext(Dispatchers.IO) { container.spaceNow().groupId?.let { id -> container.groups.account()?.let { container.groups.local(it).load(id)?.currency } } } ?: value
    }
    fun money(amount: Long) = WalletText.money(amount, currency, hidden)
    val card = cards.firstOrNull { it.id == cardId }
    LinkedPage(card?.let { "${it.name} ····${it.lastFourDigits}" }.orEmpty(), monthTitle(now), onBack) {
        WalletListCard(stringResource(R.string.family_card_month), use.current.purchases.size) {
            WalletRow(title = stringResource(R.string.family_card_you_spent), subtitle = null, amount = money(use.current.total))
            use.current.purchases.forEach { row ->
                val income = row.type == TransactionType.Income
                val installment = row.installmentNumber?.let { n -> row.totalInstallments?.let { stringResource(R.string.family_card_installment, n, it) } }
                WalletRow(
                    title = row.title, subtitle = listOfNotNull(installment, fullDate(row.date)).joinToString(" · "), amount = (if (income) "−" else "") + money(row.amount),
                    iconRes = row.category.icon(row.type), chevron = true, onClick = { onOpen(row.id) },
                )
            }
        }
        if (use.next.isNotEmpty()) WalletListCard(stringResource(R.string.family_card_next), count = null) {
            use.next.forEach { month -> WalletRow(title = monthTitle(month.month), subtitle = month.purchases.joinToString { short(it) }, amount = money(month.total)) }
        }
        Text(stringResource(R.string.family_card_note), style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}

/** "Laptop 4/10" */
private fun short(row: Transaction): String =
    if (row.installmentNumber != null && row.totalInstallments != null) "${row.title} ${row.installmentNumber}/${row.totalInstallments}" else row.title
