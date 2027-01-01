package com.arthurrios.finova.ui.groups

import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.coachMarkTarget
import com.arthurrios.finova.ui.coachmarks.CoachMarkSheet
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddCircle
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** One row of the space switcher (iOS `SpaceSwitcherViewController.Row`). */
data class SpaceRow(val groupId: String?, val name: String?, val memberCount: Int)

object SpaceSwitcherRows {
    /** Personal first, then every group this login is an active member of, by name. */
    fun rows(account: String?, groups: List<FamilyGroup>): List<SpaceRow> {
        val personal = SpaceRow(null, null, 0)
        account ?: return listOf(personal)
        return listOf(personal) + groups
            .filter { it.activeMember(account) != null }
            .sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
            .map { SpaceRow(it.id, it.name, it.activeMembers.size) }
    }
}

/** The active space's name under the greeting (iOS `DashboardView.setSpaceTitle`). */
@Composable
fun rememberSpaceTitle(): String {
    val container = LocalContext.current.appContainer
    val space by container.activeSpace().space.collectAsStateWithLifecycle()
    val version by container.groups.changes.collectAsStateWithLifecycle()
    val personal = stringResource(R.string.dashboard_context_personal)
    val name by produceState<String?>(null, space.groupId, version) {
        value = space.groupId?.let { id ->
            withContext(Dispatchers.IO) { runCatching { container.groups.local(container.currentUid()).load(id)?.name }.getOrNull() }
        }
    }
    return name ?: personal
}

/**
 * The space switcher (iOS `SpaceSwitcherViewController`, a sheet): Personal, then each group with
 * its members and place, a check on the active one, and Create group. A tap switches the whole app.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SpaceSwitcherSheet(onDismiss: () -> Unit, onCreateGroup: () -> Unit, onOpenGroup: (String) -> Unit) {
    val container = LocalContext.current.appContainer
    val active by container.activeSpace().space.collectAsStateWithLifecycle()
    val rows = SpaceSwitcherRows.rows(container.groups.account(), rememberGroups())
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)) { CoachMarkSheet {
        SpaceSwitcherList(
            rows = rows, activeGroupId = active.groupId,
            onPick = { container.activeSpace().switchTo(it); onDismiss() },
            onInfo = { onDismiss(); onOpenGroup(it) },
            onCreate = { onDismiss(); onCreateGroup() },
        )
    } }
}

/** The switcher sheet's content (also drawn by the screenshot tests). */
@Composable
fun SpaceSwitcherList(rows: List<SpaceRow>, activeGroupId: String?, onPick: (String?) -> Unit, onInfo: (String) -> Unit, onCreate: () -> Unit) {
    val drive = stringResource(R.string.groups_switcher_drive)
    run {
        Column(Modifier.navigationBarsPadding().padding(bottom = Spacing.S4)) {
            Text(
                stringResource(R.string.groups_switcher_title),
                style = FinovaType.TitleSM,
                color = FinovaColors.Gray700,
                modifier = Modifier.padding(horizontal = Spacing.S5, vertical = Spacing.S3),
            )
            val firstGroup = rows.firstOrNull { it.groupId != null }?.groupId
            rows.forEach { row ->
                val selected = row.groupId == activeGroupId
                ListItem(
                    headlineContent = { Text(row.name ?: stringResource(R.string.dashboard_context_personal), style = FinovaType.TextSMBold) },
                    supportingContent = row.groupId?.let { { Text(text(GroupText.membersLine(row.memberCount)) + " · " + drive, style = FinovaType.TextXS) } },
                    leadingContent = {
                        Icon(if (row.groupId == null) Icons.Outlined.Person else Icons.Outlined.Groups, null, tint = FinovaColors.MainMagenta)
                    },
                    trailingContent = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (selected) Icon(Icons.Outlined.Check, null, tint = FinovaColors.MainMagenta)
                            // On the active group too, or a person in one group could not open it from here.
                            if (row.groupId != null) IconButton(
                                onClick = { onInfo(row.groupId) },
                                modifier = Modifier.coachMarkTarget(CoachMarkTarget.SpacesInfo, enabled = row.groupId == firstGroup),
                            ) {
                                Icon(Icons.Outlined.Info, stringResource(R.string.groupDetails_header_title), tint = FinovaColors.MainMagenta)
                            }
                        }
                    },
                    modifier = Modifier.coachMarkTarget(CoachMarkTarget.SpacesList, enabled = row.groupId == null).clickable { onPick(row.groupId) },
                )
            }
            HorizontalDivider()
            ListItem(
                headlineContent = { Text(stringResource(R.string.groups_switcher_create), style = FinovaType.TextSMBold, color = FinovaColors.MainMagenta) },
                leadingContent = { Icon(Icons.Outlined.AddCircle, null, tint = FinovaColors.MainMagenta) },
                modifier = Modifier.coachMarkTarget(CoachMarkTarget.SpacesCreate).clickable(onClick = onCreate),
            )
        }
    }
}
