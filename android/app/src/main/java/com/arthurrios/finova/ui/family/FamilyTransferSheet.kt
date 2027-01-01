package com.arthurrios.finova.ui.family

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.AppContainer
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.groups.FamilyMoneyService
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.FamilyMoneyItem
import com.arthurrios.finova.domain.groups.FamilyShared
import com.arthurrios.finova.domain.groups.FamilyTransfer
import com.arthurrios.finova.domain.groups.FamilyTransferLink
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.groups.GroupAvatar
import com.arthurrios.finova.ui.groups.GroupText
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import com.arthurrios.finova.ui.wallets.FieldLabel
import com.arthurrios.finova.ui.wallets.WalletCard
import com.arthurrios.finova.ui.wallets.WalletDateField
import com.arthurrios.finova.ui.wallets.WalletGhostButton
import com.arthurrios.finova.ui.wallets.WalletSheet
import com.arthurrios.finova.ui.wallets.WalletText
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/*
 * Money between Personal and a group (port of iOS `FamilyTransferViewController.swift`): the form, the
 * answers to what someone sent or asked, and what an adult shares of their own money.
 */

/** Where money leaves or arrives. */
sealed interface FamilySide {
    /** This login's own Personal. */
    data object Personal : FamilySide
    data class Group(val id: String) : FamilySide
    /** Someone else's Personal, by login. */
    data class Person(val uid: String) : FamilySide
}

/** From, To, and what Save does with them. No screen in it, so it is tested alone. */
data class FamilyTransferForm(
    val account: String, val groups: List<FamilyGroup>, val mayTake: Set<String>, val from: FamilySide, val to: FamilySide, val isEditing: Boolean = false,
) {
    sealed interface Act {
        data object Give : Act
        data object Take : Act
        data class Send(val uid: String) : Act
        data object Ask : Act
    }

    val group: FamilyGroup get() = listOf(from, to).firstNotNullOfOrNull { side -> (side as? FamilySide.Group)?.let { g -> groups.firstOrNull { it.id == g.id } } } ?: groups.first()
    val act: Act
        get() {
            val person = to
            return when {
                from == FamilySide.Personal -> Act.Give
                person is FamilySide.Person -> Act.Send(person.uid)
                else -> if (isEditing || group.id in mayTake) Act.Take else Act.Ask
            }
        }

    /** The person goes with the group they are in. */
    fun fromGroup(id: String) = copy(from = FamilySide.Group(id), to = if (group.id == id && from != FamilySide.Personal) to else FamilySide.Personal)
    fun fromPersonal() = copy(from = FamilySide.Personal, to = FamilySide.Group(group.id))
    /** Nobody sends from someone else's Personal: the other way starts from one's own. */
    fun swapped() = copy(from = if (to is FamilySide.Person) FamilySide.Personal else to, to = from)

    companion object {
        /** Null when this login is in no group it can move money with. */
        fun start(account: String, groups: List<FamilyGroup>, mayTake: Set<String>, groupId: String?, person: String?): FamilyTransferForm? {
            val group = groups.firstOrNull { it.id == groupId } ?: groups.firstOrNull() ?: return null
            val (from, to) = when {
                person != null && person != account -> FamilySide.Group(group.id) to FamilySide.Person(person)
                group.id == groupId && group.id in mayTake -> FamilySide.Group(group.id) to FamilySide.Personal
                else -> FamilySide.Personal to FamilySide.Group(group.id)
            }
            return FamilyTransferForm(account, groups, mayTake, from, to)
        }

        fun editing(account: String, group: FamilyGroup, link: FamilyTransferLink): FamilyTransferForm {
            val person = link.person?.takeIf { it != account }?.let { FamilySide.Person(it) } ?: FamilySide.Personal
            val house = FamilySide.Group(group.id)
            return FamilyTransferForm(account, listOf(group), emptySet(), if (link.from == null) house else person, if (link.from == null) person else house, isEditing = true)
        }
    }
}

/** Runs one money action off the main thread, then tells the app and sends it. Null: done. */
internal suspend fun AppContainer.familyMoney(account: String, action: FamilyMoneyService.() -> Unit): Throwable? = withContext(Dispatchers.IO) {
    runCatching { groups.money(account).action() }.exceptionOrNull().also {
        if (it == null) {
            groups.notifyChanged()
            groups.requestPull("family money")
            sync.requestSync("family money")
        }
    }
}

private fun FamilyGroup.nameOf(uid: String): String = members.firstOrNull { it.uid == uid }?.name.orEmpty()

@Composable
private fun ownerName(group: FamilyGroup): String = GroupText.ownerName(group) ?: stringResource(R.string.groups_denied_theOwner)

@Composable
private fun failureText(failure: Throwable?, group: FamilyGroup): String? {
    if (failure == null) return null
    return when ((failure as? FamilyMoneyService.MoneyException)?.failure) {
        FamilyMoneyService.Failure.NOT_ALLOWED -> stringResource(R.string.family_transfer_error_not_allowed, ownerName(group))
        FamilyMoneyService.Failure.OTHER_CURRENCY ->
            stringResource(R.string.family_transfer_error_currency, group.name, group.currency, LocalContext.current.appContainer.settings.currencyCode)
        else -> stringResource(R.string.wallet_form_failed)
    }
}

private fun fullDate(date: LocalDate): String = date.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))

/**
 * The form. [person]: send to this member. [editing]: change both rows of a transfer. Closes by itself when
 * there is no group to move money with. [onWallets] shows "Between wallets" under From.
 */
@Composable
fun FamilyTransferSheet(
    groupId: String?, person: String? = null, editing: FamilyTransferLink? = null, onWallets: (() -> Unit)? = null, onDone: () -> Unit = {}, onDismiss: () -> Unit,
) {
    val container = LocalContext.current.appContainer
    val scope = rememberCoroutineScope()
    var form by remember { mutableStateOf<FamilyTransferForm?>(null) }
    var amount by remember { mutableLongStateOf(0L) }
    var date by remember { mutableStateOf(LocalDate.now()) }
    var note by remember { mutableStateOf("") }
    var missing by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<Throwable?>(null) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        val (made, held) = withContext(Dispatchers.IO) {
            val account = container.groups.account() ?: return@withContext null to null
            val service = container.groups.money(account)
            if (editing != null) {
                container.groups.local(account).load(editing.groupId)?.let { FamilyTransferForm.editing(account, it, editing) } to service.transfer(editing)
            } else {
                val groups = service.groups
                FamilyTransferForm.start(account, groups, groups.map { it.id }.filter(service::mayTake).toSet(), groupId, person) to null as FamilyTransfer?
            }
        }
        if (made == null) return@LaunchedEffect onDismiss()
        held?.let { amount = it.amount; date = it.date; note = it.link.note.orEmpty() }
        form = made
    }
    val shown = form ?: return
    val group = shown.group
    val asks = shown.act == FamilyTransferForm.Act.Ask
    WalletSheet(
        stringResource(if (editing != null) R.string.wallet_transfer_edit_title else if (asks) R.string.family_transfer_ask else R.string.wallet_transfer_title), onDismiss,
    ) {
        val personal = stringResource(R.string.dashboard_context_personal)
        fun name(side: FamilySide) = when (side) {
            FamilySide.Personal -> personal
            is FamilySide.Group -> shown.groups.firstOrNull { it.id == side.id }?.name.orEmpty()
            is FamilySide.Person -> group.nameOf(side.uid)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2), verticalAlignment = Alignment.CenterVertically) {
            SideMenu(stringResource(R.string.wallet_transfer_from), name(shown.from), enabled = editing == null, Modifier.weight(1f)) { close ->
                MenuItem(personal) { close(); form = shown.fromPersonal() }
                shown.groups.forEach { item -> MenuItem(item.name) { close(); form = shown.fromGroup(item.id) } }
                if (onWallets != null) {
                    HorizontalDivider(color = FinovaColors.Gray300)
                    MenuItem(stringResource(R.string.family_transfer_wallets)) { close(); onWallets() }
                }
            }
            if (editing == null) IconButton(onClick = { form = shown.swapped() }) {
                Icon(Icons.Filled.SwapHoriz, contentDescription = stringResource(R.string.wallet_transfer_swap), tint = FinovaColors.Gray700)
            }
            SideMenu(stringResource(R.string.wallet_transfer_to), name(shown.to), enabled = editing == null, Modifier.weight(1f)) { close ->
                if (shown.from == FamilySide.Personal) {
                    shown.groups.forEach { item -> MenuItem(item.name) { close(); form = shown.copy(to = FamilySide.Group(item.id)) } }
                } else {
                    MenuItem(personal) { close(); form = shown.copy(to = FamilySide.Personal) }
                    if (group.id in shown.mayTake) group.activeMembers.filter { it.uid != shown.account }.forEach { member ->
                        MenuItem(member.name) { close(); form = shown.copy(to = FamilySide.Person(member.uid)) }
                    }
                }
            }
        }
        FieldLabel(stringResource(if (asks) R.string.family_transfer_amount else R.string.wallet_transfer_you_send)) { CurrencyTextField(amount, { amount = it; missing = false }, group.currency) }
        FieldLabel(stringResource(R.string.wallet_transfer_date)) { WalletDateField(date, { date = it }) }
        FieldLabel(stringResource(R.string.family_transfer_note)) { FinovaTextField(value = note, onValueChange = { note = it.take(120) }, placeholder = stringResource(R.string.family_transfer_note_placeholder)) }
        Text(
            when {
                editing != null -> stringResource(R.string.family_transfer_hint_edit)
                else -> when (val act = shown.act) {
                    FamilyTransferForm.Act.Give -> stringResource(R.string.family_transfer_hint_give, group.name)
                    FamilyTransferForm.Act.Take -> stringResource(R.string.family_transfer_hint_take, group.name)
                    is FamilyTransferForm.Act.Send -> group.nameOf(act.uid).let { stringResource(R.string.family_transfer_hint_send, group.name, it, it) }
                    FamilyTransferForm.Act.Ask -> stringResource(R.string.family_transfer_hint_ask, ownerName(group))
                }
            },
            style = FinovaType.TextXS, color = FinovaColors.Gray500,
        )
        (if (missing) stringResource(R.string.wallet_transfer_amounts_missing) else failureText(failure, group))?.let { Text(it, style = FinovaType.TextXS, color = FinovaColors.MainRed) }
        FinovaButton(
            stringResource(if (editing != null) R.string.groups_save else if (asks) R.string.family_transfer_ask else R.string.wallet_transfer_save), loading = busy, modifier = Modifier.fillMaxWidth(),
            onClick = {
                if (amount <= 0) { missing = true; return@FinovaButton }
                busy = true
                scope.launch {
                    failure = container.familyMoney(shown.account) {
                        if (editing != null) return@familyMoney change(editing, amount, date, note)
                        when (val act = shown.act) {
                            FamilyTransferForm.Act.Give -> move(FamilyMoneyService.Direction.PersonalToGroup, group.id, amount, date, note)
                            FamilyTransferForm.Act.Take -> move(FamilyMoneyService.Direction.GroupTo(shown.account), group.id, amount, date, note)
                            is FamilyTransferForm.Act.Send -> move(FamilyMoneyService.Direction.GroupTo(act.uid), group.id, amount, date, note)
                            FamilyTransferForm.Act.Ask -> ask(group.id, amount, date, note)
                        }
                    }
                    busy = false
                    if (failure == null) { onDismiss(); onDone() }
                }
            },
        )
    }
}

@Composable
private fun SideMenu(caption: String, name: String, enabled: Boolean, modifier: Modifier, items: @Composable (close: () -> Unit) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        WalletCard(Modifier.clickable(enabled = enabled) { open = true }, spacing = Spacing.S1) {
            Text(caption, style = FinovaType.TextXS, color = FinovaColors.Gray500)
            Text(name, style = FinovaType.TextSMBold, color = FinovaColors.Gray700, maxLines = 2)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = FinovaColors.Gray100) { items { open = false } }
    }
}

@Composable
private fun MenuItem(title: String, onClick: () -> Unit) = DropdownMenuItem(text = { Text(title, style = FinovaType.TextSM, color = FinovaColors.Gray700) }, onClick = onClick)

// ---- An answer

/** "Ana sent you R$ 200" (add it, or send it back), "Lucas asks for R$ 100" (send it, or say no), and the question to see one's own money. */
@Composable
fun FamilyAnswerSheet(item: FamilyMoneyItem, onDismiss: () -> Unit) {
    if (item is FamilyMoneyItem.AskedToSee) return FamilyShareMoneySheet(item.groupId, onDismiss)
    val container = LocalContext.current.appContainer
    val scope = rememberCoroutineScope()
    val uid = when (item) { is FamilyMoneyItem.Incoming -> item.transfer.maker; is FamilyMoneyItem.Asked -> item.uid; is FamilyMoneyItem.AskedToSee -> "" }
    val loaded by produceState<Triple<String, FamilyGroup, ImageBitmap?>?>(null, item) {
        value = withContext(Dispatchers.IO) {
            val account = container.groups.account() ?: return@withContext null
            container.groups.local(account).load(item.groupId)?.let { Triple(account, it, container.groups.faces(item.groupId).photo(uid)) }
        }
        if (value == null) onDismiss()
    }
    val (account, group, photo) = loaded ?: return
    var failure by remember { mutableStateOf<Throwable?>(null) }
    var busy by remember { mutableStateOf(false) }
    val name = group.nameOf(uid)
    val (amount, date, note) = when (item) {
        is FamilyMoneyItem.Incoming -> Triple(item.transfer.amount, item.transfer.date, item.transfer.link.note)
        is FamilyMoneyItem.Asked -> Triple(item.request.amount, Instant.ofEpochSecond(item.request.date).atZone(ZoneId.systemDefault()).toLocalDate(), item.request.note)
        is FamilyMoneyItem.AskedToSee -> return
    }
    val money = WalletText.money(amount, group.currency)
    val incoming = item is FamilyMoneyItem.Incoming
    fun answer(yes: Boolean) {
        busy = true
        scope.launch {
            failure = container.familyMoney(account) {
                when (item) {
                    is FamilyMoneyItem.Incoming -> answer(item.transfer, yes)
                    is FamilyMoneyItem.Asked -> if (yes) approve(item) else refuse(item)
                    is FamilyMoneyItem.AskedToSee -> {}
                }
            }
            busy = false
            if (failure == null) onDismiss()
        }
    }
    WalletSheet(if (incoming) stringResource(R.string.family_money_incoming_title, group.name) else stringResource(R.string.family_money_asked_title, name), onDismiss) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
            GroupAvatar(GroupText.initials(name), faded = false, photo = photo, size = 72.dp)
            Text(stringResource(if (incoming) R.string.family_money_incoming_line else R.string.family_money_asked_line, name), style = FinovaType.TextSM, color = FinovaColors.Gray500, textAlign = TextAlign.Center)
            Text(money, style = FinovaType.TitleLG, color = FinovaColors.Gray700, textAlign = TextAlign.Center)
            Text(listOfNotNull(note, fullDate(date)).joinToString(" · "), style = FinovaType.TextSM, color = FinovaColors.Gray500, textAlign = TextAlign.Center)
        }
        Text(
            if (incoming) stringResource(R.string.family_money_incoming_note, group.name) else stringResource(R.string.family_money_asked_note, group.name, name),
            style = FinovaType.TextXS, color = FinovaColors.Gray500,
        )
        failureText(failure, group)?.let { Text(it, style = FinovaType.TextXS, color = FinovaColors.MainRed) }
        WalletGhostButton(stringResource(if (incoming) R.string.family_money_incoming_back else R.string.family_money_asked_no), { if (!busy) answer(false) })
        FinovaButton(
            if (incoming) stringResource(R.string.family_money_incoming_add) else stringResource(R.string.family_money_asked_send, money),
            onClick = { answer(true) }, loading = busy, modifier = Modifier.fillMaxWidth(),
        )
    }
}

/** What waits for an answer opens by itself once, over the dashboard. It stays in the group's screen until it is answered. */
@Composable
fun FamilyMoneyPrompt() {
    val container = LocalContext.current.appContainer
    var item by remember { mutableStateOf<FamilyMoneyItem?>(null) }
    val version by container.groups.changes.collectAsStateWithLifecycle()
    LaunchedEffect(version) {
        kotlinx.coroutines.delay(600)
        if (item == null) item = withContext(Dispatchers.IO) { runCatching { container.groups.account()?.let { container.groups.money(it).takeUnseen() } }.getOrNull() }
    }
    item?.let { shown -> FamilyAnswerSheet(shown) { item = null } }
}

// ---- The adult's choice

/** What the owner sees of this login's own money. Closes by itself for someone who has none to share here. */
@Composable
fun FamilyShareMoneySheet(groupId: String, onDismiss: () -> Unit) {
    val container = LocalContext.current.appContainer
    val scope = rememberCoroutineScope()
    var level by remember { mutableStateOf(FamilyShared.Level.NOTHING) }
    var failure by remember { mutableStateOf<Throwable?>(null) }
    val loaded by produceState<Triple<String, FamilyGroup, Boolean>?>(null, groupId) {
        value = withContext(Dispatchers.IO) {
            val account = container.groups.account() ?: return@withContext null
            val service = container.groups.money(account)
            val group = container.groups.local(account).load(groupId)
            if (group == null || !service.mayShare(groupId)) return@withContext null
            level = service.shared(groupId).level
            Triple(account, group, service.waiting(groupId).any { it is FamilyMoneyItem.AskedToSee })
        }
        if (value == null) onDismiss()
    }
    val (account, group, asks) = loaded ?: return
    val owner = ownerName(group)
    WalletSheet(stringResource(R.string.family_sharing_title), onDismiss) {
        if (asks) FamilyNote(stringResource(R.string.family_sharing_asks, owner), Icons.AutoMirrored.Outlined.HelpOutline)
        Text(stringResource(R.string.family_sharing_sees, owner), style = FinovaType.TextSMBold, color = FinovaColors.Gray600)
        FamilyCardOf(FamilyShared.Level.entries.map { option ->
            { FamilyRadioRow(stringResource(option.title), stringResource(option.detail), option == level) { level = option } }
        })
        Text(stringResource(R.string.family_sharing_note, owner, group.name), style = FinovaType.TextXS, color = FinovaColors.Gray500)
        failureText(failure, group)?.let { Text(it, style = FinovaType.TextXS, color = FinovaColors.MainRed) }
        FinovaButton(stringResource(R.string.groups_save), modifier = Modifier.fillMaxWidth(), onClick = {
            scope.launch {
                failure = container.familyMoney(account) { share(level, groupId) }
                if (failure == null) onDismiss()
            }
        })
    }
}

val FamilyShared.Level.title: Int
    get() = when (this) {
        FamilyShared.Level.NOTHING -> R.string.family_sharing_nothing
        FamilyShared.Level.TOTALS -> R.string.family_sharing_totals
        FamilyShared.Level.EVERYTHING -> R.string.family_sharing_everything
    }

private val FamilyShared.Level.detail: Int
    get() = when (this) {
        FamilyShared.Level.NOTHING -> R.string.family_sharing_nothing_detail
        FamilyShared.Level.TOTALS -> R.string.family_sharing_totals_detail
        FamilyShared.Level.EVERYTHING -> R.string.family_sharing_everything_detail
    }

/** True when this login is in a group it can move money with: the "Transfer" choices show. */
@Composable
fun rememberCanMoveMoney(): Boolean {
    val container = LocalContext.current.appContainer
    val version by container.groups.changes.collectAsStateWithLifecycle()
    val can by produceState(false, version) {
        value = withContext(Dispatchers.IO) { runCatching { container.groups.account()?.let { container.groups.money(it).groups.isNotEmpty() } ?: false }.getOrDefault(false) }
    }
    return can
}

/** What the details of one side of a transfer say: the note, whether the person took the money, and the other side. */
data class FamilyTransferInfo(val link: FamilyTransferLink, val groupName: String, val personName: String, val isWaiting: Boolean, val mayChange: Boolean)

@Composable
fun rememberFamilyTransfer(text: String?): FamilyTransferInfo? {
    val container = LocalContext.current.appContainer
    val version by container.groups.changes.collectAsStateWithLifecycle()
    val info by produceState<FamilyTransferInfo?>(null, text, version) {
        value = withContext(Dispatchers.IO) {
            val link = FamilyTransferLink.read(text) ?: return@withContext null
            val account = container.groups.account() ?: return@withContext null
            val group = container.groups.local(account).load(link.groupId) ?: return@withContext null
            val money = container.groups.money(account)
            FamilyTransferInfo(link, group.name, link.person?.let(group::nameOf).orEmpty(), money.isWaiting(link), money.mayChange(link))
        }
    }
    return info
}

@Composable
fun FamilyTransferCard(info: FamilyTransferInfo) {
    WalletCard(spacing = Spacing.S2) {
        com.arthurrios.finova.ui.wallets.WalletCaption(stringResource(R.string.family_transfer_type))
        listOfNotNull(
            info.link.note, if (info.isWaiting) stringResource(R.string.family_transfer_waiting, info.personName) else null,
            stringResource(R.string.family_transfer_linked, info.groupName),
        ).forEach { Text(it, style = FinovaType.TextSM, color = FinovaColors.Gray700) }
    }
}
