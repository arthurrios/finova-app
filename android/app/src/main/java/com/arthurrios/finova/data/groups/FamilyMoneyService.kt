package com.arthurrios.finova.data.groups

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.DeleteAct
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.FamilyMoneyItem
import com.arthurrios.finova.domain.groups.FamilyNotes
import com.arthurrios.finova.domain.groups.FamilyPartView
import com.arthurrios.finova.domain.groups.FamilyPreset
import com.arthurrios.finova.domain.groups.FamilyRequest
import com.arthurrios.finova.domain.groups.FamilySettings
import com.arthurrios.finova.domain.groups.FamilyShared
import com.arthurrios.finova.domain.groups.FamilyTransfer
import com.arthurrios.finova.domain.groups.FamilyTransferLink
import com.arthurrios.finova.domain.groups.GroupAction
import com.arthurrios.finova.domain.groups.GroupActivityNotice
import com.arthurrios.finova.domain.groups.GroupActivityText
import com.arthurrios.finova.domain.groups.GroupDataKind
import com.arthurrios.finova.domain.groups.GroupLocalSpace
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupRules
import com.arthurrios.finova.domain.groups.GroupWire
import com.arthurrios.finova.domain.groups.isHydrated
import com.arthurrios.finova.domain.sync.SyncJson
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID

/**
 * The database side of money between Personal and a group (port of iOS `FamilyMoneyService`): writes both
 * rows of a transfer, asks for money and answers, keeps a row in Personal in step with the group's row, and
 * puts together what an adult shares with the owner. Only local edits: the sync sends them.
 * One database per login, so a row with no group is this login's Personal.
 */
class FamilyMoneyService(
    private val account: String,
    private val db: () -> SupportSQLiteDatabase,
    private val local: GroupLocalSpace,
    private val transaction: (() -> Unit) -> Unit,
    /** The currency of this phone's Personal. */
    private val currency: () -> String,
    private val text: () -> GroupActivityText,
    private val zone: ZoneId = ZoneId.systemDefault(),
    /** This login's own months, for what they share ([FamilyLedgerReader.personal]). */
    private val personal: (withEntries: Boolean) -> Map<String, FamilyShared.Month> = { emptyMap() },
    /** What a limited person shares, as their part has it, on the owner's phone: (group, uid) to `family_share`. */
    private val sharedText: (groupId: String, uid: String) -> String? = { _, _ -> null },
    private val now: () -> Instant = Instant::now,
) {
    enum class Failure { NOT_ALLOWED, NOT_FOUND, INVALID_AMOUNT, OTHER_CURRENCY }
    class MoneyException(val failure: Failure) : Exception("Family money: $failure")

    sealed interface Direction {
        data object PersonalToGroup : Direction
        /** To this login's own Personal, or to someone else's. */
        data class GroupTo(val uid: String) : Direction
    }

    enum class RequestState { WAITING, REFUSED, SENT }

    private val settings = FamilySettings(local)
    private val sql get() = db()
    private fun fail(failure: Failure): Nothing = throw MoneyException(failure)

    // Who may

    fun mayTake(groupId: String): Boolean = FamilySettings.mayTake(account, groupId, local) && mayAdd(groupId)

    fun mayAdd(groupId: String): Boolean {
        val group = local.load(groupId) ?: return false
        return local.isHydrated(groupId, account) && GroupRules.decide(GroupAction.Create(GroupDataKind.TRANSACTIONS), account, group, true).isAllowed
    }

    /** The groups this login can move money with, by name. */
    val groups: List<FamilyGroup>
        get() = local.registeredZones(account).mapNotNull { local.load(it.groupId) }
            .filter { it.activeMember(account) != null && mayAdd(it.id) }.sortedBy { it.name.lowercase() }

    private fun sameCurrency(group: FamilyGroup) = group.currency.equals(currency(), ignoreCase = true)

    // Moving money

    /**
     * Writes the group's row and, when the money leaves or reaches this login's own Personal, that row too.
     * Someone else's Personal waits for their yes.
     */
    fun move(direction: Direction, groupId: String, amount: Long, date: LocalDate, note: String?, request: String? = null): FamilyTransferLink {
        if (amount <= 0) fail(Failure.INVALID_AMOUNT)
        val group = local.load(groupId) ?: fail(Failure.NOT_FOUND)
        if (!mayAdd(groupId)) fail(Failure.NOT_ALLOWED)
        val made = FamilyTransferLink(UUID.randomUUID().toString().uppercase(), groupId, note = clean(note), request = request)
        val link = when (direction) {
            Direction.PersonalToGroup -> made.copy(from = account)
            is Direction.GroupTo -> {
                if (!mayTake(groupId) || group.activeMember(direction.uid) == null) fail(Failure.NOT_ALLOWED)
                made.copy(to = direction.uid)
            }
        }
        if (link.person == account && !sameCurrency(group)) fail(Failure.OTHER_CURRENCY)
        transaction {
            insert(link, amount, date, inGroup = true, group)
            if (link.person == account) insert(link, amount, date, inGroup = false, group)
        }
        return link
    }

    /** Money the group sent this login goes into Personal, or back. */
    fun answer(transfer: FamilyTransfer, add: Boolean) {
        val group = local.load(transfer.link.groupId)
        if (transfer.link.to != account || group == null) fail(Failure.NOT_FOUND)
        if (add && !sameCurrency(group)) fail(Failure.OTHER_CURRENCY)
        transaction {
            if (add) insert(transfer.link, transfer.amount, transfer.date, inGroup = false, group)
            noteAnswer(transfer.link, if (add) FamilyNotes.Answer.ADDED else FamilyNotes.Answer.RETURNED)
        }
    }

    private fun noteAnswer(link: FamilyTransferLink, answer: FamilyNotes.Answer) =
        changeNotes(link.groupId) { it.copy(answers = it.answers.orEmpty() + (link.id to answer)) }

    /** Changes a transfer on its group row; the row in this phone's Personal follows at once. */
    fun change(link: FamilyTransferLink, amount: Long, date: LocalDate, note: String?) {
        if (amount <= 0) fail(Failure.INVALID_AMOUNT)
        if (!mayChange(link)) fail(Failure.NOT_ALLOWED)
        val changed = link.copy(note = clean(note))
        transaction {
            update(link.groupRow, changed, amount, date)
            if (isLive(link.personalRow)) update(link.personalRow, changed, amount, date)
        }
    }

    fun mayChange(link: FamilyTransferLink): Boolean {
        val row = row(link.groupRow)?.takeIf { !it.isDeleted && it.group == link.groupId } ?: return false
        return decide(GroupAction.Edit(GroupDataKind.TRANSACTIONS, row.maker), link.groupId)
    }

    private fun decide(action: GroupAction, groupId: String): Boolean {
        val group = local.load(groupId) ?: return false
        return GroupRules.decide(action, account, group, local.isHydrated(groupId, account)).isAllowed
    }

    private fun clean(note: String?): String? = note?.trim()?.take(120)?.ifEmpty { null }

    // Asking

    /** A limited person asks for money. The owner and the Partners see it. */
    fun ask(groupId: String, amount: Long, date: LocalDate, note: String?): FamilyRequest {
        if (amount <= 0) fail(Failure.INVALID_AMOUNT)
        val request = FamilyRequest(UUID.randomUUID().toString().uppercase(), amount, seconds(date), clean(note))
        val old = now().epochSecond - 60L * 24 * 3600
        val states = requests(groupId).associate { it.first.id to it.second }
        // Settled questions are kept two months, then go.
        changeNotes(groupId) { notes ->
            notes.copy(requests = notes.requests.orEmpty().filter { states[it.id] == RequestState.WAITING || it.date > old } + request)
        }
        return request
    }

    fun cancel(request: FamilyRequest, groupId: String) =
        changeNotes(groupId) { notes -> notes.copy(requests = notes.requests?.filter { it.id != request.id }) }

    /** This login's own questions, newest first. */
    fun requests(groupId: String): List<Pair<FamilyRequest, RequestState>> {
        val refused = refused(groupId, local) + FamilyPartView.read(settings.partViewText(groupId), zone).refused.orEmpty()
        val sent = answeredRequests(groupId)
        return settings.notes(account, groupId).requests.orEmpty().sortedByDescending { it.date }.map {
            it to if (it.id in sent) RequestState.SENT else if (it.id in refused) RequestState.REFUSED else RequestState.WAITING
        }
    }

    /** What others ask, for someone who may say yes. */
    fun asked(groupId: String): List<FamilyMoneyItem.Asked> {
        if (!FamilySettings.mayTake(account, groupId, local)) return emptyList()
        val group = local.load(groupId) ?: return emptyList()
        val done = refused(groupId, local) + answeredRequests(groupId)
        return group.activeMembers.filter { it.uid != account }.flatMap { member ->
            settings.notes(member.uid, groupId).requests.orEmpty().filter { it.id !in done }.map { FamilyMoneyItem.Asked(groupId, member.uid, it) }
        }.sortedBy { it.request.date }
    }

    fun approve(asked: FamilyMoneyItem.Asked): FamilyTransferLink = move(
        Direction.GroupTo(asked.uid), asked.groupId, asked.request.amount, day(asked.request.date), asked.request.note, asked.request.id,
    )

    fun refuse(asked: FamilyMoneyItem.Asked) {
        if (!mayTake(asked.groupId)) fail(Failure.NOT_ALLOWED)
        changeNotes(asked.groupId) { it.copy(refused = (it.refused.orEmpty() + asked.request.id).distinct().sorted()) }
    }

    /** Asked and sent, also when the money came back later: the question is not open again. */
    private fun answeredRequests(groupId: String): Set<String> = links(groupId, live = false).mapNotNull { it.link.request }.toSet()

    // What waits for this login

    /** Money the group sent this login, not in Personal yet and not sent back. */
    fun incoming(groupId: String): List<FamilyTransfer> {
        val answers = settings.notes(account, groupId).answers.orEmpty()
        return links(groupId, live = true).filter { transfer ->
            transfer.link.to == account && transfer.link.id !in answers && row(transfer.link.personalRow) == null &&
                // A limited person can not send money to themselves. Anyone else's row was checked when it came.
                (transfer.maker != account || FamilySettings.mayTake(account, groupId, local))
        }
    }

    fun waiting(groupId: String): List<FamilyMoneyItem> {
        val items = incoming(groupId).map { FamilyMoneyItem.Incoming(it) } + asked(groupId)
        val time = settings.member(account, groupId)?.access?.askedToSee ?: return items
        if (!mayShare(groupId)) return items
        val held = shared(groupId)
        return if (held.level == FamilyShared.Level.NOTHING && held.answered != time) items + FamilyMoneyItem.AskedToSee(groupId, time) else items
    }

    /** In every group of this login. */
    val allWaiting: List<FamilyMoneyItem>
        get() = local.registeredZones(account).filter { local.load(it.groupId)?.activeMember(account) != null }.flatMap { waiting(it.groupId) }

    /** The live transfers between the group and this person, newest first. */
    fun moved(uid: String, groupId: String): List<FamilyTransfer> =
        links(groupId, live = true).filter { it.link.person == uid }.sortedByDescending { it.date }

    /** The next item the dashboard opens by itself: each one only once on this phone. */
    fun takeUnseen(): FamilyMoneyItem? {
        val key = "family_money_seen:$account"
        val seen = strings(local.state(key)).orEmpty()
        val item = allWaiting.firstOrNull { it.id !in seen } ?: return null
        local.setState(key, SyncJson.write((seen + item.id).takeLast(200)))
        return item
    }

    /** The transfer a row is one side of, by its id. */
    fun linkOf(transactionId: Long): FamilyTransferLink? =
        sql.query("SELECT family_transfer FROM transactions WHERE id = ?", arrayOf<Any?>(transactionId))
            .use { if (it.moveToFirst()) FamilyTransferLink.read(it.getString(0)) else null }

    /** Sent to someone who has not said yes or no. */
    fun isWaiting(link: FamilyTransferLink): Boolean {
        val to = link.to ?: return false
        if (to == account && isLive(link.personalRow)) return false
        return settings.notes(to, link.groupId).answers?.containsKey(link.id) != true && row(link.groupRow)?.let { it.maker != to } == true
    }

    /** The transfer as it is now. From Personal when the group's row is not on this phone. */
    fun transfer(link: FamilyTransferLink): FamilyTransfer? = listOf(link.groupRow, link.personalRow).firstNotNullOfOrNull { uuid ->
        row(uuid)?.takeIf { !it.isDeleted }?.let { FamilyTransfer(it.link ?: link, it.amount, it.date, it.maker.orEmpty()) }
    }

    // Keeping both rows in step

    /**
     * The rows to delete together with [ids]. Deleting money that came from the group gives it back, when this
     * login may not delete the group's row. Throws before anything is deleted.
     */
    fun alsoDelete(ids: Collection<Long>): List<Long> {
        val more = mutableListOf<Long>()
        val giveBack = mutableListOf<FamilyTransferLink>()
        for (id in ids) {
            val link = linkOf(id) ?: continue
            val uuid = sql.query("SELECT uuid FROM transactions WHERE id = ?", arrayOf<Any?>(id)).use { if (it.moveToFirst()) it.getString(0) else null } ?: continue
            val partner = row(if (uuid == link.groupRow) link.personalRow else link.groupRow)?.takeIf { !it.isDeleted } ?: continue
            when {
                partner.group == null || decide(GroupAction.Delete(GroupDataKind.TRANSACTIONS, partner.maker), partner.group) -> more += partner.id
                link.to == account -> giveBack += link
                else -> fail(Failure.NOT_ALLOWED)
            }
        }
        giveBack.forEach { noteAnswer(it, FamilyNotes.Answer.RETURNED) }
        return more.filter { it !in ids }
    }

    /** Marks the other sides deleted, after [alsoDelete] named them: they are in another space than the screen's. */
    fun deleteRows(ids: Collection<Long>) = delete(ids.mapNotNull { id ->
        sql.query("SELECT uuid FROM transactions WHERE id = ?", arrayOf<Any?>(id)).use { if (it.moveToFirst()) it.getString(0) else null }
    })

    /**
     * After a group run, on any phone. The row in this login's Personal follows the group's row, and money
     * someone sent back leaves the group. Returns true when a row of the GROUP changed.
     * A group row that is only missing (another place, a group that went away) changes nothing.
     */
    fun settle(groupId: String): Boolean {
        for (transfer in links(groupId, live = true)) {
            if (transfer.link.person != account) continue
            val mine = row(transfer.link.personalRow)?.takeIf { !it.isDeleted } ?: continue
            if (mine.amount == transfer.amount && mine.date == transfer.date && mine.link == transfer.link) continue
            update(transfer.link.personalRow, transfer.link, transfer.amount, transfer.date)
        }
        delete(deletedLinks(groupId).filter { it.person == account && isLive(it.personalRow) }.map { it.personalRow })

        if (!FamilySettings.mayTake(account, groupId, local)) return false
        val group = local.load(groupId) ?: return false
        val returned = group.members.flatMap { member ->
            settings.notes(member.uid, groupId).answers.orEmpty().filterValues { it == FamilyNotes.Answer.RETURNED }.keys.map { "${member.uid}|$it" }
        }.toSet()
        val rows = links(groupId, live = true).filter { transfer ->
            transfer.link.to?.let { "$it|${transfer.link.id}" in returned } == true &&
                GroupRules.decide(GroupAction.Delete(GroupDataKind.TRANSACTIONS, transfer.maker), account, group, true).isAllowed
        }
        delete(rows.map { it.link.groupRow })
        return rows.isNotEmpty()
    }

    private fun delete(uuids: List<String>) {
        if (uuids.isEmpty()) return
        transaction {
            val isOuter = DeleteAct.open(sql)
            try {
                for (uuid in uuids) sql.execSQL("UPDATE transactions SET is_deleted = 1 WHERE uuid = ? AND is_deleted = 0", arrayOf<Any?>(uuid))
            } finally {
                if (isOuter) DeleteAct.close(sql, account, now().toEpochMilli())
            }
        }
    }

    // Rows

    private class Row(
        val id: Long, val group: String?, val maker: String?, val amount: Long, val date: LocalDate, val isDeleted: Boolean, val link: FamilyTransferLink?,
    )

    private fun row(uuid: String): Row? = sql.query(
        "SELECT id, shared_group_id, created_by_uid, amount, date, is_deleted, family_transfer FROM transactions WHERE uuid = ?", arrayOf<Any?>(uuid),
    ).use { c ->
        if (!c.moveToFirst()) null
        else Row(c.getLong(0), c.getString(1), c.getString(2), c.getLong(3), LocalDate.ofEpochDay(c.getLong(4)), c.getInt(5) != 0, FamilyTransferLink.read(c.getString(6)))
    }

    private fun isLive(uuid: String) = row(uuid)?.isDeleted == false

    /** The group rows that are one side of a transfer. A row whose link does not name it is ignored. */
    private fun links(groupId: String, live: Boolean): List<FamilyTransfer> = sql.query(
        "SELECT uuid, amount, date, created_by_uid, family_transfer FROM transactions WHERE shared_group_id = ? AND family_transfer IS NOT NULL " +
            (if (live) "AND is_deleted = 0 " else "") + "ORDER BY date, uuid", arrayOf<Any?>(groupId),
    ).use { c ->
        buildList {
            while (c.moveToNext()) {
                val link = FamilyTransferLink.read(c.getString(4)) ?: continue
                if (link.groupId == groupId && link.groupRow == c.getString(0)) add(FamilyTransfer(link, c.getLong(1), LocalDate.ofEpochDay(c.getLong(2)), c.getString(3).orEmpty()))
            }
        }
    }

    private fun deletedLinks(groupId: String): List<FamilyTransferLink> = sql.query(
        "SELECT uuid, family_transfer FROM transactions WHERE shared_group_id = ? AND family_transfer IS NOT NULL AND is_deleted = 1", arrayOf<Any?>(groupId),
    ).use { c -> buildList { while (c.moveToNext()) FamilyTransferLink.read(c.getString(1))?.takeIf { it.groupRow == c.getString(0) }?.let(::add) } }

    private fun month(date: LocalDate) = date.year * 100 + date.monthValue

    private fun insert(link: FamilyTransferLink, amount: Long, date: LocalDate, inGroup: Boolean, group: FamilyGroup) {
        val uuid = if (inGroup) link.groupRow else link.personalRow
        if (row(uuid) != null) return // another phone of this login did it
        // In the group the money comes from, or goes to, a person. In Personal, the group.
        val other = if (inGroup) group.members.firstOrNull { it.uid == link.person }?.name.orEmpty() else group.name
        val isIncome = (link.to != null) != inGroup
        val values = linkedMapOf<String, Any?>(
            "uuid" to uuid, "title" to text().format(if (isIncome) "family.transfer.fromTitle" else "family.transfer.toTitle", other),
            "category" to "transfer", "type" to if (isIncome) "income" else "expense", "amount" to amount, "date" to date.toEpochDay(),
            "budget_month" to month(date), "created_by_uid" to account, "shared_group_id" to if (inGroup) group.id else null,
            "business_day_rule" to "exact", "unadjusted_date" to date.toEpochDay(), "series_period" to month(date), "family_transfer" to link.text,
            "created_at" to now().toEpochMilli(), "is_recurring" to 0, "has_installments" to 0, "is_statement_overridden" to 0, "is_early_payment" to 0,
            "is_cancellation_refund" to 0, "is_statement_payment" to 0,
        )
        sql.execSQL("INSERT INTO transactions (${values.keys.joinToString()}) VALUES (${values.keys.joinToString { "?" }})", values.values.toTypedArray())
    }

    private fun update(uuid: String, link: FamilyTransferLink, amount: Long, date: LocalDate) = sql.execSQL(
        "UPDATE transactions SET amount = ?, date = ?, budget_month = ?, unadjusted_date = ?, series_period = ?, family_transfer = ? WHERE uuid = ?",
        arrayOf<Any?>(amount, date.toEpochDay(), month(date), date.toEpochDay(), month(date), link.text, uuid),
    )

    /** Noon, as transaction dates go on the wire. */
    private fun seconds(date: LocalDate) = date.atTime(12, 0).atZone(zone).toEpochSecond()
    private fun day(seconds: Long) = Instant.ofEpochSecond(seconds).atZone(zone).toLocalDate()

    private fun changeNotes(groupId: String, change: (FamilyNotes) -> FamilyNotes) {
        if (local.loadMembers(groupId).none { it.uid == account }) fail(Failure.NOT_FOUND)
        settings.setText(GroupWire.NOTES, change(settings.notes(account, groupId)).text, account, groupId)
    }

    // What an adult shares

    /** The person's own choice, as their phone has it. */
    fun shared(groupId: String): FamilyShared = FamilyShared.read(settings.text(GroupWire.SHARE, account, groupId), zone)

    /** Only from inside this person's own part, where nobody but the owner reads it. */
    fun mayShare(groupId: String): Boolean =
        settings.member(account, groupId)?.access?.preset == FamilyPreset.INDEPENDENT && settings.partViewText(groupId) != null

    fun share(level: FamilyShared.Level, groupId: String) {
        if (!mayShare(groupId) && level != FamilyShared.Level.NOTHING) fail(Failure.NOT_ALLOWED)
        write(FamilyShared(level, settings.member(account, groupId)?.access?.askedToSee), groupId)
    }

    /** Brings what the person shares up to date. Called before each of their group runs. */
    fun refreshShared(groupId: String) {
        val held = shared(groupId)
        if (held.level == FamilyShared.Level.NOTHING) return
        // No longer in their own part, or no longer an Independent: nothing of theirs may travel.
        write(FamilyShared(if (mayShare(groupId)) held.level else FamilyShared.Level.NOTHING, held.answered), groupId)
    }

    private fun write(shared: FamilyShared, groupId: String) {
        val full = if (shared.level == FamilyShared.Level.NOTHING) shared
        else shared.copy(currency = currency(), months = personal(shared.level == FamilyShared.Level.EVERYTHING))
        settings.setText(GroupWire.SHARE, full.text(zone), account, groupId)
    }

    /** On the owner's phone: who shares what, read from their parts. Nothing of it is in the group's rows. */
    fun sharedWithMe(groupId: String): List<Pair<GroupMember, FamilyShared>> {
        val group = local.load(groupId)?.takeIf { it.isOwner(account) } ?: return emptyList()
        return settings.members(groupId).mapNotNull { member ->
            val person = group.activeMember(member.uid)
            if (member.access?.preset != FamilyPreset.INDEPENDENT || person == null) return@mapNotNull null
            FamilyShared.read(sharedText(groupId, member.uid), zone).takeIf { it.level != FamilyShared.Level.NOTHING }?.let { person to it }
        }
    }

    /** The owner asks to see an adult's own money. They may say no, and only the first look is a question. */
    fun askToSee(uid: String, groupId: String) {
        val access = settings.member(uid, groupId)?.access?.takeIf { it.preset == FamilyPreset.INDEPENDENT }
        if (local.load(groupId)?.isOwner(account) != true || access == null) fail(Failure.NOT_ALLOWED)
        settings.save(access.withAskedToSee(now().epochSecond), uid, groupId, account)
    }

    // Alerts

    /**
     * What is new since the last time, once on this phone. A question of this person's that got a no is news
     * only when this phone already knew the group.
     */
    fun notices(groupId: String): List<GroupActivityNotice> {
        val group = local.load(groupId)?.takeIf { it.activeMember(account) != null } ?: return emptyList()
        val waiting = waiting(groupId)
        val refused = requests(groupId).filter { it.second == RequestState.REFUSED }.map { it.first }
        val key = "family_money_alerts:$groupId:$account"
        val old = strings(local.state(key))
        val now = (waiting.map { it.id } + refused.map { "no:${it.id}" }).sorted()
        if (now == old) return emptyList()
        local.setState(key, SyncJson.write(now))
        // The owner turned this person's alerts off. The app still shows what waits.
        if (!group.isOwner(account) && settings.member(account, groupId)?.access?.alertNames?.isEmpty() == true) return emptyList()

        val t = text()
        fun name(uid: String) = group.members.firstOrNull { it.uid == uid }?.name ?: t["groups.activity.someone"]
        fun money(amount: Long) = t.money(amount, group.currency)
        fun notice(uid: String, line: String, rows: List<String> = emptyList()) =
            GroupActivityNotice(groupId, uid, "${group.name}: $line", rows = rows, groupName = group.name, headline = line)
        return waiting.filter { it.id !in old.orEmpty() }.map { item ->
            when (item) {
                is FamilyMoneyItem.Incoming -> notice(
                    item.transfer.maker, t.format("family.money.alert.incoming", name(item.transfer.maker), money(item.transfer.amount)),
                    listOf("transactions|${item.transfer.link.groupRow}"),
                )
                is FamilyMoneyItem.Asked -> notice(item.uid, t.format("family.money.alert.asked", name(item.uid), money(item.request.amount)))
                is FamilyMoneyItem.AskedToSee -> notice(group.ownerUid, t.format("family.money.alert.see", name(group.ownerUid)))
            }
        } + if (old == null) emptyList() else refused.filter { "no:${it.id}" !in old }
            .map { notice(group.ownerUid, t.format("family.money.alert.refused", money(it.amount))) }
    }

    companion object {
        /** Only a no from someone who may decide counts. */
        fun refused(groupId: String, local: GroupLocalSpace): Set<String> = local.loadMembers(groupId)
            .filter { FamilySettings.mayTake(it.uid, groupId, local) }
            .flatMap { FamilyNotes.read(local.memberText(groupId, it.uid, GroupWire.NOTES)).refused.orEmpty() }.toSet()

        private fun strings(text: String?): List<String>? =
            text?.let { runCatching { (SyncJson.parse(it) as List<*>).map { s -> s as String } }.getOrNull() }
    }
}
