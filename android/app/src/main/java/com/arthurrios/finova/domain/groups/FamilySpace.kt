package com.arthurrios.finova.domain.groups

import java.time.YearMonth
import java.time.ZoneId

/**
 * A group on a limited person's phone: what the owner's phone worked out for them ([FamilyPartView]) and the
 * rows this phone holds (port of iOS `FamilySpace`). The dashboard, the allocation details, the tabs and the
 * alerts read it, so none of them adds up a ledger that is not whole.
 */
data class FamilySpace(
    val groupId: String,
    val person: FamilyPerson,
    val ownerName: String,
    /**
     * False until this phone reads this person's own part: there is nothing true to show yet, and the whole
     * group may still be here.
     */
    val hasArrived: Boolean,
    private val part: FamilyPartView,
    private val entries: Map<YearMonth, List<FamilyEntry>>,
) {
    /** [name]: a category's name on the screen. */
    fun view(month: YearMonth, name: (String) -> String = { it }): FamilyMemberView =
        if (!hasArrived) FamilyMemberView(isSettingUp = true) else part.view(month, person, entries[month].orEmpty(), name)

    /** The numbers of the month card. No balance unless the owner lets them see it. */
    fun card(month: YearMonth): FamilyCard = FamilyCard.make(person, view(month), emptyList())

    /** Null when this person may not see the allocation. */
    fun detail(key: String, month: YearMonth, name: (String) -> String = { it }): FamilyAllocationDetail? =
        FamilyAllocationDetail.make(key, person, emptyList(), view(month, name), emptyList())

    companion object {
        /** Null in a group this login sees whole. [entries]: [FamilyLedgerReader.entries] of the rows on this phone. */
        fun load(groupId: String, uid: String, local: GroupLocalSpace, zone: ZoneId = ZoneId.systemDefault(), entries: () -> Map<YearMonth, List<FamilyEntry>>): FamilySpace? {
            val settings = FamilySettings(local)
            val group = local.load(groupId) ?: return null
            val me = settings.member(uid, groupId)?.takeIf { it.isLimited && !group.isOwner(uid) } ?: return null
            val view = settings.partViewText(groupId)
            // A group that only lives in Drive is whole here until this phone moved to its part.
            val inPart = local.zone(groupId, uid)?.let { !it.isDrive || it.isPart } ?: false
            return FamilySpace(
                groupId, FamilyPerson(uid, group.activeMember(uid)?.name.orEmpty(), access = me.access),
                group.activeMember(group.ownerUid)?.name.orEmpty(), hasArrived = view != null && inPart,
                part = FamilyPartView.read(view, zone), entries = if (view != null && inPart) entries() else emptyMap(),
            )
        }
    }
}
