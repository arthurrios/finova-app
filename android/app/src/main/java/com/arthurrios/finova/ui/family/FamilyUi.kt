package com.arthurrios.finova.ui.family

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.groups.FamilyAccess
import com.arthurrios.finova.domain.groups.FamilyPreset
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.groups.GroupAvatar
import com.arthurrios.finova.ui.groups.GroupText
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing

/*
 * Pieces the "what each person sees" screens share (port of iOS `FamilyUI.swift`): the row of people, the
 * choice chips, a card of rows, and the note with an icon.
 */

/** A coloured note with an icon: magenta to explain, amber to wait or to warn. */
@Composable
fun FamilyNote(text: String, icon: ImageVector, warning: Boolean = false) {
    val color = if (warning) FinovaColors.WarningAmber else FinovaColors.AccentText
    Row(
        horizontalArrangement = Arrangement.spacedBy(Spacing.S2),
        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.Large))
            .background(if (warning) FinovaColors.LowAmber else FinovaColors.LowMagenta).padding(Spacing.S4),
    ) {
        Icon(icon, contentDescription = null, tint = color, modifier = Modifier.size(20.dp))
        Text(text, style = FinovaType.TextSM, color = color, modifier = Modifier.weight(1f))
    }
}

@Composable
fun FamilySmallText(text: String, color: Color = FinovaColors.Gray500) {
    Text(text, style = FinovaType.TextXS, color = color, modifier = Modifier.padding(horizontal = Spacing.S1))
}

/** Rows in a rounded card, with a line between them. */
@Composable
fun FamilyCardOf(rows: List<@Composable () -> Unit>, modifier: Modifier = Modifier, /** The row with the small grey gap over it. */ gapOver: Int? = null) {
    val shape = RoundedCornerShape(CornerRadius.ExtraLarge)
    Column(modifier.fillMaxWidth().clip(shape).background(FinovaColors.Gray100).border(1.dp, FinovaColors.Gray300, shape)) {
        rows.forEachIndexed { index, row ->
            if (index > 0) HorizontalDivider(color = FinovaColors.Gray300)
            if (index == gapOver) com.arthurrios.finova.ui.dashboard.PastGap()
            row()
        }
    }
}

@Composable
fun FamilyPadded(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().padding(Spacing.S4), verticalArrangement = Arrangement.spacedBy(Spacing.S3), content = content)
}

@Composable
fun FamilySwitchRow(title: String, isOn: Boolean, detail: String? = null, onChange: (Boolean) -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
        modifier = Modifier.fillMaxWidth().toggleable(isOn, role = Role.Switch, onValueChange = onChange).padding(Spacing.S4),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
            if (detail != null) Text(detail, style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
        Switch(checked = isOn, onCheckedChange = null, colors = SwitchDefaults.colors(checkedTrackColor = FinovaColors.MainMagenta, uncheckedThumbColor = FinovaColors.Gray500, uncheckedBorderColor = FinovaColors.Gray400, uncheckedTrackColor = FinovaColors.Gray200))
    }
}

@Composable
fun FamilyActionRow(title: String, icon: ImageVector, color: Color = FinovaColors.AccentText, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick).padding(Spacing.S4),
    ) {
        Icon(icon, contentDescription = null, tint = color)
        Text(title, style = FinovaType.TextSMBold, color = color)
    }
}

/** One choice of a few, each with a line that says what it does. */
@Composable
fun FamilyRadioRow(title: String, detail: String, isOn: Boolean, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
        modifier = Modifier.fillMaxWidth().selectable(isOn, role = Role.RadioButton, onClick = onClick).padding(Spacing.S4),
    ) {
        RadioButton(isOn, onClick = null, colors = RadioButtonDefaults.colors(selectedColor = FinovaColors.MainMagenta))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
            Text(detail, style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
    }
}

/** One choice out of a few, in the look of the permission chips, [perRow] in a line. */
@Composable
fun FamilyChips(titles: List<String>, selected: Int?, perRow: Int = titles.size.coerceAtLeast(1), onSelect: (Int) -> Unit) {
    val shape = RoundedCornerShape(CornerRadius.Large)
    Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
        titles.withIndex().chunked(perRow).forEach { line ->
            Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                line.forEach { (index, title) ->
                    val on = index == selected
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp).clip(shape)
                            .background(if (on) FinovaColors.MainMagenta else FinovaColors.LowMagenta)
                            .border(1.dp, if (on) FinovaColors.MainMagenta else FinovaColors.MainMagenta.copy(alpha = 0.5f), shape)
                            .selectable(on, role = Role.RadioButton) { onSelect(index) }
                            .padding(horizontal = 6.dp, vertical = Spacing.S2),
                    ) {
                        Text(
                            title, style = FinovaType.TextXS, color = if (on) Color.White else FinovaColors.AccentText,
                            textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

/** One person in [FamilyPeople]. */
data class FamilyFaceItem(val id: String, val name: String, val caption: String, val photo: ImageBitmap?, /** In place of a photo. */ val initials: String = GroupText.initials(name))

/** People as photos side by side. Tap one to select them. [onAdd] shows the "Add" circle at the end. */
@Composable
fun FamilyPeople(items: List<FamilyFaceItem>, selected: String?, onAdd: (() -> Unit)? = null, onSelect: (String) -> Unit) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
        modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = Spacing.S2, vertical = Spacing.S1),
    ) {
        items.forEach { item ->
            val on = item.id == selected
            PersonColumn(item.name, item.caption, on, { onSelect(item.id) }) {
                GroupAvatar(item.initials, faded = false, photo = item.photo, size = 60.dp)
            }
        }
        if (onAdd != null) PersonColumn(stringResource(R.string.groups_details_invite), "", false, onAdd) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.size(60.dp).clip(CircleShape).background(FinovaColors.LowMagenta)
                    .border(1.dp, FinovaColors.MainMagenta.copy(alpha = 0.5f), CircleShape),
            ) { Icon(Icons.Outlined.Add, contentDescription = null, tint = FinovaColors.IconAccent) }
        }
    }
}

@Composable
private fun PersonColumn(title: String, caption: String, selected: Boolean, onClick: () -> Unit, circle: @Composable () -> Unit) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(2.dp),
        modifier = Modifier.widthIn(min = 72.dp, max = 96.dp).clip(RoundedCornerShape(CornerRadius.Medium))
            .selectable(selected, role = Role.Button, onClick = onClick).padding(Spacing.S1),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(68.dp).then(if (selected) Modifier.border(3.dp, FinovaColors.MainMagenta, CircleShape) else Modifier),
        ) { circle() }
        Text(
            title, style = if (selected) FinovaType.TextSMBold else FinovaType.TextSM,
            color = if (selected) FinovaColors.AccentText else FinovaColors.Gray700, maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        Text(caption, style = FinovaType.TextXS, color = FinovaColors.Gray500, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** The category icon in its tile, the name, and a line of detail. */
@Composable
fun FamilyAllocationTitle(key: String, detail: String? = null) {
    val category = TransactionCategory.fromKey(key)
    val shape = RoundedCornerShape(CornerRadius.Medium)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Spacing.S3)) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(Spacing.S8).clip(shape).background(FinovaColors.Gray200).border(1.dp, FinovaColors.Gray300, shape),
        ) { Icon(painterResource(category.icon(TransactionType.Expense)), contentDescription = null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(20.dp)) }
        Column {
            Text(category.displayName(), style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
            if (detail != null) Text(detail, style = FinovaType.TextXS, color = FinovaColors.Gray500)
        }
    }
}

@Composable
fun presetName(access: FamilyAccess?): String = when {
    access == null -> stringResource(R.string.family_preset_none)
    access.isCustom -> stringResource(R.string.family_preset_custom)
    else -> stringResource(access.preset.title)
}

val FamilyPreset.title: Int
    get() = when (this) {
        FamilyPreset.PARTNER -> R.string.family_preset_partner
        FamilyPreset.INDEPENDENT -> R.string.family_preset_independent
        FamilyPreset.TEEN -> R.string.family_preset_teen
        FamilyPreset.CHILD -> R.string.family_preset_child
        FamilyPreset.HELPER -> R.string.family_preset_helper
    }

val FamilyPreset.detail: Int
    get() = when (this) {
        FamilyPreset.PARTNER -> R.string.family_preset_partner_detail
        FamilyPreset.INDEPENDENT -> R.string.family_preset_independent_detail
        FamilyPreset.TEEN -> R.string.family_preset_teen_detail
        FamilyPreset.CHILD -> R.string.family_preset_child_detail
        FamilyPreset.HELPER -> R.string.family_preset_helper_detail
    }

/** "You see a part of this group": in place of the tabs and screens that need the whole of it. */
@Composable
fun FamilyPartDialog(ownerName: String, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.family_space_part_title)) },
        text = { Text(stringResource(R.string.family_space_part_message, ownerName.ifEmpty { stringResource(R.string.groups_denied_theOwner) })) },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(android.R.string.ok)) } },
    )
}
