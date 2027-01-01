package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveApi
import com.arthurrios.finova.domain.sync.DriveFile
import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD
import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncCloud
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncPullPage
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState
import com.arthurrios.finova.domain.sync.SyncRunOptions
import com.arthurrios.finova.domain.sync.SyncRunStatus
import com.arthurrios.finova.domain.sync.SyncSession
import com.arthurrios.finova.domain.sync.SyncValue
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import java.util.UUID

/*
 * Private family sharing on Google Drive (rules: [FamilyParts]; iCloud twin: iOS `FamilyPartService`).
 * The format is in docs/sync-wire-format.md, "A limited person's part in Google Drive".
 *
 * A part is a Drive folder of its own, shared only with that person, with a key of its own and two slot
 * files: the owner's and the person's.
 *
 * - The owner's file holds ONE whole copy of everything the person may see, and is replaced as a whole. A
 *   row that is hidden later is simply not in the next copy. (A slot is always sent as a whole, so this
 *   costs nothing more.)
 * - The person's file holds their changes, like in any group.
 *
 * The owner's phone: [collect] takes the person's changes into the group, [fill] brings the copy up to
 * date. When the part is ready, the person's member row says where to go (`place` = an invite with the
 * part's key). Once their phone reads the part, they lose the group's own folder and the group gets a new key.
 * The person's phone: [next] and [move].
 */

/** The owner's copy inside a part. */
object FamilyPartCopy {
    /** Names one copy; the newest `at` (milliseconds) counts. */
    private const val COPY = "copy"
    private const val AT = "at"
    /** Tells that the content is the same, so nothing is written again. */
    private const val DIGEST = "digest"
    private const val VIEW = "view"
    private const val VIEW_CLOCK = "viewClock"

    class Header(val copy: String, val at: Long, val digest: String, val view: String, val viewClock: HybridLogicalClock?)

    fun header(content: DriveSlotContent): Header? = content.entries.mapNotNull { entry ->
        val p = entry.properties
        Header(p[COPY] ?: return@mapNotNull null, p[AT]?.toLongOrNull() ?: 0, p[DIGEST].orEmpty(), p[VIEW].orEmpty(), p[VIEW_CLOCK]?.let(HybridLogicalClock::parse))
    }.maxByOrNull { it.at }

    fun hash(text: String): String =
        MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8)).take(12).joinToString("") { "%02x".format(it) }

    /** The same rows, values and clocks give the same text. The clock of `part_view` is left out: it may be new each time. */
    fun digest(rows: Map<SyncRowKey, SyncRowState>): String = hash(
        rows.entries.sortedWith(compareBy({ it.key.table }, { it.key.id })).joinToString("\n") { (key, row) ->
            DriveSyncCloud.encodeChange(SyncChange(key.table, key.id, row.values.toSortedMap(), (row.clocks - GroupWire.PART_VIEW).toSortedMap()))
        },
    )

    fun write(
        rows: Map<SyncRowKey, SyncRowState>, groupId: String, key: ByteArray, epoch: Int, digest: String, view: String, viewClock: HybridLogicalClock?, at: Long,
    ): DriveSlotContent {
        val copy = UUID.randomUUID().toString().replace("-", "").take(16)
        val space = DriveGroupCloud.space(groupId)
        val changes = rows.entries.sortedWith(compareBy({ rank(it.key.table) }, { it.key.table }, { it.key.id }))
            .map { (key, row) -> SyncChange(key.table, key.id, row.values.filterKeys { it in row.clocks }, row.clocks.filterKeys { it in row.values }) }
        val files = changes.chunked(DriveSyncCloud.MAX_CHANGES_PER_FILE).ifEmpty { listOf(emptyList()) }
        return DriveSlotContent(
            files.mapIndexed { index, batch ->
                val seq = index + 1
                DriveSlotEntry(
                    UUID.randomUUID().toString(), "$space.$copy.changes.${String.format(Locale.ROOT, "%010d", seq)}.jsonl",
                    mapOf("space" to space, "kind" to "changes", "device" to copy, "seq" to "$seq", COPY to copy, AT to "$at", DIGEST to digest, VIEW to view) +
                        listOfNotNull(viewClock?.let { VIEW_CLOCK to it.toString() }),
                    GroupDriveCrypto.seal(GroupDrivePacking.pack(DriveSyncCloud.encodeLines(batch)), key, epoch, groupId),
                )
            },
        )
    }

    /** The rows of the newest copy. Null: the owner's file has none. */
    fun rows(content: DriveSlotContent, groupId: String, keys: Map<Int, ByteArray>): Map<SyncRowKey, SyncRowState>? {
        val copy = header(content)?.copy ?: return null
        val out = linkedMapOf<SyncRowKey, SyncRowState>()
        for (entry in content.entries.filter { it.properties[COPY] == copy }) {
            val lines = GroupDrivePacking.unpack(GroupDriveCrypto.open(entry.data, keys, groupId))
            for (change in DriveSyncCloud.decodeLines(lines, entry.name)) {
                val row = SyncRowKey(change.table, change.id)
                out[row] = FamilyParts.merged(out[row], change)
            }
        }
        return out
    }

    private fun rank(table: String) = when (table) {
        GroupWire.GROUPS_TABLE -> 0
        GroupWire.MEMBERS_TABLE -> 1
        else -> 2
    }
}

class FamilyDriveParts(
    private val local: GroupLocalSpace,
    private val backend: () -> DriveGroupBackend?,
    private val keys: GroupKeyStore,
    /** The group's months as the owner sees them, by month ([FamilyPartView.monthKey]). */
    private val ledgers: (groupId: String, account: String, withBalance: Boolean) -> Map<String, FamilyLedger>,
    /** Questions for money that got a no. */
    private val refused: (groupId: String) -> Set<String> = { emptySet() },
    private val zone: ZoneId = ZoneId.systemDefault(),
    private val now: () -> Long = System::currentTimeMillis,
    private val log: (String) -> Unit = {},
) {
    private val settings = FamilySettings(local)

    private fun google(): DriveGroupBackend = requireNotNull(backend()) { "Google Drive is not connected" }

    private fun partKey(groupId: String, uid: String) = "$PART$groupId:$uid"
    private fun readKey(folder: String) = "family_drive_read:$folder"

    /** What a person lets the owner see of their own money, as their part has it (owner's phone). */
    fun sharedText(groupId: String, uid: String): String? = local.state(shareKey(groupId, uid))
    private fun shareKey(groupId: String, uid: String) = "$SHARED$groupId:$uid"

    private fun folder(place: String) = DriveSlotPlace.folderId(place)

    private fun isPartOf(place: FamilyPlace?, groupId: String, uid: String) = place?.zone == FamilyParts.zoneName(groupId, uid)

    /** The person's part, as their row says it, or as this phone kept it while they come back. */
    private fun part(member: FamilySettings.Member, groupId: String): DriveGroupInvite? {
        if (isPartOf(member.place, groupId, member.uid)) {
            val url = member.place!!.url
            val invite = DriveGroupInvite.parse(url) ?: return null // an iCloud part
            if (local.state(partKey(groupId, member.uid)) != url) local.setState(partKey(groupId, member.uid), url)
            return invite
        }
        return local.state(partKey(groupId, member.uid))?.let(DriveGroupInvite::parse)
    }

    /** What the group needs on Drive for private sharing: new slot files, owned by this login. */
    private fun canFill(main: GroupZoneTarget) = main.isSlots && !main.isPart && main.ownedHere

    // The owner's phone: what people changed

    /** Every part's changes, into the group on this phone. The group's run then sends them on. */
    fun collect(main: GroupZoneTarget, account: String): List<GroupRunChanges> {
        if (!canFill(main)) return emptyList()
        return settings.members(main.groupId).filter { it.uid != account && !it.isRemoved }.mapNotNull { member ->
            val part = part(member, main.groupId) ?: return@mapNotNull null
            runCatching { collect(member, part, main.groupId, account) }
                .onFailure { log("[Family] part of ${member.uid.take(6)} not read: $it") }.getOrNull()
        }
    }

    /** Only the files of the person's own slot. */
    private class PersonFiles(private val files: DriveApi, private val person: String) : DriveApi by files {
        override fun list(properties: Map<String, String>): List<DriveFile> = files.list(properties).filter { it.ownerId == person }
    }

    /** Lets only the person's own kind of changes by ([FamilyParts.inbound]). */
    private class Inbox(
        private val inner: SyncCloud, private val memberRow: String, private val access: FamilyAccess?, private val store: SyncLocalStore, private val onShare: (String?) -> Unit,
    ) : SyncCloud {
        override fun accountMarker(): String? = null
        override fun claim(account: String) {}
        override fun push(changes: List<SyncChange>, device: String) {} // `fill` sends
        override fun pull(after: String?, limit: Int): SyncPullPage {
            val page = inner.pull(after, limit)
            // For the owner only: it never goes into the group's own files, which others read.
            page.changes.filter { it.table == GroupWire.MEMBERS_TABLE && it.id == memberRow && GroupWire.SHARE in it.values }
                .maxByOrNull { it.clocks[GroupWire.SHARE]?.toString().orEmpty() }
                ?.let { onShare(FamilyParts.text(it.values[GroupWire.SHARE])) }
            return page.copy(changes = page.changes.mapNotNull { FamilyParts.inbound(it, memberRow, store.row(SyncRowKey(it.table, it.id)), access) })
        }
    }

    private fun collect(member: FamilySettings.Member, part: DriveGroupInvite, groupId: String, account: String): GroupRunChanges? {
        val cloudId = member.cloudId ?: return null
        val google = google()
        val folder = folder(part.folderId)
        val slot = google.slotStore(part.folderId).slots().firstOrNull { it.person == cloudId } ?: return null
        if (slot.lastWriter != cloudId || local.state(readKey(folder)) == slot.revision) return null // nothing of theirs, or read

        val store = local.partStore(groupId, account, folder)
        val clock = HybridLogicalClockGenerator(local.deviceId)
        val files = SealedDriveFolder(PersonFiles(google.files(part.folderId), cloudId), groupId, packs = true) { GroupKeyChain(part.key, part.epoch) }
        val guarded = GroupGuardedCloud(
            inner = Inbox(DriveSyncCloud(files, DriveGroupCloud.space(groupId), local.deviceId), GroupWire.memberRowUuid(groupId, member.uid), member.access, store) { local.setState(shareKey(groupId, member.uid), it) },
            groupId = groupId, me = account, myCloudId = google.myPermissionId(), zoneOwnerCloudId = GroupGuardedCloud.CURRENT_USER,
            store = store, clock = clock, log = log, takesHistory = false, loadGroup = { local.load(groupId) },
        )
        val options = SyncRunOptions(pullOnly = true)
        val report = SyncSession(store, guarded, clock).run(options)
        if (guarded.needsRepull) {
            // A phone of the person became known in this pull: judge its changes again.
            local.forgetPart(groupId, account, folder)
            report.changed += SyncSession(store, guarded, clock).run(options).changed
        }
        for ((key, fields) in guarded.restores) local.restamp(key, fields, clock)
        // The owner vouches for the person's phones, so everyone else's phones know who wrote their rows.
        for (key in guarded.endorsements) local.restamp(key, setOf(GroupWire.DEVICE_IDS), clock)
        if (report.status == SyncRunStatus.Ok) local.setState(readKey(folder), slot.revision)
        if (report.changed.isEmpty()) return null
        return GroupRunChanges(
            groupId, account, report.changed.toSet(), guarded.makers.filterKeys { it in report.changed }, wasFirstPull = false,
            before = guarded.before.filterKeys { it in report.changed },
            after = report.changed.mapNotNull { key -> store.row(key)?.let { key to it } }.toMap(),
        )
    }

    // The owner's phone: what people get

    /**
     * Brings every part up to date. True when the group's own rows changed and must be sent. [hasNews]:
     * this run brought or sent something. Without news a part is only looked at once a day (the balance of
     * the day), or while a person's phone is still moving.
     */
    fun fill(main: GroupZoneTarget, account: String, hasNews: Boolean): Boolean {
        val groupId = main.groupId
        if (!canFill(main)) return false
        val day = Instant.ofEpochMilli(now()).atZone(zone).toLocalDate().toString()
        val members = settings.members(groupId).filter { it.uid != account }
        if (members.none { it.isLimited || it.place != null || local.state(partKey(groupId, it.uid)) != null }) return false
        if (!hasNews && settings.filledDay(groupId) == day) return false
        settings.setFilledDay(null, groupId)
        var changed = false
        var isDone = true
        val shared by lazy { ledgers(groupId, account, members.any { it.isLimited && it.access?.seesBalance == true }) }
        for (member in members) {
            try {
                changed = when {
                    member.isRemoved -> removePart(member, groupId, account)
                    member.isLimited -> fill(member, main, account) { shared }
                    else -> bringBack(member, main, account)
                } || changed
            } catch (e: Exception) {
                isDone = false
                log("[Family] part of ${member.uid.take(6)} waits: $e")
            }
        }
        // A phone that did not take its new place yet: look again in the next run.
        val waits = settings.members(groupId).any {
            it.uid != account && !it.isRemoved && it.cloudId != null &&
                (it.isLimited && !settings.isClosed(it.uid, groupId) || !it.isLimited && local.state(partKey(groupId, it.uid)) != null)
        }
        if (isDone && !waits) settings.setFilledDay(day, groupId)
        return changed
    }

    private fun email(place: String, cloudId: String): String? = google().permissions(place).firstOrNull { it.id == cloudId }?.email

    private fun makePart(member: FamilySettings.Member, main: GroupZoneTarget): DriveGroupInvite? {
        val groupId = main.groupId
        val group = local.load(groupId) ?: return null
        // The address Google shared the group with. Only the owner sees it.
        val email = email(main.driveFolderId ?: return null, member.cloudId ?: return null) ?: return null
        val google = google()
        val place = google.createPart("Nituva – ${group.name}", groupId)
        try {
            google.share(place, email, DriveShareRole.WRITER)
        } catch (e: Exception) {
            runCatching { google.trashFolder(place) }
            throw e
        }
        val invite = DriveGroupInvite(
            groupId, place, google.myPermissionId(), 0, GroupDriveCrypto.newKey(), group.name, group.activeMember(group.ownerUid)?.name ?: "",
        )
        local.setState(partKey(groupId, member.uid), invite.url)
        return invite
    }

    private fun fill(member: FamilySettings.Member, main: GroupZoneTarget, account: String, ledgers: () -> Map<String, FamilyLedger>): Boolean {
        val groupId = main.groupId
        // Their Google account, from when they joined. Without it nobody can be let in.
        val cloudId = member.cloudId ?: return false
        if (isPartOf(member.place, groupId, member.uid) && part(member, groupId) == null) return false // an iCloud part
        val isNew = !isPartOf(member.place, groupId, member.uid)
        val part = part(member, groupId) ?: makePart(member, main) ?: run {
            log("[Family] ${member.uid.take(6)} has no Google address here: no part yet")
            return false
        }
        var changed = settings.clearAddresses(member.uid, groupId)
        // On the row first, so the copy says it too. The group gets it after this, when the part is whole.
        if (isNew) changed = settings.setPlace(FamilyPlace(FamilyParts.zoneName(groupId, member.uid), part.url), member.uid, groupId) || changed
        try {
            writeCopy(member, part, groupId, account, ledgers())
        } catch (e: Exception) {
            if (isNew) member.place?.let { settings.setPlace(it, member.uid, groupId) } ?: settings.clearPlace(member.uid, groupId)
            throw e
        }
        if (isNew) {
            settings.setBack(null, member.uid, groupId)
            settings.setClosed(false, member.uid, groupId)
        } else if (!settings.isClosed(member.uid, groupId) && settings.notes(member.uid, groupId).at == folder(part.folderId)) {
            val place = main.driveFolderId ?: return changed
            google().removePermission(place, cloudId)
            DriveGroupCloud.rotateKey(main, google(), keys)
            settings.setClosed(true, member.uid, groupId)
            // Their copy of the notice key stops working too.
            GroupNoticeData(local).rotateIfMemberLeft(groupId)
            log("[Family] ${member.uid.take(6)} now has only their part")
            changed = true
        }
        return changed
    }

    private class Held(val slot: DriveSlot, val content: DriveSlotContent, val header: FamilyPartCopy.Header?)

    private fun held(part: DriveGroupInvite): Pair<DriveSlotStore, Held> {
        val files = google().slotStore(part.folderId)
        val me = google().myPermissionId()
        val slot = files.slots().firstOrNull { it.person == me } ?: throw DriveSlotException.NoSlot()
        val content = DriveSlotContent.decode(files.read(slot.id, slot.revision), slot.id)
        return files to Held(slot, content, FamilyPartCopy.header(content))
    }

    private fun writeCopy(member: FamilySettings.Member, part: DriveGroupInvite, groupId: String, account: String, ledgers: Map<String, FamilyLedger>) {
        val person = FamilyPerson(member.uid, "", access = member.access)
        val asked = settings.notes(member.uid, groupId).requests.orEmpty().map { it.id }.toSet()
        val view = FamilyPartView.make(person, ledgers).copy(refused = (asked intersect refused(groupId)).sorted().ifEmpty { null }).text(zone)
        val rows = local.allRows(groupId, account)
        val clock = HybridLogicalClockGenerator(local.deviceId)
        for (row in rows.values) row.clocks.values.forEach(clock::observe)
        val (files, held) = held(part)
        held.header?.viewClock?.let(clock::observe)
        val viewHash = FamilyPartCopy.hash(view)
        val viewClock = held.header?.takeIf { it.view == viewHash }?.viewClock ?: clock.next()
        val wanted = FamilyParts.project(rows, person, settings.visibility(groupId), view, emptyMap(), zone) { viewClock }.toMutableMap()
        // Their own rows deleted by someone else: Drive has no other way to say it.
        for ((key, row) in rows) {
            if (row.isDeleted && key !in wanted && key.table != GroupWire.MEMBERS_TABLE && FamilyParts.text(row.values[GroupWire.CREATED_BY]) == member.uid) {
                wanted[key] = FamilyParts.tombstone(row)
            }
        }
        val digest = FamilyPartCopy.digest(wanted)
        if (held.header?.digest == digest) return
        if (held.header != null && now() - held.header.at in 0 until RECENT) {
            // Another of the owner's phones wrote a moment ago, and this one has nothing newer: leave it.
            val theirs = FamilyPartCopy.rows(held.content, groupId, mapOf(part.epoch to part.key)).orEmpty()
            val hasNews = wanted.any { (key, row) ->
                row.clocks.any { (field, at) -> field != GroupWire.PART_VIEW && theirs[key]?.clocks?.get(field)?.let { it < at } ?: true }
            }
            if (!hasNews && theirs.keys.containsAll(wanted.keys) && wanted.keys.containsAll(theirs.keys) && held.header.view == viewHash) return
        }
        put(files, held, wanted, part, digest, viewHash, viewClock)
        log("[Family] part of ${member.uid.take(6)}: ${wanted.size} rows")
    }

    private fun put(
        files: DriveSlotStore, held: Held, rows: Map<SyncRowKey, SyncRowState>, part: DriveGroupInvite, digest: String, view: String, viewClock: HybridLogicalClock?,
    ) {
        val at = maxOf(now(), (held.header?.at ?: 0) + 1)
        files.write(held.slot.id, FamilyPartCopy.write(rows, part.groupId, part.key, part.epoch, digest, view, viewClock, at).encoded())
    }

    /** The person sees everything again: back into the group's own folder, then their part goes. */
    private fun bringBack(member: FamilySettings.Member, main: GroupZoneTarget, account: String): Boolean {
        val groupId = main.groupId
        val cloudId = member.cloudId ?: return false
        val part = part(member, groupId) ?: return false
        val mainPlace = main.driveFolderId ?: return false
        val google = google()
        if (isPartOf(member.place, groupId, member.uid)) {
            val group = local.load(groupId) ?: return false
            if (google.permissions(mainPlace).none { it.id == cloudId }) {
                val role = if (group.activeMember(member.uid)?.isViewOnly == true) DriveShareRole.READER else DriveShareRole.WRITER
                google.share(mainPlace, email(part.folderId, cloudId) ?: return false, role)
            }
            val chain = keys.load(groupId)
            val key = chain?.currentKey ?: throw DriveGroupException.NoKey()
            val invite = DriveGroupInvite(
                groupId, google.currentPlace(mainPlace), google.myPermissionId(), chain.current, key, group.name, group.activeMember(group.ownerUid)?.name ?: "",
            )
            val changed = settings.setPlace(FamilyPlace("Group-$groupId", invite.url), member.uid, groupId)
            // Only their own row in the copy: where to go.
            val (files, held) = held(part)
            val row = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(groupId, member.uid))
            val rows = FamilyPartCopy.rows(held.content, groupId, mapOf(part.epoch to part.key))
            val mine = local.allRows(groupId, account)[row]
            if (rows != null && mine != null) {
                put(files, held, rows + (row to FamilyParts.ownMemberRow(mine)), part, "", held.header?.view.orEmpty(), held.header?.viewClock)
            }
            settings.setClosed(false, member.uid, groupId)
            settings.setBack(now(), member.uid, groupId)
            return changed
        }
        val back = settings.back(member.uid, groupId) ?: now().also { settings.setBack(it, member.uid, groupId) }
        val isHere = settings.notes(member.uid, groupId).at == folder(mainPlace)
        // The part stays a day, so each of their phones finds the way back; much longer when none did yet.
        if (now() - back >= (if (isHere) PART_STAYS else PART_WAITS)) removePart(member, groupId, account)
        return false
    }

    private fun removePart(member: FamilySettings.Member, groupId: String, account: String): Boolean {
        val part = part(member, groupId) ?: return false
        google().trashFolder(part.folderId)
        local.forgetPart(groupId, account, folder(part.folderId))
        local.setState(readKey(folder(part.folderId)), null)
        local.setState(partKey(groupId, member.uid), null)
        settings.setClosed(false, member.uid, groupId)
        settings.setBack(null, member.uid, groupId)
        local.setState(shareKey(groupId, member.uid), null)
        log("[Family] part of ${member.uid.take(6)} deleted")
        if (!isPartOf(member.place, groupId, member.uid)) return false
        settings.clearPlace(member.uid, groupId)
        return true
    }

    /** The group is deleted for everyone: its parts too. Read before the group leaves this phone. */
    fun partPlaces(groupId: String): List<String> = settings.members(groupId).mapNotNull { part(it, groupId)?.folderId }

    fun forgetParts(groupId: String) {
        for (prefix in listOf(PART, SHARED, FamilySettings.CLOSED, FamilySettings.BACK)) local.stateKeys("$prefix$groupId:").forEach { local.setState(it, null) }
        settings.setFilledDay(null, groupId)
    }

    // A person's phone

    /** Where the owner's phone says this login must read the group, when that is not where it reads it now. */
    fun next(current: GroupZoneTarget, account: String): DriveGroupInvite? {
        if (current.ownedHere || !current.isSlots) return null
        val url = FamilyPlace.read(local.memberText(current.groupId, account, GroupWire.PLACE))?.url ?: return null
        val invite = DriveGroupInvite.parse(url)?.takeIf { it.groupId == current.groupId } ?: return null
        val slots = DriveSlotPlace.parse(invite.folderId) ?: return null
        return invite.takeIf { slots.folder != folder(current.driveFolderId.orEmpty()) }
    }

    /**
     * Leaves this phone's whole copy of the group and reads the one of [invite]. False (and nothing changed)
     * when that place does not hold the group and this login yet. Throws [DriveSlotException.NotAllPicked]
     * when the person must choose its files first. [run]: one run of the group.
     */
    fun move(old: GroupZoneTarget, invite: DriveGroupInvite, account: String, run: (GroupZoneTarget) -> Unit): Boolean {
        val groupId = old.groupId
        val google = google()
        val owner = google.folderOwner(invite.folderId) ?: return false
        if (owner != invite.ownerCloudId) throw DriveGroupException.WrongOwner()
        val next = GroupZoneTarget.drive(groupId, invite.folderId, owner)
        // Looks first: nothing leaves this phone before the new place is here.
        val chain = MemoryKeys(GroupKeyChain(invite.key, invite.epoch))
        val look = DriveGroupCloud(next, google, chain, local.deviceId, null, log)
        val seen = mutableSetOf<SyncRowKey>()
        var token: String? = null
        do {
            val page = look.pull(token, 500)
            token = page.nextToken
            page.changes.mapTo(seen) { SyncRowKey(it.table, it.id) }
        } while (page.hasMore)
        val mine = SyncRowKey(GroupWire.MEMBERS_TABLE, GroupWire.memberRowUuid(groupId, account))
        if (look.zoneWasDeleted || SyncRowKey(GroupWire.GROUPS_TABLE, groupId) !in seen || mine !in seen) return false

        // On disk before anything goes: an app that stops in the middle puts it back later.
        keep(unsent(old, next, account), groupId, account)
        // No backup: it would keep a copy of what this person may no longer see.
        local.removeGroupLocally(groupId, account, { true }, "family-place")
        keys.remove(groupId)
        keys.save(chain.held, groupId)
        local.registerZone(next, account)
        old.driveFolderId?.let { local.setState("$LEFT$groupId:${folder(it)}", it) }
        local.setState("$LEFT$groupId:${folder(invite.folderId)}", null)
        GroupCopying.start(local, groupId, account)
        run(next)
        if (putBack(next, account)) run(next)
        log("[Family] ${groupId.take(8)}: this phone now uses ${if (next.isPart) "its own part" else "the whole group"}")
        return true
    }

    /**
     * The other places of the group this person's Google account may still open: the ones this phone moved away
     * from (a part stays a day for their other phones), and the one it did not move to yet. Who leaves gives
     * them all up.
     */
    fun leftPlaces(target: GroupZoneTarget, account: String): List<String> =
        local.stateKeys("$LEFT${target.groupId}:").mapNotNull(local::state) + listOfNotNull(next(target, account)?.folderId)

    fun forgetLeftPlaces(groupId: String) = local.stateKeys("$LEFT$groupId:").forEach { local.setState(it, null) }

    private class MemoryKeys(var held: GroupKeyChain) : GroupKeyStore {
        override fun load(groupId: String): GroupKeyChain = held
        override fun save(chain: GroupKeyChain, groupId: String) { held = chain }
        override fun remove(groupId: String) {}
    }

    /** After a run of this phone's part: takes off what the owner's copy does not hold any more. Returns those rows. */
    fun dropHidden(target: GroupZoneTarget, account: String): Set<SyncRowKey> {
        val groupId = target.groupId
        val place = target.driveFolderId ?: return emptySet()
        val files = google().slotStore(place)
        val slot = files.slots().firstOrNull { it.person == target.cloudOwner && it.lastWriter == it.person } ?: return emptySet()
        val key = "family_part_seen:$groupId"
        if (local.state(key) == slot.revision) return emptySet()
        val chain = keys.load(groupId) ?: return emptySet()
        val copy = FamilyPartCopy.rows(DriveSlotContent.decode(files.read(slot.id, slot.revision), slot.id), groupId, chain.keys) ?: return emptySet()
        val unsent = local.syncStore(groupId, account).dirtyChanges().map { SyncRowKey(it.table, it.id) }.toSet()
        val gone = local.allRows(groupId, account).filter { (row, state) ->
            row.table in PART_TABLES && row !in copy && row !in unsent && FamilyParts.text(state.values[GroupWire.CREATED_BY]) != account
        }.keys
        if (gone.isNotEmpty()) local.removeRows(gone, groupId)
        local.setState(key, slot.revision)
        return gone
    }

    /** Says on this login's row which files this phone reads, once the owner gave it a place. True when it wrote. */
    fun noteWhereIAm(target: GroupZoneTarget, account: String): Boolean {
        val groupId = target.groupId
        if (target.ownedHere || local.memberText(groupId, account, GroupWire.PLACE).isNullOrEmpty()) return false
        val at = folder(target.driveFolderId ?: return false)
        val notes = settings.notes(account, groupId)
        return notes.at != at && settings.setText(GroupWire.NOTES, notes.copy(at = at).text, account, groupId)
    }

    // What a move takes along: this phone's changes that reached no cloud

    /** [isWhole]: every field is here, so the row can be made again when the new place does not have it. */
    private class Unsent(val change: SyncChange, val isWhole: Boolean, val isEdited: Boolean) {
        val key get() = SyncRowKey(change.table, change.id)
        fun toMap() = mapOf("c" to DriveSyncCloud.encodeChange(change), "w" to isWhole, "e" to isEdited)

        companion object {
            fun from(map: Map<*, *>): Unsent? =
                (map["c"] as? String)?.let(DriveSyncCloud::decodeChange)?.let { Unsent(it, map["w"] == true, map["e"] == true) }
        }
    }

    private fun unsentKey(groupId: String, account: String) = "family_unsent:$account:$groupId"

    private fun kept(groupId: String, account: String): List<Unsent> = local.state(unsentKey(groupId, account))?.let { text ->
        runCatching { (SyncJson.parse(text) as List<*>).mapNotNull { Unsent.from(it as Map<*, *>) } }.getOrNull()
    }.orEmpty()

    private fun keep(rows: List<Unsent>, groupId: String, account: String) {
        // Rows of a move that stopped are still there: both.
        val all = kept(groupId, account).filter { old -> rows.none { it.key == old.key } } + rows
        if (all.isNotEmpty()) local.setState(unsentKey(groupId, account), SyncJson.write(all.map { it.toMap() }))
    }

    private fun unsent(old: GroupZoneTarget, next: GroupZoneTarget, account: String): List<Unsent> {
        val store = local.syncStore(old.groupId, account)
        val dirty = store.dirtyChanges()
            // Not the group's own rows: the new place has its own, and this phone writes its row again there.
            .filter { it.table != GroupWire.GROUPS_TABLE && it.table != GroupWire.MEMBERS_TABLE }
            .map { change ->
                val row = store.row(SyncRowKey(change.table, change.id))
                Unsent(change, isWhole = row != null && change.values.keys.containsAll(row.values.keys), isEdited = true)
            }
        // Back to the whole group: a row of theirs that is not there was lost with the part.
        if (!old.isPart || next.isPart) return dirty
        val known = dirty.map { it.key }.toSet()
        return dirty + local.allRows(old.groupId, account).filter { (key, row) ->
            key !in known && key.table == "transactions" && !row.isDeleted && FamilyParts.text(row.values[GroupWire.CREATED_BY]) == account
        }.map { (key, row) -> Unsent(SyncChange(key.table, key.id, row.values.filterKeys { it in row.clocks }, row.clocks), isWhole = true, isEdited = false) }
    }

    /** What a move took along, back into the group once it is here. True when something must be sent. */
    fun putBack(target: GroupZoneTarget, account: String): Boolean {
        val groupId = target.groupId
        val held = kept(groupId, account)
        if (held.isEmpty()) return false
        val store = local.syncStore(groupId, account)
        if (!store.firstPullDone) return false
        val token = store.pullToken ?: return false
        val wanted = held.filter { item -> if (store.row(item.key) == null) item.isWhole else item.isEdited }
        if (wanted.isNotEmpty()) {
            val clock = HybridLogicalClockGenerator(local.deviceId)
            wanted.forEach { it.change.clocks.values.forEach(clock::observe) }
            val page = SyncPullPage(wanted.map { it.change }, token, hasMore = false)
            val fixed = object : SyncCloud {
                override fun accountMarker(): String? = null
                override fun claim(account: String) {}
                override fun push(changes: List<SyncChange>, device: String) {}
                override fun pull(after: String?, limit: Int) = page
            }
            SyncSession(store, fixed, clock).run(SyncRunOptions(pullOnly = true, confirmDeletes = true))
            for (item in wanted) local.restamp(item.key, item.change.values.keys, clock)
            log("[Family] ${groupId.take(8)} took ${wanted.size} unsent rows along")
        }
        local.setState(unsentKey(groupId, account), null)
        return wanted.isNotEmpty()
    }

    companion object {
        const val PART = "family_drive_part:"
        private const val LEFT = "family_left_place:"
        private const val SHARED = "family_drive_shared:"
        /** The tables a part can hold, apart from the group and its people. */
        private val PART_TABLES = setOf(
            "transactions", "categories", "credit_cards", "credit_card_statements", "budgets", "budget_allocations",
            "currency_budgets", "currency_budget_allocations", "wallets", "wallet_entries",
        )
        private const val RECENT = 10 * 60_000L
        private const val PART_STAYS = 24 * 3_600_000L
        private const val PART_WAITS = 30 * 24 * 3_600_000L
    }
}
