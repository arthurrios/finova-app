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
    /** Before the run pulls and sends: this login's photo goes out with it, also in a limited person's part. */
    fun beforeRun(target: GroupZoneTarget, account: String) {}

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
 * - It also puts this login's profile photo there ([GroupMemberPhotos]).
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
    /** This phone's signing keys for addresses (plan step 7e). Null: none (no key, no address box). */
    private val deviceKeys: GroupDeviceKeyStore? = null,
    /** This login's profile photo file, shown to the other members. Null: none. */
    private val profilePhoto: (account: String) -> ByteArray? = { null },
    private val shrinkPhoto: (ByteArray) -> ByteArray? = { null },
    /** A smaller photo for a View only member's relay: file, side in pixels, JPEG quality. */
    private val shrinkForRelay: (ByteArray, Int, Int) -> ByteArray? = { _, _, _ -> null },
    private val nowSeconds: () -> Long = { System.currentTimeMillis() / 1000 },
) : GroupNoticeSteps {
    override fun beforeRun(target: GroupZoneTarget, account: String) {
        if (!data.isViewOnly(target.groupId, account)) publishPhoto(target.groupId, account)
    }

    private fun publishPhoto(groupId: String, account: String): Boolean =
        profilePhoto(account)?.let { GroupMemberPhotos(local).publish(it, groupId, account, nowSeconds(), shrinkPhoto) } == true

    override fun prepare(target: GroupZoneTarget, account: String): Boolean {
        val groupId = target.groupId
        var wrote = false
        if (target.ownedHere && data.ensureNoticeKey(groupId)) wrote = true
        // A member left or was removed: a new key, so their copy of the old one stops working.
        if (target.ownedHere && data.rotateIfMemberLeft(groupId)) {
            wrote = true
            log("[Notices] ${groupId.take(8)}: new notice key, a member left")
        }
        val viewOnly = data.isViewOnly(groupId, account)
        // While this phone can write: its public signing key on its own row, so the owner can trust
        // its signed address later, if this member becomes View only.
        if (!viewOnly) {
            val signer = deviceKeys?.signer(groupId, account)
            if (signer != null && data.setMyDeviceKey(signer.publicKeyText, groupId, account, local.deviceId)) wrote = true
            if (publishPhoto(groupId, account)) wrote = true
        } else {
            sendPhotoToOwner(groupId, account)
        }
        val pushed = pushToken() ?: return wrote
        // A limited person gets no push: it would say what they may not see ([FamilyAlertRules] tells them).
        if (FamilySettings(local).isLimited(account, groupId)) return wrote
        val token = if (alertsOn(groupId, account)) pushed else ""
        if (viewOnly) sendAddressToOwner(token, groupId, account)
        else if (data.setMyToken(token, groupId, account, local.deviceId)) wrote = true
        return wrote
    }

    /**
     * A View only member's phone: its address goes to the owner's phones (the owner writes it), once
     * per new address and again after 6 hours while it is not on the row.
     */
    private fun sendAddressToOwner(token: String, groupId: String, account: String) {
        val now = nowSeconds()
        if (data.hasToken(token, groupId, account, local.deviceId) || !data.addressDue(groupId, token, now)) return
        val key = data.noticeKey(groupId) ?: return
        val signer = deviceKeys?.signer(groupId, account) ?: return
        val owners = data.ownerTokens(groupId).takeIf { it.isNotEmpty() } ?: return
        val address = GroupDeviceKeys.signed(GroupNoticeAddress(u = account, d = local.deviceId, t = token), groupId, signer, now)
        sender.sendAddress(groupId, address, key, owners)
        data.noteAddressSent(groupId, token, now)
    }

    /** A View only member's phone: its photo goes to the owner's phones the same way ([GroupPhotoRelay]). */
    private fun sendPhotoToOwner(groupId: String, account: String) {
        val photo = profilePhoto(account) ?: return
        val key = data.noticeKey(groupId) ?: return
        val signer = deviceKeys?.signer(groupId, account) ?: return
        val owners = data.ownerTokens(groupId).takeIf { it.isNotEmpty() } ?: return
        val parts = GroupPhotoRelay(local).due(photo, groupId, account, signer, nowSeconds(), shrinkForRelay)
        if (parts.isNotEmpty()) sender.sendPhoto(groupId, parts, key, owners)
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
