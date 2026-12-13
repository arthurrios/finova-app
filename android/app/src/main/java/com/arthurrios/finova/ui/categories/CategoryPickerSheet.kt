package com.arthurrios.finova.ui.categories

import androidx.annotation.StringRes
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.paywall.newCategoryAllowed
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.ui.components.FinovaTextField
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.dashboard.tint
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing

/**
 * The category input of a form: looks like a text field and opens [CategoryPickerSheet].
 * [options] null = every pickable category (system ones left out, [selected] kept even if hidden).
 */
@Composable
fun CategoryPickerField(
    selected: TransactionCategory?,
    @StringRes placeholder: Int,
    modifier: Modifier = Modifier,
    isError: Boolean = false,
    enabled: Boolean = true,
    options: List<TransactionCategory>? = null,
    type: TransactionType = TransactionType.Expense,
    onSelect: (TransactionCategory) -> Unit,
) {
    var open by rememberSaveable { mutableStateOf(false) }
    FinovaTextField(
        value = selected?.displayName().orEmpty(),
        onValueChange = {},
        placeholder = stringResource(placeholder),
        isError = isError,
        enabled = enabled,
        leadingIcon = selected?.icon(type) ?: R.drawable.ic_tag,
        onClick = { if (enabled) open = true },
        modifier = modifier,
    )
    if (open) {
        CategoryPickerSheet(
            selected = selected,
            options = options,
            type = type,
            onSelect = {
                open = false
                onSelect(it)
            },
            onDismiss = { open = false },
        )
    }
}

/**
 * Port of the iOS CategoryPickerViewController: "New category…" on top, then the user's own
 * categories, then the defaults, with a search field. A new category is picked as soon as it saves.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CategoryPickerSheet(
    selected: TransactionCategory?,
    options: List<TransactionCategory>? = null,
    type: TransactionType = TransactionType.Expense,
    onSelect: (TransactionCategory) -> Unit,
    onDismiss: () -> Unit,
) {
    val rows by CategoryCatalog.flow.collectAsState()
    var query by rememberSaveable { mutableStateOf("") }
    var creating by rememberSaveable { mutableStateOf(false) }
    val pickerContext = androidx.compose.ui.platform.LocalContext.current
    val context = LocalContext.current

    val all = remember(rows, options, selected) {
        options ?: CategoryCatalog.pickable(including = selected)
    }
    val folded = CategoryCatalog.fold(query)
    val shown = if (folded.isEmpty()) all else all.filter {
        CategoryCatalog.fold(it.displayName(context)).contains(folded)
    }
    val yours = shown.filter { !it.isBuiltIn }
    val defaults = shown.filter { it.isBuiltIn }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = FinovaColors.SheetSurface,
    ) {
        Text(
            stringResource(R.string.categories_picker_title),
            style = FinovaType.TitleSM,
            color = FinovaColors.Gray700,
            modifier = Modifier.padding(horizontal = Spacing.S5),
        )
        FinovaTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = stringResource(R.string.categories_picker_search),
            leadingIcon = R.drawable.ic_search,
            clearable = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = Spacing.S5, vertical = Spacing.S3),
        )
        LazyColumn(Modifier.fillMaxWidth().fillMaxHeight(0.85f).navigationBarsPadding()) {
            item("new") {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable(role = Role.Button) { if (newCategoryAllowed(pickerContext)) creating = true }
                        .padding(horizontal = Spacing.S5, vertical = Spacing.S3),
                ) {
                    Icon(Icons.Filled.Add, null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(22.dp))
                    Spacer(Modifier.width(Spacing.S3))
                    Text(stringResource(R.string.categories_new), style = FinovaType.TextSMBold, color = FinovaColors.AccentText)
                }
            }
            if (yours.isNotEmpty()) {
                item("yours") { SectionTitle(R.string.categories_section_yours) }
                items(yours, key = { "y" + it.key }) { PickerRow(it, it == selected, type) { onSelect(it) } }
            }
            if (defaults.isNotEmpty()) {
                item("defaults") { SectionTitle(R.string.categories_section_defaults) }
                items(defaults, key = { "d" + it.key }) { PickerRow(it, it == selected, type) { onSelect(it) } }
            }
        }
    }

    if (creating) {
        CategoryEditSheet(
            editing = null,
            initialName = query.trim(),
            onDismiss = { creating = false },
            onSaved = {
                creating = false
                onSelect(it)
            },
        )
    }
}

@Composable
internal fun SectionTitle(@StringRes title: Int) {
    Text(
        stringResource(title).uppercase(),
        style = FinovaType.TextXS,
        color = FinovaColors.Gray500,
        modifier = Modifier.padding(start = Spacing.S5, end = Spacing.S5, top = Spacing.S4, bottom = Spacing.S1),
    )
}

@Composable
private fun PickerRow(category: TransactionCategory, isSelected: Boolean, type: TransactionType, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = Spacing.S5, vertical = Spacing.S3),
    ) {
        Icon(painterResource(category.icon(type)), null, tint = category.tint, modifier = Modifier.size(22.dp))
        Text(category.displayName(), style = FinovaType.Input, color = FinovaColors.Gray700, modifier = Modifier.weight(1f))
        if (isSelected) Icon(Icons.Filled.Check, null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(20.dp))
    }
}
