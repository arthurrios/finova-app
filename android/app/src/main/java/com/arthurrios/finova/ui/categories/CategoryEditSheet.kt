package com.arthurrios.finova.ui.categories

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.repo.CategoryWriteException
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.model.CategoryNameError
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.tags.AllocationTagPalette
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.dashboard.CategoryIconLibrary
import com.arthurrios.finova.ui.dashboard.categoryName
import com.arthurrios.finova.ui.dashboard.label
import com.arthurrios.finova.ui.tags.inkColor
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.launch

/** The name each live category shows on screen, for the duplicate check. */
internal fun shownNameOf(context: Context): (com.arthurrios.finova.domain.model.CategoryEntry) -> String =
    { entry -> categoryName(entry.category, entry, context) }

/**
 * Port of the iOS CategoryEditViewController: name, icon and colour, for a new category
 * ([editing] null) or an existing one. A built-in shows its default name as the placeholder;
 * leaving the field empty keeps (or resets to) that name.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun CategoryEditSheet(
    editing: TransactionCategory?,
    onDismiss: () -> Unit,
    onSaved: (TransactionCategory) -> Unit,
    initialName: String = "",
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val entry = remember(editing) { editing?.let(CategoryCatalog::entry) }
    val builtIn = editing?.builtIn
    val defaultName = builtIn?.let { stringResource(it.label) }

    var name by rememberSaveable { mutableStateOf(entry?.customName ?: initialName) }
    var iconAsset by rememberSaveable {
        mutableStateOf(entry?.iconAsset ?: builtIn?.let(CategoryIconLibrary::defaultAsset))
    }
    var iconSearch by rememberSaveable { mutableStateOf("") }
    var colorIndex by rememberSaveable { mutableStateOf(entry?.colorIndex) }
    var error by remember { mutableStateOf<String?>(null) }
    var hiddenTwin by remember { mutableStateOf<TransactionCategory?>(null) }
    var saving by remember { mutableStateOf(false) }

    val errorEmpty = stringResource(R.string.categories_error_empty)
    val errorTooLong = stringResource(R.string.categories_error_tooLong)
    val errorDuplicate = stringResource(R.string.categories_error_duplicate)
    val errorDuplicateHidden = stringResource(R.string.categories_error_duplicateHidden)
    val errorLimit = stringResource(R.string.categories_error_limit)
    val errorSave = stringResource(R.string.categories_error_save)

    fun save() {
        if (saving) return
        saving = true
        error = null
        hiddenTwin = null
        scope.launch {
            val repo = context.appContainer.categoryRepository()
            // The default icon of a built-in is stored as "no choice", so a later icon update follows.
            val icon = iconAsset.takeUnless { builtIn != null && it == CategoryIconLibrary.defaultAsset(builtIn) }
            val result = runCatching {
                if (editing == null) {
                    repo.create(name, icon, colorIndex, language = null, shownName = shownNameOf(context))
                } else {
                    repo.update(editing, name, icon, colorIndex, language = null, defaultName = defaultName, shownName = shownNameOf(context))
                    editing
                }
            }
            saving = false
            result.onSuccess(onSaved).onFailure { failure ->
                error = when (failure) {
                    is CategoryCatalog.NameException -> when (val e = failure.error) {
                        CategoryNameError.Empty -> errorEmpty
                        CategoryNameError.TooLong -> errorTooLong
                        is CategoryNameError.Duplicate -> if (e.isHidden) {
                            hiddenTwin = e.existing
                            errorDuplicateHidden
                        } else errorDuplicate
                    }
                    is CategoryWriteException.LimitReached -> errorLimit
                    else -> errorSave
                }
            }
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = FinovaColors.SheetSurface,
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f, fill = false)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = Spacing.S5, vertical = Spacing.S2),
        ) {
            Text(
                stringResource(if (editing == null) R.string.categories_new_title else R.string.categories_edit_title),
                style = FinovaType.TitleMD,
                color = FinovaColors.Gray700,
            )
            Label(R.string.categories_edit_name)
            FinovaTextField(
                value = name,
                onValueChange = {
                    name = it.take(CategoryCatalog.MAX_NAME_LENGTH)
                    error = null
                    hiddenTwin = null
                },
                placeholder = defaultName ?: stringResource(R.string.categories_edit_name_placeholder),
                isError = error != null,
                modifier = Modifier.fillMaxWidth(),
            )
            if (defaultName != null) {
                Text(stringResource(R.string.categories_edit_defaultName_format, defaultName), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }
            Label(R.string.categories_edit_icon)
            FinovaTextField(
                value = iconSearch,
                onValueChange = { iconSearch = it },
                placeholder = stringResource(R.string.icons_picker_search),
                modifier = Modifier.fillMaxWidth(),
            )
            val iconGroups = remember(iconSearch, context) { CategoryIconLibrary.search(iconSearch) { context.getString(it.title) } }
            if (iconGroups.isEmpty()) {
                Text(stringResource(R.string.icons_picker_empty), style = FinovaType.TextSM, color = FinovaColors.Gray500)
            }
            iconGroups.forEach { group ->
            Text(stringResource(group.title), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(Spacing.S2), verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                group.icons.forEach { (asset, drawable) ->
                    val chosen = asset == iconAsset
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(44.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (chosen) FinovaColors.LowMagenta else FinovaColors.Gray200)
                            .border(1.dp, if (chosen) FinovaColors.MainMagenta else Color.Transparent, RoundedCornerShape(8.dp))
                            .clickable { iconAsset = asset },
                    ) {
                        Icon(painterResource(drawable), null, tint = tintFor(colorIndex), modifier = Modifier.size(22.dp))
                    }
                }
            }
            }

            Label(R.string.categories_edit_color)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(Spacing.S3), verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                Swatch(FinovaColors.MainMagenta, chosen = colorIndex == null) { colorIndex = null }
                AllocationTagPalette.entries.forEachIndexed { index, entry ->
                    Swatch(entry.inkColor, chosen = colorIndex == index) { colorIndex = index }
                }
            }
            if (colorIndex == null) {
                Text(stringResource(R.string.categories_edit_color_default), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }

        }
        // Pinned under the icon list, with the error beside it: at the end of the 180 icons the
        // button slid off screen, and a refused save showed its reason out of sight at the top.
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S2),
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = Spacing.S5, vertical = Spacing.S3),
        ) {
            error?.let { message ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(message, style = FinovaType.TextXS, color = FinovaColors.MainRed, modifier = Modifier.weight(1f))
                    hiddenTwin?.let { twin ->
                        TextButton(onClick = {
                            scope.launch {
                                runCatching { context.appContainer.categoryRepository().setHidden(twin, false) }
                                    .onSuccess { onSaved(twin) }
                            }
                        }) { Text(stringResource(R.string.categories_error_showAgain), color = FinovaColors.AccentText) }
                    }
                }
            }
            FinovaButton(
                text = stringResource(R.string.categories_save),
                onClick = ::save,
                loading = saving,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

private fun tintFor(colorIndex: Int?): Color =
    colorIndex?.takeIf { it in AllocationTagPalette.entries.indices }?.let { AllocationTagPalette.entries[it].inkColor }
        ?: FinovaColors.MainMagenta

@Composable
private fun Label(id: Int) {
    Text(stringResource(id), style = FinovaType.TitleXS, color = FinovaColors.Gray600, modifier = Modifier.padding(top = Spacing.S2))
}

@Composable
private fun Swatch(color: Color, chosen: Boolean, onClick: () -> Unit) {
    Box(
        Modifier
            .size(32.dp)
            .border(2.dp, if (chosen) FinovaColors.Gray700 else Color.Transparent, CircleShape)
            .padding(4.dp)
            .clip(CircleShape)
            .background(color)
            .clickable(onClick = onClick),
    )
}

/** Hide a category, or ask: used categories cannot be deleted (plan Q2: offer Hide instead). */
@Composable
fun DeleteCategoryFlow(category: TransactionCategory, onDone: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var inUse by remember { mutableStateOf<Int?>(null) }
    var started by remember { mutableStateOf(false) }
    if (!started) {
        started = true
        scope.launch {
            runCatching { context.appContainer.categoryRepository().delete(category) }
                .onSuccess { onDone() }
                .onFailure { failure ->
                    if (failure is CategoryWriteException.InUse) inUse = failure.count else onDone()
                }
        }
    }
    inUse?.let { count ->
        AlertDialog(
            onDismissRequest = onDone,
            title = { Text(pluralStringResource(R.plurals.categories_delete_inUse_title, count, categoryName(category, CategoryCatalog.entry(category), context), count)) },
            text = { Text(stringResource(R.string.categories_delete_inUse_body)) },
            confirmButton = {
                TextButton(onClick = {
                    scope.launch {
                        runCatching { context.appContainer.categoryRepository().setHidden(category, true) }
                        onDone()
                    }
                }) { Text(stringResource(R.string.categories_hide), color = FinovaColors.AccentText) }
            },
            dismissButton = { TextButton(onClick = onDone) { Text(stringResource(R.string.alert_cancel)) } },
            containerColor = FinovaColors.SheetSurface,
        )
    }
}
