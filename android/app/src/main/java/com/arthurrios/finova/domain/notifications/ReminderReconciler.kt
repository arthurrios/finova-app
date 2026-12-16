package com.arthurrios.finova.domain.notifications

import java.time.LocalDate

/** A reminder still showing on the phone, as read back from the notification shade. */
data class PostedReminder(
    /** The Android notification id it was posted with (`reminderId.hashCode()`). */
    val key: Int,
    /** The planner id (`transaction_12_2026-12-16`), or null for one posted before ids were stored. */
    val reminderId: String?,
    /** The morning it was sent for: the planner is asked again for that day. */
    val day: LocalDate,
    val title: String,
    val body: String,
)

/** What a reminder would say if it were sent now, from the current data. */
data class RenderedReminder(val id: String, val title: String, val body: String)

sealed interface ReminderFix {
    val key: Int
    /** Its row is gone, deleted, moved to another day, paid, or the reminder no longer applies. */
    data class Cancel(override val key: Int) : ReminderFix
    /** Still due, but its text (title, amount, count) changed: shown again, silently, with the new text. */
    data class Update(override val key: Int, val day: LocalDate, val reminder: RenderedReminder) : ReminderFix
}

/**
 * The safety net behind every way a transaction can change (a local edit, a delete, a cloud sync
 * apply, a restore): it compares what the shade shows with what the planner would send for that
 * same morning from the data as it is now. Pure, so it is tested on the JVM.
 */
object ReminderReconciler {

    /**
     * [planFor] is asked once per distinct day among [posted] (usually one), never per reminder.
     * A reminder the plan no longer holds is cancelled; one whose text changed is updated.
     */
    fun fixes(posted: List<PostedReminder>, planFor: (LocalDate) -> List<RenderedReminder>): List<ReminderFix> {
        if (posted.isEmpty()) return emptyList()
        val plans = posted.map { it.day }.distinct().associateWith(planFor)
        return posted.mapNotNull { shown ->
            val plan = plans.getValue(shown.day)
            val now = if (shown.reminderId != null) plan.firstOrNull { it.id == shown.reminderId }
            else plan.firstOrNull { it.id.hashCode() == shown.key }
            when {
                now == null -> ReminderFix.Cancel(shown.key)
                now.title != shown.title || now.body != shown.body -> ReminderFix.Update(shown.key, shown.day, now)
                else -> null
            }
        }
    }
}
