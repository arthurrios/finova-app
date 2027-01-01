package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.sync.DeleteActCover
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncValue
import java.time.Instant
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId

/**
 * Private family sharing: what goes into one limited person's own copy of a group, and what comes back
 * from it (port of iOS `FamilyParts.swift`). Pure code; `FamilyPartService` does the cloud and database work.
 *
 * - The group's own place stays as it is, for the people who see everything.
 * - Each limited person gets their own place, a PART, shared with nobody else. It holds only the rows and
 *   amounts they may see, so nothing else ever reaches their phone.
 * - Only the owner's phone fills a part, and carries that person's changes into the group.
 * - A row keeps the clocks it has in the group. A field the person may not have goes empty, with its
 *   clock, so their phone never sends an emptiness of its own.
 */
data class FamilyPartView(
    /** By month ("2027-01"). Without expenses (they are rows), and with no amount used in the person's own limits. */
    val months: Map<String, FamilyMemberView> = emptyMap(),
    /** This person's questions for money that got a no ([FamilyRequest.id]). */
    val refused: List<String>? = null,
) {
    fun text(zone: ZoneId): String = SyncJson.write(compact("months" to months.mapValues { it.value.json(zone) }, "refused" to refused))

    /** The person's month on their own phone: what the owner worked out, and the rows they hold. */
    fun view(month: YearMonth, person: FamilyPerson, entries: List<FamilyEntry>, name: (String) -> String): FamilyMemberView {
        val access = person.access ?: return FamilyMemberView(isSettingUp = true)
        val held = months[monthKey(month)] ?: FamilyMemberView()
        // The limits from the person's settings, not from the last calculation.
        val own = entries.filter { it.authorId == person.id && !it.isIncome }
        val limits = listOfNotNull(access.simpleLimit?.let { FamilyMemberView.simple(it, access, own) }) +
            held.limits.mapNotNull { it.key }.mapNotNull { key ->
                (access.share(key) as? FamilyShare.OwnLimit)?.let { share ->
                    FamilyMemberView.Limit(key, name(key), share.amount, own.filter { it.categoryKey == key }.sumOf { it.amount })
                }
            }
        return held.copy(
            limits = limits,
            whole = held.whole.map { it.copy(name = it.key?.let(name) ?: "") },
            progress = held.progress.map { it.copy(name = name(it.key)) },
            addOnly = held.addOnly.map { it.copy(name = name(it.key)) },
            entries = entries,
        )
    }

    companion object {
        fun monthKey(month: YearMonth): String = "%04d-%02d".format(month.year, month.monthValue)

        fun read(text: String?, zone: ZoneId): FamilyPartView = readObject(text) { m ->
            FamilyPartView(
                (m["months"] as Map<*, *>).entries.associate { (k, v) -> k as String to FamilyMemberView.read(v as Map<*, *>, zone) },
                (m["refused"] as List<*>?)?.map { it as String },
            )
        } ?: FamilyPartView()

        fun make(person: FamilyPerson, ledgers: Map<String, FamilyLedger>): FamilyPartView = FamilyPartView(
            ledgers.mapValues { (_, ledger) ->
                val view = FamilyMemberView.make(person, ledger)
                view.copy(
                    entries = emptyList(), limits = view.limits.map { it.copy(name = "", used = 0) }, whole = view.whole.map { it.copy(name = "") },
                    progress = view.progress.map { it.copy(name = "") }, addOnly = view.addOnly.map { it.copy(name = "") },
                )
            }.filterValues { it != FamilyMemberView() }, // a month with nothing to say is not sent
        )
    }
}

/**
 * Where a person's phone should sync the group: their part, or the group itself. On the person's own
 * member row, written by the owner's phone once the place is ready. [url]: the iCloud share, or the Drive invite.
 */
data class FamilyPlace(val zone: String, val url: String) {
    val text: String get() = SyncJson.write(mapOf("zone" to zone, "url" to url))

    companion object {
        fun read(text: String?): FamilyPlace? = readObject(text) { FamilyPlace(it["zone"] as String, it["url"] as String) }
    }
}

object FamilyParts {
    const val ZONE_PREFIX = "GroupPart-"

    /** The same name on each of the owner's phones, and again when the person is limited a second time. */
    fun zoneName(groupId: String, uid: String): String =
        "$ZONE_PREFIX$groupId-${DeterministicIdentity.v5("grouppart|$groupId|$uid").replace("-", "")}"

    fun groupId(zone: String): String? = zone.takeIf { it.startsWith(ZONE_PREFIX) }?.removePrefix(ZONE_PREFIX)
        ?.substringBeforeLast('-', "")?.ifEmpty { null }

    // From the group to the part

    /** The fields another person's expense keeps. Nothing that links it to a card, a wallet, a statement or a series. */
    private val othersTransaction = setOf(
        "title", "category", "type", "amount", "date", "budget_month_date", GroupWire.CREATED_BY, SYNC_DELETED_FIELD, GroupWire.TRANSFER,
    )
    /** A deleted transfer still says so to the person whose Personal has the other side. */
    private val deletedTransfer = setOf(GroupWire.CREATED_BY, GroupWire.TRANSFER, SYNC_DELETED_FIELD)
    /** A card the person may use. Never its limit. */
    private val cardFields = setOf(
        "name", "last_four_digits", "card_brand", "closing_day", "due_day", "card_color", "created_at", GroupWire.CREATED_BY, SYNC_DELETED_FIELD,
    )
    /** A statement of that card: its dates only. Nothing paid or owed. */
    private val statementFields = setOf(
        "credit_card_uuid", "closing_date", "due_date", "is_dates_overridden", "created_at", GroupWire.CREATED_BY, SYNC_DELETED_FIELD,
    )
    private val ownTransactionDrops = setOf("statement_payment_uuid", "import_batch_uuid")
    private val cardLinks = setOf("credit_card_uuid", "statement_uuid")
    private val groupFields = setOf("name", "currency", GroupWire.OWNER_UID, "created_at", SYNC_DELETED_FIELD)
    private val memberFields = setOf(
        GroupWire.UID, "name", GroupWire.ROLE, GroupWire.DEVICE_IDS, GroupWire.IS_REMOVED, "joined_at", GroupWire.PHOTO, SYNC_DELETED_FIELD,
    )
    private val ownMemberFields = memberFields + setOf(
        GroupWire.PERMISSIONS, GroupWire.PUBLISHES, GroupWire.CLOUD_ID, GroupWire.ACCESS, GroupWire.PLACE, GroupWire.NOTES,
    )

    fun text(value: SyncValue?): String? = (value as? SyncValue.Text)?.value?.takeIf { it.isNotEmpty() }
    private fun isOn(value: SyncValue?) = value == SyncValue.Bool(true) || value == SyncValue.Int(1)
    private fun number(value: SyncValue?) = (value as? SyncValue.Int)?.value

    /** Every field stays with its clock; the ones not kept are empty. */
    private fun keeping(fields: Set<String>, row: SyncRowState) = SyncRowState(
        row.values.mapValues { (field, value) ->
            when {
                field in fields -> value
                value is SyncValue.Bool -> SyncValue.Bool(false)
                field == GroupWire.PUBLISHES -> SyncValue.Int(0)
                else -> SyncValue.Null
            }
        },
        row.clocks,
    )

    /** A deleted row of the person's own, for a place that can not take a row out (Google Drive): who made it, and that it is gone. */
    fun tombstone(row: SyncRowState): SyncRowState = keeping(setOf(GroupWire.CREATED_BY, SYNC_DELETED_FIELD), row)

    /** The person's own member row, as their part holds it. */
    fun ownMemberRow(row: SyncRowState): SyncRowState = keeping(ownMemberFields, row)

    /**
     * A group expense as the rules see it. Null for a row that is not one: a card statement, its payment, a
     * move between wallets, an installment already paid early, the first row of a series.
     */
    fun entry(id: String, row: SyncRowState, zone: ZoneId, visibility: Map<String, Boolean> = emptyMap()): FamilyEntry? {
        val v = row.values
        if (row.isDeleted || isOn(v["is_credit_card_statement"]) || isOn(v["is_statement_payment"])) return null
        if (text(v["wallet_transfer_uuid"]) != null || text(v["settled_by_transaction_uuid"]) != null) return null
        if ((isOn(v["is_recurring"]) || isOn(v["has_installments"])) && text(v["parent_transaction_uuid"]) == null) return null
        return FamilyEntry(
            id = id, title = text(v["title"]) ?: "", categoryKey = text(v["category"]), amount = number(v["amount"]) ?: return null,
            isIncome = text(v["type"])?.lowercase() == "income", authorId = text(v[GroupWire.CREATED_BY]) ?: "",
            date = Instant.ofEpochSecond(number(v["date"]) ?: return null).atZone(zone).toLocalDate(), visibility = visibility,
        )
    }

    /**
     * Everything one limited person's part must hold.
     * @param rows the group's rows on the owner's phone, deleted ones too.
     * @param visibility per expense, who it is shown to or hidden from.
     * @param view [FamilyPartView.text]. Keeps its clock in [mirror] while the text is the same.
     */
    fun project(
        rows: Map<SyncRowKey, SyncRowState>, person: FamilyPerson, visibility: Map<String, Map<String, Boolean>>, view: String,
        mirror: Map<SyncRowKey, SyncRowState>, zone: ZoneId, newClock: () -> HybridLogicalClock,
    ): Map<SyncRowKey, SyncRowState> {
        val access = person.access ?: return emptyMap()
        val part = linkedMapOf<SyncRowKey, SyncRowState>()
        val usedCategories = access.sharedKeys.toMutableSet()

        for ((key, row) in rows) {
            if (key.table != "transactions") continue
            val isOwn = text(row.values[GroupWire.CREATED_BY]) == person.id
            val transfer = FamilyTransferLink.read(text(row.values[GroupWire.TRANSFER]))
            if (row.isDeleted) {
                if (transfer != null && transfer.person == person.id) part[key] = keeping(deletedTransfer, row)
                continue
            }
            if (isOwn) {
                // Their own always, also a template or a move of their own. Never a card statement.
                if (isOn(row.values["is_credit_card_statement"]) || isOn(row.values["is_statement_payment"])) continue
                val drops = if (text(row.values["credit_card_uuid"])?.let(access::usesCard) == true) ownTransactionDrops else ownTransactionDrops + cardLinks
                part[key] = keeping(row.values.keys - drops, row)
            } else {
                val entry = entry(key.id, row, zone, visibility[key.id].orEmpty()) ?: continue
                if (transfer?.person != person.id && !FamilyMemberView.sees(entry, person, access)) continue
                part[key] = keeping(othersTransaction, row)
            }
            text(row.values["category"])?.let { usedCategories += it }
        }

        for ((key, row) in rows) {
            if (row.isDeleted) continue
            when (key.table) {
                GroupWire.GROUPS_TABLE -> {
                    val group = keeping(groupFields, row)
                    val sent = mirror[key]
                    val clock = sent?.clocks?.get(GroupWire.PART_VIEW)?.takeIf { sent.values[GroupWire.PART_VIEW] == SyncValue.Text(view) } ?: newClock()
                    part[key] = SyncRowState(group.values + (GroupWire.PART_VIEW to SyncValue.Text(view)), group.clocks + (GroupWire.PART_VIEW to clock))
                }
                GroupWire.MEMBERS_TABLE -> part[key] = keeping(if (text(row.values[GroupWire.UID]) == person.id) ownMemberFields else memberFields, row)
                // A name can say a lot: only the ones they meet, or made.
                "categories" -> if (text(row.values[GroupWire.CREATED_BY]) == person.id || text(row.values["key"])?.let { it in usedCategories } == true) part[key] = row
                "credit_cards" -> if (access.usesCard(key.id)) part[key] = keeping(cardFields, row)
                "credit_card_statements" ->
                    if (text(row.values["credit_card_uuid"])?.let(access::usesCard) == true) part[key] = keeping(statementFields, row)
                else -> {} // no budgets, allocations or wallets
            }
        }
        return part
    }

    data class Changes(val send: List<SyncChange> = emptyList(), val remove: List<SyncRowKey> = emptyList()) {
        val isEmpty: Boolean get() = send.isEmpty() && remove.isEmpty()
    }

    /**
     * What to send so that the part ([mirror]) becomes [wanted]. A row of the part that the group does not
     * know stays: it may be the person's own, refused or not read yet, and nothing of theirs is thrown away.
     */
    fun changes(mirror: Map<SyncRowKey, SyncRowState>, wanted: Map<SyncRowKey, SyncRowState>, knows: (SyncRowKey) -> Boolean): Changes {
        val send = wanted.mapNotNull { (key, row) ->
            val held = mirror[key]
            val isNews = row.clocks.any { (field, clock) -> held?.clocks?.get(field)?.let { it < clock } ?: true }
            if (!isNews) return@mapNotNull null
            val whole = merged(held, SyncChange(key.table, key.id, row.values, row.clocks, 1))
            SyncChange(key.table, key.id, whole.values.filterKeys { it in whole.clocks }, whole.clocks, 1)
        }
        // The group and its people first: their phone can judge nothing without them.
        val order = compareBy<SyncChange>({ rank(it.table) }, { it.table }, { it.id })
        return Changes(
            send.sortedWith(order),
            mirror.keys.filter { it !in wanted && knows(it) }.sortedWith(compareBy({ it.table }, { it.id })),
        )
    }

    private fun rank(table: String) = when (table) {
        GroupWire.GROUPS_TABLE -> 0
        GroupWire.MEMBERS_TABLE -> 1
        else -> 2
    }

    /** The part's own copy of a row after [change]: per field, the newer clock. */
    fun merged(row: SyncRowState?, change: SyncChange): SyncRowState {
        val values = row?.values.orEmpty().toMutableMap()
        val clocks = row?.clocks.orEmpty().toMutableMap()
        for ((field, value) in change.values) {
            val clock = change.clocks[field] ?: continue
            if (clocks[field]?.let { it >= clock } == true) continue
            values[field] = value
            clocks[field] = clock
        }
        return SyncRowState(values, clocks)
    }

    // From the part to the group

    private val ownMemberEdits = setOf("name", GroupWire.DEVICE_IDS, GroupWire.PHOTO, GroupWire.IS_REMOVED, GroupWire.PUBLISHES, GroupWire.NOTES)

    /**
     * The person's changes for the group: only their own kind of rows and only newer fields. Everything that
     * is left is then judged like any member's change ([GroupChangeGuard]).
     */
    fun inbound(change: SyncChange, memberRowId: String, local: SyncRowState?, access: FamilyAccess?): SyncChange? {
        var allowed: Set<String>? = null
        fun uses(card: SyncValue?) = text(card)?.let { access?.usesCard(it) == true } ?: true
        when {
            change.table == "transactions" -> {
                // Taking money out of the group is for people who see everything.
                val link = FamilyTransferLink.read(text(change.values[GroupWire.TRANSFER]))
                if (link?.to != null && change.values[GroupWire.TRANSFER] != local?.values?.get(GroupWire.TRANSFER)) return null
                // A card they may not use: the expense comes without it, and the one it had stays.
                if (!uses(change.values["credit_card_uuid"])) allowed = change.values.keys - cardLinks
            }
            change.table == "categories" || change.table == DeleteActCover.WIRE -> {}
            // A month of the card that only this person has bought in so far. Nobody else's statement changes.
            change.table == "credit_card_statements" && local == null && text(change.values["credit_card_uuid"]) != null &&
                uses(change.values["credit_card_uuid"]) -> allowed = statementFields
            change.table == GroupWire.MEMBERS_TABLE && change.id == memberRowId -> allowed = ownMemberEdits
            else -> return null
        }
        val keep = change.values.keys.filter { field ->
            val clock = change.clocks[field]
            (allowed?.contains(field) ?: true) && clock != null && local?.clocks?.get(field)?.let { it < clock } ?: true
        }.toSet()
        if (keep.isEmpty()) return null
        return change.copy(values = change.values.filterKeys { it in keep }, clocks = change.clocks.filterKeys { it in keep })
    }
}
