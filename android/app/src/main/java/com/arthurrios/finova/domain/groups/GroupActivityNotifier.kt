package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import java.math.BigDecimal
import java.text.NumberFormat
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Currency
import java.util.Locale

/** One notification to show (iOS `GroupActivityNotice`). */
data class GroupActivityNotice(
    val groupId: String,
    /** The member the notice is about (the maker, or who joined or left). */
    val memberUid: String,
    val body: String,
    /** For a summary: one sentence per change, shown under the summary and as an in-app sublist. */
    val details: List<String> = emptyList(),
    /** Row keys ("table|id") the notice is about. */
    val rows: List<String> = emptyList(),
)

/**
 * The words of group notices in ONE language: the maker's (the maker's phone writes the text and
 * seals it for the others), never simply the phone's. iOS uses the app's language through
 * `.localized`; Android picks the table by language so the maker's choice is explicit.
 *
 * Amounts use [locale] like the iOS `currencyString` uses the phone's locale.
 */
class GroupActivityText private constructor(
    val language: String,
    val locale: Locale,
    private val table: Map<String, String>,
    private val monthPattern: String,
) {
    /** The text of [key]; the key itself when missing, like iOS `.localized`. */
    operator fun get(key: String): String = table[key] ?: key

    /** iOS `"key".localized(args)`: `%1$@`, `%2$@`, … and `%@` take the arguments in order. */
    fun format(key: String, vararg args: String): String {
        val pattern = this[key]
        var next = 0
        return PLACEHOLDER.replace(pattern) { match ->
            val index = match.groupValues[1].toIntOrNull()?.minus(1) ?: next++
            args.getOrElse(index) { "" }
        }
    }

    /** iOS `Int.currencyString(in:)`: the currency's own number of decimals. */
    fun money(minor: Long, currencyCode: String): String {
        val currency = runCatching { Currency.getInstance(currencyCode) }.getOrNull()
            ?: return BigDecimal.valueOf(minor, 2).toPlainString() + " " + currencyCode
        val digits = currency.defaultFractionDigits.coerceAtLeast(0)
        val formatter = NumberFormat.getCurrencyInstance(locale).apply {
            this.currency = currency
            minimumFractionDigits = digits
            maximumFractionDigits = digits
        }
        return formatter.format(BigDecimal.valueOf(minor, digits))
    }

    /** iOS `DateFormatter` template "MMMMyyyy" in UTC: "December 2026", "dezembro de 2026". */
    fun month(year: Int, month: Int): String =
        DateTimeFormatter.ofPattern(monthPattern, locale).format(java.time.LocalDate.of(year, month, 15))

    companion object {
        private val PLACEHOLDER = Regex("""%(?:(\d+)\$)?@""")

        val en = GroupActivityText("en", Locale.US, GroupActivityStrings.en, "MMMM yyyy")
        val ptBR = GroupActivityText("pt-BR", Locale.forLanguageTag("pt-BR"), GroupActivityStrings.ptBR, "MMMM 'de' yyyy")

        /** Portuguese for any "pt…" tag, else English (the app's two languages). [locale] sets the amount format. */
        fun forLanguage(tag: String?, locale: Locale? = null): GroupActivityText {
            val base = if (tag?.lowercase()?.startsWith("pt") == true) ptBR else en
            return if (locale == null) base else GroupActivityText(base.language, locale, base.table, base.monthPattern)
        }
    }
}

/**
 * The TEXT RULES of family group activity notices. Port of the pure part of iOS
 * `GroupActivityNotifier.swift` (docs/family-groups-plan.md section 10). Posting, the per-group
 * switch storage and the database lookups are the app's.
 *
 * - No notice for: my own devices (maker = this login), the group's first full pull on this phone,
 *   rows whose values did not change, generated rows (recurring months and installments added from
 *   their series, allocation months, statements made per month), a child whose series row changed in
 *   the same run (the series notice covers it), the group row and member rows other than joins and
 *   leaves.
 * - One change by a person: the full sentence. Several by one person in one run: one summary with
 *   the sentences as details. Several people: one notice each. Joins and leaves: one line each.
 */
object GroupActivityNotifier {
    const val CATEGORY_IDENTIFIER = "GROUP_ACTIVITY"
    /** Notice extra of the group id (a tap opens that group). */
    const val GROUP_ID_KEY = "groupId"
    const val IDENTIFIER_PREFIX = "group-activity."
    /** This notice is one line under a summary (not kept in the in-app history). */
    const val DETAIL_KEY = "groupDetail"
    /** The summary's lines, for the in-app sublist. */
    const val DETAILS_KEY = "groupDetails"
    /** The row keys of a notice ([GroupActivityNotice.rows]). */
    const val ROWS_KEY = "groupRows"
    /** At most this many line notices per summary; the in-app sublist has all. */
    const val MAX_DETAIL_NOTICES = 10

    /** Key of the per group, per login switch "Notify me about changes" (default ON). Same text as iOS. */
    fun enabledKey(groupId: String, account: String): String = "groups.activity.enabled:$account:$groupId"

    /** "Notify me about changes": [stored] is what the switch store holds for [enabledKey], null = never set. */
    fun isEnabled(stored: Boolean?): Boolean = stored ?: true

    enum class Kind { ADDED, EDITED, DELETED }

    /** Reads one row on this phone, for a name a notice needs: (table, column, value) → the row's columns. */
    fun interface RowLookup {
        fun row(table: String, column: String, value: String): Map<String, Any?>?
    }

    private val noLookup = RowLookup { _, _, _ -> null }

    /** Which local tables and columns a [RowLookup] is asked about (iOS `lookup(_:)` refuses the rest). */
    val LOOKUP_TABLES: Set<String> = setOf("Wallets", "CreditCards", "Categories", "WalletEntries")
    val LOOKUP_COLUMNS: Set<String> = setOf("uuid", "key", "transfer_uuid")

    /** The fields the rate pass writes on a foreign row. What the person typed (`fx_amount`) is not here. */
    val RATE_FIELDS: Set<String> = setOf("amount", "fx_rate_micros", "fx_rate_date", "fx_locked_at", "fx_rate_source")

    private fun changedFields(before: SyncRowState, after: SyncRowState): Set<String> =
        (before.values.keys + after.values.keys).filter { before.values[it] != after.values[it] }.toSet()

    /** A foreign row where only the conversion changed: the app moved it to a newer rate or locked it. */
    fun onlyRateMoved(before: SyncRowState?, after: SyncRowState?): Boolean {
        if (before == null || after == null || text(after.values["fx_currency"]) == null) return false
        val changed = changedFields(before, after)
        return changed.isNotEmpty() && RATE_FIELDS.containsAll(changed)
    }

    /** Only the amount changed (a split leg re-priced with its income). */
    fun onlyAmountChanged(before: SyncRowState?, after: SyncRowState?): Boolean =
        before != null && after != null && changedFields(before, after) == setOf("amount")

    /** A main-ledger leg of a split part: the person edits the income; its parts follow it. */
    fun isSplitLeg(row: SyncRowState, lookup: RowLookup): Boolean {
        val transfer = text(row.values["wallet_transfer_uuid"]) ?: return false
        val entry = lookup.row("WalletEntries", "transfer_uuid", transfer) ?: return false
        return listOf("split_of_transaction_id", "split_of_tx_uuid", "split_of_tx_id")
            .any { (entry[it]?.toString() ?: "").isNotEmpty() }
    }

    /** The run without the rows the maker's encrypted notice already showed on this phone. */
    fun withoutShown(run: GroupRunChanges, shown: Set<String>): GroupRunChanges {
        if (shown.isEmpty()) return run
        val keep = run.changed.filter { "${it.table}|${it.id}" !in shown }.toSet()
        if (keep.size == run.changed.size) return run
        return run.copy(
            changed = keep,
            makers = run.makers.filterKeys { it in keep },
            before = run.before.filterKeys { it in keep },
            after = run.after.filterKeys { it in keep },
        )
    }

    /** The group left this phone: the owner deleted it or removed this login. */
    fun groupGone(groupId: String, name: String, ownerUid: String, text: GroupActivityText): GroupActivityNotice =
        GroupActivityNotice(groupId, ownerUid, text.format("groups.activity.group.gone", name))

    /** Owner's phone: a member's phone asks for group alerts and waits for the code check. */
    fun addressRequest(groupId: String, memberUid: String, memberName: String, text: GroupActivityText): GroupActivityNotice =
        GroupActivityNotice(groupId, memberUid, text.format("groups.alerts.request.notice", memberName))

    /** One data change worth telling, already worded. */
    private data class Item(val maker: String, val sentence: String)

    private data class SeriesRow(val kind: Kind, val row: SyncRowState, val isHead: Boolean, val orphanTitle: String?)

    private data class SeriesKey(val key: String, val isHead: Boolean, val orphanTitle: String?)

    /**
     * The series a transaction row belongs to, or null for a plain one-time transaction. A row's own
     * uuid as its parent marks the first row of a repeating series.
     */
    private fun seriesKey(id: String, row: SyncRowState): SeriesKey? {
        val parent = text(row.values["parent_transaction_uuid"])
        if (parent != null && parent != id) return SeriesKey(parent, false, null)
        if (yes(row.values["is_recurring"]) || yes(row.values["has_installments"])) return SeriesKey(id, true, null)
        // An installment with no link (older builds pushed the link later). A repeating month with no
        // link looks like a one-time row; `notices` matches it to its first row by title.
        if (int(row.values["installment_number"]) != null) {
            val title = baseTitle(row)
            return SeriesKey("orphan:$title", false, title)
        }
        return null
    }

    private const val PARENT_SUFFIX = " - Installment Parent"

    private fun baseTitle(row: SyncRowState): String {
        val title = text(row.values["title"]) ?: ""
        return if (title.endsWith(PARENT_SUFFIX)) title.dropLast(PARENT_SUFFIX.length) else title
    }

    /** One sentence for all rows of one series that one person changed in this run. */
    private fun seriesSentence(rows: List<SeriesRow>, maker: String, group: FamilyGroup, t: GroupActivityText): String? {
        val head = rows.firstOrNull { it.isHead }
        // Months or installments added with no first row in the run: the app made them (a new month).
        if (head == null && rows.all { it.kind == Kind.ADDED }) return null
        val kind = head?.kind ?: if (rows.all { it.kind == Kind.DELETED }) Kind.DELETED else Kind.EDITED
        val row = (head ?: rows[0]).row
        val who = name(maker, group, t)
        val title = baseTitle(row).ifEmpty { t["groups.activity.aTransaction"] }
        val isInstallments = yes(row.values["has_installments"]) ||
            int(row.values["installment_number"]) != null ||
            rows.any { int(it.row.values["installment_number"]) != null }
        if (isInstallments) {
            return when (kind) {
                Kind.ADDED -> {
                    val total = kotlin.math.abs(int(row.values["original_amount"]) ?: int(row.values["amount"]) ?: 0)
                    val count = int(row.values["total_installments"]) ?: rows.count { !it.isHead }.toLong()
                    t.format("groups.activity.installments.added", who, title, t.money(total, group.currency), count.toString(), group.name)
                }
                Kind.EDITED -> t.format("groups.activity.installments.edited", who, title, group.name)
                Kind.DELETED -> t.format("groups.activity.installments.deleted", who, title, group.name)
            }
        }
        return when (kind) {
            Kind.ADDED -> {
                val amount = t.money(kotlin.math.abs(int(row.values["amount"]) ?: 0), group.currency)
                t.format("groups.activity.recurring.added", who, title, amount, group.name)
            }
            Kind.EDITED -> t.format("groups.activity.recurring.edited", who, title, group.name)
            Kind.DELETED -> t.format("groups.activity.recurring.deleted", who, title, group.name)
        }
    }

    /**
     * The notices for one run, worded in [text] (the maker's language when the maker's phone writes
     * them). The group model gives the people's names; [lookup] gives the names of wallets, cards and
     * categories.
     */
    fun notices(
        run: GroupRunChanges,
        group: FamilyGroup,
        text: GroupActivityText,
        lookup: RowLookup = noLookup,
    ): List<GroupActivityNotice> {
        if (run.wasFirstPull) return emptyList()
        val changedIds: Map<String, Set<String>> = run.changed.groupBy { it.table }.mapValues { (_, keys) -> keys.map { it.id }.toSet() }
        val items = mutableListOf<Item?>()
        val lines = mutableListOf<GroupActivityNotice>()
        // A repeating or installment transaction is many rows. It is told as ONE change: the rows of
        // one series by one person collect here, in run order.
        val seriesSlot = mutableMapOf<String, Int>()
        val seriesRows = mutableMapOf<String, MutableList<SeriesRow>>()
        // "maker|title" of each first row of a series in this run.
        val headTitles: Set<String> = run.changed.mapNotNull { key ->
            if (key.table != "transactions") return@mapNotNull null
            val maker = run.makers[key] ?: return@mapNotNull null
            val row = run.after[key] ?: run.before[key] ?: return@mapNotNull null
            if (seriesKey(key.id, row)?.isHead != true) return@mapNotNull null
            maker + "|" + baseTitle(row)
        }.toSet()

        for (key in run.changed.sortedWith(compareBy<SyncRowKey>({ it.table }, { it.id }))) {
            val maker = run.makers[key] ?: continue
            if (maker == run.account) continue
            val before = run.before[key]
            val after = run.after[key]
            if (before?.values == after?.values) continue // nothing a person would see changed

            if (key.table == GroupWire.MEMBERS_TABLE) {
                membershipLine(maker, before, after, run, group, text)?.let { lines += it }
                continue
            }
            val kind = kind(before, after) ?: continue
            val row = after ?: before ?: SyncRowState()
            // The app's own follow-up writes are not news (iOS d7817168): a foreign row moved to a new
            // rate, and a split leg whose amount followed its income. Added or deleted parts still are.
            if (key.table == "transactions" && kind == Kind.EDITED && onlyRateMoved(before, after)) continue
            if (key.table == "transactions" && kind == Kind.EDITED && onlyAmountChanged(before, after) &&
                isSplitLeg(row, lookup)) continue
            if (key.table == "transactions") {
                val series = seriesKey(key.id, row)
                if (series != null) {
                    val slot = maker + "|" + series.key
                    if (slot !in seriesSlot) {
                        seriesSlot[slot] = items.size
                        items += null
                    }
                    seriesRows.getOrPut(slot) { mutableListOf() } += SeriesRow(kind, row, series.isHead, series.orphanTitle)
                    continue
                }
            }
            // A new month added with its series' first row, but without the link (older builds).
            if (key.table == "transactions" && kind == Kind.ADDED && (maker + "|" + baseTitle(row)) in headTitles) continue
            if (isGenerated(key.table, key.id, row, kind, changedIds)) continue
            val sentence = sentence(key.table, kind, row, before, maker, group, text, lookup) ?: continue
            items += Item(maker, sentence)
        }

        // Installments with no link to their first row (older builds) are covered by a first row of
        // the same title in this run.
        for ((slot, index) in seriesSlot) {
            val rows = seriesRows[slot] ?: emptyList()
            val maker = slot.split("|").firstOrNull() ?: ""
            val orphan = rows.firstOrNull()?.orphanTitle
            if (orphan != null && (maker + "|" + orphan) in headTitles) continue
            val sentence = seriesSentence(rows, maker, group, text) ?: continue
            items[index] = Item(maker, sentence)
        }

        val order = mutableListOf<String>()
        val byMaker = mutableMapOf<String, MutableList<Item>>()
        for (item in items.filterNotNull()) {
            if (item.maker !in byMaker) order += item.maker
            byMaker.getOrPut(item.maker) { mutableListOf() } += item
        }
        val notices = order.map { maker ->
            val made = byMaker[maker] ?: emptyList()
            val body = if (made.size == 1) made[0].sentence
            else text.format("groups.activity.summary", name(maker, group, text), made.size.toString(), group.name)
            GroupActivityNotice(run.groupId, maker, body, if (made.size == 1) emptyList() else made.map { it.sentence })
        }
        return notices + lines
    }

    fun kind(before: SyncRowState?, after: SyncRowState?): Kind? {
        val wasAlive = before?.let { it.values.isNotEmpty() && !it.isDeleted } ?: false
        val isAlive = after?.let { it.values.isNotEmpty() && !it.isDeleted } ?: false
        return when {
            !wasAlive && isAlive -> Kind.ADDED
            wasAlive && isAlive -> Kind.EDITED
            wasAlive && !isAlive -> Kind.DELETED
            else -> null
        }
    }

    /** Rows the app makes by itself from another row. Their maker did not do anything new. */
    private fun isGenerated(table: String, id: String, row: SyncRowState, kind: Kind, changedIds: Map<String, Set<String>>): Boolean =
        when (table) {
            "transactions" -> {
                // Recurring months and installments hang off their series row.
                val parent = text(row.values["parent_transaction_uuid"])
                parent != null && (kind == Kind.ADDED || changedIds["transactions"]?.contains(parent) == true)
            }
            "budget_allocations" -> {
                val parent = text(row.values["parent_allocation_uuid"])
                parent != null && (kind == Kind.ADDED || changedIds["budget_allocations"]?.contains(parent) == true)
            }
            // Made and removed per month with the card; only a change to one (paid, dates) is news.
            "credit_card_statements" -> kind != Kind.EDITED
            "wallet_entries" -> {
                // A transfer's main side is a transaction, already told. Repeats and installments hang
                // off their first entry.
                if (text(row.values["transfer_uuid"]) != null) {
                    true
                } else {
                    val series = text(row.values["series_uuid"])
                    series != null && series != id &&
                        (kind == Kind.ADDED || changedIds["wallet_entries"]?.contains(series) == true)
                }
            }
            else -> false
        }

    private fun sentence(
        table: String,
        kind: Kind,
        row: SyncRowState,
        before: SyncRowState?,
        maker: String,
        group: FamilyGroup,
        t: GroupActivityText,
        lookup: RowLookup,
    ): String? {
        val who = name(maker, group, t)
        fun named(table: String, uuid: SyncValue?, fallback: String): String {
            val id = text(uuid) ?: return t[fallback]
            val found = lookup.row(table, "uuid", id)?.get("name") as? String
            return if (found.isNullOrEmpty()) t[fallback] else found
        }
        fun category(key: SyncValue?): String {
            val raw = text(key) ?: return t["groups.activity.aCategory"]
            val custom = lookup.row("Categories", "key", raw)?.get("name") as? String
            if (!custom.isNullOrEmpty()) return custom
            val builtIn = TransactionCategory.fromKey(raw).builtIn ?: return t["groups.activity.aCategory"]
            return t["category.${builtIn.key}"]
        }
        fun by(kind: Kind, prefix: String) = when (kind) {
            Kind.ADDED -> "$prefix.added"
            Kind.EDITED -> "$prefix.edited"
            Kind.DELETED -> "$prefix.deleted"
        }
        return when (table) {
            "transactions" -> {
                val title = text(row.values["title"])?.ifEmpty { null } ?: t["groups.activity.aTransaction"]
                val amount = t.money(kotlin.math.abs(int(row.values["amount"]) ?: 0), group.currency)
                t.format(by(kind, "groups.activity.transaction"), who, title, amount, group.name)
            }
            "credit_cards" -> {
                val card = text(row.values["name"])?.ifEmpty { null } ?: t["groups.activity.aCard"]
                t.format(by(kind, "groups.activity.card"), who, card, group.name)
            }
            "budgets" -> {
                val month = monthName(int(row.values["month_date"]), t)
                if (kind == Kind.DELETED) {
                    t.format("groups.activity.budget.deleted", who, month, group.name)
                } else {
                    val amount = t.money(int(row.values["amount"]) ?: 0, group.currency)
                    t.format("groups.activity.budget.set", who, month, amount, group.name)
                }
            }
            "budget_allocations", "currency_budget_allocations" -> {
                val currency = if (table == "budget_allocations") group.currency else text(row.values["currency"]) ?: group.currency
                val name = category(row.values["category_key"])
                if (kind == Kind.DELETED) {
                    t.format("groups.activity.allocation.deleted", who, name, group.name)
                } else {
                    val amount = t.money(kotlin.math.abs(int(row.values["allocated_amount"]) ?: 0), currency)
                    t.format("groups.activity.allocation.set", who, name, amount, group.name)
                }
            }
            "credit_card_statements" -> {
                val card = named("CreditCards", row.values["credit_card_uuid"], "groups.activity.aCard")
                val paidNow = yes(row.values["is_paid"]) && !yes(before?.values?.get("is_paid"))
                t.format(if (paidNow) "groups.activity.statement.paid" else "groups.activity.statement.edited", who, card, group.name)
            }
            "wallets" -> {
                val wallet = text(row.values["name"])?.ifEmpty { null } ?: t["groups.activity.aWallet"]
                t.format(by(kind, "groups.activity.wallet"), who, wallet, group.name)
            }
            "wallet_entries" -> {
                val wallet = lookup.row("Wallets", "uuid", text(row.values["wallet_uuid"]) ?: "")
                val walletName = (wallet?.get("name") as? String)?.ifEmpty { null } ?: t["groups.activity.aWallet"]
                val currency = (wallet?.get("currency") as? String) ?: group.currency
                val fallback = when (text(row.values["kind"])) {
                    "income" -> "groups.activity.anIncome"
                    "adjustment" -> "groups.activity.aCorrection"
                    else -> "groups.activity.anExpense"
                }
                val title = text(row.values["title"])?.ifEmpty { null } ?: t[fallback]
                val amount = t.money(kotlin.math.abs(int(row.values["amount_minor"]) ?: 0), currency)
                t.format(by(kind, "groups.activity.entry"), who, title, amount, walletName, group.name)
            }
            "currency_budgets" -> {
                val currency = text(row.values["currency"]) ?: group.currency
                val month = monthName(int(row.values["month_date"]), t)
                if (kind == Kind.DELETED) {
                    t.format("groups.activity.currencyBudget.deleted", who, currency, month, group.name)
                } else {
                    val amount = t.money(int(row.values["amount"]) ?: 0, currency)
                    t.format("groups.activity.currencyBudget.set", who, currency, month, amount, group.name)
                }
            }
            else -> null
        }
    }

    /** "Bruno joined Casa", "Bruno left Casa", "Bruno was removed from Casa". Never about me. */
    private fun membershipLine(
        maker: String,
        before: SyncRowState?,
        after: SyncRowState?,
        run: GroupRunChanges,
        group: FamilyGroup,
        t: GroupActivityText,
    ): GroupActivityNotice? {
        val uid = text(after?.values?.get(GroupWire.UID)) ?: text(before?.values?.get(GroupWire.UID)) ?: return null
        if (uid == run.account) return null
        fun active(row: SyncRowState?): Boolean =
            row != null && row.values.isNotEmpty() && !row.isDeleted && !yes(row.values[GroupWire.IS_REMOVED])
        val member = text(after?.values?.get("name"))?.ifEmpty { null } ?: name(uid, group, t)
        val key = when {
            !active(before) && active(after) -> "groups.activity.member.joined"
            active(before) && !active(after) ->
                if (maker == uid) "groups.activity.member.left" else "groups.activity.member.removed"
            else -> return null
        }
        return GroupActivityNotice(run.groupId, uid, t.format(key, member, group.name))
    }

    // ---- Helpers ---------------------------------------------------------------------------------

    private fun name(uid: String, group: FamilyGroup, t: GroupActivityText): String =
        group.members.firstOrNull { it.uid == uid }?.name?.ifEmpty { null } ?: t["groups.activity.someone"]

    /** The month of a month anchor, read the way the derived uuids read it (zone-independent). */
    private fun monthName(anchor: Long?, t: GroupActivityText): String {
        if (anchor == null) return ""
        val utc = Instant.ofEpochSecond(anchor + ANCHOR_SHIFT_SECONDS).atZone(ZoneOffset.UTC)
        return t.month(utc.year, utc.monthValue)
    }

    /** iOS `DeterministicIdentity.monthKey`: a month anchor read 14 hours later, in UTC. */
    private const val ANCHOR_SHIFT_SECONDS = 14L * 60 * 60

    private fun text(value: SyncValue?): String? = (value as? SyncValue.Text)?.value

    private fun int(value: SyncValue?): Long? = (value as? SyncValue.Int)?.value

    private fun yes(value: SyncValue?): Boolean = when (value) {
        is SyncValue.Bool -> value.value
        is SyncValue.Int -> value.value != 0L
        else -> false
    }
}
