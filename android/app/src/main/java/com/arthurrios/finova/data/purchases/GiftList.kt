package com.arthurrios.finova.data.purchases

import com.arthurrios.finova.domain.purchases.AndroidPlans
import com.arthurrios.finova.domain.purchases.PlanTier

/**
 * Subscriptions (2.0): Arthur's gift list. Firestore `gifts/<lowercased sign-in email>` (or
 * `gifts/<Firebase uid>`, for Apple "Hide My Email" and email+password accounts) gives a
 * person Plus or Family with no purchase. Fields: tier ("plus" | "family"), until
 * (timestamp, optional = no end), note (optional, never read). Read through the Firestore REST
 * address with the user's Firebase ID token, so no Firestore SDK is needed. firestore.rules lets
 * a signed-in user read only the doc of their own uid or their own verified email. See docs/gift-list.md.
 * Mirrors iOS `GiftList.swift`.
 */
data class Gift(
    val tier: PlanTier,
    /** null = no end. */
    val untilMillis: Long?,
    /** When Firestore last gave this gift. */
    val checkedAtMillis: Long,
)

sealed class GiftFetchResult {
    data class Found(val gift: Gift) : GiftFetchResult()
    /** No gift (no doc, ended, unknown tier, or the rules said no). */
    data object None : GiftFetchResult()
    /** No answer (offline, server error): keep what the app remembers. */
    data object Failed : GiftFetchResult()
}

object GiftList {
    const val COLLECTION = "gifts"

    fun documentId(email: String): String = email.trim().lowercase()

    /** [docId] as it is: a lowercased email ([documentId]) or a uid (case kept). */
    fun documentUrl(projectId: String, docId: String): String? {
        val id = docId.trim()
        if (id.isEmpty() || projectId.isEmpty()) return null
        val encoded = id.map { c ->
            if (c.isLetterOrDigit() && c.code < 128 || c in "@._-+") c.toString()
            else c.toString().toByteArray().joinToString("") { "%%%02X".format(it) }
        }.joinToString("")
        return "https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/$COLLECTION/$encoded"
    }

    /** The HTTP answer → result. 404 (no doc) and 403 (rules said no) both mean "no gift". */
    fun interpret(status: Int, body: String, nowMillis: Long, familyOffered: Boolean = AndroidPlans.FAMILY_OFFERED): GiftFetchResult =
        when (status) {
            200 -> parse(body, nowMillis, familyOffered)?.let { GiftFetchResult.Found(it) } ?: GiftFetchResult.None
            403, 404 -> GiftFetchResult.None
            else -> GiftFetchResult.Failed
        }

    private fun field(body: String, name: String, kind: String): String? =
        Regex("\"$name\"\\s*:\\s*\\{\\s*\"$kind\"\\s*:\\s*\"([^\"\\\\]*)\"").find(body)?.groupValues?.get(1)

    /**
     * A Firestore REST document → Gift. null for an unknown tier, a broken date or a gift that has
     * already ended. A gifted Family may own a group, like a buyer; with the code switch
     * [AndroidPlans.FAMILY_OFFERED] off it gives Plus.
     */
    fun parse(body: String, checkedAtMillis: Long, familyOffered: Boolean = AndroidPlans.FAMILY_OFFERED): Gift? {
        if (!body.contains("\"fields\"")) return null
        val tier = when (field(body, "tier", "stringValue")?.trim()?.lowercase()) {
            "plus" -> PlanTier.PLUS
            "family" -> if (familyOffered) PlanTier.FAMILY_OWNER else PlanTier.PLUS
            else -> return null
        }
        var until: Long? = null
        if (Regex("\"until\"\\s*:\\s*\\{\\s*\"timestampValue\"").containsMatchIn(body)) {
            val text = field(body, "until", "timestampValue") ?: return null
            until = runCatching { java.time.Instant.parse(text).toEpochMilli() }.getOrNull() ?: return null
        }
        if (until != null && checkedAtMillis >= until) return null
        return Gift(tier, until, checkedAtMillis)
    }

    /**
     * The email doc and the uid doc together: the better gift wins (higher tier, then the later end).
     * Any failure with no gift found = [GiftFetchResult.Failed] (keep the remembered gift).
     */
    fun merge(results: List<GiftFetchResult>): GiftFetchResult {
        val found = results.filterIsInstance<GiftFetchResult.Found>().map { it.gift }
        val best = found.maxWithOrNull(compareBy<Gift>({ it.tier.ordinal }, { it.untilMillis ?: Long.MAX_VALUE }))
        return when {
            best != null -> GiftFetchResult.Found(best)
            results.any { it is GiftFetchResult.Failed } -> GiftFetchResult.Failed
            else -> GiftFetchResult.None
        }
    }

    fun encode(g: Gift) = "${g.tier.name}|${g.untilMillis ?: ""}|${g.checkedAtMillis}"

    fun decode(text: String): Gift? {
        val parts = text.split('|')
        if (parts.size != 3) return null
        val tier = runCatching { PlanTier.valueOf(parts[0]) }.getOrNull() ?: return null
        val checked = parts[2].toLongOrNull() ?: return null
        return Gift(tier, parts[1].toLongOrNull(), checked)
    }

    /** Reads the person's email doc and uid doc (blocking: call off the main thread). */
    fun fetch(projectId: String, email: String?, uid: String, idToken: String, nowMillis: Long): GiftFetchResult =
        merge(listOfNotNull(email?.let { fetchDoc(projectId, documentId(it), idToken, nowMillis) },
            fetchDoc(projectId, uid, idToken, nowMillis)))

    private fun fetchDoc(projectId: String, docId: String, idToken: String, nowMillis: Long): GiftFetchResult {
        val url = documentUrl(projectId, docId) ?: return GiftFetchResult.None
        return runCatching {
            val connection = java.net.URL(url).openConnection() as java.net.HttpURLConnection
            connection.connectTimeout = 15_000
            connection.readTimeout = 15_000
            connection.useCaches = false
            connection.setRequestProperty("Authorization", "Bearer $idToken")
            try {
                val status = connection.responseCode
                val stream = if (status in 200..299) connection.inputStream else connection.errorStream
                val body = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
                interpret(status, body, nowMillis)
            } finally {
                connection.disconnect()
            }
        }.getOrDefault(GiftFetchResult.Failed)
    }
}
