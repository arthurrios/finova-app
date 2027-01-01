package com.arthurrios.finova.ui.groups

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
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ExitToApp
import androidx.compose.material.icons.outlined.AddCircle
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.PersonAdd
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
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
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

// Join (iOS `GroupJoinViewController`)

/** Where the join screen is. */
sealed interface JoinState {
    data object Invited : JoinState
    data class Joining(val downloaded: Int) : JoinState
    data class Failed(val message: Text) : JoinState
    /** Back in a group this person left: it opens when the owner's phone answers. */
    data object Waiting : JoinState
}

@Composable
fun GroupJoinScreen(link: String, onClose: () -> Unit, onJoined: (String) -> Unit) {
    val container = LocalContext.current.appContainer
    val groups = container.groups
    val invite = remember(link) { DriveGroupInvite.parse(link) }
    val busy = remember { mutableStateOf(false) }
    val message = remember { mutableStateOf<GroupMessage?>(null) }
    val work = rememberGroupWork(busy, message)
    val askAlerts = rememberGroupAlertsPermissionAsk()
    val scope = rememberCoroutineScope()
    var state by remember { mutableStateOf<JoinState>(JoinState.Invited) }
    if (invite == null) {
        AlertDialog(
            onDismissRequest = onClose,
            title = { Text(stringResource(R.string.groups_error_title)) },
            text = { Text(stringResource(R.string.groups_join_error_drive)) },
            confirmButton = { TextButton(onClick = onClose) { Text(stringResource(android.R.string.ok)) } },
        )
        return
    }
    GroupJoinContent(
        groupName = invite.groupName, ownerName = invite.ownerName, state = state, busy = busy.value, onClose = onClose,
        onJoin = {
            val account = groups.account()
            if (account == null) { state = JoinState.Failed(Text(R.string.groups_join_error_signIn)); return@GroupJoinContent }
            state = JoinState.Joining(0)
            work.run(stopped = { state = JoinState.Invited }) {
                try {
                    groups.service(account).join(invite, account, groups.myName())
                } catch (e: com.arthurrios.finova.domain.groups.DriveSlotException.NotAllPicked) {
                    throw e // Google's file list first, then the join runs again
                } catch (e: Exception) {
                    withContext(Dispatchers.Main) { state = JoinState.Failed(GroupErrors.joinMessage(e)) }
                    return@run
                }
                val isIn = groups.local(account).load(invite.groupId)?.activeMember(account) != null
                withContext(Dispatchers.Main) {
                    askAlerts()
                    if (!isIn) {
                        container.activeSpace().openLater(invite.groupId)
                        state = JoinState.Waiting
                        return@withContext
                    }
                    onJoined(invite.groupId)
                }
            }
            // The first full pull can be long: show how many rows are on this phone so far.
            scope.launch {
                while (state is JoinState.Joining) {
                    kotlinx.coroutines.delay(300)
                    val count = withContext(Dispatchers.IO) { runCatching { groups.local(account).syncStore(invite.groupId, account).liveRowCount() }.getOrDefault(0) }
                    if (state is JoinState.Joining) state = JoinState.Joining(count)
                }
            }
        },
    )
    GroupMessageDialog(message)
    if (state == JoinState.Waiting) {
        AlertDialog(
            onDismissRequest = onClose,
            title = { Text(stringResource(R.string.groups_join_done)) },
            text = { Text(stringResource(R.string.groups_join_waiting, invite.groupName, invite.ownerName.ifEmpty { stringResource(R.string.groups_denied_theOwner) })) },
            confirmButton = { TextButton(onClick = onClose) { Text(stringResource(android.R.string.ok)) } },
        )
    }
}

/** The join screen body (also drawn by the screenshot tests). */
@Composable
fun GroupJoinContent(groupName: String, ownerName: String, state: JoinState, busy: Boolean, onJoin: () -> Unit, onClose: () -> Unit) {
    val owner = ownerName.ifEmpty { stringResource(R.string.groups_denied_theOwner) }
    GroupPage(stringResource(R.string.groups_join_title, groupName), onBack = onClose, busy = busy) {
        Text(
            if (ownerName.isEmpty()) stringResource(R.string.groups_join_subtitle_noOwner) else stringResource(R.string.groups_join_subtitle, ownerName),
            style = FinovaType.TitleSM, color = FinovaColors.Gray700,
        )
        GroupCard {
            listOf(
                stringResource(R.string.groups_join_privacy_personal),
                stringResource(R.string.groups_join_privacy_transparent),
                stringResource(R.string.groups_join_privacy_drive, owner),
                stringResource(R.string.groups_privacy_syncAndAlerts),
            ).forEach { line ->
                Text("•  $line", style = FinovaType.TextSM, color = FinovaColors.Gray600, modifier = Modifier.padding(horizontal = Spacing.S4, vertical = Spacing.S1))
            }
        }
        when (val now = state) {
            is JoinState.Joining -> Text(
                if (now.downloaded == 0) stringResource(R.string.groups_join_progress_start) else stringResource(R.string.groups_join_progress_count, now.downloaded),
                style = FinovaType.TextSM, color = FinovaColors.Gray600,
            )
            is JoinState.Failed -> Text(text(now.message), style = FinovaType.TextSM, color = FinovaColors.MainRed)
            JoinState.Invited, JoinState.Waiting -> {}
        }
        Button(
            onClick = onJoin,
            enabled = !busy,
            colors = ButtonDefaults.buttonColors(containerColor = FinovaColors.MainMagenta),
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.groups_join_button)) }
        TextButton(onClick = onClose, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
            Text(stringResource(R.string.groups_join_later), color = FinovaColors.Gray700)
        }
    }
}
