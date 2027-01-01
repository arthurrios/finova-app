package com.arthurrios.finova.ui.family

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.AttachMoney
import androidx.compose.material.icons.outlined.Group
import androidx.compose.material.icons.outlined.PersonRemove
import androidx.compose.material.icons.outlined.PieChart
import androidx.compose.material.icons.outlined.SwapHoriz
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.groups.FamilyAccess
import com.arthurrios.finova.domain.groups.FamilyAccessRules
import com.arthurrios.finova.domain.groups.FamilyAlert
import com.arthurrios.finova.domain.groups.FamilyEditScope
import com.arthurrios.finova.domain.groups.FamilyMemberView
import com.arthurrios.finova.domain.groups.FamilyPerson
import com.arthurrios.finova.domain.groups.FamilyPreset
import com.arthurrios.finova.domain.groups.FamilyShare
import com.arthurrios.finova.domain.groups.availableAlerts
import com.arthurrios.finova.domain.groups.gets
import com.arthurrios.finova.domain.groups.getsAlerts
import com.arthurrios.finova.domain.groups.withAlert
import com.arthurrios.finova.domain.groups.withAlerts
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.ui.format.Money
import com.arthurrios.finova.ui.components.CurrencyTextField
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.CardHeader
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.groups.GroupAvatar
import com.arthurrios.finova.ui.groups.GroupErrors
import com.arthurrios.finova.ui.groups.GroupMessage
import com.arthurrios.finova.ui.groups.GroupMessageDialog
import com.arthurrios.finova.ui.groups.GroupSectionTitle
import com.arthurrios.finova.ui.groups.GroupText
import com.arthurrios.finova.ui.groups.errorMessage
import com.arthurrios.finova.ui.groups.rememberGroupWork
import com.arthurrios.finova.ui.groups.text
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/*
 * Changing what people see (port of iOS `FamilyAccessViewController.swift`): on the person, or on one
 * allocation or transaction. Both edit the same setting, and the change waits for Save.
 */

/** The group for a family screen. Null while it loads; [onGone] when this phone does not have it. */
@Composable
fun rememberFamilyStore(groupId: String, onGone: () -> Unit): GroupFamilyStore? {
    val container = LocalContext.current.appContainer
    val store by produceState<GroupFamilyStore?>(null, groupId) {
        value = runCatching { GroupFamilyStore.load(container, groupId) }.getOrNull().also { if (it == null) onGone() }
    }
    return store
}

// ---- On the person

@Composable
fun FamilyAccessScreen(
    groupId: String, personId: String, onBack: () -> Unit, onRole: (String) -> Unit, onSeeAs: (GroupFamilyStore, String) -> Unit,
    onSendMoney: (String) -> Unit,
) {
    val store = rememberFamilyStore(groupId, onBack) ?: return Box(Modifier.fillMaxSize().background(FinovaColors.Gray200))
    var selected by rememberSaveable { mutableStateOf(personId) }
    val save = rememberFamilySave(store, onBack)
    BackHandler(enabled = true) { save.leave() }
    val message = remember { mutableStateOf<GroupMessage?>(null) }
    val removing = remember { mutableStateOf(false) }
    val groups = LocalContext.current.appContainer.groups
    val work = rememberGroupWork(removing, message)
    val scope = rememberCoroutineScope()
    var confirmRemove by remember { mutableStateOf(false) }
    val person = store.person(selected)

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = stringResource(R.string.family_access_title), subtitle = null, onBack = { save.leave() })
        FamilyAccessContent(
            store, selected, { selected = it }, busy = save.isSaving || removing.value, modifier = Modifier.weight(1f),
            onRole = { onRole(selected) }, onSeeAs = { onSeeAs(store, selected) }, onSendMoney = { onSendMoney(selected) },
            onAsk = {
                person?.let { scope.launch { runCatching { store.askToSee(it) }.onFailure { e -> message.value = errorMessage(GroupErrors.message(e)) } } }
            },
            onRemove = { confirmRemove = true },
        )
        save.Button()
    }
    save.Dialogs()
    if (confirmRemove && person != null) {
        AlertDialog(
            onDismissRequest = { confirmRemove = false },
            title = { Text(stringResource(R.string.permissions_removeMember_button)) },
            text = { Text(stringResource(R.string.groups_permissions_remove_message, person.name)) },
            confirmButton = {
                TextButton(onClick = {
                    confirmRemove = false
                    work.run { groups.service(store.account).removeMember(groupId, person.id, store.account); withContext(Dispatchers.Main) { onBack() } }
                }) { Text(stringResource(R.string.permissions_removeMember_button), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmRemove = false }) { Text(stringResource(android.R.string.cancel)) } },
        )
    }
    GroupMessageDialog(message)
}

/** The people on top, and everything about the one that is selected. */
@Composable
fun FamilyAccessContent(
    store: GroupFamilyStore, selected: String, onSelect: (String) -> Unit, busy: Boolean, modifier: Modifier = Modifier,
    onRole: () -> Unit, onSeeAs: () -> Unit, onSendMoney: () -> Unit, onAsk: () -> Unit, onRemove: () -> Unit,
) {
    val person = store.person(selected) ?: return
    val change: ((FamilyAccess) -> FamilyAccess) -> Unit = { if (!busy) store.change(selected, it) }
    Column(
        modifier.verticalScroll(rememberScrollState()).imePadding().padding(Spacing.S4),
        verticalArrangement = Arrangement.spacedBy(Spacing.S3),
    ) {
        FamilyPeople(
            store.invited.map { FamilyFaceItem(it.id, it.firstName, if (it.access == null) store.role(it.id)?.let { role -> text(role) }.orEmpty() else presetName(it.access), store.faces.photo(it.id)) },
            selected, onSelect = onSelect,
        )
        GroupSectionTitle(stringResource(R.string.family_access_preset))
        FamilyChips(
            FamilyPreset.entries.map { stringResource(it.title) }, person.access?.let { FamilyPreset.entries.indexOf(it.preset) }, perRow = 3,
        ) { if (!busy) store.setPreset(FamilyPreset.entries[it], selected) }
        val access = person.access
        val removeRow = @Composable { FamilyActionRow(stringResource(R.string.permissions_removeMember_button), Icons.Outlined.PersonRemove, FinovaColors.MainRed, onRemove) }
        if (access == null) {
            FamilyNote(stringResource(R.string.family_access_today, person.firstName), Icons.Outlined.Visibility)
            FamilyCardOf(listOf({ FamilyActionRow(stringResource(R.string.family_access_role), Icons.Outlined.Tune, onClick = onRole) }, removeRow))
            return@Column
        }
        FamilySmallText(stringResource(access.preset.detail))
        if (!access.seesEverything) {
            GroupSectionTitle(stringResource(R.string.family_access_allocations))
            SharesEditor(store, person, access, change)
            if (store.cards.isNotEmpty()) {
                GroupSectionTitle(stringResource(R.string.family_access_cards))
                FamilyCardOf(store.cards.map { (uuid, name) ->
                    { FamilySwitchRow(name, access.usesCard(uuid), stringResource(R.string.family_access_cards_detail)) { on -> change { it.withCard(uuid, on) } } }
                })
            }
        }
        GroupSectionTitle(stringResource(R.string.family_access_sees))
        FamilyCardOf(listOf(
            { FamilySwitchRow(stringResource(R.string.family_access_balance), access.seesBalance) { on -> change { it.withBalance(on) } } },
            { FamilySwitchRow(stringResource(R.string.family_access_income), access.seesIncome) { on -> change { it.withIncome(on) } } },
            { FamilySwitchRow(stringResource(R.string.family_access_others), access.seesOthersExpenses, stringResource(R.string.family_access_others_detail)) { on -> change { it.withOthersExpenses(on) } } },
        ))
        if (access.nearlyRevealsBalance) FamilyNote(stringResource(R.string.family_access_warning, person.firstName), Icons.Outlined.WarningAmber, warning = true)
        GroupSectionTitle(stringResource(R.string.family_access_does))
        FamilyCardOf(buildList {
            add { FamilySwitchRow(stringResource(R.string.family_access_add), access.canAdd) { on -> change { it.withAdd(on) } } }
            add {
                FamilyPadded {
                    Text(stringResource(R.string.family_access_edits), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                    FamilyChips(FamilyEditScope.entries.map { stringResource(it.title) }, FamilyEditScope.entries.indexOf(access.edits)) { i -> change { it.withEdits(FamilyEditScope.entries[i]) } }
                }
            }
            // Only someone with the whole group can hand out its link.
            if (access.seesEverything) add { FamilySwitchRow(stringResource(R.string.family_access_invite), access.canInvite) { on -> change { it.withInvite(on) } } }
        })
        if (!access.seesEverything) AlertSection(person, access, change)
        val question = store.question(person)
        FamilyCardOf(buildList {
            add { FamilyActionRow(stringResource(R.string.family_see_as_row, person.firstName), Icons.Outlined.Visibility, onClick = onSeeAs) }
            if (store.mayTake) add { FamilyActionRow(stringResource(R.string.family_transfer_send), Icons.Outlined.SwapHoriz, onClick = onSendMoney) }
            when (question) {
                GroupFamilyStore.Question.CAN_ASK -> add { FamilyActionRow(stringResource(R.string.family_sharing_ask, person.firstName), Icons.AutoMirrored.Outlined.HelpOutline, onClick = onAsk) }
                GroupFamilyStore.Question.ASKED -> add { FamilyPadded { Text(stringResource(R.string.family_sharing_asked, person.firstName), style = FinovaType.TextSM, color = FinovaColors.Gray500) } }
                null -> {}
            }
            add(removeRow)
        })
    }
}

/** On or off for the person, then only the kinds that fit what they see. */
@Composable
private fun AlertSection(person: FamilyPerson, access: FamilyAccess, change: ((FamilyAccess) -> FamilyAccess) -> Unit) {
    GroupSectionTitle(stringResource(R.string.family_alerts_title))
    if (access.availableAlerts.isEmpty()) return FamilySmallText(stringResource(R.string.family_alerts_none, person.firstName))
    FamilyCardOf(buildList {
        add { FamilySwitchRow(stringResource(R.string.family_alerts_on, person.firstName), access.getsAlerts) { on -> change { it.withAlerts(on) } } }
        if (access.getsAlerts) access.availableAlerts.forEach { alert ->
            val (title, detail) = alert.texts
            add { FamilySwitchRow(stringResource(title), access.gets(alert), stringResource(detail)) { on -> change { it.withAlert(alert, on) } } }
        }
    })
    FamilySmallText(stringResource(R.string.family_alerts_note))
}

private val FamilyAlert.texts: Pair<Int, Int>
    get() = when (this) {
        FamilyAlert.LIMIT -> R.string.family_alerts_limit to R.string.family_alerts_limit_detail
        FamilyAlert.CHANGES -> R.string.family_alerts_changes to R.string.family_alerts_changes_detail
        FamilyAlert.ALLOCATION -> R.string.family_alerts_allocation to R.string.family_alerts_allocation_detail
        FamilyAlert.ACTIVITY -> R.string.family_alerts_activity to R.string.family_alerts_activity_detail
        FamilyAlert.BALANCE -> R.string.family_alerts_balance to R.string.family_alerts_balance_detail
    }

private val FamilyEditScope.title: Int
    get() = when (this) {
        FamilyEditScope.NONE -> R.string.family_access_edits_none
        FamilyEditScope.OWN -> R.string.family_access_edits_own
        FamilyEditScope.ALL -> R.string.family_access_edits_all
    }

/** The allocations of one person, or the one amount of the Child preset. */
@Composable
private fun SharesEditor(store: GroupFamilyStore, person: FamilyPerson, access: FamilyAccess, change: ((FamilyAccess) -> FamilyAccess) -> Unit) {
    if (access.preset == FamilyPreset.CHILD) {
        FamilyCardOf(listOf({
            FamilyPadded {
                Text(stringResource(R.string.family_limits_simple), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                CurrencyTextField(access.simpleLimit ?: 0, { cents -> change { it.withSimpleLimit(cents.takeIf { c -> c > 0 }) } }, store.currency)
            }
        }))
        return
    }
    if (store.allocations.isEmpty()) return FamilyNote(stringResource(R.string.family_access_no_allocations), Icons.Outlined.PieChart)
    FamilyCardOf(store.allocations.map { allocation ->
        { ShareRow(person.id, allocation.key, null, access, store.currency) { share -> change { it.withShare(share, allocation.key) } } }
    })
}

/** The category, the choices this preset has, and the amount of an own limit. */
@Composable
private fun ShareRow(personId: String, key: String, detail: String?, access: FamilyAccess, currency: String, onChange: (FamilyShare) -> Unit) {
    val share = access.share(key)
    // Kept while another choice is looked at.
    var limit by remember(personId, key) { mutableStateOf((share as? FamilyShare.OwnLimit)?.amount ?: 0L) }
    val choices = when (access.preset) {
        FamilyPreset.HELPER -> listOf(FamilyShare.AddOnly, FamilyShare.Hidden)
        // A Partner with something turned off still starts from the whole allocation.
        FamilyPreset.PARTNER -> listOf(FamilyShare.Full, FamilyShare.OwnLimit(limit), FamilyShare.Progress, FamilyShare.Hidden)
        else -> listOf(FamilyShare.OwnLimit(limit), FamilyShare.Progress, FamilyShare.Hidden)
    }
    FamilyPadded {
        FamilyAllocationTitle(key, detail)
        FamilyChips(choices.map { stringResource(it.title) }, choices.indexOfFirst { it::class == share::class }.takeIf { it >= 0 }, perRow = if (choices.size > 3) 2 else choices.size) { onChange(choices[it]) }
        if (share is FamilyShare.OwnLimit) CurrencyTextField(share.amount, { limit = it; onChange(FamilyShare.OwnLimit(it)) }, currency)
    }
}

private val FamilyShare.title: Int
    get() = when (this) {
        FamilyShare.Hidden -> R.string.family_share_hidden
        FamilyShare.Progress -> R.string.family_share_progress
        is FamilyShare.OwnLimit -> R.string.family_share_limit
        FamilyShare.AddOnly -> R.string.family_share_add_only
        FamilyShare.Full -> R.string.family_share_full
    }

// ---- On one item

/** "Who sees this", for an [allocation] (category key) or a [transaction] (uuid). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FamilyWhoSeesSheet(groupId: String?, allocation: String? = null, transaction: String? = null, onDismiss: () -> Unit) {
    if (groupId == null) return LaunchedEffect(Unit) { onDismiss() }
    val store = rememberFamilyStore(groupId, onDismiss) ?: return
    val save = rememberFamilySave(store, onDismiss)
    val holds by rememberUpdatedState(save.isSaving || store.changed.isNotEmpty())
    ModalBottomSheet(
        onDismissRequest = { save.leave() },
        // A draft, or the moment it is sent: the sheet can not be pulled away.
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true, confirmValueChange = { it != SheetValue.Hidden || !holds }),
        containerColor = FinovaColors.Gray200,
    ) {
        var selected by rememberSaveable { mutableStateOf((store.invited.firstOrNull { !it.seesEverything } ?: store.invited.firstOrNull())?.id) }
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).imePadding().padding(horizontal = Spacing.S4),
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
        ) {
            Text(stringResource(R.string.family_who_title), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
            FamilyPeople(
                store.invited.map { FamilyFaceItem(it.id, it.firstName, whoCaption(it, allocation, transaction, store), store.faces.photo(it.id)) }, selected,
            ) { selected = it }
            selected?.let(store::person)?.let { person ->
                val access = person.access
                when {
                    person.seesEverything -> FamilyNote(stringResource(R.string.family_who_everything_detail, person.firstName), Icons.Outlined.Visibility)
                    access == null -> FamilyNote(stringResource(R.string.family_who_today, person.firstName), Icons.Outlined.Visibility)
                    allocation != null -> WhoSeesAllocation(store, allocation, person, access, save.isSaving)
                    transaction != null -> WhoSeesTransaction(store, transaction, person)
                }
            }
        }
        if (allocation != null) save.Button() else Box(Modifier.navigationBarsPadding().size(Spacing.S6))
    }
    save.Dialogs()
}

/** What this person gets of the item, in a word or an amount. */
@Composable
private fun whoCaption(person: FamilyPerson, allocation: String?, transaction: String?, store: GroupFamilyStore): String {
    val access = person.access
    if (person.seesEverything || access == null) return stringResource(R.string.family_who_everything)
    if (allocation != null) {
        val share = access.share(allocation)
        return if (share is FamilyShare.OwnLimit) Money.format(share.amount, store.currency) else stringResource(share.title)
    }
    val entry = transaction?.let(store::entry) ?: return ""
    return stringResource(if (FamilyMemberView.sees(entry, person, access)) R.string.family_who_sees else R.string.family_share_hidden)
}

@Composable
private fun WhoSeesAllocation(store: GroupFamilyStore, key: String, person: FamilyPerson, access: FamilyAccess, busy: Boolean) {
    if (access.preset == FamilyPreset.CHILD) return FamilyNote(stringResource(R.string.family_who_child, person.firstName), Icons.Outlined.AttachMoney)
    FamilyCardOf(listOf({ ShareRow(person.id, key, person.firstName, access, store.currency) { share -> if (!busy) store.change(person.id) { it.withShare(share, key) } } }))
    val amount = store.allocations.firstOrNull { it.key == key }?.amount ?: 0
    val given = FamilyAccessRules.givenOut(key, store.people)
    FamilySmallText(
        stringResource(R.string.family_who_given, Money.format(given, store.currency), Money.format(amount, store.currency)),
        if (given > amount) FinovaColors.MainRed else FinovaColors.Gray500,
    )
}

@Composable
private fun WhoSeesTransaction(store: GroupFamilyStore, id: String, person: FamilyPerson) {
    val entry = store.entry(id) ?: return
    val scope = rememberCoroutineScope()
    if (entry.authorId == person.id) return FamilyNote(stringResource(R.string.family_who_own, person.firstName), Icons.Outlined.Group)
    val same = entry.categoryKey?.let { stringResource(R.string.family_who_same, TransactionCategory.fromKey(it).displayName()) } ?: stringResource(R.string.family_who_default)
    FamilyCardOf(listOf({
        FamilyPadded {
            Column {
                Text(entry.title, style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                Text(Money.format(entry.amount, store.currency), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }
            val chosen = entry.visibility[person.id]
            FamilyChips(listOf(same, stringResource(R.string.family_who_show), stringResource(R.string.family_who_hide)), if (chosen == null) 0 else if (chosen) 1 else 2) { i ->
                scope.launch { store.setVisibility(if (i == 0) null else i == 1, id, person.id) }
            }
        }
    }))
    FamilySmallText(stringResource(R.string.family_who_transaction_note, person.firstName))
}

// ---- Save

/** The Save button that wakes up with a change, its questions, and the way out. */
class FamilySave internal constructor(private val store: GroupFamilyStore, private val close: () -> Unit, private val start: (suspend () -> Unit) -> Unit) {
    var isSaving by mutableStateOf(false)
        private set
    private var asksLeave by mutableStateOf(false)
    private var asksSave by mutableStateOf(false)
    internal val message = mutableStateOf<GroupMessage?>(null)
    private var closesAfterMessage by mutableStateOf(false)

    fun leave() {
        if (isSaving) return
        if (store.changed.isEmpty()) close() else asksLeave = true
    }

    /** From the tap until everything is sent nothing else can be changed. */
    private fun save() {
        isSaving = true
        start {
            runCatching { store.save() }
                .onSuccess { problem ->
                    // Saved on this phone already: it goes with the next sync.
                    if (problem == null) close() else { closesAfterMessage = true; message.value = errorMessage(GroupErrors.message(problem)) }
                }
                .onFailure { message.value = errorMessage(GroupErrors.message(it)) }
            isSaving = false
        }
    }

    @Composable
    fun Button() {
        FinovaButton(
            stringResource(R.string.groups_save), onClick = { if (store.newlyLimited.isEmpty()) save() else asksSave = true },
            enabled = store.changed.isNotEmpty(), loading = isSaving,
            modifier = Modifier.fillMaxWidth().navigationBarsPadding().padding(Spacing.S4),
        )
    }

    @Composable
    fun Dialogs() {
        if (asksLeave) AlertDialog(
            onDismissRequest = { asksLeave = false },
            title = { Text(stringResource(R.string.family_save_discard_title)) },
            confirmButton = { TextButton(onClick = { asksLeave = false; close() }) { Text(stringResource(R.string.family_save_discard_leave), color = FinovaColors.MainRed) } },
            dismissButton = { TextButton(onClick = { asksLeave = false }) { Text(stringResource(R.string.family_save_discard_stay)) } },
        )
        // The first time something is hidden from someone, say when it really happens.
        if (asksSave) AlertDialog(
            onDismissRequest = { asksSave = false },
            title = { Text(stringResource(R.string.family_save_title, store.newlyLimited.joinToString { it.firstName })) },
            text = { Text(stringResource(R.string.family_save_message)) },
            confirmButton = { TextButton(onClick = { asksSave = false; save() }) { Text(stringResource(R.string.groups_save)) } },
            dismissButton = { TextButton(onClick = { asksSave = false }) { Text(stringResource(android.R.string.cancel)) } },
        )
        GroupMessageDialog(message)
        LaunchedEffect(message.value) { if (message.value == null && closesAfterMessage) close() }
    }
}

@Composable
private fun rememberFamilySave(store: GroupFamilyStore, close: () -> Unit): FamilySave {
    val scope = rememberCoroutineScope()
    val latest by rememberUpdatedState(close)
    return remember(store) { FamilySave(store, { latest() }) { work -> scope.launch { work() } } }
}

// ---- In the allocation details

/** "Divided between people", and the way to change it (iOS `AllocationPeopleView`). */
@Composable
fun AllocationPeople(face: FamilyDetailFace, currencyCode: String, valuesHidden: Boolean, onWhoSees: () -> Unit) {
    Column {
        CardHeader(stringResource(if (face.parts.isEmpty()) R.string.family_split_none else R.string.family_split_title))
        FamilyCardOf(buildList {
            face.parts.forEach { part ->
                add {
                    val person = part.personId?.let(face.people::get)
                    Row(
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = Spacing.S5, vertical = Spacing.S4),
                    ) {
                        if (person != null) GroupAvatar(GroupText.initials(person.first), faded = false, photo = person.second, size = Spacing.S8)
                        else Box(Modifier.size(Spacing.S8), contentAlignment = Alignment.Center) { Icon(Icons.Outlined.Group, contentDescription = null, tint = FinovaColors.Gray500) }
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(person?.first ?: stringResource(R.string.family_split_rest), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                            Text(
                                if (valuesHidden) Money.formatMasked(0, currencyCode, true) else "${Money.compact(part.used, currencyCode)} / ${Money.compact(part.limit, currencyCode)}",
                                style = FinovaType.TextXS, color = FinovaColors.Gray500,
                            )
                        }
                        Icon(
                            painterResource(if (part.left < 0) R.drawable.ic_arrow_down else R.drawable.ic_arrow_up), contentDescription = null,
                            tint = if (part.left < 0) FinovaColors.MainRed else FinovaColors.MainGreen, modifier = Modifier.size(16.dp),
                        )
                        Text(Money.compactMasked(kotlin.math.abs(part.left), currencyCode, valuesHidden), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
                    }
                }
            }
            if (face.managesAccess) add {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().clickable(onClick = onWhoSees).padding(horizontal = Spacing.S5, vertical = Spacing.S4),
                ) {
                    Text(stringResource(R.string.family_who_title), style = FinovaType.TextSMBold, color = FinovaColors.AccentText, modifier = Modifier.weight(1f))
                    Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, contentDescription = null, tint = FinovaColors.Gray400)
                }
            }
        })
    }
}
