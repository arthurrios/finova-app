package com.arthurrios.finova.ui.groups

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.family.FamilyNote
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The group on screen when it gets nothing more until this person chooses its files. Null otherwise. */
@Composable
fun rememberWaitsForFiles(): String? {
    val container = LocalContext.current.appContainer
    val space by container.activeSpace().space.collectAsStateWithLifecycle()
    val groupId = space.groupId ?: return null
    val version by container.groups.changes.collectAsStateWithLifecycle()
    val waits by produceState(false, groupId, version) {
        value = withContext(Dispatchers.IO) {
            runCatching { container.groups.account()?.let { container.groups.waitsForFiles(groupId, it) } }.getOrNull() == true
        }
    }
    return groupId.takeIf { waits }
}

/** Home: what to do, and the button that does it. [partOf]: the owner who chose what this person sees. */
@Composable
fun GroupFilesStep(groupId: String, partOf: String?) {
    val groups = LocalContext.current.appContainer.groups
    val busy = remember { mutableStateOf(false) }
    val message = remember { mutableStateOf<GroupMessage?>(null) }
    val work = rememberGroupWork(busy, message)
    GroupFilesStepContent(partOf, busy.value) {
        val account = groups.account()
        if (account != null) work.run(partOf) { groups.chooseFiles(groupId, account) }
    }
    GroupMessageDialog(message)
}

@Composable
internal fun GroupFilesStepContent(partOf: String?, busy: Boolean, onChoose: () -> Unit) {
    Column(
        Modifier.fillMaxWidth().padding(start = Spacing.S4, end = Spacing.S4, top = Spacing.S4),
        verticalArrangement = Arrangement.spacedBy(Spacing.S3),
    ) {
        FamilyNote(
            if (partOf != null) stringResource(R.string.family_space_files_part, partOf) else stringResource(R.string.family_space_files_group),
            Icons.Outlined.Checklist, warning = true,
        )
        FinovaButton(stringResource(R.string.family_space_files_choose), onClick = onChoose, loading = busy)
    }
}
