package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncChange
import com.arthurrios.finova.domain.sync.SyncRowKey
import com.arthurrios.finova.domain.sync.SyncRowState

/** The maker's side of encrypted group notices (iOS `GroupNoticeOutgoing`). */
object GroupNoticeOutgoing {
    /** The clock triggers' mark for "the whole row is new" (`SyncFieldClocks.ALL_FIELDS`). */
    private const val ALL_FIELDS = "*"

    /**
     * The run as the other phones will see it: each sent row with its state now, and before it the
     * same row without the fields this run sent (empty = a new row). The maker is this login, and
     * `account` is empty so the notifier does not skip "my own" changes.
     * [newFields]: per row, the fields that were new to the cloud ("*" = the whole row). A push
     * carries the whole row, so without them every edit looked like a new row.
     */
    fun run(
        groupId: String,
        sent: List<SyncChange>,
        me: String,
        newFields: Map<SyncRowKey, Set<String>> = emptyMap(),
        row: (SyncRowKey) -> SyncRowState?,
    ): GroupRunChanges {
        val keys = linkedSetOf<SyncRowKey>()
        val fields = mutableMapOf<SyncRowKey, MutableSet<String>>()
        for (change in sent) {
            val key = SyncRowKey(change.table, change.id)
            keys += key
            val new = newFields[key]
            val add = if (!new.isNullOrEmpty() && ALL_FIELDS !in new) new else change.values.keys
            fields.getOrPut(key) { mutableSetOf() } += add
        }
        val after = mutableMapOf<SyncRowKey, SyncRowState>()
        val before = mutableMapOf<SyncRowKey, SyncRowState?>()
        for (key in keys) {
            val now = row(key) ?: continue
            after[key] = now
            val gone = fields[key].orEmpty()
            val previous = now.copy(values = now.values - gone, clocks = now.clocks - gone)
            before[key] = previous.takeIf { it.values.isNotEmpty() }
        }
        return GroupRunChanges(
            groupId = groupId, account = "", changed = keys, makers = keys.associateWith { me },
            wasFirstPull = false, before = before, after = after,
        )
    }

    /** One box content per notice. The row keys ride on the first one: the receiving app skips its own notice for them. */
    fun contents(
        groupId: String,
        notices: List<GroupActivityNotice>,
        rows: Set<SyncRowKey>,
        makeId: () -> String = { java.util.UUID.randomUUID().toString().uppercase() },
    ): List<GroupNoticeContent> {
        val rowKeys = rows.map { "${it.table}|${it.id}" }.sorted()
        return notices.mapIndexed { index, notice ->
            notice.content(id = makeId(), rows = if (index == 0) rowKeys else emptyList())
        }
    }
}

/** The relay calls of encrypted notices (iOS `GroupNoticeSending`). */
interface GroupNoticeSending : GroupNoticeOwnerDelete {
    /** This login sent [rows] to the group; [notices] are the sentences about them. */
    fun send(groupId: String, notices: List<GroupActivityNotice>, rows: Set<SyncRowKey>, noticeKey: ByteArray, tokens: List<String>)
    /** Owner's phone: the group's relay entry for this key (once per key). */
    fun registerOwner(groupId: String, noticeKey: ByteArray)
    /** Tries the pending relay deletes again (app open, group runs). */
    fun retryPendingDeletes()
    /** A View only member's phone: its own signed address, sealed, to the owner's phones. */
    fun sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: ByteArray, tokens: List<String>) {}
    /** The same, for the parts of their photo ([GroupPhotoRelay]). */
    fun sendPhoto(groupId: String, parts: List<GroupNoticePhotoPart>, noticeKey: ByteArray, tokens: List<String>) {}

    companion object {
        val NONE = object : GroupNoticeSending {
            override fun send(groupId: String, notices: List<GroupActivityNotice>, rows: Set<SyncRowKey>, noticeKey: ByteArray, tokens: List<String>) {}
            override fun registerOwner(groupId: String, noticeKey: ByteArray) {}
            override fun retryPendingDeletes() {}
            override fun deleteOwner(groupId: String) {}
        }
    }
}
