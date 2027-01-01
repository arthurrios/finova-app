package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.HybridLogicalClock
import com.arthurrios.finova.domain.sync.SYNC_DELETED_FIELD

/**
 * "Who added this, and who changed what" for one row of a family group (iOS `GroupRowHistory`).
 *
 * Every synced field carries a clock `<ms>-<counter>-<device>`, and every member row lists that
 * member's phones, so a change has a time and a person. One edit = one clock for all its fields.
 * The clocks know only the last change of each field, with no values. For transactions the local log
 * ([GroupChangeLog]) has every change with old and new values; its lines replace the clock's.
 */
data class GroupRowHistory(
    /** The member in `created_by_uid`. Null for an old row with no maker. */
    val addedBy: Person?,
    /** When the row was made (its oldest clock). Null when the phone has no clock for it. */
    val addedAtMillis: Long?,
    /** Newest first. Only changes after the row was made. */
    val changes: List<Change>,
    /** The first value the log knows for a field: the old value of its first change. */
    val firstValues: Map<String, String?> = emptyMap(),
) {
    /** [name] is null for a phone of no member, and for a former member with no name left. */
    data class Person(val uid: String?, val name: String?, val isMe: Boolean, val isFormer: Boolean)

    data class ValueChange(val field: String, val old: String?, val new: String?)

    data class Change(
        val who: Person,
        /** Wire field names, in [FIELD_ORDER]. */
        val fields: List<String>,
        val atMillis: Long,
        /** Empty for a change known only by its clock. */
        val values: List<ValueChange> = emptyList(),
    )

    companion object {
        private const val ALL_FIELDS = "*"

        /** Lines of one person this close are one change (one save can run more than one UPDATE). */
        private const val SAME_CHANGE_MILLIS = 3_000L

        /** Fields the app keeps by itself: never shown as a change by a person. */
        val BOOKKEEPING: Set<String> = setOf(
            GroupWire.CREATED_BY, "budget_month_date", "unadjusted_date", "statement_uuid",
            "parent_transaction_uuid", "settled_by_transaction_uuid", "cancelled_by_transaction_uuid",
            "statement_payment_uuid", "series_period", "repeat_rule", "import_batch_uuid", "created_at",
            "parent_allocation_uuid", "month_date",
        )

        val FIELD_ORDER = listOf(
            "title", "name", "amount", "allocated_amount", "credit_limit", "closing_day", "due_day",
            "date", "category", "category_key", "type", "credit_card_uuid",
            "is_recurring", "has_installments", "total_installments", SYNC_DELETED_FIELD,
        )

        private fun ordered(fields: Collection<String>): List<String> = fields.distinct().sortedWith(
            compareBy<String> { f -> FIELD_ORDER.indexOf(f).let { if (it < 0) FIELD_ORDER.size else it } }.thenBy { it },
        )

        private fun person(member: GroupMember, me: String?) =
            Person(member.uid, member.name.takeUnless { it.isEmpty() || it == GroupMember.FORMER_MEMBER_KEY }, member.uid == me, member.isRemoved)

        /** Every phone a member ever used, removed members too: their rows keep their name. */
        private fun phones(group: FamilyGroup): Map<String, GroupMember> =
            group.members.flatMap { member -> member.deviceIds.map { it to member } }.toMap()

        /** From a row's maker and its field clocks. */
        fun build(createdBy: String?, clocks: Map<String, HybridLogicalClock>, group: FamilyGroup, me: String?): GroupRowHistory {
            val phones = phones(group)
            val addedBy = createdBy?.let { uid ->
                group.members.firstOrNull { it.uid == uid }?.let { person(it, me) } ?: Person(uid, null, uid == me, isFormer = true)
            }
            // The `*` clock on the maker's phone; on the others a new row has one clock on each field.
            val made = clocks[ALL_FIELDS] ?: clocks.values.minOrNull()
            val changes = clocks.entries
                .filter { (field, clock) -> field != ALL_FIELDS && field !in BOOKKEEPING && made != null && clock > made }
                .groupBy({ it.value }, { it.key })
                .toSortedMap(reverseOrder())
                .map { (clock, fields) ->
                    Change(phones[clock.device]?.let { person(it, me) } ?: Person(null, null, isMe = false, isFormer = false), ordered(fields), clock.millis)
                }
            return GroupRowHistory(addedBy, made?.millis, changes)
        }

        /** The log's lines (oldest first) instead of the clock's changes. */
        fun withLog(history: GroupRowHistory, lines: List<GroupChangeLog.Line>, group: FamilyGroup, me: String?): GroupRowHistory {
            if (lines.isEmpty()) return history
            val phones = phones(group)
            class Open(val who: Person, val start: Long) {
                var last = start
                val values = linkedMapOf<String, ValueChange>()
            }
            val open = mutableListOf<Open>()
            for (line in lines) {
                val member = line.whoUid?.let { uid -> group.members.firstOrNull { it.uid == uid } } ?: line.device?.let(phones::get)
                val who = member?.let { person(it, me) } ?: Person(line.whoUid, null, line.whoUid != null && line.whoUid == me, isFormer = false)
                val current = open.lastOrNull()?.takeIf { it.who == who && line.atMillis - it.last <= SAME_CHANGE_MILLIS }
                    ?: Open(who, line.atMillis).also(open::add)
                current.last = line.atMillis
                // The same field twice in one change: the first old value and the last new one.
                val old = current.values[line.field]
                current.values[line.field] = ValueChange(line.field, if (old != null) old.old else line.old, line.new)
            }
            val changes = open.asReversed().mapNotNull { entry ->
                val real = entry.values.filterValues { it.old != it.new }
                if (real.isEmpty()) return@mapNotNull null
                val fields = ordered(real.keys)
                Change(entry.who, fields, entry.start, fields.map(real::getValue))
            }
            val first = linkedMapOf<String, String?>()
            for (line in lines) if (line.field !in first) first[line.field] = line.old
            return history.copy(changes = changes, firstValues = first)
        }
    }
}
