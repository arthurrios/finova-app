package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncLocalStore
import com.arthurrios.finova.domain.sync.SyncRowKey

/**
 * The notice work of one group run (the encrypted-notice part of iOS `GroupSyncController.run`).
 * [GroupDriveRunner] calls [prepare] after the first full pull, before its second session, and
 * [afterRun] once at the end of the run.
 */
interface GroupNoticeSteps {
    /** Writes this phone's notice data in the group. True when it wrote rows the run must send. */
    fun prepare(target: GroupZoneTarget, account: String): Boolean = false

    /** The run is over: tell the other members' phones what this phone sent (one call per run). */
    fun afterRun(
        target: GroupZoneTarget,
        account: String,
        sent: List<SyncChange>,
        sentFields: Map<SyncRowKey, Set<String>>,
        store: SyncLocalStore,
    ) {}

    companion object {
        val NONE = object : GroupNoticeSteps {}
    }
}

/**
 * - The owner's phone makes the group's notice key once, and a new one when a member left.
 * - Every phone that can write puts its push address on its own member row. The "Notify me about
 *   changes" switch off puts "" (the other phones stop sending to it).
 */
class GroupNoticeRun(
    private val local: GroupLocalSpace,
    /** The FCM address Firebase last gave this phone (null: none yet). */
    private val pushToken: () -> String?,
    /** iOS `GroupActivityNotifier.isEnabled`: this login's switch for the group (default on). */
    private val alertsOn: (groupId: String, account: String) -> Boolean = { _, _ -> true },
    private val data: GroupNoticeData = GroupNoticeData(local),
    private val log: (String) -> Unit = {},
    private val sender: GroupNoticeSending = GroupNoticeSending.NONE,
    /** The maker's language (this phone's): the other phones show the text as written here. */
    private val text: () -> GroupActivityText = { GroupActivityText.en },
    private val lookup: GroupActivityNotifier.RowLookup = GroupActivityNotifier.RowLookup { _, _, _ -> null },
) : GroupNoticeSteps {
    override fun prepare(target: GroupZoneTarget, account: String): Boolean {
        val groupId = target.groupId
        var wrote = false
        if (target.ownedHere && data.ensureNoticeKey(groupId)) wrote = true
        // A member left or was removed: a new key, so their copy of the old one stops working.
        if (target.ownedHere && data.rotateIfMemberLeft(groupId)) {
            wrote = true
            log("[Notices] ${groupId.take(8)}: new notice key, a member left")
        }
        val pushed = pushToken() ?: return wrote
        val token = if (alertsOn(groupId, account)) pushed else ""
        if (!data.isViewOnly(groupId, account) && data.setMyToken(token, groupId, account, local.deviceId)) wrote = true
        return wrote
    }

    /**
     * iOS `GroupSyncController.sendNotices`: one call for the whole run, only for what THIS phone
     * sent, to the other members' phones only. The owner's phone also keeps the group on the relay.
     * Nothing without a notice key.
     */
    override fun afterRun(
        target: GroupZoneTarget,
        account: String,
        sent: List<SyncChange>,
        sentFields: Map<SyncRowKey, Set<String>>,
        store: SyncLocalStore,
    ) {
        val groupId = target.groupId
        val key = data.noticeKey(groupId) ?: return
        if (target.ownedHere) sender.registerOwner(groupId, key)
        if (sent.isEmpty()) return
        val group = local.load(groupId) ?: return
        val mine = data.myTokens(groupId, account)
        val tokens = data.otherMembersTokens(groupId, account).filter { it !in mine }
        if (tokens.isEmpty()) return
        val run = GroupNoticeOutgoing.run(groupId, sent, account, sentFields) { store.row(it) }
        val notices = GroupActivityNotifier.notices(run, group, text(), lookup)
        if (notices.isEmpty()) return
        sender.send(groupId, notices, run.changed, key, tokens)
    }
}
