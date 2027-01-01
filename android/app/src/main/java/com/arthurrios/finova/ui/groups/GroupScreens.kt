package com.arthurrios.finova.ui.groups

import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import com.arthurrios.finova.domain.coachmarks.CoachMarkEvent
import com.arthurrios.finova.ui.coachmarks.LocalCoachMarks
import com.arthurrios.finova.ui.coachmarks.coachMarkFill
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ExitToApp
import androidx.compose.material.icons.outlined.AddCircle
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.PersonAdd
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.outlined.HourglassEmpty
import androidx.compose.material.icons.outlined.MoveToInbox
import androidx.compose.material.icons.outlined.Visibility
import com.arthurrios.finova.data.groups.FamilyMoneyService
import com.arthurrios.finova.domain.groups.FamilySettings
import com.arthurrios.finova.domain.groups.FamilyMoneyItem
import com.arthurrios.finova.domain.groups.FamilyRequest
import com.arthurrios.finova.domain.groups.FamilyShared
import com.arthurrios.finova.ui.family.FamilyFaceItem
import com.arthurrios.finova.ui.family.FamilyPeople
import com.arthurrios.finova.ui.family.GroupFamilyStore
import com.arthurrios.finova.ui.family.familyMoney
import com.arthurrios.finova.ui.family.presetName
import com.arthurrios.finova.ui.family.title
import com.arthurrios.finova.ui.wallets.WalletText
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.groups.DriveGroupInvite
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/*
 * The family group screens (plan step 8), the Android counterparts of the iOS ones in
 * `Scenes/Groups`: Settings → Groups, Create group (Google Drive only on Android), the group screen,
 * a member's permissions, and the join screen of an invite link. iOS table rows map to Material 3
 * list items in rounded cards, iOS alerts to AlertDialog, the iOS share sheet to Android's.
 */

@Composable
internal fun GroupPage(title: String, subtitle: String? = null, onBack: () -> Unit, busy: Boolean = false, contentModifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = title, subtitle = subtitle, onBack = onBack)
        if (busy) LinearProgressIndicator(color = FinovaColors.MainMagenta, modifier = Modifier.fillMaxWidth())
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
            modifier = Modifier.weight(1f).then(contentModifier).verticalScroll(rememberScrollState()).navigationBarsPadding().padding(Spacing.S4),
        ) { content() }
    }
}

private val rowColors @Composable get() = ListItemDefaults.colors(containerColor = Color.Transparent)

@Composable
private fun ActionRow(title: String, icon: androidx.compose.ui.graphics.vector.ImageVector, locked: Boolean = false, tint: Color = FinovaColors.AccentText, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(title, style = FinovaType.TextSMBold, color = if (locked) FinovaColors.Gray500 else tint) },
        leadingContent = { Icon(icon, contentDescription = null, tint = if (locked) FinovaColors.Gray500 else tint) },
        trailingContent = if (locked) {
            { Icon(Icons.Outlined.Lock, contentDescription = stringResource(R.string.groups_denied_title), tint = FinovaColors.Gray500, modifier = Modifier.size(16.dp())) }
        } else null,
        colors = rowColors,
        modifier = Modifier.clickable(onClick = onClick),
    )
}

private fun Int.dp() = androidx.compose.ui.unit.Dp(this.toFloat())

/** The groups of the signed-in login, reloaded on every group change. */
@Composable
internal fun rememberGroups(): List<FamilyGroup> {
    val groups = LocalContext.current.appContainer.groups
    val version by groups.changes.collectAsStateWithLifecycle()
    val loaded by produceState(emptyList<FamilyGroup>(), version) {
        value = withContext(Dispatchers.IO) { groups.account()?.let { runCatching { groups.groups(it) }.getOrDefault(emptyList()) } ?: emptyList() }
    }
    return loaded
}

// Settings → Groups (iOS `GroupsListViewController`)

@Composable
fun GroupsListScreen(onBack: () -> Unit, onOpenGroup: (String) -> Unit, onCreate: () -> Unit) {
    val groups = LocalContext.current.appContainer.groups
    val account = remember { groups.account() }
    GroupsListContent(GroupList.rows(rememberGroups(), account ?: ""), onBack, onOpenGroup, onCreate)
}

/** The Groups screen body: data in, taps out (also drawn by the screenshot tests). */
@Composable
fun GroupsListContent(rows: List<GroupList.Row>, onBack: () -> Unit, onOpenGroup: (String) -> Unit, onCreate: () -> Unit) {
    GroupPage(stringResource(R.string.groups_settings_title), onBack = onBack) {
        if (rows.isNotEmpty()) {
            GroupCard {
                rows.forEach { row ->
                    ListItem(
                        headlineContent = { Text(row.name, style = FinovaType.TextSMBold, color = FinovaColors.Gray700) },
                        supportingContent = {
                            Text(
                                stringResource(if (row.isOwner) R.string.groups_role_owner else R.string.groups_role_member) + " · " + text(GroupText.membersLine(row.memberCount)),
                                style = FinovaType.TextXS, color = FinovaColors.Gray500,
                            )
                        },
                        leadingContent = { Icon(Icons.Outlined.Groups, contentDescription = null, tint = FinovaColors.IconAccent) },
                        colors = rowColors,
                        modifier = Modifier.clickable { onOpenGroup(row.groupId) },
                    )
                }
            }
        } else {
            GroupFooter(stringResource(R.string.budgetGroups_empty_subtitle))
        }
        GroupCard { ActionRow(stringResource(R.string.groups_switcher_create), Icons.Outlined.AddCircle, onClick = onCreate) }
        GroupFooter(stringResource(R.string.groups_settings_footer))
    }
}

// Create (iOS `CreateGroupViewController`; the place is Google Drive on Android)

@Composable
fun CreateGroupScreen(onBack: () -> Unit, onCreated: (String) -> Unit) {
    val container = LocalContext.current.appContainer
    val groups = container.groups
    val entitlements = container.entitlements
    val plan by entitlements.state.collectAsStateWithLifecycle()
    val canOwn = remember(plan) { entitlements.canOwnGroup }
    var name by remember { mutableStateOf("") }
    var currency by remember { mutableStateOf(container.settings.currencyCode) }
    var currencyMenu by remember { mutableStateOf(false) }
    var copyPersonal by remember { mutableStateOf(false) }
    val busy = remember { mutableStateOf(false) }
    val message = remember { mutableStateOf<GroupMessage?>(null) }
    val work = rememberGroupWork(busy, message)
    val askAlerts = rememberGroupAlertsPermissionAsk()
    val scope = rememberCoroutineScope()
    val coachMarks = LocalCoachMarks.current

    CreateGroupContent(
        name = name, onName = { name = it.take(CreateGroupRules.MAX_NAME_LENGTH) },
        currency = currency, currencyMenu = currencyMenu, onCurrencyMenu = { currencyMenu = it }, onCurrency = { currency = it; currencyMenu = false },
        canOwn = canOwn, busy = busy.value, onBack = onBack,
        copyPersonal = copyPersonal, onCopyPersonal = { copyPersonal = it },
        onCreate = {
            if (!canOwn) {
                // Never a dead button: with Family not on sale, say so.
                if (!entitlements.showPaywall(PaidFeature.FAMILY_GROUP)) message.value = familyNotOnSaleMessage()
                return@CreateGroupContent
            }
            val account = groups.account() ?: return@CreateGroupContent
            val trimmed = CreateGroupRules.trimmed(name)
            work.run {
                val group = groups.service(account).createGroup(trimmed, currency, account, groups.myName())
                if (copyPersonal) {
                    // The group exists either way: a failed copy can be run again from its screen.
                    runCatching { groups.copyPersonal(group.id, account) }
                        .onFailure { android.util.Log.w("NituvaGroups", "Starting copy failed", it) }
                }
                scope.launch {
                    askAlerts()
                    // After the question, or the guide would look for the group's screen under it.
                    coachMarks?.post(CoachMarkEvent.GroupCreated)
                    onCreated(group.id)
                }
            }
        },
    )
    GroupMessageDialog(message)
}

/** The Create group body (also drawn by the screenshot tests). */
@Composable
fun CreateGroupContent(
    name: String, onName: (String) -> Unit, currency: String, currencyMenu: Boolean, onCurrencyMenu: (Boolean) -> Unit,
    onCurrency: (String) -> Unit, canOwn: Boolean, busy: Boolean, onBack: () -> Unit, onCreate: () -> Unit,
    copyPersonal: Boolean = false, onCopyPersonal: (Boolean) -> Unit = {},
) {
    GroupPage(stringResource(R.string.budgetGroups_create_title), onBack = onBack, busy = busy, contentModifier = Modifier.coachMarkTarget(CoachMarkTarget.GroupCreateForm)) {
        Text(stringResource(R.string.groups_create_heading), style = FinovaType.TitleSM, color = FinovaColors.Gray700)
        Text(stringResource(R.string.groups_create_message), style = FinovaType.TextSM, color = FinovaColors.Gray600)
        OutlinedTextField(
            value = name,
            onValueChange = onName,
            label = { Text(stringResource(R.string.groupDetails_name_label)) },
            placeholder = { Text(stringResource(R.string.budgetGroups_create_namePlaceholder)) },
            singleLine = true,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words),
            modifier = Modifier.fillMaxWidth().coachMarkTarget(CoachMarkTarget.GroupCreateName).coachMarkFill(CoachMarkTarget.GroupCreateName) { name.isNotBlank() },
        )
        GroupSectionTitle(stringResource(R.string.groupDetails_currency_title))
        Column {
            OutlinedButton(onClick = { onCurrencyMenu(true) }, modifier = Modifier.fillMaxWidth()) {
                Text(currency, color = FinovaColors.Gray700)
            }
            DropdownMenu(expanded = currencyMenu, onDismissRequest = { onCurrencyMenu(false) }) {
                (listOf(currency) + CREATE_CURRENCIES).distinct().forEach { code ->
                    DropdownMenuItem(text = { Text(code) }, onClick = { onCurrency(code) })
                }
            }
        }
        GroupSectionTitle(stringResource(R.string.groups_create_place_title))
        Text(stringResource(R.string.groups_create_place_drive), style = FinovaType.TextSM, color = FinovaColors.Gray700, modifier = Modifier.padding(horizontal = Spacing.S4))
        GroupFooter(stringResource(R.string.groups_create_footnote_drive))
        GroupCard(Modifier.coachMarkTarget(CoachMarkTarget.GroupCreateCopy)) {
            ListItem(
                headlineContent = { Text(stringResource(R.string.groups_copy_switch), style = FinovaType.TextSM, color = FinovaColors.Gray700) },
                trailingContent = {
                    Switch(
                        checked = copyPersonal,
                        onCheckedChange = null,
                        colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta),
                    )
                },
                colors = rowColors,
                modifier = Modifier.toggleable(copyPersonal, enabled = !busy, role = Role.Switch, onValueChange = onCopyPersonal),
            )
        }
        GroupFooter(stringResource(R.string.groups_copy_confirmMessage))
        if (!canOwn) GroupFooter(stringResource(R.string.groups_create_gate))
        GroupFooter(stringResource(R.string.groups_privacy_syncAndAlerts))
        Spacer(Modifier.size(Spacing.S2))
        Button(
            onClick = onCreate,
            // Without Family the button opens the paywall, so it needs no name.
            enabled = !busy && (!canOwn || CreateGroupRules.isValid(name, canOwn = true)),
            colors = ButtonDefaults.buttonColors(containerColor = FinovaColors.MainMagenta),
            modifier = Modifier.fillMaxWidth().coachMarkTarget(CoachMarkTarget.GroupCreateSave),
        ) { Text(stringResource(R.string.budgetGroups_create_button)) }
    }
}

/** The currencies offered at create (the app's own currency is always first). */
private val CREATE_CURRENCIES = listOf("BRL", "USD", "EUR", "GBP", "CAD", "AUD", "ARS", "CLP", "COP", "MXN", "PEN", "UYU", "JPY", "CHF")

// The group screen (iOS `GroupDetailsViewController`)

@Composable
fun GroupDetailsScreen(groupId: String, onBack: () -> Unit, onOpenMember: (String) -> Unit, onOpenAccess: (String) -> Unit = onOpenMember) {
    val context = LocalContext.current
    val groups = context.appContainer.groups
    val account = remember { groups.account() } ?: return
    val version by groups.changes.collectAsStateWithLifecycle()
    val loaded by produceState<Pair<GroupDetailsModel, List<com.arthurrios.finova.domain.groups.GroupNoticeData.AddressRequest>>?>(null, version) {
        value = withContext(Dispatchers.IO) {
            val group = groups.local(account).load(groupId) ?: return@withContext null
            val model = GroupDetailsModel(group, account, groups.isHydrated(groupId, account), groups.canCopyPersonal(group, account))
            model to if (model.isOwner) groups.addressRequests(groupId, account) else emptyList()
        }
    }
    val code by produceState<String?>(null, version) {
        value = withContext(Dispatchers.IO) { runCatching { groups.myAddressCodeIfNeeded(groupId, account) }.getOrNull() }
    }
    val needsFiles by produceState(false, version) {
        value = withContext(Dispatchers.IO) { runCatching { groups.needsFilePick(groupId, account) }.getOrDefault(false) }
    }
    val drive by produceState(GroupDriveRow.None as GroupDriveRow, version) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                val service = groups.service(account)
                service.moveProgress(groupId, account)?.let { (moved, all) -> GroupDriveRow.Moving(moved, all) }
                    ?: if (service.canUpdateSharing(groupId, account)) GroupDriveRow.Update else GroupDriveRow.None
            }.getOrDefault(GroupDriveRow.None)
        }
    }
    val faces by produceState(GroupFaces.NONE, version) {
        value = withContext(Dispatchers.IO) { runCatching { groups.faces(groupId) }.getOrDefault(GroupFaces.NONE) }
    }
    val family by produceState(GroupFamilyRows(), version) {
        value = withContext(Dispatchers.IO) { runCatching { groupFamilyRows(context.appContainer, groupId, account) }.getOrDefault(GroupFamilyRows()) }
    }
    val busy = remember { mutableStateOf(false) }
    val message = remember { mutableStateOf<GroupMessage?>(null) }
    val work = rememberGroupWork(busy, message)
    val scope = rememberCoroutineScope()
    var dialog by remember { mutableStateOf<DetailsDialog?>(null) }
    var moneyDialog by remember { mutableStateOf<GroupMoneyDialog?>(null) }
    val reminders = remember { com.arthurrios.finova.notifications.PersonalRemindersSwitch(context.appContainer) }
    var remindersOn by remember(groupId) { mutableStateOf(true) }
    LaunchedEffect(groupId) { remindersOn = reminders.groups().none { it.first == groupId && it.third } }
    var alertsOn by remember(groupId) { mutableStateOf(groups.alertsOn(groupId, account)) }
    val (model, requests) = loaded ?: run {
        GroupPage(stringResource(R.string.groupDetails_header_title), onBack = onBack) {}
        return
    }
    if (!model.exists) {
        LaunchedEffect(Unit) { onBack() }
        return
    }
    val owner = GroupText.ownerName(model.group)
    fun locked(action: GroupAction): Boolean {
        val denied = model.denied(action) ?: return false
        message.value = lockMessage(denied)
        return true
    }

    GroupDetailsContent(
        model = model, code = code, alertsOn = alertsOn, busy = busy.value, onBack = onBack,
        onAlerts = { on -> alertsOn = on; groups.setAlertsOn(groupId, account, on) },
        onMember = { uid ->
            // A Partner does not change what others see, but may send them money.
            if (model.denied(GroupAction.EditPermissions(uid)) != null && family.mayTake) moneyDialog = GroupMoneyDialog.Send(uid)
            else if (!locked(GroupAction.EditPermissions(uid))) { if (family.mayLimit) onOpenAccess(uid) else onOpenMember(uid) }
        },
        family = family,
        remindersOn = remindersOn,
        onReminders = { on -> remindersOn = on; scope.launch { reminders.setOff(!on, groupId) } },
        onMoney = { moneyDialog = it },
        onInvite = { if (!locked(GroupAction.Invite)) dialog = DetailsDialog.Invite },
        onRename = { if (!locked(GroupAction.Rename)) dialog = DetailsDialog.Rename },
        onDelete = { if (!locked(GroupAction.DeleteGroup)) dialog = DetailsDialog.CopyFirst(DetailsDialog.Delete) },
        onLeave = { if (!locked(GroupAction.Leave)) dialog = DetailsDialog.CopyFirst(DetailsDialog.Leave) },
        onCopyPersonal = { dialog = DetailsDialog.CopyPersonal },
        onMerge = { dialog = DetailsDialog.Merge },
        needsFiles = needsFiles,
        onChooseFiles = { work.run(owner) { groups.service(account).chooseFiles(groupId, account) } },
        drive = drive,
        onUpdateDrive = { if (!locked(GroupAction.MoveCloud)) dialog = DetailsDialog.UpdateDrive },
        faces = faces,
    )
    GroupDetailsDialogs(groupId, account, model, owner, requests, dialog, { dialog = it }, work, onBack)
    GroupMessageDialog(message)
    when (val shown = moneyDialog) {
        null -> {}
        GroupMoneyDialog.Share -> com.arthurrios.finova.ui.family.FamilyShareMoneySheet(groupId) { moneyDialog = null }
        is GroupMoneyDialog.Send -> com.arthurrios.finova.ui.family.FamilyTransferSheet(groupId, person = shown.uid) { moneyDialog = null }
        is GroupMoneyDialog.Answer -> com.arthurrios.finova.ui.family.FamilyAnswerSheet(shown.item) { moneyDialog = null }
        is GroupMoneyDialog.Mine -> AlertDialog(
            onDismissRequest = { moneyDialog = null },
            title = { Text(stringResource(R.string.family_money_row_mine, WalletText.money(shown.request.amount, model.group.currency))) },
            text = shown.request.note?.let { { Text(it) } },
            dismissButton = { TextButton(onClick = { moneyDialog = null }) { Text(stringResource(R.string.family_money_mine_keep)) } },
            confirmButton = {
                TextButton(onClick = {
                    moneyDialog = null
                    work.run(owner) { context.appContainer.familyMoney(account) { cancel(shown.request, groupId) }?.let { throw it } }
                }) { Text(stringResource(R.string.family_money_mine_cancel), color = FinovaColors.MainRed) }
            },
        )
    }
}

/** What the family parts of the group screen read. */
data class GroupFamilyRows(
    /** What others wait for this login to answer. */
    val waiting: List<FamilyMoneyItem> = emptyList(),
    /** This login's own questions without an answer. */
    val mine: List<FamilyRequest> = emptyList(),
    /** What the owner sees of this login's own money. Null for someone who has none to share. */
    val sharing: FamilyShared.Level? = null,
    val mayTake: Boolean = false,
    val mayLimit: Boolean = false,
    /** The presets by person, under their photo. */
    val access: Map<String, com.arthurrios.finova.domain.groups.FamilyAccess?> = emptyMap(),
)

sealed interface GroupMoneyDialog {
    data class Answer(val item: FamilyMoneyItem) : GroupMoneyDialog
    data class Mine(val request: FamilyRequest) : GroupMoneyDialog
    data class Send(val uid: String) : GroupMoneyDialog
    data object Share : GroupMoneyDialog
}

private fun groupFamilyRows(container: com.arthurrios.finova.AppContainer, groupId: String, account: String): GroupFamilyRows {
    val money = container.groups.money(account)
    return GroupFamilyRows(
        waiting = money.waiting(groupId), mine = money.requests(groupId).filter { it.second == FamilyMoneyService.RequestState.WAITING }.map { it.first },
        sharing = if (money.mayShare(groupId)) money.shared(groupId).level else null, mayTake = money.mayTake(groupId),
        mayLimit = GroupFamilyStore.mayLimit(container, groupId, account),
        access = FamilySettings(container.groups.local(account)).members(groupId).associate { it.uid to it.access },
    )
}

/** The group screen body (also drawn by the screenshot tests). */
@Composable
fun GroupDetailsContent(
    model: GroupDetailsModel, code: String?, alertsOn: Boolean, busy: Boolean, onBack: () -> Unit,
    onAlerts: (Boolean) -> Unit, onMember: (String) -> Unit, onInvite: () -> Unit, onRename: () -> Unit,
    onDelete: () -> Unit, onLeave: () -> Unit, onCopyPersonal: () -> Unit = {}, onMerge: () -> Unit = {},
    needsFiles: Boolean = false, onChooseFiles: () -> Unit = {},
    drive: GroupDriveRow = GroupDriveRow.None, onUpdateDrive: () -> Unit = {},
    faces: GroupFaces = GroupFaces.NONE,
    family: GroupFamilyRows = GroupFamilyRows(), onMoney: (GroupMoneyDialog) -> Unit = {},
    remindersOn: Boolean = true, onReminders: (Boolean) -> Unit = {},
) {
    val owner = GroupText.ownerName(model.group)
    val subtitle = stringResource(
        R.string.groups_details_subtitle,
        if (model.isOwner) stringResource(R.string.groups_details_you) else owner ?: stringResource(R.string.groups_denied_theOwner),
        model.group.currency,
    ) + " · " + stringResource(R.string.groups_switcher_drive)

    GroupPage(model.group.name, subtitle = subtitle, onBack = onBack, busy = busy) {
        if (needsFiles) {
            GroupCard { ActionRow(stringResource(R.string.groups_files_row), Icons.Outlined.Checklist, onClick = onChooseFiles) }
        }
        if (family.waiting.isNotEmpty() || family.mine.isNotEmpty()) {
            GroupSectionTitle(stringResource(R.string.family_money_waiting))
            GroupCard {
                fun money(amount: Long) = WalletText.money(amount, model.group.currency)
                fun name(uid: String?) = model.group.members.firstOrNull { it.uid == uid }?.name.orEmpty()
                family.waiting.forEach { item ->
                    val title = when (item) {
                        is FamilyMoneyItem.Incoming -> stringResource(R.string.family_money_row_incoming, name(item.transfer.maker), money(item.transfer.amount))
                        is FamilyMoneyItem.Asked -> stringResource(R.string.family_money_row_asked, name(item.uid), money(item.request.amount))
                        is FamilyMoneyItem.AskedToSee -> stringResource(R.string.family_money_row_see, owner ?: stringResource(R.string.groups_denied_theOwner))
                    }
                    ActionRow(title, if (item is FamilyMoneyItem.Incoming) Icons.Outlined.MoveToInbox else Icons.AutoMirrored.Outlined.HelpOutline) { onMoney(GroupMoneyDialog.Answer(item)) }
                }
                family.mine.forEach { request ->
                    ActionRow(stringResource(R.string.family_money_row_mine, money(request.amount)), Icons.Outlined.HourglassEmpty) { onMoney(GroupMoneyDialog.Mine(request)) }
                }
            }
        }
        GroupSectionTitle(stringResource(R.string.groupDetails_members_title))
        GroupCard(Modifier.coachMarkTarget(CoachMarkTarget.GroupPeople)) {
            FamilyPeople(
                model.memberRows.filter { !it.isFormer }.map { row ->
                    val access = family.access[row.uid]
                    FamilyFaceItem(
                        row.uid, if (row.isMe) stringResource(R.string.family_people_you) else row.name.substringBefore(' '),
                        if (access != null && !row.isOwner) presetName(access) else text(row.role), faces.photo(row.uid), row.initials,
                    )
                },
                selected = null, onAdd = onInvite,
            ) { uid -> model.memberRows.firstOrNull { it.uid == uid && !it.isMe && !it.isOwner }?.let { onMember(uid) } }
            model.memberRows.filter { it.isFormer }.forEach { row ->
                val name = row.name.ifEmpty { stringResource(R.string.groups_member_former) }
                ListItem(
                    headlineContent = { Text(name, style = FinovaType.TextSMBold, color = if (row.isFormer) FinovaColors.Gray500 else FinovaColors.Gray700) },
                    supportingContent = { Text(text(row.role), style = FinovaType.TextXS, color = FinovaColors.Gray500) },
                    leadingContent = { GroupAvatar(row.initials, faded = row.isFormer, photo = faces.photo(row.uid)) },
                    colors = rowColors,
                )
            }
        }
        if (model.isOwner && model.memberRows.any { !it.isFormer && !it.isOwner }) GroupFooter(stringResource(R.string.family_details_footer))
        GroupFooter(stringResource(R.string.groups_members_photoNote))
        code?.let { GroupFooter(stringResource(R.string.groups_alerts_code_member, it)) }

        GroupSectionTitle(stringResource(R.string.groups_details_section_you))
        GroupCard {
            ListItem(
                headlineContent = { Text(stringResource(R.string.groups_notify_title), style = FinovaType.TextSMBold, color = FinovaColors.Gray700) },
                supportingContent = { Text(stringResource(R.string.groups_notify_detail), style = FinovaType.TextXS, color = FinovaColors.Gray500) },
                trailingContent = {
                    Switch(
                        checked = alertsOn,
                        onCheckedChange = onAlerts,
                        colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta),
                    )
                },
                colors = rowColors,
            )
            ListItem(
                headlineContent = { Text(stringResource(R.string.groups_reminders_title), style = FinovaType.TextSMBold, color = FinovaColors.Gray700) },
                supportingContent = { Text(stringResource(R.string.groups_reminders_detail), style = FinovaType.TextXS, color = FinovaColors.Gray500) },
                trailingContent = { Switch(checked = remindersOn, onCheckedChange = onReminders, colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta)) },
                colors = rowColors,
            )
            family.sharing?.let { level ->
                ActionRow(stringResource(R.string.family_sharing_row, stringResource(level.title)), Icons.Outlined.Visibility) { onMoney(GroupMoneyDialog.Share) }
            } ?: ListItem(
                headlineContent = { Text(stringResource(R.string.groups_transparent_title), style = FinovaType.TextSMBold, color = FinovaColors.Gray500) },
                supportingContent = { Text(stringResource(R.string.groups_transparent_soon), style = FinovaType.TextXS, color = FinovaColors.Gray500) },
                trailingContent = { Switch(checked = false, onCheckedChange = null, enabled = false) },
                colors = rowColors,
            )
            if (model.isOwner) {
                ActionRow(stringResource(R.string.groupDetails_rename_title), Icons.Outlined.Edit, onClick = onRename)
            }
            if (model.canCopyPersonal) {
                ActionRow(stringResource(R.string.groups_copy_row), Icons.Outlined.ContentCopy, onClick = onCopyPersonal)
            }
            ActionRow(stringResource(R.string.groups_merge_row), Icons.Outlined.FileDownload, onClick = onMerge)
        }
        if (family.sharing == null) GroupFooter(stringResource(R.string.groups_transparent_footer))

        when (drive) {
            GroupDriveRow.None -> {}
            GroupDriveRow.Update -> {
                GroupSectionTitle(stringResource(R.string.groups_move_section))
                GroupCard {
                    ActionRow(stringResource(R.string.groups_update_row), Icons.Outlined.Sync, locked = model.denied(GroupAction.MoveCloud) != null, onClick = onUpdateDrive)
                }
                GroupFooter(stringResource(R.string.groups_update_footer))
            }
            is GroupDriveRow.Moving -> {
                GroupSectionTitle(stringResource(R.string.groups_move_section))
                GroupCard {
                    ListItem(
                        headlineContent = {
                            Text(stringResource(R.string.groups_move_progress, drive.moved, drive.all), style = FinovaType.TextSM, color = FinovaColors.Gray700)
                        },
                        colors = rowColors,
                    )
                }
            }
        }

        GroupSectionTitle(stringResource(R.string.groupDetails_dangerZone_title))
        GroupCard {
            if (model.isOwner) {
                ActionRow(stringResource(R.string.groupDetails_delete_button), Icons.Outlined.Delete, tint = FinovaColors.MainRed, onClick = onDelete)
            } else {
                ActionRow(stringResource(R.string.groupDetails_leave_button), Icons.AutoMirrored.Outlined.ExitToApp, tint = FinovaColors.MainRed, onClick = onLeave)
            }
        }
        GroupFooter(stringResource(if (model.isOwner) R.string.groups_delete_footer else R.string.groups_leave_footer))
    }
}

@Composable
private fun GroupDetailsDialogs(
    groupId: String, account: String, model: GroupDetailsModel, owner: String?,
    requests: List<com.arthurrios.finova.domain.groups.GroupNoticeData.AddressRequest>,
    dialog: DetailsDialog?, setDialog: (DetailsDialog?) -> Unit, work: GroupWork, onBack: () -> Unit,
) {
    val context = LocalContext.current
    val groups = context.appContainer.groups
    val scope = rememberCoroutineScope()
    // The owner checks the 16-digit code of a View only member's new phone (plan step 7e).
    requests.firstOrNull()?.let { request ->
        AddressRequestDialog(
            memberName = model.group.activeMember(request.uid)?.name ?: "",
            code = request.code,
            onConfirm = { scope.launch(Dispatchers.IO) { groups.confirmAddress(request, account); groups.notifyChanged() } },
            onRefuse = { scope.launch(Dispatchers.IO) { groups.refuseAddress(request, account); groups.notifyChanged() } },
            onLater = { scope.launch { /* asked again the next time the screen opens */ } },
        )
    }

    // Copies the group into personal, says what it did, then goes on with [next] (leave or delete).
    fun merge(next: DetailsDialog?) {
        setDialog(null)
        work.run(owner) {
            val done = groups.copyToPersonal(groupId, account)
            withContext(Dispatchers.Main) {
                setDialog(DetailsDialog.Done(context.getString(R.string.groups_merge_done, done.updated, done.added), next))
            }
        }
    }

    when (dialog) {
        DetailsDialog.CopyPersonal -> ConfirmDialog(
            title = stringResource(R.string.groups_copy_confirmTitle),
            message = stringResource(R.string.groups_copy_confirmMessage),
            confirm = stringResource(R.string.groups_copy_confirm),
            onDismiss = { setDialog(null) },
            onConfirm = {
                setDialog(null)
                work.run(owner) {
                    val done = groups.copyPersonal(groupId, account)
                    withContext(Dispatchers.Main) {
                        setDialog(DetailsDialog.Done(context.getString(R.string.groups_copy_done, done.transactions), null))
                    }
                }
            },
            destructive = false,
        )
        DetailsDialog.UpdateDrive -> ConfirmDialog(
            title = stringResource(R.string.groups_update_confirmTitle),
            message = stringResource(R.string.groups_update_confirmMessage),
            confirm = stringResource(R.string.groups_update_confirmButton),
            onDismiss = { setDialog(null) },
            onConfirm = {
                setDialog(null)
                work.run(owner) { groups.service(account).moveToSlotFiles(groupId, account) }
            },
            destructive = false,
        )
        DetailsDialog.Merge -> ConfirmDialog(
            title = stringResource(R.string.groups_merge_confirmTitle),
            message = stringResource(R.string.groups_merge_confirmMessage),
            confirm = stringResource(R.string.groups_merge_confirm),
            onDismiss = { setDialog(null) },
            onConfirm = { merge(null) },
            destructive = false,
        )
        is DetailsDialog.CopyFirst -> AlertDialog(
            onDismissRequest = { setDialog(null) },
            title = { Text(stringResource(R.string.groups_merge_beforeTitle)) },
            text = { Text(stringResource(R.string.groups_merge_beforeMessage)) },
            confirmButton = {
                Column {
                    TextButton(onClick = { merge(dialog.next) }) { Text(stringResource(R.string.groups_merge_beforeCopy)) }
                    TextButton(onClick = { setDialog(dialog.next) }) { Text(stringResource(R.string.groups_merge_beforeSkip)) }
                    TextButton(onClick = { setDialog(null) }) { Text(stringResource(R.string.alert_cancel)) }
                }
            },
        )
        is DetailsDialog.Done -> AlertDialog(
            onDismissRequest = { setDialog(dialog.next) },
            text = { Text(dialog.message) },
            confirmButton = { TextButton(onClick = { setDialog(dialog.next) }) { Text(stringResource(android.R.string.ok)) } },
        )
        DetailsDialog.Invite -> InviteDialog(
            onDismiss = { setDialog(null) },
            onNext = { email ->
                setDialog(null)
                work.run(owner) {
                    val invite = groups.service(account).invite(groupId, email, account)
                    withContext(Dispatchers.Main) { shareInvite(context, invite) }
                }
            },
        )
        DetailsDialog.Rename -> TextDialog(
            title = stringResource(R.string.groupDetails_rename_title),
            message = null,
            initial = model.group.name,
            confirm = stringResource(R.string.groups_save),
            onDismiss = { setDialog(null) },
            enabled = { it.isNotBlank() },
            onConfirm = { newName ->
                setDialog(null)
                work.run(owner) { groups.service(account).rename(groupId, newName, account) }
            },
        )
        DetailsDialog.Leave -> ConfirmDialog(
            title = stringResource(R.string.groupDetails_leave_button),
            message = stringResource(R.string.groups_leave_message, model.group.name),
            confirm = stringResource(R.string.groups_leave_confirm),
            onDismiss = { setDialog(null) },
            onConfirm = {
                setDialog(null)
                work.run(owner) { groups.service(account).leave(groupId, account); withContext(Dispatchers.Main) { onBack() } }
            },
        )
        DetailsDialog.Delete -> TextDialog(
            title = stringResource(R.string.groupDetails_delete_button),
            message = stringResource(R.string.groups_delete_message, model.group.name, model.otherMembers, model.group.name),
            initial = "",
            placeholder = model.group.name,
            confirm = stringResource(R.string.groups_delete_confirm),
            destructive = true,
            onDismiss = { setDialog(null) },
            enabled = model::deleteConfirmationMatches,
            onConfirm = {
                setDialog(null)
                work.run(owner) { groups.service(account).deleteGroup(groupId, account); withContext(Dispatchers.Main) { onBack() } }
            },
        )
        null -> {}
    }
}

/** The owner's row about the group's place in Google Drive. */
sealed interface GroupDriveRow {
    data object None : GroupDriveRow
    /** The group lives in an older folder: copy it to files the members can choose. */
    data object Update : GroupDriveRow
    data class Moving(val moved: Int, val all: Int) : GroupDriveRow
}

private sealed interface DetailsDialog {
    data object Invite : DetailsDialog
    data object Rename : DetailsDialog
    data object Leave : DetailsDialog
    data object Delete : DetailsDialog
    data object CopyPersonal : DetailsDialog
    data object Merge : DetailsDialog
    data object UpdateDrive : DetailsDialog
    /** Before leave or delete: "copy to your personal account first?" */
    data class CopyFirst(val next: DetailsDialog) : DetailsDialog
    data class Done(val message: String, val next: DetailsDialog?) : DetailsDialog
}

/** The invite link goes to one person only (it holds the group key): Android's share sheet. */
private fun shareInvite(context: android.content.Context, invite: DriveGroupInvite) {
    val send = android.content.Intent(android.content.Intent.ACTION_SEND).apply {
        type = "text/plain"
        putExtra(android.content.Intent.EXTRA_TEXT, invite.url)
    }
    context.startActivity(android.content.Intent.createChooser(send, null))
}

@Composable
private fun InviteDialog(onDismiss: () -> Unit, onNext: (String) -> Unit) {
    var email by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.groups_invite_drive_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3)) {
                Text(stringResource(R.string.groups_invite_drive_message))
                OutlinedTextField(
                    value = email, onValueChange = { email = it.trim() }, singleLine = true,
                    placeholder = { Text(stringResource(R.string.groups_invite_drive_placeholder)) },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                )
            }
        },
        confirmButton = { TextButton(onClick = { onNext(email) }, enabled = email.contains('@')) { Text(stringResource(R.string.groups_invite_drive_next)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) } },
    )
}

@Composable
private fun ConfirmDialog(title: String, message: String, confirm: String, onDismiss: () -> Unit, onConfirm: () -> Unit, destructive: Boolean = true) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(message) },
        confirmButton = { TextButton(onClick = onConfirm) { Text(confirm, color = if (destructive) FinovaColors.MainRed else FinovaColors.AccentText) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) } },
    )
}

@Composable
private fun TextDialog(
    title: String,
    message: String?,
    initial: String,
    confirm: String,
    onDismiss: () -> Unit,
    enabled: (String) -> Boolean,
    onConfirm: (String) -> Unit,
    placeholder: String? = null,
    destructive: Boolean = false,
) {
    var value by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.S3)) {
                message?.let { Text(it) }
                OutlinedTextField(
                    value = value, onValueChange = { value = it }, singleLine = true,
                    placeholder = placeholder?.let { { Text(it) } },
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words),
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { onConfirm(value) }, enabled = enabled(value)) {
                Text(confirm, color = if (!enabled(value)) FinovaColors.Gray400 else if (destructive) FinovaColors.MainRed else FinovaColors.AccentText)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_cancel)) } },
    )
}

// A member's permissions (iOS `MemberPermissionsViewController`)

@Composable
fun MemberPermissionsScreen(groupId: String, memberUid: String, onBack: () -> Unit) {
    val groups = LocalContext.current.appContainer.groups
    val account = remember { groups.account() } ?: return
    val editor by produceState<PermissionsEditor?>(null) {
        value = withContext(Dispatchers.IO) {
            groups.local(account).load(groupId)?.let { PermissionsEditor(it, memberUid, account, groups.isHydrated(groupId, account)) }
        }
    }
    val model = editor ?: run { GroupPage(stringResource(R.string.groupDetails_header_title), onBack = onBack) {}; return }
    val busy = remember { mutableStateOf(false) }
    val message = remember { mutableStateOf<GroupMessage?>(null) }
    val work = rememberGroupWork(busy, message)
    var revision by remember { mutableIntStateOf(0) }
    var confirmRemove by remember { mutableStateOf(false) }
    val ownerName = remember(model) { groups.local(account).load(groupId)?.let(GroupText::ownerName) }
    MemberPermissionsContent(
        model = model, revision = revision, busy = busy.value, onBack = onBack, onChanged = { revision++ },
        onSave = { work.run(ownerName) { groups.service(account).updatePermissions(groupId, memberUid, model.permissions, account); withContext(Dispatchers.Main) { onBack() } } },
        onRemove = {
            val denied = model.removeDenied
            if (denied != null) message.value = lockMessage(GroupText.denied(denied, GroupAction.RemoveMember(memberUid), ownerName))
            else confirmRemove = true
        },
    )
    if (confirmRemove) {
        ConfirmDialog(
            title = stringResource(R.string.permissions_removeMember_button),
            message = stringResource(R.string.groups_permissions_remove_message, model.memberName),
            confirm = stringResource(R.string.permissions_removeMember_button),
            onDismiss = { confirmRemove = false },
            onConfirm = {
                confirmRemove = false
                work.run(ownerName) { groups.service(account).removeMember(groupId, memberUid, account); withContext(Dispatchers.Main) { onBack() } }
            },
        )
    }
    GroupMessageDialog(message)
}

@Composable
private fun SwitchRow(title: String, checked: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit) {
    ListItem(
        headlineContent = { Text(title, style = FinovaType.TextSM, color = if (enabled) FinovaColors.Gray700 else FinovaColors.Gray500) },
        trailingContent = {
            Switch(checked = checked, onCheckedChange = onChange, enabled = enabled, colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta))
        },
        colors = rowColors,
    )
}


/** The member permissions body (also drawn by the screenshot tests). */
@Composable
fun MemberPermissionsContent(
    model: PermissionsEditor, revision: Int, busy: Boolean, onBack: () -> Unit,
    onChanged: () -> Unit, onSave: () -> Unit, onRemove: () -> Unit,
) {
    @Suppress("UNUSED_EXPRESSION") revision // read: the switches below follow every change
    GroupPage(model.memberName, onBack = onBack, busy = busy) {
        GroupSectionTitle(stringResource(R.string.groups_permissions_presets))
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2), modifier = Modifier.padding(horizontal = Spacing.S2)) {
            GroupPreset.entries.forEach { preset ->
                FilterChip(
                    selected = model.preset == preset,
                    onClick = { model.apply(preset); onChanged() },
                    enabled = model.canEdit,
                    label = { Text(stringResource(preset.title)) },
                )
            }
        }
        GroupFooter(stringResource(R.string.groups_permissions_presets_footer))
        com.arthurrios.finova.domain.groups.GroupDataKind.entries.forEach { kind ->
            GroupSectionTitle(stringResource(PermissionsEditor.kindTitle(kind)))
            GroupCard {
                PermissionsEditor.dataSwitches.filter { it.kind == kind }.forEach { item ->
                    SwitchRow(stringResource(PermissionsEditor.actionTitle(item.action)), model.isOn(item), model.canEdit) { model.set(item, it); onChanged() }
                }
            }
            if (kind == com.arthurrios.finova.domain.groups.GroupDataKind.CARDS) GroupFooter(stringResource(R.string.groups_permissions_cards_footer))
        }
        GroupSectionTitle(stringResource(R.string.permissions_section_group))
        GroupCard {
            SwitchRow(stringResource(R.string.groups_permissions_invite), model.permissions.canInvite, model.canEdit) { model.setCanInvite(it); onChanged() }
            SwitchRow(stringResource(R.string.groups_permissions_removeMembers), model.permissions.canRemoveMembers, model.canEdit) { model.setCanRemoveMembers(it); onChanged() }
        }
        Button(
            onClick = onSave,
            enabled = model.canEdit && model.hasChanges && !busy,
            colors = ButtonDefaults.buttonColors(containerColor = FinovaColors.MainMagenta),
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.groups_save)) }
        GroupCard {
            ActionRow(stringResource(R.string.permissions_removeMember_button), Icons.Outlined.Delete, locked = model.removeDenied != null, tint = FinovaColors.MainRed, onClick = onRemove)
        }
        GroupFooter(stringResource(R.string.groups_permissions_remove_footer))
    }
}