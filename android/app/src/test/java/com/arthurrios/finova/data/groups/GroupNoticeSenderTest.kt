package com.arthurrios.finova.data.groups

import com.arthurrios.finova.domain.groups.GroupActivityNotice
import com.arthurrios.finova.domain.groups.GroupNoticeBox
import com.arthurrios.finova.domain.sync.SyncRowKey
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twins of the iOS `GroupNoticeBoxTests` sender, pending-delete and log-line tests. */
class GroupNoticeSenderTest {
    private class Secrets : OwnerSecrets, PendingDeletes {
        val saved = mutableMapOf<String, String>()
        val items = mutableMapOf<String, PendingDelete>()
        override fun secret(groupId: String) = saved[groupId]
        override fun existing(groupId: String) = saved[groupId]
        override fun remove(groupId: String) { saved.remove(groupId) }
        override fun allPending() = items.toMap()
        override fun savePending(entry: PendingDelete, groupId: String) { items[groupId] = entry }
        override fun removePending(groupId: String) { items.remove(groupId) }
    }

    private val calls = mutableListOf<Pair<String, Map<String, Any?>>>()
    private var status = 200
    private var secrets = Secrets()
    private val stamps = MemoryStringStore()
    private val secret = "a".repeat(64)
    private fun sender() = GroupNoticeSender({ name, data -> calls += name to data; status to null }, secrets, secrets, stamps, queue = { it.run() })
    private val key = ByteArray(32) { 7 }

    init { secrets.saved["G1"] = secret }

    @Test fun eachNoticeIsOneSealedCallToTheOtherPhonesOnly() {
        val notices = listOf(
            GroupActivityNotice("G1", "uid-ana", "Ana added Pharmacy"),
            GroupActivityNotice("G1", "uid-carla", "Carla joined Casa"),
        )
        val tokens = (1..45).map { "token-$it-000000000000000000" }
        sender().send("G1", notices, setOf(SyncRowKey("transactions", "T1")), key, tokens)
        assertEquals(listOf("groupNotice", "groupNotice"), calls.map { it.first })
        val first = calls[0].second
        assertEquals(GroupNoticeBox.joinSecret(key), first["joinSecret"])
        assertEquals("the relay takes 40 at most", 40, (first["tokens"] as List<*>).size)
        val box = first["box"] as String
        assertEquals(2088, box.length)
        val opened = GroupNoticeBox.open(box, key)
        assertEquals("Ana added Pharmacy", opened.b)
        assertEquals(listOf("transactions|T1"), opened.r)
        assertEquals("rows ride on the first one only", emptyList<String>(), GroupNoticeBox.open(calls[1].second["box"] as String, key).r)

        calls.clear()
        sender().send("G1", notices, emptySet(), key, emptyList())
        assertTrue("nobody to alert: no call", calls.isEmpty())
    }

    @Test fun theOwnerPutsTheGroupOnTheRelayOncePerKey() {
        sender().registerOwner("G1", key)
        sender().registerOwner("G1", key)
        assertEquals(1, calls.size)
        assertEquals(GroupNoticeBox.sha256Hex(secret), calls[0].second["ownerHash"])
        assertEquals(GroupNoticeBox.sha256Hex(GroupNoticeBox.joinSecret(key)), calls[0].second["joinHash"])
        sender().registerOwner("G1", ByteArray(32) { 8 })
        assertEquals("a new key: a new join proof", 2, calls.size)
        status = 500
        sender().registerOwner("G1", ByteArray(32) { 9 })
        sender().registerOwner("G1", ByteArray(32) { 9 })
        assertEquals("not stamped after a failure: tried again", 4, calls.size)
    }

    @Test fun aFailedDeleteKeepsTheEntryAndTheSecret() {
        for (code in listOf(0, 403, 404, 429, 500)) {
            status = code
            sender().deleteOwner("G1")
            assertEquals("$code: try again later", secret, secrets.items["G1"]?.secret)
            assertNotNull(secrets.saved["G1"])
        }
        assertEquals("no answer (offline) does not use up a try", 4, secrets.items["G1"]?.tries)
    }

    @Test fun theServersOkEndsItAndDropsTheSecret() {
        status = 500
        sender().deleteOwner("G1")
        status = 200
        sender().retryPendingDeletes()
        assertEquals(2, calls.size)
        assertEquals(mapOf("groupId" to "G1", "ownerSecret" to secret), calls.last().second)
        assertTrue(secrets.items.isEmpty())
        assertNull(secrets.saved["G1"])
    }

    @Test fun aRetryAfterARestartNeedsNoSignIn() {
        status = 0
        sender().deleteOwner("G1")
        secrets.saved.clear()
        stamps.values.clear()
        status = 200
        sender().retryPendingDeletes()
        assertEquals(mapOf("groupId" to "G1", "ownerSecret" to secret), calls.last().second)
        assertTrue(secrets.items.isEmpty())
    }

    @Test fun offlineNeverUsesUpTheTriesAndALastingRefusalStops() {
        status = 0
        sender().deleteOwner("G1")
        repeat(GroupNoticeSender.MAX_ATTEMPTS + 5) { sender().retryPendingDeletes() }
        assertEquals(0, secrets.items["G1"]?.tries)
        calls.clear()
        status = 403
        repeat(GroupNoticeSender.MAX_ATTEMPTS + 5) { sender().retryPendingDeletes() }
        assertEquals(GroupNoticeSender.MAX_ATTEMPTS, calls.size)
        assertTrue(secrets.items.isEmpty())
    }

    @Test fun aGroupNeverOnTheRelayHasNothingToDelete() {
        sender().deleteOwner("G2")
        assertTrue(calls.isEmpty())
        assertTrue(secrets.items.isEmpty())
    }

    @Test fun sealedOwnerSecretsAndPendingDeletesSurviveARestart() {
        val hardware = javax.crypto.KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val prefs = MemoryStringStore()
        fun store() = SealedNoticeSecrets(SealedStringStore(AesGcmSecretBox({ hardware }), prefs))
        val made = store().secret("G1")!!
        assertTrue(Regex("^[0-9a-f]{64}$").matches(made))
        assertEquals(made, store().secret("G1"))
        store().savePending(PendingDelete(made, 3), "G1")
        assertEquals(mapOf("G1" to PendingDelete(made, 3)), store().allPending())
        store().removePending("G1")
        assertTrue(store().allPending().isEmpty())
        assertFalse(prefs.values.values.any { it.contains(made) })
    }

    @Test fun theLogLineHasCountsAndCodesButNoToken() {
        val token = "fcmTokenOfPhoneB:APA91bXYZ"
        val body = """{"result":{"sent":1,"failed":{"messaging/third-party-auth-error":2,"$token":1},"dead":[3]}}"""
        val line = GroupNoticeReport.line("groupNotice", 200, body)
        assertEquals("groupNotice answered 200 delivered 1 messaging/third-party-auth-error 2 other 1 gone 1", line)
        assertEquals("groupNotice answered 0", GroupNoticeReport.line("groupNotice", 0, null))
        assertEquals("registerNoticeGroup answered 403",
            GroupNoticeReport.line("registerNoticeGroup", 403, """{"error":{"status":"PERMISSION_DENIED","message":"wrong proof"}}"""))
    }
}
