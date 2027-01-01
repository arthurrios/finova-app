package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlin.math.max
import kotlin.math.min

/**
 * What each person in a family group sees and may do (port of iOS `FamilyAccess.swift`): a preset per
 * person, and per allocation an own limit, progress only, or hidden. Pure values.
 *
 * [FamilyMemberView] is the exact part of the group a limited member's phone may receive. Amounts are in
 * minor units (cents). The texts are the same as the iPhone's `JSONEncoder` with sorted keys.
 */
enum class FamilyPreset(val wire: String) {
    /** Sees and does everything. */
    PARTNER("partner"),
    /** An adult with their own money in Personal. In the group, sees only what the owner picks. */
    INDEPENDENT("independent"),
    /** Own limit per allocation. */
    TEEN("teen"),
    /** One simple limit: an allocation of their own. */
    CHILD("child"),
    /** Adds expenses where allowed. No amount left is shown. */
    HELPER("helper"),
}

/** What one person gets of one allocation. */
sealed interface FamilyShare {
    /** The default. Not even the name is shown. */
    data object Hidden : FamilyShare
    /** A rounded bar, no amounts. */
    data object Progress : FamilyShare
    /** Money set aside for this person. */
    data class OwnLimit(val amount: Long) : FamilyShare
    /** May add expenses here, and sees only their own. */
    data object AddOnly : FamilyShare
    /** The allocation as the group has it. A Partner's default. */
    data object Full : FamilyShare
}

enum class FamilyEditScope(val wire: String) { NONE("none"), OWN("own"), ALL("all") }

data class FamilyAccess private constructor(
    /**
     * As it is saved. An Independent is saved as a Teen with [hasOwnMoney]: a build that does not know the
     * word must still read a limited person, and never take them for one who sees everything.
     */
    private val base: FamilyPreset,
    private val hasOwnMoney: Boolean?,
    val seesBalance: Boolean,
    val seesIncome: Boolean,
    val seesOthersExpenses: Boolean,
    val canAdd: Boolean,
    val edits: FamilyEditScope,
    val canInvite: Boolean,
    /** "Change what others see". Only for a person who sees everything. */
    val canChangeAccess: Boolean,
    /** By category key. A missing key has the preset's default. */
    val shares: Map<String, FamilyShare>,
    /** The Child preset's single limit. */
    val simpleLimit: Long?,
    /** [FamilyAlert] names the owner turned on. Null: the usual ones. */
    val alertNames: List<String>?,
    /** Uuids of the group's cards this person may use. */
    val cards: List<String>?,
    /** When the owner asked to see this person's own money (seconds). Null: never asked. */
    val askedToSee: Long?,
) {
    val preset: FamilyPreset get() = if (hasOwnMoney == true) FamilyPreset.INDEPENDENT else base

    /** Everything in the group, with no part hidden. */
    val seesEverything: Boolean get() = preset == FamilyPreset.PARTNER && seesBalance && seesIncome && seesOthersExpenses

    /** A switch was changed after the preset was picked. Limits are not a change. */
    val isCustom: Boolean
        get() {
            val plain = of(preset)
            return seesBalance != plain.seesBalance || seesIncome != plain.seesIncome || seesOthersExpenses != plain.seesOthersExpenses ||
                canAdd != plain.canAdd || edits != plain.edits || canInvite != plain.canInvite || canChangeAccess != plain.canChangeAccess
        }

    /** Income minus everyone's expenses is nearly the balance: say so when the balance is hidden. */
    val nearlyRevealsBalance: Boolean get() = !seesBalance && seesIncome && seesOthersExpenses

    /** False once the person no longer sees everything, whatever was set before. */
    val mayChangeAccess: Boolean get() = canChangeAccess && seesEverything

    fun withChangeAccess(on: Boolean): FamilyAccess = if (on && !seesEverything) this else copy(canChangeAccess = on)
    fun withBalance(on: Boolean) = copy(seesBalance = on)
    fun withIncome(on: Boolean) = copy(seesIncome = on)
    fun withOthersExpenses(on: Boolean) = copy(seesOthersExpenses = on)
    fun withAdd(on: Boolean) = copy(canAdd = on)
    fun withEdits(scope: FamilyEditScope) = copy(edits = scope)
    fun withInvite(on: Boolean) = copy(canInvite = on)
    fun withAlertNames(names: List<String>?) = copy(alertNames = names)
    fun withAskedToSee(seconds: Long?) = copy(askedToSee = seconds)
    fun withSimpleLimit(amount: Long?) = copy(simpleLimit = amount?.let { max(0, it) })

    private val defaultShare: FamilyShare get() = if (preset == FamilyPreset.PARTNER) FamilyShare.Full else FamilyShare.Hidden

    fun share(key: String): FamilyShare = if (seesEverything) FamilyShare.Full else shares[key] ?: defaultShare

    fun withShare(share: FamilyShare, key: String): FamilyAccess = copy(
        shares = when {
            share is FamilyShare.OwnLimit -> shares + (key to FamilyShare.OwnLimit(max(0, share.amount)))
            share == defaultShare -> shares - key
            else -> shares + (key to share)
        },
    )

    /** The categories with a choice other than hidden. */
    val sharedKeys: List<String> get() = shares.filterValues { it != FamilyShare.Hidden }.keys.toList()

    fun usesCard(uuid: String): Boolean = cards?.contains(uuid) == true

    fun withCard(uuid: String, on: Boolean): FamilyAccess {
        val list = cards.orEmpty().toSet().let { if (on) it + uuid else it - uuid }
        return copy(cards = list.sorted().ifEmpty { null })
    }

    /** What the person may spend in the month, over all their limits. Null when nobody set one. */
    val totalLimit: Long?
        get() {
            val own = shares.values.filterIsInstance<FamilyShare.OwnLimit>()
            return if (simpleLimit == null && own.isEmpty()) null else (simpleLimit ?: 0) + own.sumOf { it.amount }
        }

    /**
     * Today's switches that say the same, so every phone that checks a change ([GroupChangeGuard]), old
     * builds too, goes by the person's preset. Budgets and cards belong to people who see everything.
     */
    val permissions: GroupPermissions
        get() {
            var result = GroupPermissions(canInvite = canInvite && seesEverything)
            for (kind in if (seesEverything) GroupDataKind.entries else listOf(GroupDataKind.TRANSACTIONS)) {
                if (canAdd) result = result.with(GroupDataAction.CREATE, kind, true)
                if (edits != FamilyEditScope.NONE) {
                    result = result.with(GroupDataAction.EDIT_OWN, kind, true).with(GroupDataAction.DELETE_OWN, kind, true)
                }
                if (edits == FamilyEditScope.ALL) {
                    result = result.with(GroupDataAction.EDIT_ALL, kind, true).with(GroupDataAction.DELETE_ALL, kind, true)
                }
            }
            // A purchase can be the first one in a month of the card: that month's statement is made with it.
            if (!seesEverything && canAdd && !cards.isNullOrEmpty()) result = result.with(GroupDataAction.CREATE, GroupDataKind.CARDS, true)
            return result
        }

    val text: String
        get() {
            val out = mutableMapOf<String, Any?>(
                "preset" to base.wire, "seesBalance" to seesBalance, "seesIncome" to seesIncome,
                "seesOthersExpenses" to seesOthersExpenses, "canAdd" to canAdd, "edits" to edits.wire, "canInvite" to canInvite,
                "canChangeAccess" to canChangeAccess, "shares" to shares.mapValues { shareJson(it.value) },
            )
            hasOwnMoney?.let { out["hasOwnMoney"] = it }
            simpleLimit?.let { out["simpleLimit"] = it }
            alertNames?.let { out["alertNames"] = it }
            cards?.let { out["cards"] = it }
            askedToSee?.let { out["askedToSee"] = it }
            return SyncJson.write(out)
        }

    companion object {
        fun of(preset: FamilyPreset): FamilyAccess {
            val all = preset == FamilyPreset.PARTNER
            return FamilyAccess(
                base = if (preset == FamilyPreset.INDEPENDENT) FamilyPreset.TEEN else preset,
                hasOwnMoney = if (preset == FamilyPreset.INDEPENDENT) true else null,
                seesBalance = all, seesIncome = all, seesOthersExpenses = all, canAdd = true,
                edits = if (all) FamilyEditScope.ALL else FamilyEditScope.OWN, canInvite = all, canChangeAccess = false,
                shares = emptyMap(), simpleLimit = null, alertNames = null, cards = null, askedToSee = null,
            )
        }

        /** Null for no text or one this app can not read. */
        fun read(text: String?): FamilyAccess? = text?.let {
            runCatching {
                val m = SyncJson.parse(it) as Map<*, *>
                FamilyAccess(
                    base = FamilyPreset.entries.first { p -> p.wire == m["preset"] },
                    hasOwnMoney = m["hasOwnMoney"] as Boolean?,
                    seesBalance = m["seesBalance"] as Boolean, seesIncome = m["seesIncome"] as Boolean,
                    seesOthersExpenses = m["seesOthersExpenses"] as Boolean, canAdd = m["canAdd"] as Boolean,
                    edits = FamilyEditScope.entries.first { e -> e.wire == m["edits"] },
                    canInvite = m["canInvite"] as Boolean, canChangeAccess = m["canChangeAccess"] as Boolean,
                    shares = (m["shares"] as Map<*, *>).entries.associate { (k, v) -> k as String to readShare(v as Map<*, *>) },
                    simpleLimit = m["simpleLimit"] as Long?,
                    alertNames = (m["alertNames"] as List<*>?)?.map { n -> n as String },
                    cards = (m["cards"] as List<*>?)?.map { c -> c as String },
                    askedToSee = m["askedToSee"] as Long?,
                )
            }.getOrNull()
        }

        /**
         * True when the text says this person does not see the whole group. A text this version can not
         * read counts as limited: it must never be taken for "sees everything".
         */
        fun isLimited(text: String?): Boolean = !text.isNullOrEmpty() && read(text)?.seesEverything != true

        /** Swift's own form of an enum with values. */
        private fun shareJson(share: FamilyShare): Map<String, Any?> = when (share) {
            FamilyShare.Hidden -> mapOf("hidden" to emptyMap<String, Any?>())
            FamilyShare.Progress -> mapOf("progress" to emptyMap<String, Any?>())
            FamilyShare.AddOnly -> mapOf("addOnly" to emptyMap<String, Any?>())
            FamilyShare.Full -> mapOf("full" to emptyMap<String, Any?>())
            is FamilyShare.OwnLimit -> mapOf("ownLimit" to mapOf("_0" to share.amount))
        }

        private fun readShare(json: Map<*, *>): FamilyShare = when (json.keys.single()) {
            "hidden" -> FamilyShare.Hidden
            "progress" -> FamilyShare.Progress
            "addOnly" -> FamilyShare.AddOnly
            "full" -> FamilyShare.Full
            "ownLimit" -> FamilyShare.OwnLimit((json["ownLimit"] as Map<*, *>)["_0"] as Long)
            else -> error("unknown share")
        }
    }
}

data class FamilyPerson(
    val id: String,
    val name: String,
    val isOwner: Boolean = false,
    /** Null until the owner picks a preset: the person then sees and downloads nothing. */
    val access: FamilyAccess? = null,
) {
    val firstName: String get() = name.split(" ").firstOrNull { it.isNotEmpty() } ?: name
    val seesEverything: Boolean get() = isOwner || access?.seesEverything == true
}

data class FamilyAllocation(val key: String, val name: String, val amount: Long)

data class FamilyEntry(
    val id: String,
    val title: String,
    /** Null is the Child preset's own allocation, or an expense with no allocation. */
    val categoryKey: String?,
    val amount: Long,
    val isIncome: Boolean = false,
    val authorId: String,
    val date: LocalDate,
    /** Person id to shown or hidden. A missing person follows the allocation. */
    val visibility: Map<String, Boolean> = emptyMap(),
) {
    internal fun json(zone: ZoneId): Map<String, Any?> = mutableMapOf<String, Any?>(
        "id" to id, "title" to title, "amount" to amount, "isIncome" to isIncome, "authorId" to authorId,
        // Swift's `Date`: seconds since 2001.
        "date" to (date.atTime(12, 0).atZone(zone).toEpochSecond() - SWIFT_EPOCH).toDouble(), "visibility" to visibility,
    ).also { if (categoryKey != null) it["categoryKey"] = categoryKey }

    companion object {
        private const val SWIFT_EPOCH = 978_307_200L

        internal fun read(m: Map<*, *>, zone: ZoneId) = FamilyEntry(
            id = m["id"] as String, title = m["title"] as String, categoryKey = m["categoryKey"] as String?,
            amount = m["amount"] as Long, isIncome = m["isIncome"] as Boolean, authorId = m["authorId"] as String,
            date = Instant.ofEpochSecond((m["date"] as Number).toLong() + SWIFT_EPOCH).atZone(zone).toLocalDate(),
            visibility = (m["visibility"] as Map<*, *>).entries.associate { (k, v) -> k as String to v as Boolean },
        )
    }
}

/** The whole group's month, as the owner's phone holds it. */
data class FamilyLedger(
    val balance: Long = 0,
    val forecast: Long = 0,
    val allocations: List<FamilyAllocation> = emptyList(),
    val entries: List<FamilyEntry> = emptyList(),
    /** The balance at the end of each day of the month, day 1 first. */
    val dayBalances: List<Long> = emptyList(),
)

private fun List<FamilyEntry>.spent() = sumOf { it.amount }

// ---- Who may change what ---------------------------------------------------------------------------

object FamilyAccessRules {
    /** The limits given out in one allocation. */
    fun givenOut(key: String, people: List<FamilyPerson>): Long =
        people.sumOf { (it.access?.share(key) as? FamilyShare.OwnLimit)?.amount ?: 0 }

    /** The most [person] can get in [allocation] without giving out more than it holds. */
    fun largestLimit(person: FamilyPerson, allocation: FamilyAllocation, people: List<FamilyPerson>): Long =
        max(0, allocation.amount - givenOut(allocation.key, people.filter { it.id != person.id }))
}

// ---- What a person gets ----------------------------------------------------------------------------

/**
 * The part of the group one person may see. For a limited member this is also all their phone may hold:
 * two groups that differ only in hidden data give the same value (tested).
 */
data class FamilyMemberView(
    /** The owner has not picked a preset: nothing is shown or sent. */
    val isSettingUp: Boolean = false,
    val limits: List<Limit> = emptyList(),
    /** Allocations shown whole: [Limit.limit] is the group's amount, [Limit.used] is everyone's. */
    val whole: List<Limit> = emptyList(),
    val progress: List<Progress> = emptyList(),
    val addOnly: List<Place> = emptyList(),
    val entries: List<FamilyEntry> = emptyList(),
    val balance: Long? = null,
    val forecast: Long? = null,
    /** Empty unless the balance is shown. */
    val dayBalances: List<Long> = emptyList(),
) {
    /** [key] null is the Child preset's single limit. */
    data class Limit(val key: String?, val name: String, val limit: Long, val used: Long) {
        /** Negative when over. */
        val left: Long get() = limit - used
    }

    /** [percent]: 0, 10 ... 100. Never exact, so a known expense does not give the total away. */
    data class Progress(val key: String, val name: String, val percent: Int)
    data class Place(val key: String, val name: String)

    val totalLimit: Long get() = limits.sumOf { it.limit }
    val totalUsed: Long get() = limits.sumOf { it.used }
    val totalLeft: Long get() = totalLimit - totalUsed

    internal fun json(zone: ZoneId): Map<String, Any?> {
        fun limit(it: Limit) = mutableMapOf<String, Any?>("name" to it.name, "limit" to it.limit, "used" to it.used)
            .also { m -> if (it.key != null) m["key"] = it.key }
        return mutableMapOf<String, Any?>(
            "isSettingUp" to isSettingUp, "limits" to limits.map(::limit), "whole" to whole.map(::limit),
            "progress" to progress.map { mapOf("key" to it.key, "name" to it.name, "percent" to it.percent) },
            "addOnly" to addOnly.map { mapOf("key" to it.key, "name" to it.name) },
            "entries" to entries.map { it.json(zone) }, "dayBalances" to dayBalances,
        ).also { m ->
            if (balance != null) m["balance"] = balance
            if (forecast != null) m["forecast"] = forecast
        }
    }

    companion object {
        internal fun read(m: Map<*, *>, zone: ZoneId): FamilyMemberView {
            fun items(name: String) = (m[name] as List<*>).map { it as Map<*, *> }
            fun limit(it: Map<*, *>) = Limit(it["key"] as String?, it["name"] as String, it["limit"] as Long, it["used"] as Long)
            return FamilyMemberView(
                isSettingUp = m["isSettingUp"] as Boolean, limits = items("limits").map(::limit), whole = items("whole").map(::limit),
                progress = items("progress").map { Progress(it["key"] as String, it["name"] as String, (it["percent"] as Long).toInt()) },
                addOnly = items("addOnly").map { Place(it["key"] as String, it["name"] as String) },
                entries = items("entries").map { FamilyEntry.read(it, zone) },
                balance = m["balance"] as Long?, forecast = m["forecast"] as Long?,
                dayBalances = (m["dayBalances"] as List<*>).map { it as Long },
            )
        }

        fun make(person: FamilyPerson, ledger: FamilyLedger): FamilyMemberView {
            if (person.seesEverything) {
                return FamilyMemberView(entries = ledger.entries, balance = ledger.balance, forecast = ledger.forecast, dayBalances = ledger.dayBalances)
            }
            val access = person.access ?: return FamilyMemberView(isSettingUp = true)
            val own = ledger.entries.filter { it.authorId == person.id && !it.isIncome }
            val limits = mutableListOf<Limit>()
            val whole = mutableListOf<Limit>()
            val progress = mutableListOf<Progress>()
            val addOnly = mutableListOf<Place>()
            access.simpleLimit?.let { limits += simple(it, access, own) }
            for (allocation in ledger.allocations) {
                val everyone = ledger.entries.filter { it.categoryKey == allocation.key && !it.isIncome }
                when (val share = access.share(allocation.key)) {
                    FamilyShare.Hidden -> {}
                    is FamilyShare.OwnLimit ->
                        limits += Limit(allocation.key, allocation.name, share.amount, own.filter { it.categoryKey == allocation.key }.spent())
                    FamilyShare.Progress ->
                        progress += Progress(allocation.key, allocation.name, roundedPercent(everyone.spent(), allocation.amount))
                    FamilyShare.Full -> whole += Limit(allocation.key, allocation.name, allocation.amount, everyone.spent())
                    FamilyShare.AddOnly -> addOnly += Place(allocation.key, allocation.name)
                }
            }
            return FamilyMemberView(
                limits = limits, whole = whole, progress = progress, addOnly = addOnly,
                // Who else an entry is hidden from is not this person's business.
                entries = ledger.entries.filter { sees(it, person, access) }.map { it.copy(visibility = emptyMap()) },
                balance = ledger.balance.takeIf { access.seesBalance }, forecast = ledger.forecast.takeIf { access.seesBalance },
                dayBalances = if (access.seesBalance) ledger.dayBalances else emptyList(),
            )
        }

        /** One limit covers every expense with no limit of its own. */
        internal fun simple(limit: Long, access: FamilyAccess, own: List<FamilyEntry>) =
            Limit(null, "", limit, own.filter { it.categoryKey == null || access.share(it.categoryKey) !is FamilyShare.OwnLimit }.spent())

        /** Own rows always. Then the row's own setting, then its allocation's. */
        fun sees(entry: FamilyEntry, person: FamilyPerson, access: FamilyAccess): Boolean {
            if (person.seesEverything || entry.authorId == person.id) return true
            entry.visibility[person.id]?.let { return it }
            if (entry.isIncome) return access.seesIncome
            if (!access.seesOthersExpenses) return false
            val key = entry.categoryKey ?: return access.preset == FamilyPreset.PARTNER
            // Progress only means no amounts, so its expenses stay hidden too.
            return when (access.share(key)) {
                is FamilyShare.OwnLimit, FamilyShare.AddOnly, FamilyShare.Full -> true
                FamilyShare.Hidden, FamilyShare.Progress -> false
            }
        }

        /** Steps of 10. "100" only when it is really full, "0" only when nothing was used. */
        fun roundedPercent(used: Long, amount: Long): Int {
            if (used <= 0) return 0
            if (amount <= 0 || used >= amount) return 100
            // Swift's `rounded()`: a half goes away from zero.
            val nearest = Math.floor(used.toDouble() / amount * 10 + 0.5).toInt() * 10
            return min(90, max(10, nearest))
        }
    }
}

// ---- What the month card says ----------------------------------------------------------------------

/**
 * The number on a person's month card. A balance only for someone who may see it: every other kind
 * carries no balance at all, so no screen can show one by mistake.
 */
data class FamilyCard(
    val kind: Kind,
    val used: Long,
    /** Null when this person has no limit. */
    val limit: Long?,
    val balance: Long?,
    val forecast: Long?,
    val dayBalances: List<Long>,
) {
    enum class Kind {
        /** The group's balance, day by day. */
        BALANCE,
        /** What is left of this person's own limits. */
        OWN_LIMIT,
        /** What is left of the group's allocations shown whole. */
        GROUP_LIMIT,
        /** Nothing to compare with: what this person spent. */
        SPENT,
    }

    /** The number shown big. */
    val headline: Long
        get() = when (kind) {
            Kind.BALANCE -> balance ?: 0
            Kind.OWN_LIMIT, Kind.GROUP_LIMIT -> (limit ?: 0) - used
            Kind.SPENT -> used
        }

    companion object {
        fun make(person: FamilyPerson, view: FamilyMemberView, allocations: List<FamilyAllocation>): FamilyCard {
            val used: Long
            val limit: Long?
            var kind = Kind.SPENT
            if (person.seesEverything) {
                used = view.entries.filter { !it.isIncome }.spent()
                limit = allocations.sumOf { it.amount }
            } else if (view.whole.isNotEmpty()) {
                // Money set aside for this person inside an allocation is part of what they can use.
                used = view.whole.sumOf { it.used } + view.totalUsed
                limit = view.whole.sumOf { it.limit } + view.totalLimit
                kind = Kind.GROUP_LIMIT
            } else if (view.limits.isNotEmpty()) {
                used = view.totalUsed
                limit = view.totalLimit
                kind = Kind.OWN_LIMIT
            } else {
                used = view.entries.filter { it.authorId == person.id && !it.isIncome }.spent()
                limit = null
            }
            val showsBalance = person.seesEverything || person.access?.seesBalance == true
            return FamilyCard(
                if (showsBalance) Kind.BALANCE else kind, used, limit, view.balance.takeIf { showsBalance },
                view.forecast.takeIf { showsBalance }, if (showsBalance) view.dayBalances else emptyList(),
            )
        }
    }
}

// ---- One allocation's details ----------------------------------------------------------------------

/**
 * What one person's details screen of an allocation says. Made from what they may see, so the screen has
 * no amount to hide.
 */
data class FamilyAllocationDetail(
    val amounts: Amounts,
    /**
     * How the allocation is divided, only for someone who sees everything. Empty when it is not divided.
     * The parts add up to the allocation.
     */
    val parts: List<Part>,
    val entries: List<FamilyEntry>,
) {
    sealed interface Amounts {
        /** The whole allocation, and what everyone used. */
        data class Group(val limit: Long, val used: Long) : Amounts
        /** This person's own limit, and what they used. */
        data class Own(val limit: Long, val used: Long) : Amounts
        /** Rounded, and no amount. */
        data class Percent(val percent: Int) : Amounts
        /** May only add here: what they spent themselves. */
        data class Spent(val amount: Long) : Amounts
    }

    /** A person's limit inside the allocation. [personId] null is the rest, shared by everyone with no limit here. */
    data class Part(val personId: String?, val limit: Long, val used: Long) {
        val left: Long get() = limit - used
    }

    companion object {
        /** Null when this person may not see the allocation at all. [view]: what this person may see of the month. */
        fun make(key: String, person: FamilyPerson, people: List<FamilyPerson>, view: FamilyMemberView, allocations: List<FamilyAllocation>): FamilyAllocationDetail? {
            val entries = view.entries.filter { it.categoryKey == key && !it.isIncome }
            if (person.seesEverything) {
                val allocation = allocations.firstOrNull { it.key == key } ?: return null
                return FamilyAllocationDetail(Amounts.Group(allocation.amount, entries.spent()), split(allocation, people, entries), entries)
            }
            val own = view.limits.firstOrNull { it.key == key }
            val whole = view.whole.firstOrNull { it.key == key }
            val progress = view.progress.firstOrNull { it.key == key }
            val amounts = when {
                own != null -> Amounts.Own(own.limit, own.used)
                whole != null -> Amounts.Group(whole.limit, whole.used)
                progress != null -> Amounts.Percent(progress.percent)
                view.addOnly.any { it.key == key } -> Amounts.Spent(entries.filter { it.authorId == person.id }.spent())
                else -> return null
            }
            return FamilyAllocationDetail(amounts, emptyList(), entries)
        }

        fun split(allocation: FamilyAllocation, people: List<FamilyPerson>, entries: List<FamilyEntry>): List<Part> {
            val parts = people.mapNotNull { person ->
                val limit = (person.access?.share(allocation.key) as? FamilyShare.OwnLimit)?.amount?.takeIf { it > 0 } ?: return@mapNotNull null
                Part(person.id, limit, entries.filter { it.authorId == person.id }.spent())
            }.sortedByDescending { it.limit }
            if (parts.isEmpty()) return emptyList()
            val rest = Part(null, allocation.amount - parts.sumOf { it.limit }, entries.spent() - parts.sumOf { it.used })
            return if (rest.limit == 0L && rest.used == 0L) parts else parts + rest
        }
    }
}

// ---- Before saving an expense ----------------------------------------------------------------------

sealed interface FamilySpendCheck {
    /** Fits. What is left after. */
    data class Fits(val left: Long) : FamilySpendCheck
    /** Goes over by this much. The person may still save. */
    data class Over(val amount: Long) : FamilySpendCheck
    /** Nothing to compare with: no limit here. */
    data object NoLimit : FamilySpendCheck

    companion object {
        /** [replacing]: the amount this expense already had there, when it is edited. */
        fun make(amount: Long, categoryKey: String?, view: FamilyMemberView, replacing: Long = 0): FamilySpendCheck {
            val limit = view.limits.firstOrNull { it.key != null && it.key == categoryKey } ?: view.limits.firstOrNull { it.key == null } ?: return NoLimit
            val after = limit.left + replacing - amount
            return if (after < 0) Over(-after) else Fits(after)
        }
    }
}
