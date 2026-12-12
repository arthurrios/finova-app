package com.arthurrios.finova.ui.categories

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.paywall.newCategoryAllowed
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.model.CategoryCatalog
import com.arthurrios.finova.domain.model.CategoryEntry
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.dashboard.label
import com.arthurrios.finova.ui.dashboard.tint
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.launch

/**
 * Settings → Categories. Port of the iOS CategoriesListViewController: the user's own categories,
 * then the defaults, then the hidden ones. Tap edits; the row menu moves, hides, shows or deletes
 * (Material has no swipe actions with labels, so the menu stands in for the iOS swipe).
 */
@Composable
fun CategoriesScreen(onBack: () -> Unit) {
    val rows by CategoryCatalog.flow.collectAsState()
    val live = rows.filter { !it.isDeleted }
    val shown = live.filter { !it.isHidden }
    val yours = shown.filter { !it.isBuiltIn }
    val defaults = shown.filter { it.isBuiltIn }
    val hidden = live.filter { it.isHidden }
    var editing by remember { mutableStateOf<TransactionCategory?>(null) }
    var creating by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<TransactionCategory?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    fun move(entry: CategoryEntry, by: Int) {
        val order = live.map { it.category }.toMutableList()
        // Move within its own group of shown rows, so a step is always visible.
        val group = (if (entry.isBuiltIn) defaults else yours).map { it.category }
        val at = group.indexOf(entry.category)
        val target = group.getOrNull(at + by) ?: return
        val from = order.indexOf(entry.category)
        val to = order.indexOf(target)
        order.removeAt(from)
        order.add(to, entry.category)
        scope.launch { runCatching { context.appContainer.categoryRepository().reorder(order) } }
    }

    fun setHidden(category: TransactionCategory, hide: Boolean) {
        scope.launch { runCatching { context.appContainer.categoryRepository().setHidden(category, hide) } }
    }

    Box(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        Column(Modifier.fillMaxSize()) {
            ScreenHeader(title = stringResource(R.string.categories_title), subtitle = null, onBack = onBack)
            LazyColumn(Modifier.weight(1f).navigationBarsPadding()) {
                item("yours") { SectionTitle(R.string.categories_section_yours) }
                if (yours.isEmpty()) {
                    item("empty") {
                        Text(
                            stringResource(R.string.categories_footer_empty),
                            style = FinovaType.TextXS, color = FinovaColors.Gray500,
                            modifier = Modifier.padding(horizontal = Spacing.S5, vertical = Spacing.S2),
                        )
                    }
                }
                items(yours, key = { "y" + it.category.key }) { entry ->
                    ListRow(entry, yours, onEdit = { editing = entry.category }, onMove = { move(entry, it) },
                        onHide = { setHidden(entry.category, true) }, onDelete = { deleting = entry.category })
                }
                item("defaults") { SectionTitle(R.string.categories_section_defaults) }
                items(defaults, key = { "d" + it.category.key }) { entry ->
                    ListRow(entry, defaults, onEdit = { editing = entry.category }, onMove = { move(entry, it) },
                        onHide = { setHidden(entry.category, true) }, onDelete = null)
                }
                if (hidden.isNotEmpty()) {
                    item("hidden") { SectionTitle(R.string.categories_section_hidden) }
                    items(hidden, key = { "h" + it.category.key }) { entry ->
                        ListRow(entry, hidden, onEdit = { editing = entry.category }, onMove = null,
                            onShow = { setHidden(entry.category, false) },
                            onDelete = if (entry.isBuiltIn) null else ({ deleting = entry.category }))
                    }
                }
                item("footer") {
                    Text(
                        stringResource(R.string.categories_footer_android),
                        style = FinovaType.TextXS, color = FinovaColors.Gray500,
                        modifier = Modifier.padding(Spacing.S5).padding(bottom = 72.dp),
                    )
                }
            }
        }
        FloatingActionButton(
            onClick = { if (newCategoryAllowed(context)) creating = true },
            containerColor = FinovaColors.AccentFill,
            contentColor = FinovaColors.TextOnColor,
            modifier = Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(Spacing.S5),
        ) { Icon(Icons.Filled.Add, contentDescription = stringResource(R.string.categories_new_title)) }
    }

    if (creating) CategoryEditSheet(editing = null, onDismiss = { creating = false }, onSaved = { creating = false })
    editing?.let { category ->
        CategoryEditSheet(editing = category, onDismiss = { editing = null }, onSaved = { editing = null })
    }
    deleting?.let { category -> DeleteCategoryFlow(category) { deleting = null } }
}

@Composable
private fun ListRow(
    entry: CategoryEntry,
    group: List<CategoryEntry>,
    onEdit: () -> Unit,
    onMove: ((Int) -> Unit)?,
    onHide: (() -> Unit)? = null,
    onShow: (() -> Unit)? = null,
    onDelete: (() -> Unit)?,
) {
    val category = entry.category
    var menu by remember { mutableStateOf(false) }
    val index = group.indexOf(entry)
    val defaultName = entry.builtIn?.takeIf { !entry.customName.isNullOrBlank() }?.let { stringResource(it.label) }
    Column(Modifier.background(FinovaColors.Gray100)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
            modifier = Modifier
                .fillMaxWidth()
                .clickable(onClick = onEdit)
                .padding(start = Spacing.S5, end = Spacing.S1, top = Spacing.S2, bottom = Spacing.S2)
                .alpha(if (entry.isHidden) 0.55f else 1f),
        ) {
            Icon(painterResource(category.icon(TransactionType.Expense)), null, tint = category.tint, modifier = Modifier.size(22.dp))
            Column(Modifier.weight(1f)) {
                Text(category.displayName(), style = FinovaType.Input, color = FinovaColors.Gray700)
                if (defaultName != null) {
                    Text(stringResource(R.string.categories_defaultName_format, defaultName), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                }
            }
            Box {
                IconButton(onClick = { menu = true }) {
                    Icon(Icons.Filled.MoreVert, contentDescription = null, tint = FinovaColors.Gray500)
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = FinovaColors.SheetSurface) {
                    if (onMove != null && index > 0) {
                        DropdownMenuItem(text = { Text(stringResource(R.string.categories_move_up)) }, onClick = { menu = false; onMove(-1) })
                    }
                    if (onMove != null && index in 0 until group.lastIndex) {
                        DropdownMenuItem(text = { Text(stringResource(R.string.categories_move_down)) }, onClick = { menu = false; onMove(1) })
                    }
                    if (onHide != null && category !in CategoryCatalog.neverHidden) {
                        DropdownMenuItem(text = { Text(stringResource(R.string.categories_hide)) }, onClick = { menu = false; onHide() })
                    }
                    if (onShow != null) {
                        DropdownMenuItem(text = { Text(stringResource(R.string.categories_show)) }, onClick = { menu = false; onShow() })
                    }
                    if (onDelete != null) {
                        DropdownMenuItem(text = { Text(stringResource(R.string.categories_delete), color = FinovaColors.MainRed) }, onClick = { menu = false; onDelete() })
                    }
                }
            }
        }
        HorizontalDivider(color = FinovaColors.Gray200)
    }
}
