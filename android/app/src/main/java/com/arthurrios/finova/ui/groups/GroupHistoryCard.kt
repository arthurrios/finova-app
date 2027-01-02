package com.arthurrios.finova.ui.groups

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.groups.GroupChangeLogStore
import com.arthurrios.finova.domain.groups.GroupRowHistory
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/** The words of a row's history, pure (iOS `GroupRowHistoryReader.fieldsText` and `historyLabel`). */
object GroupHistoryText {
    /** "the amount", "the date": one word per kind of field, in order. The delete mark has none. */
    fun fieldWords(fields: List<String>): List<Int> = fields.filter { it != SYNC_DELETED_FIELD }.map {
        when (it) {
            "title", "name" -> R.string.groups_history_field_title
            "amount", "amount_minor", "allocated_amount", "fx_amount", "original_amount" -> R.string.groups_history_field_amount
            "date" -> R.string.groups_history_field_date
            "credit_limit" -> R.string.groups_history_field_limit
            "closing_day", "due_day" -> R.string.groups_history_field_cardDays
            "category", "category_key" -> R.string.groups_history_field_category
            "type", "kind" -> R.string.groups_history_field_type
            "credit_card_uuid" -> R.string.groups_history_field_card
            "is_recurring" -> R.string.groups_history_field_repeat
            "has_installments", "total_installments" -> R.string.groups_history_field_installments
            else -> R.string.groups_history_field_details
        }
    }.distinct()

    fun label(field: String): Int = when (field) {
        "amount" -> R.string.groups_history_label_amount
        "date" -> R.string.groups_history_label_date
        "category" -> R.string.groups_history_label_category
        "type" -> R.string.groups_history_label_type
        "credit_card_uuid" -> R.string.groups_history_label_card
        "is_recurring" -> R.string.groups_history_label_repeat
        "has_installments", "total_installments" -> R.string.groups_history_label_installments
        else -> R.string.groups_history_label_title
    }
}

/** Most changes listed at first; a tap on the line that counts the older ones lists them all. */
private const val MAX_ROWS = 8

/**
 * "In the group": who added the row, then each change (iOS `configureGroupHistory`). Nothing for a
 * personal row. [table] is `transactions`, `wallet_entries`, `budget_allocations`,
 * `currency_budget_allocations` or `credit_cards`; [version] reloads it after an edit. [amount]: today's,
 * shown as the amount it was added with when the log has no change of it (null: not shown).
 */
@Composable
fun GroupHistoryCard(table: String, uuid: String, amount: Long?, version: Any?, money: (Long) -> String) {
    val container = LocalContext.current.appContainer
    val changes by container.groups.changes.collectAsStateWithLifecycle()
    val loaded by produceState<Pair<GroupRowHistory, Map<String, String>>?>(null, table, uuid, version, changes) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                val history = container.groups.history(table, uuid) ?: return@runCatching null
                val cards = container.currentDatabase().creditCards().getAll(container.spaceNow().groupId)
                history to cards.mapNotNull { card -> card.uuid?.let { it to card.name } }.toMap()
            }.onFailure { android.util.Log.w("NituvaGroups", "Row history not read", it) }.getOrNull()
        }
    }
    val (history, cards) = loaded ?: return
    GroupHistoryContent(history, amount, cards, money)
}

/** The card body: data in (also drawn by the screenshot tests). */
@Composable
fun GroupHistoryContent(history: GroupRowHistory, amount: Long?, cards: Map<String, String>, money: (Long) -> String) {
    var open by rememberSaveable { mutableStateOf(false) }
    var showsAll by rememberSaveable { mutableStateOf(false) }
    val shape = RoundedCornerShape(CornerRadius.ExtraLarge)
    val you = stringResource(R.string.groups_history_you)
    val someone = stringResource(R.string.groups_history_someone)
    val former = stringResource(R.string.groups_member_former)
    fun name(person: GroupRowHistory.Person) = person.name ?: if (person.isFormer) former else someone
    fun who(person: GroupRowHistory.Person) = if (person.isMe) you else name(person)

    Column(Modifier.fillMaxWidth().clip(shape).background(FinovaColors.Gray100).border(1.dp, FinovaColors.Gray300, shape).animateContentSize()) {
        Box(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = Spacing.S5), contentAlignment = Alignment.CenterStart) {
            Text(stringResource(R.string.groups_history_header).uppercase(), style = FinovaType.Title2XS, color = FinovaColors.Gray500)
        }
        HorizontalDivider(color = FinovaColors.Gray300)
        val shown = if (open) history.changes.take(if (showsAll) Int.MAX_VALUE else MAX_ROWS).asReversed() else emptyList()
        val older = if (open) history.changes.size - shown.size else 0
        Column(Modifier.padding(start = Spacing.S5, end = Spacing.S5, top = Spacing.S4)) {
            val maker = history.addedBy
            // The amount it was added with: the old value of its first logged change, else today's.
            val first = if ("amount" in history.firstValues) history.firstValues["amount"]?.toLongOrNull() else amount
            Step(
                person = maker, initials = maker?.name?.let(GroupText::initials) ?: "–",
                title = when {
                    maker == null -> stringResource(R.string.groups_history_addedUnknown)
                    maker.isMe -> stringResource(R.string.groups_history_addedByYou)
                    else -> stringResource(R.string.groups_history_addedBy, name(maker))
                },
                atMillis = history.addedAtMillis, continues = shown.isNotEmpty(),
            ) { first?.let { ValueLine(null, null, money(it)) } }
            if (older > 0) TextButton(onClick = { showsAll = true }) {
                Text(stringResource(R.string.groups_history_more, older), style = FinovaType.TextSM, color = FinovaColors.AccentText)
                Icon(Icons.Outlined.ExpandMore, contentDescription = null, tint = FinovaColors.AccentText)
            }
            shown.forEachIndexed { i, change ->
                val deleted = change.fields == listOf(SYNC_DELETED_FIELD) && change.values.firstOrNull()?.new == "1"
                val words = GroupHistoryText.fieldWords(change.fields).map { stringResource(it) }.joinToString(", ")
                Step(
                    person = change.who, initials = change.who.name?.let(GroupText::initials) ?: "?",
                    title = when {
                        deleted -> stringResource(R.string.groups_history_deleted, who(change.who))
                        words.isEmpty() -> stringResource(R.string.groups_history_restored, who(change.who))
                        else -> stringResource(R.string.groups_history_changed, who(change.who), words)
                    },
                    atMillis = change.atMillis, continues = i < shown.lastIndex,
                ) {
                    change.values.filter { it.field != SYNC_DELETED_FIELD }.forEach { value ->
                        ValueLine(stringResource(GroupHistoryText.label(value.field)), valueText(value.field, value.old, cards, money), valueText(value.field, value.new, cards, money))
                    }
                }
            }
        }
        if (history.changes.isNotEmpty()) {
            HorizontalDivider(color = FinovaColors.Gray300)
            TextButton(onClick = { open = !open; showsAll = false }, modifier = Modifier.padding(horizontal = Spacing.S2)) {
                Text(
                    if (open) stringResource(R.string.groups_history_hideChanges) else stringResource(R.string.groups_history_showChanges, history.changes.size),
                    style = FinovaType.TextSM, color = FinovaColors.AccentText,
                )
                Icon(
                    if (open) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                    contentDescription = stringResource(R.string.groups_history_toggleHint), tint = FinovaColors.AccentText,
                )
            }
            if (open && history.changes.any { it.values.isEmpty() }) {
                Text(
                    stringResource(R.string.groups_history_lastChangeNote), style = FinovaType.TextXS, color = FinovaColors.Gray500,
                    modifier = Modifier.padding(start = Spacing.S5, end = Spacing.S5, bottom = Spacing.S4),
                )
            }
        }
    }
}

/** One step: the person (or a small dot), a line down to the next step, and the text. */
@Composable
private fun Step(person: GroupRowHistory.Person?, initials: String?, title: String, atMillis: Long?, continues: Boolean, lines: @Composable () -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S3), modifier = Modifier.height(IntrinsicSize.Min).semantics(mergeDescendants = true) {}) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.width(36.dp)) {
            if (initials == null) Box(Modifier.padding(top = 4.dp).size(10.dp).clip(CircleShape).background(FinovaColors.Gray300))
            else GroupAvatar(initials, faded = person?.uid == null || person.isFormer, photo = LocalGroupFaces.current.photo(person?.uid))
            if (continues) Box(Modifier.padding(top = 4.dp).width(2.dp).weight(1f).background(FinovaColors.Gray300))
        }
        Column(verticalArrangement = Arrangement.spacedBy(Spacing.S1), modifier = Modifier.weight(1f).padding(top = if (initials == null) 0.dp else Spacing.S1, bottom = Spacing.S5)) {
            Text(title, style = if (initials == null) FinovaType.TextSM else FinovaType.TextSMBold, color = if (initials == null) FinovaColors.Gray500 else FinovaColors.Gray700)
            atMillis?.let {
                val format = DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
                Text(Instant.ofEpochMilli(it).atZone(ZoneId.systemDefault()).format(format), style = FinovaType.TextXS, color = FinovaColors.Gray500)
            }
            lines()
        }
    }
}

/** "Amount  R$ 10,00  →  R$ 12,00": the old value struck through, the new one strong. */
@Composable
private fun ValueLine(label: String?, old: String?, new: String) {
    val spoken = listOfNotNull(label, old?.let { stringResource(R.string.groups_history_from, it) }, new).joinToString(" ")
    val quiet = FinovaColors.Gray500
    val strong = FinovaColors.Gray700
    Text(
        buildAnnotatedString {
            label?.let { withStyle(SpanStyle(color = quiet, fontSize = FinovaType.TextXS.fontSize)) { append("$it  ") } }
            old?.let {
                withStyle(SpanStyle(color = quiet, textDecoration = TextDecoration.LineThrough)) { append(it) }
                withStyle(SpanStyle(color = quiet)) { append("  →  ") }
            }
            withStyle(SpanStyle(color = strong, fontWeight = FontWeight.Bold)) { append(new) }
        },
        style = FinovaType.TextSM,
        modifier = Modifier.semantics { contentDescription = spoken },
    )
}

/** A logged value as a person reads it. */
@Composable
private fun valueText(field: String, value: String?, cards: Map<String, String>, money: (Long) -> String): String {
    if (value.isNullOrEmpty()) return stringResource(R.string.groups_history_value_none)
    return when (field) {
        "amount" -> value.toLongOrNull()?.let(money) ?: value
        "date" -> value.toLongOrNull()?.let {
            GroupChangeLogStore.epochDayOrSeconds(it, ZoneId.systemDefault()).format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))
        } ?: value
        "category" -> TransactionCategory.fromKey(value).displayName()
        "type" -> stringResource(if (value.equals("income", ignoreCase = true)) R.string.groups_history_value_income else R.string.groups_history_value_expense)
        "credit_card_uuid" -> cards[value] ?: stringResource(R.string.groups_history_value_aCard)
        "is_recurring" -> stringResource(if (value == "1") R.string.groups_history_value_repeats else R.string.groups_history_value_oneTime)
        "has_installments" -> stringResource(if (value == "1") R.string.groups_history_value_installments else R.string.groups_history_value_noInstallments)
        "total_installments" -> stringResource(R.string.groups_history_value_nInstallments, value)
        else -> value
    }
}
