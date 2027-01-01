package com.arthurrios.finova.ui.family

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.arthurrios.finova.AppContainer
import com.arthurrios.finova.data.db.DataSpace
import com.arthurrios.finova.data.groups.FamilyMoneyService
import com.arthurrios.finova.domain.groups.FamilyAccess
import com.arthurrios.finova.domain.groups.FamilyAllocation
import com.arthurrios.finova.domain.groups.FamilyAllocationDetail
import com.arthurrios.finova.domain.groups.FamilyEntry
import com.arthurrios.finova.domain.groups.FamilyLedger
import com.arthurrios.finova.domain.groups.FamilyPartView
import com.arthurrios.finova.domain.groups.FamilyPerson
import com.arthurrios.finova.domain.groups.FamilyPreset
import com.arthurrios.finova.domain.groups.FamilySettings
import com.arthurrios.finova.domain.groups.FamilyShared
import com.arthurrios.finova.domain.groups.GroupServiceException
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.ui.groups.GroupFaces
import com.arthurrios.finova.ui.groups.GroupText
import com.arthurrios.finova.ui.groups.Text
import java.time.YearMonth
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

/**
 * A group for the family screens: its people with what each one sees, and its months (port of iOS
 * `GroupFamilyStore`). Changes are a draft until [save]: picking a preset starts moving that person's phone
 * to its own part, so one tap must not do it. Who sees one expense saves at once.
 * Read it on the main thread; [load], [save] and the questions run off it.
 */
class GroupFamilyStore private constructor(
    private val container: AppContainer,
    val groupId: String,
    val account: String,
    private val held: Held,
) {
    /** One reading of the group. */
    private class Held(
        val name: String, val currency: String, val people: List<FamilyPerson>, val allocations: List<FamilyAllocation>,
        val months: Map<String, FamilyLedger>, val roles: Map<String, Text>, val cards: List<Pair<String, String>>,
        val faces: GroupFaces, val rows: List<Transaction>, val mayLimit: Boolean, val mayTake: Boolean, val sharing: Set<String>,
    )

    val groupName: String get() = held.name
    val currency: String get() = held.currency
    val allocations: List<FamilyAllocation> get() = held.allocations
    val cards: List<Pair<String, String>> get() = held.cards
    val rows: List<Transaction> get() = held.rows
    val faces: GroupFaces get() = held.faces
    /** The owner of a Drive group whose files the parts can be filled from ([com.arthurrios.finova.domain.groups.FamilyDriveParts]). */
    val mayLimit: Boolean get() = held.mayLimit
    /** May send money out of the group. */
    val mayTake: Boolean get() = held.mayTake
    val money: FamilyMoneyService get() = container.groups.money(account)

    var people: List<FamilyPerson> by mutableStateOf(held.people)
        private set
    private var saved: Map<String, FamilyAccess> by mutableStateOf(held.people.mapNotNull { p -> p.access?.let { p.id to it } }.toMap())
    private var months: Map<String, FamilyLedger> by mutableStateOf(held.months)

    val invited: List<FamilyPerson> get() = people.filter { !it.isOwner }
    val owner: FamilyPerson? get() = people.firstOrNull { it.isOwner }
    fun person(id: String): FamilyPerson? = people.firstOrNull { it.id == id }
    fun role(id: String): Text? = held.roles[id]
    fun ledger(month: YearMonth): FamilyLedger = months[FamilyPartView.monthKey(month)] ?: FamilyLedger()
    fun entry(id: String): FamilyEntry? = months.values.firstNotNullOfOrNull { m -> m.entries.firstOrNull { it.id == id } }

    // Changes

    val changed: List<FamilyPerson> get() = invited.filter { it.access != saved[it.id] }
    /** The people Save takes something away from. */
    val newlyLimited: List<FamilyPerson> get() = changed.filter { !it.seesEverything && saved[it.id]?.seesEverything != false }

    fun setPreset(preset: FamilyPreset, id: String) = update(id) { if (it.access?.preset == preset) it else it.copy(access = FamilyAccess.of(preset)) }
    fun change(id: String, change: (FamilyAccess) -> FamilyAccess) = update(id) { person -> person.access?.let { person.copy(access = change(it)) } ?: person }
    private fun update(id: String, change: (FamilyPerson) -> FamilyPerson) {
        people = people.map { if (it.id == id && !it.isOwner) change(it) else it }
    }

    /**
     * Saved on this phone, then sent while the person waits. Without internet it goes with the next sync:
     * the result says why it was not sent.
     */
    suspend fun save(): Throwable? {
        val changes = changed.mapNotNull { p -> p.access?.let { p.id to it } }
        val sent = withContext(Dispatchers.IO) {
            if (!held.mayLimit) throw GroupServiceException.NotAllowed(com.arthurrios.finova.domain.groups.GroupDenial.ONLY_OWNER)
            val settings = FamilySettings(container.groups.local(account))
            changes.forEach { (id, access) -> check(settings.save(access, id, groupId, account)) { "family access not saved" } }
            container.groups.notifyChanged()
            runCatching { container.groups.service(account).syncGroup(groupId, account) }.exceptionOrNull()
        }
        saved = saved + changes
        return sent
    }

    /** One expense for one person. Null: it follows its allocation again. */
    suspend fun setVisibility(shown: Boolean?, entryId: String, personId: String) {
        if (!held.mayLimit) return
        val done = withContext(Dispatchers.IO) { FamilySettings(container.groups.local(account)).setVisibility(shown, entryId, personId, groupId) }
        if (!done) return
        months = months.mapValues { (_, ledger) ->
            ledger.copy(entries = ledger.entries.map { entry ->
                if (entry.id != entryId) entry else entry.copy(visibility = if (shown == null) entry.visibility - personId else entry.visibility + (personId to shown))
            })
        }
        container.groups.notifyChanged()
        container.groups.requestPull("one expense's visibility")
    }

    // An adult's own money

    enum class Question { CAN_ASK, ASKED }

    /** Null when there is nothing to ask: no own money, not saved yet, or they share already. */
    fun question(person: FamilyPerson): Question? {
        val access = saved[person.id] ?: return null
        if (!mayLimit || access.preset != FamilyPreset.INDEPENDENT || person.access?.preset != FamilyPreset.INDEPENDENT || person.id in held.sharing) return null
        // After a month the owner may ask again.
        val asked = access.askedToSee ?: return Question.CAN_ASK
        return if (System.currentTimeMillis() / 1000 - asked < 30L * 24 * 3600) Question.ASKED else Question.CAN_ASK
    }

    /** Saves only the question: what else was changed on the screen still waits for Save. */
    suspend fun askToSee(person: FamilyPerson) {
        val time = withContext(Dispatchers.IO) {
            money.askToSee(person.id, groupId)
            FamilySettings(container.groups.local(account)).member(person.id, groupId)?.access?.askedToSee
        }
        saved[person.id]?.let { saved = saved + (person.id to it.withAskedToSee(time)) }
        change(person.id) { it.withAskedToSee(time) }
        container.groups.notifyChanged()
        container.groups.requestPull("asked to see")
    }

    companion object {
        /** Null when the group is not on this phone. */
        suspend fun load(container: AppContainer, groupId: String): GroupFamilyStore? = withContext(Dispatchers.IO) {
            val groups = container.groups
            val account = groups.account() ?: return@withContext null
            val local = groups.local(account)
            val group = local.load(groupId)?.takeIf { it.activeMember(it.ownerUid) != null } ?: return@withContext null
            val access = FamilySettings(local).members(groupId).associate { it.uid to it.access }
            val people = group.activeMembers.map {
                FamilyPerson(it.uid, it.name, group.isOwner(it.uid), if (group.isOwner(it.uid)) null else access[it.uid])
            }
            val space = DataSpace(groupId, account)
            val months = groups.ledgers(groupId, account)
            val current = months[FamilyPartView.monthKey(YearMonth.now())]?.allocations.orEmpty()
            // Someone may have a limit in an allocation this month does not have.
            val more = people.flatMap { it.access?.sharedKeys.orEmpty() }.toSet() - current.map { it.key }.toSet()
            val money = groups.money(account)
            GroupFamilyStore(
                container, groupId, account,
                Held(
                    group.name, group.currency, people, current + more.sorted().map { FamilyAllocation(it, "", 0) }, months,
                    roles = group.activeMembers.associate { it.uid to GroupText.roleLabel(it, group) },
                    cards = container.financeRepository(space).allCards.first().filter { !it.isDeleted && it.uuid != null }
                        .map { it.uuid!! to listOf(it.name, it.lastFourDigits).filter(String::isNotEmpty).joinToString(" · ") },
                    faces = groups.faces(groupId), rows = container.financeRepository(space).ledgerRows.first(),
                    mayLimit = mayLimit(container, groupId, account), mayTake = money.mayTake(groupId),
                    sharing = money.sharedWithMe(groupId).filter { it.second.level != FamilyShared.Level.NOTHING }.map { it.first.uid }.toSet(),
                ),
            )
        }

        /** Parts are filled only by the owner's phone, from a group in the newer two-files-each form. */
        fun mayLimit(container: AppContainer, groupId: String, account: String): Boolean {
            val local = container.groups.local(account)
            val zone = local.zone(groupId, account) ?: return false
            return local.load(groupId)?.isOwner(account) == true && zone.isDrive && zone.isSlots && !zone.isPart && zone.ownedHere
        }

        /** How an allocation of the open group is divided. Null when nobody is limited and nobody can be. */
        suspend fun divided(container: AppContainer, key: String, month: YearMonth): FamilyDetailFace? {
            val groupId = container.spaceNow().groupId ?: return null
            val store = load(container, groupId) ?: return null
            if (store.people.none { it.access != null } && !(store.mayLimit && store.invited.isNotEmpty())) return null
            val ledger = store.ledger(month)
            val allocation = ledger.allocations.firstOrNull { it.key == key }
            return FamilyDetailFace(
                parts = allocation?.let { FamilyAllocationDetail.split(it, store.people, ledger.entries) }.orEmpty(),
                people = store.people.associate { it.id to (it.firstName to store.faces.photo(it.id)) },
                managesAccess = store.mayLimit && store.invited.isNotEmpty(),
            )
        }
    }
}
