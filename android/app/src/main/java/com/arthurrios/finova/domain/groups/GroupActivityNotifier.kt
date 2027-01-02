package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import com.arthurrios.finova.domain.wallet.PlanKey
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
    /** One change: its sentence. Several: the summary with the group, the in-app row's first line. */
    val body: String,
    /** Several changes: the in-app sublist, each thing once, grouped by kind. */
    val details: List<GroupNoticeLine> = emptyList(),
    /** Row keys ("table|id") the notice is about. */
    val rows: List<String> = emptyList(),
    /** Several changes: the alert title (the group name) ... */
    val groupName: String? = null,
    /** ... line 1 ("Ana made 2 changes") ... */
    val headline: String? = null,
    /** ... and the lines under it: the counts by kind and the examples. */
    val stack: List<String> = emptyList(),
    /** When the change was made (the newest field clock of its rows), Unix seconds. */
    val time: Long? = null,
) {
    /** The box form. */
    fun content(id: String, rows: List<String>): GroupNoticeContent = GroupNoticeContent(
        g = groupId, id = id, b = body, d = if (headline == null) emptyList() else stack, r = rows, t = time,
        n = if (headline == null) null else groupName, w = headline, e = details.ifEmpty { null },
    )
}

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
 * - One change by a person: the full sentence. Several by one person in one run (iOS 2026-12-17,
 *   "stacked alert"): ONE alert, the group name as the title and three lines: who and how many, the
 *   counts by kind ("30 deleted · 2 edited") and up to three examples ("To BTG Internacional ×28 ·
 *   Netflix, R$ 28.90 · Uber, R$ 32.10 · and 2 more"). Things are counted, not rows: a series is one,
 *   the same title and amount on several rows is one example "Title ×N". Several people: one notice
 *   each. Joins and leaves: one line each.
 * - Each notice carries the newest field clock of its rows ([GroupActivityNotice.time]).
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
    /** Most lines per kind in the in-app sublist; then "and N more". */
    const val MAX_LINES_PER_KIND = 20

    /** Key of the per group, per login switch "Notify me about changes" (default ON). Same text as iOS. */
    fun enabledKey(groupId: String, account: String): String = "groups.activity.enabled:$account:$groupId"

    /** "Notify me about changes": [stored] is what the switch store holds for [enabledKey], null = never set. */
    fun isEnabled(stored: Boolean?): Boolean = stored ?: true

    enum class Kind(val code: String) { ADDED("a"), EDITED("e"), DELETED("d") }

    /** Reads one row on this phone, for a name a notice needs: (table, column, value) → the row's columns. */
    fun interface RowLookup {
        fun row(table: String, column: String, value: String): Map<String, Any?>?
    }

    private val noLookup = RowLookup { _, _, _ -> null }

    /** Which local tables and columns a [RowLookup] is asked about (iOS `lookup(_:)` refuses the rest). */
    val LOOKUP_TABLES: Set<String> = setOf("Wallets", "CreditCards", "Categories", "WalletEntries", "Transactions")
    val LOOKUP_COLUMNS: Set<String> = setOf("uuid", "key", "transfer_uuid", "wallet_transfer_uuid")

    /** The fields the rate pass writes on a foreign row. What the person typed (`fx_amount`) is not here. */
    val RATE_FIELDS: Set<String> = setOf("amount", "fx_rate_micros", "fx_rate_date", "fx_locked_at", "fx_rate_source")

    private fun changedFields(before: SyncRowState, after: SyncRowState): Set<String> =
        (before.values.keys + after.values.keys).filter { before.values[it] != after.values[it] }.toSet()

    /** A foreign row where only the conversion changed: the app moved it to a newer rate or locked it. */
    fun onlyRateMoved(before: SyncRowState?, after: SyncRowState?): Boolean {
        if (before == null || after == null || text(after.values["fx_currency"]) == null) return false
        // A final value typed by hand is an edit, also when it replaces an earlier typed one.
        if (after.values["fx_is_received"] == SyncValue.Bool(true)) return false
        val changed = changedFields(before, after)
        return changed.isNotEmpty() && RATE_FIELDS.containsAll(changed)
    }

    /** Only the amount changed (a split leg re-priced with its income). */
    fun onlyAmountChanged(before: SyncRowState?, after: SyncRowState?): Boolean =
        before != null && after != null && changedFields(before, after) == setOf("amount")

    /**
     * Fields the app keeps by itself (iOS `GroupRowHistory.bookkeepingFields`): links, slots, the
     * statement a row sits on. A change to only these is the app's own follow-up (a relink, a series
     * repair, a statement move), never a person's edit.
     */
    val BOOKKEEPING_FIELDS: Set<String> = setOf(
        GroupWire.CREATED_BY, "budget_month_date", "unadjusted_date", "statement_uuid", "parent_transaction_uuid",
        "settled_by_transaction_uuid", "cancelled_by_transaction_uuid", "statement_payment_uuid", "series_period", "repeat_rule",
        "import_batch_uuid", "created_at",
    )

    /** Only bookkeeping fields changed (Arthur 2026-12-18: 12 "edited" months a minute after his edit). */
    fun onlyBookkeeping(before: SyncRowState?, after: SyncRowState?): Boolean {
        if (before == null || after == null) return false
        val changed = changedFields(before, after)
        return changed.isNotEmpty() && BOOKKEEPING_FIELDS.containsAll(changed)
    }

    /** The first month was deleted: the next one became the first, and the others point at it. Nobody edited them. */
    private fun onlyTookOver(key: SyncRowKey, before: SyncRowState?, after: SyncRowState?, run: GroupRunChanges): Boolean {
        if (before == null || after == null) return false
        val changed = changedFields(before, after)
        if (!(BOOKKEEPING_FIELDS + "is_recurring").containsAll(changed)) return false
        fun isDeleted(first: SyncRowKey) = first in run.changed && kind(run.before[first], run.after[first]) == Kind.DELETED
        text(before.values["parent_transaction_uuid"])?.let { return isDeleted(SyncRowKey("transactions", it)) }
        // The maker's own run ([GroupNoticeOutgoing]) knows that the link changed, not what it was: then it
        // is the first month with the same name that the same person deleted.
        return "parent_transaction_uuid" in changed && run.changed.any { first ->
            first.table == "transactions" && first != key && run.makers[first] == run.makers[key] && isDeleted(first) &&
                run.after[first]?.let { seriesKey(first.id, it)?.isHead == true && baseTitle(it) == baseTitle(after) } == true
        }
    }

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
        // A transaction left over from a series whose other rows the box told goes too (iOS twin).
        fun links(key: SyncRowKey): Set<String> {
            if (key.table != "transactions") return emptySet()
            return setOf(key.id) + listOfNotNull(run.after[key], run.before[key]).mapNotNull { text(it.values["parent_transaction_uuid"]) }
        }
        val shownSeries = run.changed.filter { "${it.table}|${it.id}" in shown }.flatMap { links(it) }.toSet()
        val keep = run.changed.filter { "${it.table}|${it.id}" !in shown && links(it).none { l -> l in shownSeries } }.toSet()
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

    /** One data change worth telling (one thing: a row, or a whole series), already worded. */
    private data class Item(
        val maker: String,
        val sentence: String,
        val kind: Kind,
        /** The example name ("Netflix", "Chargeblast (repeating, 12 months)"). */
        val label: String,
        val amount: Long? = null,
        val currency: String = "",
        /** Rows with the same label and amount make one example "Label ×N" (not a series). */
        val groupable: Boolean = false,
        /** The transaction row a tap opens ("transactions|<uuid>"). */
        val row: String? = null,
        val time: Long? = null,
    )

    private data class SeriesRow(
        val kind: Kind, val row: SyncRowState, val isHead: Boolean, val orphanTitle: String?,
        val key: String = "", val time: Long? = null,
    )

    /** When a row was changed: its newest field clock, Unix seconds. */
    fun editTime(before: SyncRowState?, after: SyncRowState?): Long? {
        val clocks = after?.clocks?.takeIf { it.isNotEmpty() } ?: before?.clocks ?: return null
        return clocks.values.maxOfOrNull { it.millis }?.div(1000)
    }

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

    /** The kind of a whole series change, or null when the app made it (months added with no first row). */
    private fun seriesKind(rows: List<SeriesRow>): Kind? {
        val head = rows.firstOrNull { it.isHead }
        if (head == null && rows.all { it.kind == Kind.ADDED }) return null
        return head?.kind ?: if (rows.all { it.kind == Kind.DELETED }) Kind.DELETED else Kind.EDITED
    }

    private fun isInstallments(rows: List<SeriesRow>): Boolean {
        val row = (rows.firstOrNull { it.isHead } ?: rows[0]).row
        return yes(row.values["has_installments"]) ||
            int(row.values["installment_number"]) != null ||
            rows.any { int(it.row.values["installment_number"]) != null }
    }

    /** The only month of a repeat deleted in this run, or null: "deleted the repeating X" would sound like all of them. */
    private fun onlyMonthDeleted(rows: List<SeriesRow>): SyncRowState? {
        if (isInstallments(rows) || rows.any { it.kind == Kind.EDITED }) return null
        return rows.singleOrNull { it.kind == Kind.DELETED }?.row
    }

    /** The example name of a series: "Chargeblast (repeating, 12 months)", "TV (10 installments)". */
    private fun seriesLabel(rows: List<SeriesRow>, t: GroupActivityText): String {
        val row = (rows.firstOrNull { it.isHead } ?: rows[0]).row
        val title = baseTitle(row).ifEmpty { t["groups.activity.aTransaction"] }
        if (onlyMonthDeleted(rows) != null) return title
        if (isInstallments(rows)) {
            val count = int(row.values["total_installments"]) ?: rows.count { !it.isHead }.toLong()
            return if (count > 1) t.format("groups.activity.example.installments", title, count.toString()) else title
        }
        return if (rows.size > 1) t.format("groups.activity.example.recurring", title, rows.size.toString())
        else t.format("groups.activity.example.recurring.one", title)
    }

    /** One sentence for all rows of one series that one person changed in this run. */
    private fun seriesSentence(rows: List<SeriesRow>, maker: String, group: FamilyGroup, t: GroupActivityText): String? {
        // Months or installments added with no first row in the run: the app made them (a new month).
        val kind = seriesKind(rows) ?: return null
        val head = rows.firstOrNull { it.isHead }
        val row = (head ?: rows[0]).row
        val who = name(maker, group, t)
        val title = baseTitle(row).ifEmpty { t["groups.activity.aTransaction"] }
        onlyMonthDeleted(rows)?.let { month ->
            val amount = t.money(kotlin.math.abs(int(month.values["amount"]) ?: 0), group.currency)
            return t.format("groups.activity.transaction.deleted", who, title, amount, group.name)
        }
        if (isInstallments(rows)) {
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
        val loose = mutableListOf<Loose>()
        val allocSlot = mutableMapOf<String, Int>()
        val allocRows = mutableMapOf<String, MutableList<Triple<Kind, SyncRowState, SyncRowState?>>>()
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
                membershipLine(maker, before, after, run, group, text)?.let { lines += it.copy(time = editTime(before, after)) }
                continue
            }
            val kind = kind(before, after) ?: continue
            val row = after ?: before ?: SyncRowState()
            if (key.table == "transactions" && kind == Kind.EDITED && onlyTookOver(key, before, after, run)) continue
            // The app's own follow-up writes are not news (iOS d7817168): a foreign row moved to a new
            // rate, and a split leg whose amount followed its income. Added or deleted parts still are.
            if (key.table == "transactions" && kind == Kind.EDITED && onlyRateMoved(before, after)) continue
            if (kind == Kind.EDITED && onlyBookkeeping(before, after)) continue
            if (key.table == "transactions" && kind == Kind.EDITED && onlyAmountChanged(before, after) &&
                isSplitLeg(row, lookup)) continue
            val time = editTime(before, after)
            if (key.table == "transactions") {
                val series = seriesKey(key.id, row)
                if (series != null) {
                    val slot = maker + "|" + series.key
                    if (slot !in seriesSlot) {
                        seriesSlot[slot] = items.size
                        items += null
                    }
                    seriesRows.getOrPut(slot) { mutableListOf() } +=
                        SeriesRow(kind, row, series.isHead, series.orphanTitle, "${key.table}|${key.id}", time)
                    continue
                }
            }
            // A month with no link in the same run as its series' first row (older builds): part of
            // that series, not a thing of its own.
            if (key.table == "transactions" && (maker + "|" + baseTitle(row)) in headTitles) {
                if (kind != Kind.ADDED) loose += Loose(maker, baseTitle(row), SeriesRow(kind, row, false, null, "${key.table}|${key.id}", time))
                continue
            }
            if (isGenerated(key.table, key.id, row, kind, changedIds, lookup)) continue
            // The months of a repeating budget line changed "from here on" (their first row not in
            // the run): one thing, like a transaction series.
            val allocParent = if (key.table in ALLOCATION_TABLES) text(row.values["parent_allocation_uuid"])
                ?: allocationRule(row)?.group ?: before?.let(::allocationRule)?.group else null
            if (allocParent != null && allocParent != key.id) {
                val slot = "$maker|${key.table}|$allocParent"
                if (slot !in allocSlot) { allocSlot[slot] = items.size; items += null }
                allocRows.getOrPut(slot) { mutableListOf() } += Triple(kind, row, before)
                continue
            }
            val sentence = sentence(key.table, kind, row, before, maker, group, text, lookup) ?: continue
            items += example(key.table, row, maker, sentence, kind, group, text, lookup).copy(
                time = time, row = if (key.table == "transactions") "${key.table}|${key.id}" else null)
        }

        mergeLooseSeries(seriesSlot, seriesRows, loose)

        for ((slot, index) in allocSlot) {
            val rows = allocRows[slot] ?: continue
            val (maker, table) = slot.split("|").let { it[0] to it[1] }
            val kind = when {
                rows.all { it.first == Kind.DELETED } -> Kind.DELETED
                rows.all { it.first == Kind.ADDED } -> Kind.ADDED
                else -> Kind.EDITED
            }
            // A repeat changed from one month on also ends its older months, with the amount they had: tell a
            // month with a new amount.
            val told = rows.filter { it.first == kind }.sortedBy { int(it.second.values["month_date"]) ?: 0 }
            val (_, row, before) = told.firstOrNull { (_, now, old) -> old != null && old.values["allocated_amount"] != now.values["allocated_amount"] }
                ?: told.firstOrNull() ?: rows[0]
            val sentence = sentence(table, kind, row, before, maker, group, text, lookup) ?: continue
            val one = example(table, row, maker, sentence, kind, group, text, lookup)
            val label = if (rows.size > 1) text.format("groups.activity.example.recurring", one.label, rows.size.toString()) else one.label
            items[index] = one.copy(label = label, groupable = true, time = rows.mapNotNull { editTime(it.third, it.second) }.maxOrNull())
        }

        // Installments with no link to their first row (older builds) are covered by a first row of
        // the same title in this run.
        for ((slot, index) in seriesSlot) {
            val rows = seriesRows[slot] ?: emptyList()
            val maker = slot.split("|").firstOrNull() ?: ""
            val orphan = rows.firstOrNull()?.orphanTitle
            if (orphan != null && rows.none { it.isHead } && (maker + "|" + orphan) in headTitles) continue
            val kind = seriesKind(rows) ?: continue
            val sentence = seriesSentence(rows, maker, group, text) ?: continue
            val head = rows.firstOrNull { it.isHead } ?: rows[0]
            // In a list a series reads like any other item: its name, then one month's amount.
            items[index] = Item(maker, sentence, kind, seriesLabel(rows, text),
                amount = int(head.row.values["amount"])?.let { kotlin.math.abs(it) }, currency = group.currency,
                groupable = true, row = head.key, time = rows.mapNotNull { it.time }.maxOrNull())
        }

        val order = mutableListOf<String>()
        val byMaker = mutableMapOf<String, MutableList<Item>>()
        for (item in items.filterNotNull()) {
            if (item.maker !in byMaker) order += item.maker
            byMaker.getOrPut(item.maker) { mutableListOf() } += item
        }
        val notices = order.map { maker ->
            val made = byMaker[maker] ?: emptyList()
            if (made.size == 1) GroupActivityNotice(run.groupId, maker, made[0].sentence, time = made[0].time)
            else stacked(made, maker, run, group, text)
        }
        return notices + lines
    }

    private val ALLOCATION_TABLES = setOf("budget_allocations", "currency_budget_allocations")

    /** A transaction row with no series link that belongs to a series in the same run (by title). */
    private data class Loose(val maker: String, val title: String, val row: SeriesRow)

    /**
     * A series is ONE thing, also when its rows lost their link (Arthur 2026-12-18): a slot made of
     * one row that is its own first row, or of unlinked installments, joins the linked series of the
     * same person and title in this run, else the other such slots of that title. Linked series of
     * the same title stay apart (two "Gym" series are two things, shown "×2").
     */
    private fun mergeLooseSeries(
        seriesSlot: MutableMap<String, Int>,
        seriesRows: MutableMap<String, MutableList<SeriesRow>>,
        loose: List<Loose>,
    ) {
        fun makerOf(slot: String) = slot.substringBefore("|")
        fun titleOf(slot: String) = seriesRows[slot]?.let { rows -> baseTitle((rows.firstOrNull { it.isHead } ?: rows[0]).row) } ?: ""
        fun isLoose(slot: String): Boolean {
            val rows = seriesRows[slot] ?: return false
            return slot.substringAfter("|").startsWith("orphan:") || (rows.size == 1 && rows[0].isHead)
        }
        val ordered = seriesSlot.entries.sortedBy { it.value }.map { it.key }
        val target = mutableMapOf<String, String>()   // "maker|title" -> the slot that keeps the rows
        for (slot in ordered) if (!isLoose(slot)) target.putIfAbsent(makerOf(slot) + "|" + titleOf(slot), slot)
        for (slot in ordered) {
            if (!isLoose(slot)) continue
            val id = makerOf(slot) + "|" + titleOf(slot)
            val keep = target[id]
            if (keep == null) { target[id] = slot; continue }
            if (keep == slot) continue
            seriesRows.getOrPut(keep) { mutableListOf() } += seriesRows.remove(slot) ?: emptyList()
            seriesSlot.remove(slot)
        }
        for (item in loose) {
            val keep = target[item.maker + "|" + item.title] ?: continue
            seriesRows.getOrPut(keep) { mutableListOf() } += item.row
        }
    }

    // ---- Stacked alert ---------------------------------------------------------------------------

    /** Things with the same kind, label and amount, told once ("To BTG Internacional ×28"). */
    private class Cluster(val items: MutableList<Item>, val first: Int) {
        val count get() = items.size
        val time get() = items.mapNotNull { it.time }.maxOrNull() ?: 0L
        val kind get() = items[0].kind
    }

    /** Newest first; the same time keeps run order. */
    private fun clusters(items: List<Item>): List<Cluster> {
        val found = mutableListOf<Cluster>()
        val index = mutableMapOf<String, Int>()
        items.forEachIndexed { position, item ->
            if (!item.groupable) {
                found += Cluster(mutableListOf(item), position)
                return@forEachIndexed
            }
            val key = "${item.kind}|${item.label}|${item.amount ?: -1}|${item.currency}"
            val at = index[key]
            if (at != null) found[at].items += item
            else {
                index[key] = found.size
                found += Cluster(mutableListOf(item), position)
            }
        }
        return found.sortedWith(compareByDescending<Cluster> { it.time }.thenBy { it.first })
    }

    /** "Netflix, R$ 28,90", "To BTG ×28" (an example), or with the rows' total ([sum], the sublist). */
    private fun textOf(cluster: Cluster, sum: Boolean, t: GroupActivityText): String {
        val first = cluster.items[0]
        val amount = first.amount?.let { t.money(it * (if (sum) cluster.count else 1), first.currency) }
        if (cluster.count > 1) {
            val label = "${first.label} ×${cluster.count}"
            return if (sum && amount != null) "$label, $amount" else label
        }
        return if (amount != null) "${first.label}, $amount" else first.label
    }

    /** The counts line and the sublist: deleted, edited, added (the approved design's order). */
    private val KIND_ORDER = listOf(Kind.DELETED, Kind.EDITED, Kind.ADDED)

    private fun countKey(kind: Kind, one: Boolean): String {
        val base = "groups.activity.count." + kind.name.lowercase()
        return if (one) "$base.one" else base
    }

    /** Several things by one person: the summary, the alert's three lines and the in-app sublist. */
    private fun stacked(made: List<Item>, maker: String, run: GroupRunChanges, group: FamilyGroup, t: GroupActivityText): GroupActivityNotice {
        val who = name(maker, group, t)
        val total = made.size
        val counts = KIND_ORDER.mapNotNull { kind ->
            val n = made.count { it.kind == kind }
            if (n == 0) null else t.format(countKey(kind, n == 1), n.toString())
        }.joinToString(" · ")

        val all = clusters(made)
        val shown = all.take(3)
        val examples = shown.map { textOf(it, false, t) }.toMutableList()
        val more = total - shown.sumOf { it.count }
        if (more > 0) examples += t.format("groups.activity.more", more.toString())

        val details = mutableListOf<GroupNoticeLine>()
        for (kind in KIND_ORDER) {
            val ofKind = all.filter { it.kind == kind }
            if (ofKind.isEmpty()) continue
            details += GroupNoticeLine("h", t.format("groups.activity.header." + kind.name.lowercase(), ofKind.sumOf { it.count }.toString()))
            for (cluster in ofKind.take(MAX_LINES_PER_KIND)) {
                details += GroupNoticeLine(kind.code, textOf(cluster, true, t), if (kind == Kind.DELETED) null else cluster.items[0].row)
            }
            val rest = ofKind.drop(MAX_LINES_PER_KIND).sumOf { it.count }
            if (rest > 0) details += GroupNoticeLine(kind.code, t.format("groups.activity.more", rest.toString()))
        }
        return GroupActivityNotice(
            groupId = run.groupId, memberUid = maker,
            body = t.format("groups.activity.summary", who, total.toString(), group.name),
            details = details, groupName = group.name,
            headline = t.format("groups.activity.stack.made", who, total.toString()),
            stack = listOf(counts, examples.joinToString(" · ")),
            time = made.mapNotNull { it.time }.maxOrNull(),
        )
    }

    /** The example of one changed row: its name and amount. */
    private fun example(
        table: String, row: SyncRowState, maker: String, sentence: String, kind: Kind,
        group: FamilyGroup, t: GroupActivityText, lookup: RowLookup,
    ): Item {
        fun named(value: SyncValue?, fallback: String) = text(value)?.ifEmpty { null } ?: t[fallback]
        return when (table) {
            "transactions" -> Item(maker, sentence, kind, named(row.values["title"], "groups.activity.aTransaction"),
                kotlin.math.abs(int(row.values["amount"]) ?: 0), group.currency, groupable = true)
            "wallet_entries" -> {
                val wallet = lookup.row("Wallets", "uuid", text(row.values["wallet_uuid"]) ?: "")
                val fallback = when (text(row.values["kind"])) {
                    "income" -> "groups.activity.anIncome"
                    "adjustment" -> "groups.activity.aCorrection"
                    "transfer_out" -> "groups.activity.aTransfer"
                    else -> "groups.activity.anExpense"
                }
                Item(maker, sentence, kind, named(row.values["title"], fallback), kotlin.math.abs(int(row.values["amount_minor"]) ?: 0),
                    (wallet?.get("currency") as? String) ?: group.currency, groupable = true)
            }
            "credit_cards" -> Item(maker, sentence, kind, named(row.values["name"], "groups.activity.aCard"))
            "wallets" -> Item(maker, sentence, kind, named(row.values["name"], "groups.activity.aWallet"))
            "credit_card_statements" -> {
                val card = text(row.values["credit_card_uuid"])?.let { lookup.row("CreditCards", "uuid", it)?.get("name") as? String }
                    ?.ifEmpty { null } ?: t["groups.activity.aCard"]
                Item(maker, sentence, kind, t.format("groups.activity.example.statement", card))
            }
            "budgets", "currency_budgets" -> {
                val currency = if (table == "budgets") group.currency else planCurrency(row, group, lookup)
                Item(maker, sentence, kind, t.format("groups.activity.example.budget", monthName(int(row.values["month_date"]), t)),
                    if (kind == Kind.DELETED) null else int(row.values["amount"]) ?: 0, currency)
            }
            "budget_allocations", "currency_budget_allocations" -> {
                val currency = if (table == "budget_allocations") group.currency else planCurrency(row, group, lookup)
                val raw = text(row.values["category_key"])
                val custom = raw?.let { lookup.row("Categories", "key", it)?.get("name") as? String }?.ifEmpty { null }
                val label = custom ?: raw?.let { TransactionCategory.fromKey(it).builtIn }?.let { t["category.${it.key}"] }
                    ?: t["groups.activity.aCategory"]
                Item(maker, sentence, kind, label,
                    if (kind == Kind.DELETED) null else kotlin.math.abs(int(row.values["allocated_amount"]) ?: 0), currency)
            }
            else -> Item(maker, sentence, kind, sentence)
        }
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

    private fun allocationRule(row: SyncRowState) = com.arthurrios.finova.domain.series.RepeatRule.parse(text(row.values["repeat_rule"]))

    /** Rows the app makes by itself from another row. Their maker did not do anything new. */
    private fun isGenerated(table: String, id: String, row: SyncRowState, kind: Kind, changedIds: Map<String, Set<String>>, lookup: RowLookup): Boolean =
        // The total of someone's own view of the wallets is not the group's news.
        text(row.values["currency"])?.let(com.arthurrios.finova.domain.wallet.PlanKey::viewUuid) != null || when (table) {
            "transactions" -> {
                // Recurring months and installments hang off their series row.
                val parent = text(row.values["parent_transaction_uuid"])
                parent != null && (kind == Kind.ADDED || changedIds["transactions"]?.contains(parent) == true)
            }
            "budget_allocations", "currency_budget_allocations" -> {
                val parent = text(row.values["parent_allocation_uuid"])
                val rule = allocationRule(row)
                // A repeat with a rule: its later months are news only with its first one.
                if (rule != null) kind == Kind.ADDED && changedIds[table]?.contains(
                    com.arthurrios.finova.domain.importer.DeterministicIdentity.allocationRepeat(rule.group, java.time.YearMonth.from(rule.from)),
                ) != true
                else parent != null && (kind == Kind.ADDED || changedIds[table]?.contains(parent) == true)
            }
            // Made and removed per month with the card; only a change to one (paid, dates) is news.
            "credit_card_statements" -> kind != Kind.EDITED
            "wallet_entries" -> {
                // A transfer's main side is a transaction, already told. Repeats and installments hang
                // off their first entry.
                val transfer = text(row.values["transfer_uuid"])
                if (transfer != null) {
                    // Between two wallets there is no main side: the sender's entry tells it, once.
                    text(row.values["kind"]) != "transfer_out" || lookup.row("Transactions", "wallet_transfer_uuid", transfer) != null
                } else {
                    val series = text(row.values["series_uuid"])
                    series != null && series != id &&
                        (kind == Kind.ADDED || changedIds["wallet_entries"]?.contains(series) == true)
                }
            }
            else -> false
        }

    /** The money a wallet budget is in: its key is a currency, one wallet, or every account. */
    private fun planCurrency(row: SyncRowState, group: FamilyGroup, lookup: RowLookup): String {
        val key = text(row.values["currency"])
        if (key == null || key == PlanKey.ALL) return group.currency
        val wallet = PlanKey.walletUuid(key) ?: return key
        return lookup.row("Wallets", "uuid", wallet)?.get("currency") as? String ?: group.currency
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
                val currency = if (table == "budget_allocations") group.currency else planCurrency(row, group, lookup)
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
                    "transfer_out" -> "groups.activity.aTransfer"
                    else -> "groups.activity.anExpense"
                }
                val title = text(row.values["title"])?.ifEmpty { null } ?: t[fallback]
                val amount = t.money(kotlin.math.abs(int(row.values["amount_minor"]) ?: 0), currency)
                t.format(by(kind, "groups.activity.entry"), who, title, amount, walletName, group.name)
            }
            "currency_budgets" -> {
                val currency = planCurrency(row, group, lookup)
                val month = monthName(int(row.values["month_date"]), t)
                // Whose budget: a currency's, one wallet's, or the one for every account.
                val plan = text(row.values["currency"]) ?: currency
                val owner = if (plan == PlanKey.ALL) t["groups.activity.allWallets"]
                else PlanKey.walletUuid(plan)?.let { named("Wallets", SyncValue.Text(it), "groups.activity.aWallet") } ?: currency
                if (kind == Kind.DELETED) {
                    t.format("groups.activity.currencyBudget.deleted", who, owner, month, group.name)
                } else {
                    val amount = t.money(int(row.values["amount"]) ?: 0, currency)
                    t.format("groups.activity.currencyBudget.set", who, owner, month, amount, group.name)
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
