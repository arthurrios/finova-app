package com.arthurrios.finova.data.groups

import com.arthurrios.finova.domain.groups.GroupActivityNotice
import com.arthurrios.finova.domain.groups.GroupNoticeAddress
import com.arthurrios.finova.domain.groups.GroupNoticeBox
import com.arthurrios.finova.domain.groups.GroupNoticeContent
import com.arthurrios.finova.domain.groups.GroupNoticeOutgoing
import com.arthurrios.finova.domain.groups.GroupNoticePhotoPart
import com.arthurrios.finova.domain.groups.GroupNoticeSending
import com.arthurrios.finova.domain.groups.GroupPhotoRelay
import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowKey
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.Executors

/**
 * The maker's side of end-to-end encrypted group notices (iOS `GroupNoticeSender`,
 * functions/notice.js). After this phone sends changes to a family group, it writes the notice text
 * itself, seals it in a [GroupNoticeBox], and asks our relay to alert the OTHER members' phones.
 *
 * - Never this login's phones: only the other members' addresses go in the call.
 * - No sign-in token: App Check proves the call comes from this app; the relay sees no uid.
 * - Owner's phone: puts the group on the relay once per key (join proof hash + owner proof hash).
 *   The owner secret is random and stays on this phone, sealed.
 * - [send] and [sendAddress] run on the caller's thread (a group run, in a worker): the worker does
 *   not end before the call does. iOS holds background time for the same reason (`SendHold`).
 * - A failure only means the others see the change at their next pull.
 */
class GroupNoticeSender(
    /** One HTTPS call to a relay function: name, data → HTTP status (0 = no answer) and body. */
    private val transport: (name: String, data: Map<String, Any?>) -> Pair<Int, String?>,
    private val ownerSecrets: OwnerSecrets,
    private val pending: PendingDeletes,
    /** Which join proof each group is registered with ("groups.notice.registered.<group>"). */
    private val stamps: StringStore,
    /** The queue of owner calls (one thread in the app; tests run inline). */
    private val queue: (Runnable) -> Unit = Executors.newSingleThreadExecutor()::execute,
    private val log: (String) -> Unit = {},
) : GroupNoticeSending {

    override fun send(groupId: String, notices: List<GroupActivityNotice>, rows: Set<SyncRowKey>, noticeKey: ByteArray, tokens: List<String>) {
        if (notices.isEmpty() || tokens.isEmpty()) return
        val joinSecret = GroupNoticeBox.joinSecret(noticeKey)
        for (content in GroupNoticeOutgoing.contents(groupId, notices, rows)) {
            val box = runCatching { GroupNoticeBox.seal(content, noticeKey) }.getOrElse { log("[Notices] Box not sealed"); continue }
            call("groupNotice", mapOf("groupId" to groupId, "joinSecret" to joinSecret, "box" to box, "tokens" to tokens.take(MAX_TOKENS)))
        }
    }

    override fun sendAddress(groupId: String, address: GroupNoticeAddress, noticeKey: ByteArray, tokens: List<String>) {
        if (tokens.isEmpty()) return
        val box = runCatching { addressBox(groupId, address, noticeKey) }.getOrNull() ?: return
        call("groupNotice", mapOf(
            "groupId" to groupId, "joinSecret" to GroupNoticeBox.joinSecret(noticeKey), "box" to box,
            "tokens" to tokens.take(MAX_TOKENS), "kind" to "address",
        ))
    }

    override fun sendPhoto(groupId: String, parts: List<GroupNoticePhotoPart>, noticeKey: ByteArray, tokens: List<String>) {
        if (tokens.isEmpty()) return
        for (part in parts) {
            val box = runCatching { GroupPhotoRelay.box(groupId, part, noticeKey) }.getOrNull() ?: return
            call("groupNotice", mapOf(
                "groupId" to groupId, "joinSecret" to GroupNoticeBox.joinSecret(noticeKey), "box" to box,
                "tokens" to tokens.take(MAX_TOKENS), "kind" to "address",
            ))
        }
    }

    override fun registerOwner(groupId: String, noticeKey: ByteArray) = queue(Runnable {
        val joinHash = GroupNoticeBox.sha256Hex(GroupNoticeBox.joinSecret(noticeKey))
        val stampKey = "$STAMP$groupId"
        if (stamps.get(stampKey) == joinHash) return@Runnable
        val ownerSecret = ownerSecrets.secret(groupId) ?: return@Runnable
        val (status, _) = call("registerNoticeGroup", mapOf(
            "groupId" to groupId, "joinHash" to joinHash, "ownerHash" to GroupNoticeBox.sha256Hex(ownerSecret),
        ))
        if (status == 200) stamps.put(stampKey, joinHash)
    })

    override fun deleteOwner(groupId: String) = queue(Runnable {
        val secret = ownerSecrets.existing(groupId) ?: return@Runnable
        if (pending.allPending()[groupId] == null) pending.savePending(PendingDelete(secret, 0), groupId)
        tryDelete(groupId)
    })

    /** Needs no sign-in and no group: runs at app start too. */
    override fun retryPendingDeletes() = queue(Runnable {
        for (groupId in pending.allPending().keys.sorted()) tryDelete(groupId)
    })

    /** On the queue. Only the server's 200 ends it; no answer (offline) does not use up a try. */
    private fun tryDelete(groupId: String) {
        val entry = pending.allPending()[groupId] ?: return
        val (status, _) = call("deleteNoticeGroup", mapOf("groupId" to groupId, "ownerSecret" to entry.secret))
        if (status == 200) {
            pending.removePending(groupId)
            stamps.put("$STAMP$groupId", null)
            ownerSecrets.remove(groupId)
            return
        }
        if (status == 0) return
        val tries = entry.tries + 1
        if (tries >= MAX_ATTEMPTS) {
            log("[Notices] deleteNoticeGroup gave up after $tries refusals")
            pending.removePending(groupId)
        } else {
            pending.savePending(entry.copy(tries = tries), groupId)
        }
    }

    private fun call(name: String, data: Map<String, Any?>): Pair<Int, String?> {
        val answer = runCatching { transport(name, data) }.getOrDefault(0 to null)
        log("[Notices] " + GroupNoticeReport.line(name, answer.first, answer.second))
        return answer
    }

    companion object {
        /** A family is small; the relay refuses more. */
        const val MAX_TOKENS = 40
        /** Server answers per group before giving up (a lasting refusal must not call forever). */
        const val MAX_ATTEMPTS = 30
        private const val STAMP = "groups.notice.registered."

        /** The sealed address (the same fixed size as a notice). */
        fun addressBox(groupId: String, address: GroupNoticeAddress, noticeKey: ByteArray): String =
            GroupNoticeBox.seal(GroupNoticeContent(g = groupId, id = UUID.randomUUID().toString().uppercase(), b = "", a = address), noticeKey)
    }
}

/** One deleted group whose relay entry still has to go. */
data class PendingDelete(val secret: String, val tries: Int)

interface PendingDeletes {
    fun allPending(): Map<String, PendingDelete>
    fun savePending(entry: PendingDelete, groupId: String)
    fun removePending(groupId: String)
}

/** The owner's random secret per group (64 hex), made on first use. */
interface OwnerSecrets {
    fun secret(groupId: String): String?
    fun existing(groupId: String): String?
    fun remove(groupId: String)
}

/** Owner secrets and pending deletes, sealed with Android Keystore (iOS: the synced iCloud Keychain). */
class SealedNoticeSecrets(private val values: SealedStringStore, private val random: SecureRandom = SecureRandom()) :
    OwnerSecrets, PendingDeletes {
    @Synchronized override fun secret(groupId: String): String? = existing(groupId) ?: run {
        val made = ByteArray(32).also(random::nextBytes).joinToString("") { "%02x".format(it) }
        values.put("$OWNER$groupId", made)
        existing(groupId)
    }

    override fun existing(groupId: String): String? = values.get("$OWNER$groupId")
    override fun remove(groupId: String) = values.put("$OWNER$groupId", null)

    @Suppress("UNCHECKED_CAST")
    override fun allPending(): Map<String, PendingDelete> = values.keys(PENDING).mapNotNull { key ->
        val map = runCatching { SyncJson.parse(values.get(key) ?: return@mapNotNull null) as Map<String, Any?> }.getOrNull() ?: return@mapNotNull null
        val secret = map["secret"] as? String ?: return@mapNotNull null
        key.removePrefix(PENDING) to PendingDelete(secret, (map["tries"] as? Number)?.toInt() ?: 0)
    }.toMap()

    override fun savePending(entry: PendingDelete, groupId: String) =
        values.put("$PENDING$groupId", SyncJson.write(mapOf("secret" to entry.secret, "tries" to entry.tries)))

    override fun removePending(groupId: String) = values.put("$PENDING$groupId", null)

    private companion object {
        const val OWNER = "owner:"
        const val PENDING = "pending:"
    }
}

/**
 * The log line of one relay call: the call name, the HTTP status, and for groupNotice how many
 * phones Google or Apple accepted and each refusal code with its count. Never a token, id or box.
 */
object GroupNoticeReport {
    @Suppress("UNCHECKED_CAST")
    fun line(call: String, status: Int, body: String?): String {
        var text = "${safe(call)} answered $status"
        val result = runCatching { (SyncJson.parse(body ?: return text) as Map<String, Any?>)["result"] as Map<String, Any?> }.getOrNull()
            ?: return text
        (result["sent"] as? Number)?.let { text += " delivered ${it.toLong()}" }
        (result["failed"] as? Map<String, Any?>)?.let { failed ->
            val counts = sortedMapOf<String, Long>()
            for ((code, count) in failed) counts[safe(code)] = (counts[safe(code)] ?: 0) + ((count as? Number)?.toLong() ?: 0)
            for ((code, count) in counts) text += " $code $count"
        }
        (result["dead"] as? List<*>)?.takeIf { it.isNotEmpty() }?.let { text += " gone ${it.size}" }
        return text
    }

    private val SAFE = Regex("^[A-Za-z0-9/_-]{1,64}$")
    fun safe(code: String): String = if (SAFE.matches(code)) code else "other"
}
