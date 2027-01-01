package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.importer.DeterministicIdentity
import com.arthurrios.finova.domain.sync.SyncJson
import java.time.ZoneId

/**
 * Money between a person's Personal and a family group (port of iOS `FamilyMoney.swift`). Pure values;
 * the database work is in `FamilyMoneyService`.
 *
 * A transfer is two ordinary transactions, one in each place, with the same [FamilyTransferLink]. The
 * group's row is the one that counts: the row in Personal follows it. Each phone writes only its own
 * login's Personal, so money from the group waits until the person takes it.
 *
 * - Anyone who may add expenses can send from their Personal to the group.
 * - Only the owner, or a Partner who sees everything, can send from the group to a Personal. Everyone
 *   else asks ([FamilyNotes.requests]).
 */
data class FamilyTransferLink(
    val id: String,
    val groupId: String,
    /** The login whose Personal the money left. Null: it left the group. */
    val from: String? = null,
    /** The login whose Personal gets the money. Null: the group gets it. */
    val to: String? = null,
    val note: String? = null,
    /** The [FamilyRequest] this answers. */
    val request: String? = null,
) {
    /** The login with a row in Personal. */
    val person: String? get() = from ?: to

    /** The same on every phone, so nothing makes a row twice. */
    val groupRow: String get() = DeterministicIdentity.v5("familytransfer|$id|group")
    val personalRow: String get() = DeterministicIdentity.v5("familytransfer|$id|personal")

    val text: String
        get() = SyncJson.write(compact("id" to id, "groupId" to groupId, "from" to from, "to" to to, "note" to note, "request" to request))

    companion object {
        fun read(text: String?): FamilyTransferLink? = readObject(text) { m ->
            FamilyTransferLink(m["id"] as String, m["groupId"] as String, m["from"] as String?, m["to"] as String?, m["note"] as String?, m["request"] as String?)
        }
    }
}

/** Someone who may not take money from the group asks for it. [date] in seconds. */
data class FamilyRequest(val id: String, val amount: Long, val date: Long, val note: String? = null)

/** What a member says about money, on their own member row (`family_notes`). */
data class FamilyNotes(
    val requests: List<FamilyRequest>? = null,
    /** By transfer id: what this person did with money the group sent them. */
    val answers: Map<String, Answer>? = null,
    /** Requests this person said no to (the owner or a Partner). */
    val refused: List<String>? = null,
    /** The Drive folder this person's phone last read the group from ([FamilyDriveParts]): the owner's phone sees that they moved. */
    val at: String? = null,
) {
    enum class Answer(val wire: String) { ADDED("added"), RETURNED("returned") }

    val text: String
        get() = SyncJson.write(
            compact(
                "requests" to requests?.map { compact("id" to it.id, "amount" to it.amount, "date" to it.date, "note" to it.note) },
                "answers" to answers?.mapValues { it.value.wire }, "refused" to refused, "at" to at,
            ),
        )

    companion object {
        fun read(text: String?): FamilyNotes = readObject(text) { m ->
            FamilyNotes(
                requests = (m["requests"] as List<*>?)?.map { it as Map<*, *> }?.map { FamilyRequest(it["id"] as String, it["amount"] as Long, it["date"] as Long, it["note"] as String?) },
                answers = (m["answers"] as Map<*, *>?)?.entries?.associate { (k, v) -> k as String to Answer.entries.first { it.wire == v } },
                refused = (m["refused"] as List<*>?)?.map { it as String }, at = m["at"] as String?,
            )
        } ?: FamilyNotes()
    }
}

/**
 * What an adult with their own money lets the owner see (`family_share`). It stays in that person's own
 * part: the group's files, which the Partners read, never have it.
 */
data class FamilyShared(
    val level: Level = Level.NOTHING,
    /** [FamilyAccess.askedToSee] when the person last chose: the same question is not shown again. */
    val answered: Long? = null,
    val currency: String? = null,
    /** By [FamilyPartView.monthKey]. */
    val months: Map<String, Month>? = null,
) {
    enum class Level(val wire: String) { NOTHING("nothing"), TOTALS("totals"), EVERYTHING("everything") }

    data class Month(
        val income: Long = 0,
        val expenses: Long = 0,
        /** At the end of the month; today's in the current month. */
        val balance: Long = 0,
        /** Only with [Level.EVERYTHING]. */
        val entries: List<FamilyEntry>? = null,
    )

    fun text(zone: ZoneId): String = SyncJson.write(
        compact(
            "level" to level.wire, "answered" to answered, "currency" to currency,
            "months" to months?.mapValues { (_, m) ->
                compact("income" to m.income, "expenses" to m.expenses, "balance" to m.balance, "entries" to m.entries?.map { it.json(zone) })
            },
        ),
    )

    companion object {
        fun read(text: String?, zone: ZoneId): FamilyShared = readObject(text) { m ->
            FamilyShared(
                level = Level.entries.first { it.wire == m["level"] }, answered = m["answered"] as Long?, currency = m["currency"] as String?,
                months = (m["months"] as Map<*, *>?)?.entries?.associate { (k, v) ->
                    v as Map<*, *>
                    k as String to Month(
                        v["income"] as Long, v["expenses"] as Long, v["balance"] as Long,
                        (v["entries"] as List<*>?)?.map { FamilyEntry.read(it as Map<*, *>, zone) },
                    )
                },
            )
        } ?: FamilyShared()
    }
}

/** What the whole family has: the group, and everyone who shares. Not a real account. */
data class FamilyTogether(val parts: List<Part>) {
    /** [personId] null is the group. */
    data class Part(val personId: String?, val balance: Long)

    /** Money between the two places is never in both balances, so nothing is counted twice. */
    val total: Long get() = parts.sumOf { it.balance }

    companion object {
        /** Someone with another currency is left out: amounts in two currencies do not add up. */
        fun make(groupBalance: Long, currency: String, shared: List<Pair<String, FamilyShared>>, month: String) = FamilyTogether(
            listOf(Part(null, groupBalance)) + shared.mapNotNull { (id, value) ->
                if (value.level == FamilyShared.Level.NOTHING || value.currency != currency) null
                else value.months?.get(month)?.let { Part(id, it.balance) }
            },
        )
    }
}

/** A JSON object without its empty fields, as Swift writes it. */
internal fun compact(vararg fields: Pair<String, Any?>): Map<String, Any?> = fields.toMap().filterValues { it != null }

/** Null for no text or one this version can not read. */
internal fun <T> readObject(text: String?, make: (Map<*, *>) -> T): T? =
    if (text.isNullOrEmpty()) null else runCatching { make(SyncJson.parse(text) as Map<*, *>) }.getOrNull()

/** One transfer as its group row has it. */
data class FamilyTransfer(
    val link: FamilyTransferLink,
    val amount: Long,
    val date: java.time.LocalDate,
    /** The login that made the group's row. */
    val maker: String,
)

/** What waits for this login's answer (iOS `FamilyMoneyItem`). */
sealed interface FamilyMoneyItem {
    val id: String
    val groupId: String

    /** Money the group sent. */
    data class Incoming(val transfer: FamilyTransfer) : FamilyMoneyItem {
        override val id get() = transfer.link.id
        override val groupId get() = transfer.link.groupId
    }

    /** A question from a member, for someone who may say yes. */
    data class Asked(override val groupId: String, val uid: String, val request: FamilyRequest) : FamilyMoneyItem {
        override val id get() = request.id
    }

    /** The owner asks to see an adult's own money. [time]: [FamilyAccess.askedToSee]. */
    data class AskedToSee(override val groupId: String, val time: Long) : FamilyMoneyItem {
        override val id get() = "see:$groupId:$time"
    }
}
