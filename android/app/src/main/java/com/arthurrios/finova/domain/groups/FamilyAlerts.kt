package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import com.arthurrios.finova.domain.sync.SyncRowKey
import java.time.ZoneId

/**
 * Alerts for a limited person (port of iOS `FamilyAlerts.swift`). The owner picks them per person, and
 * only the kinds that fit what that person may see are offered. Their own phone makes them, from their
 * own part, so an alert can not say more than their screens do. Nothing is sent to their push address.
 */
enum class FamilyAlert(val wire: String) {
    /** Their own limit is nearly used, or used up. */
    LIMIT("limit"),
    /** The owner gave, changed or took a limit. */
    CHANGES("changes"),
    /** An allocation they see (whole, or its progress) is nearly used, or used up. */
    ALLOCATION("allocation"),
    /** Someone added, edited or deleted something they may see. */
    ACTIVITY("activity"),
    /** The balance they see goes below zero. */
    BALANCE("balance"),
}

/** The kinds that say something this person may see. Someone who sees everything has today's alerts. */
val FamilyAccess.availableAlerts: List<FamilyAlert>
    get() {
        if (seesEverything) return emptyList()
        val seesAllocation = preset == FamilyPreset.PARTNER || shares.values.any { it == FamilyShare.Progress || it == FamilyShare.Full }
        return FamilyAlert.entries.filter {
            when (it) {
                FamilyAlert.LIMIT, FamilyAlert.CHANGES -> totalLimit != null
                FamilyAlert.ALLOCATION -> seesAllocation
                FamilyAlert.ACTIVITY -> seesIncome || seesOthersExpenses
                FamilyAlert.BALANCE -> seesBalance
            }
        }
    }

/**
 * What is on before the owner touches it: everything about their own money. News about other people
 * only for a Partner.
 */
private val FamilyAccess.defaultAlerts: List<FamilyAlert>
    get() = if (preset == FamilyPreset.PARTNER) FamilyAlert.entries else listOf(FamilyAlert.LIMIT, FamilyAlert.CHANGES, FamilyAlert.ALLOCATION)

val FamilyAccess.getsAlerts: Boolean get() = alertNames?.isEmpty() != true

private fun FamilyAccess.isChosen(alert: FamilyAlert) = alertNames?.contains(alert.wire) ?: (alert in defaultAlerts)

/** The owner turned this kind on, and it still fits what the person sees. */
fun FamilyAccess.gets(alert: FamilyAlert): Boolean = isChosen(alert) && alert in availableAlerts

/** Off: none at all. On again: the usual ones. */
fun FamilyAccess.withAlerts(on: Boolean): FamilyAccess = withAlertNames(if (on) null else emptyList())

fun FamilyAccess.withAlert(alert: FamilyAlert, on: Boolean): FamilyAccess =
    withAlertNames(FamilyAlert.entries.filter { if (it == alert) on else isChosen(it) }.map { it.wire })

/** What the person was last told, so each thing is told once. */
data class FamilyAlertState(
    val month: String = "",
    /** 1: from 80% on. 2: used up, or below zero. Missing: fine. */
    val levels: Map<String, Int> = emptyMap(),
    /** By category key; "" is the Child preset's single limit. */
    val limits: Map<String, Long> = emptyMap(),
) {
    val text: String get() = SyncJson.write(mapOf("month" to month, "levels" to levels.mapValues { it.value.toLong() }, "limits" to limits))

    companion object {
        fun read(text: String?): FamilyAlertState? = readObject(text) { m ->
            FamilyAlertState(
                m["month"] as String,
                (m["levels"] as Map<*, *>).entries.associate { (k, v) -> k as String to (v as Long).toInt() },
                (m["limits"] as Map<*, *>).entries.associate { (k, v) -> k as String to v as Long },
            )
        }
    }
}

sealed interface FamilyAlertNews {
    /** [key] null: the single limit. [left] below zero: over. */
    data class Limit(val key: String?, val left: Long) : FamilyAlertNews
    data class Allocation(val key: String, val isFull: Boolean) : FamilyAlertNews
    data object Balance : FamilyAlertNews
    /** [amount] null: taken away. */
    data class Changed(val key: String?, val amount: Long?) : FamilyAlertNews
}

object FamilyAlertRules {
    fun stateKey(groupId: String, uid: String): String = "family_alerts:$groupId:$uid"

    private fun level(used: Long, limit: Long): Int = when {
        used <= 0 -> 0
        limit <= 0 || used >= limit -> 2
        used.toDouble() >= limit * 0.8 -> 1
        else -> 0
    }

    private fun levels(view: FamilyMemberView): Map<String, Int> {
        val result = mutableMapOf<String, Int>()
        for (limit in view.limits) result["limit:${limit.key.orEmpty()}"] = level(limit.used, limit.limit)
        for (whole in view.whole) result["allocation:${whole.key.orEmpty()}"] = level(whole.used, whole.limit)
        for (progress in view.progress) result["allocation:${progress.key}"] = level(progress.percent.toLong(), 100)
        if (view.forecast != null && view.forecast < 0) result["balance"] = 2
        return result.filterValues { it > 0 }
    }

    private fun limits(access: FamilyAccess): Map<String, Long> =
        access.sharedKeys.mapNotNull { key -> (access.share(key) as? FamilyShare.OwnLimit)?.let { key to it.amount } }.toMap() +
            (access.simpleLimit?.let { mapOf("" to it) } ?: emptyMap())

    /**
     * What is new since [old], and what to remember. Nothing is news the first time ([old] null): the
     * person has just got their part. A kind that is off is remembered too, so turning it on later does
     * not tell old things.
     */
    fun check(access: FamilyAccess, view: FamilyMemberView, month: String, old: FamilyAlertState?): Pair<List<FamilyAlertNews>, FamilyAlertState> {
        val state = FamilyAlertState(month, levels(view), limits(access))
        if (old == null) return emptyList<FamilyAlertNews>() to state
        val news = mutableListOf<FamilyAlertNews>()
        // The last limit taken away leaves no limit to offer the choice for: say it all the same.
        if (access.gets(FamilyAlert.CHANGES) || (state.limits.isEmpty() && access.getsAlerts)) {
            for (name in (old.limits.keys + state.limits.keys).sorted()) {
                if (old.limits[name] != state.limits[name]) news += FamilyAlertNews.Changed(name.ifEmpty { null }, state.limits[name])
            }
        }
        val before = if (old.month == month) old.levels else emptyMap()
        for ((name, level) in state.levels.toSortedMap()) {
            if (level <= (before[name] ?: 0)) continue
            val key = name.substringAfter(':', "")
            when (name.substringBefore(':')) {
                "limit" -> if (access.gets(FamilyAlert.LIMIT)) {
                    view.limits.firstOrNull { it.key.orEmpty() == key }?.let { news += FamilyAlertNews.Limit(it.key, it.left) }
                }
                "allocation" -> if (access.gets(FamilyAlert.ALLOCATION)) news += FamilyAlertNews.Allocation(key, level == 2)
                "balance" -> if (access.gets(FamilyAlert.BALANCE)) news += FamilyAlertNews.Balance
            }
        }
        return news to state
    }

    /**
     * The rows of a sync run an activity alert may tell. Until their phone has moved to its part it still
     * holds the whole group, so every row is judged here too. An old expense that was only shown to them
     * now is not news.
     */
    fun visible(run: GroupRunChanges, access: FamilyAccess, visibility: Map<String, Map<String, Boolean>>, nowSeconds: Long, zone: ZoneId): GroupRunChanges {
        val person = FamilyPerson(run.account, "", access = access)
        val keep = run.changed.filterTo(mutableSetOf<SyncRowKey>()) { key ->
            if (key.table == GroupWire.MEMBERS_TABLE) return@filterTo true
            if (key.table != "transactions") return@filterTo false
            val before = run.before[key]
            val row = listOfNotNull(run.after[key], before).firstOrNull { !it.isDeleted } ?: return@filterTo false
            val entry = FamilyParts.entry(key.id, row, zone, visibility[key.id].orEmpty()) ?: return@filterTo false
            if (!FamilyMemberView.sees(entry, person, access)) return@filterTo false
            if (before != null) return@filterTo true
            val time = GroupActivityNotifier.editTime(null, run.after[key]) ?: return@filterTo true
            nowSeconds - time < 2 * 24 * 3600
        }
        return run.copy(
            changed = keep, makers = run.makers.filterKeys { it in keep },
            before = run.before.filterKeys { it in keep }, after = run.after.filterKeys { it in keep },
        )
    }

    /** The sentences, in this phone's language. */
    fun lines(news: List<FamilyAlertNews>, ownerName: String, currency: String, text: GroupActivityText, name: (String) -> String): List<String> {
        val result = mutableListOf<String>()
        val changes = news.count { it is FamilyAlertNews.Changed }
        if (changes > 1) result += text.format("family.alert.changed.many", ownerName, "$changes")
        for (item in news) {
            when (item) {
                is FamilyAlertNews.Changed -> if (changes == 1) {
                    result += when {
                        item.key != null && item.amount != null -> text.format("family.alert.changed", ownerName, name(item.key), text.money(item.amount, currency))
                        item.key != null -> text.format("family.alert.removed", ownerName, name(item.key))
                        item.amount != null -> text.format("family.alert.changed.month", ownerName, text.money(item.amount, currency))
                        else -> text.format("family.alert.removed.month", ownerName)
                    }
                }
                is FamilyAlertNews.Limit -> {
                    val month = if (item.key == null) ".month" else ""
                    val names = listOfNotNull(item.key?.let(name)).toTypedArray()
                    result += when {
                        item.left > 0 -> text.format("family.alert.left$month", text.money(item.left, currency), *names)
                        item.left == 0L -> text.format("family.alert.used$month", *names)
                        else -> text.format("family.alert.over$month", text.money(-item.left, currency), *names)
                    }
                }
                is FamilyAlertNews.Allocation -> result += text.format(if (item.isFull) "family.alert.allocation.full" else "family.alert.allocation.near", name(item.key))
                FamilyAlertNews.Balance -> result += text["family.alert.balance"]
            }
        }
        return result
    }

    /** A category's own name for an alert: custom ones from the group's list, the app's by language. */
    fun categoryName(text: GroupActivityText, custom: (String) -> String?): (String) -> String = { key ->
        custom(key) ?: text["category.$key"].takeIf { it != "category.$key" } ?: key
    }
}
