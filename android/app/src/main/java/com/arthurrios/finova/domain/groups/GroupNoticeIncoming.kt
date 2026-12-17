package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson

/**
 * The receiving side of encrypted group notices (the Android twin of the iOS Notification Service
 * Extension, `NituvaNotices/NotificationService.swift`). The relay sends data only:
 * `{type: "group-notice", nb: <box>}` for an alert, `{type: "group-address", nb}` for a View only
 * member's push address (functions/notice.js).
 *
 * - The box opens with exactly one of this login's notice keys (the box hides which group).
 * - Any failure (no key yet, a key changed, a bad box, an address box sent as an alert): the
 *   generic text `groups.push.alert.body`, like iOS.
 * - A notice id already shown is not shown again.
 */
sealed interface IncomingNotice {
    data class Show(
        val groupId: String,
        val id: String,
        /** Empty for one change: the app name goes there. */
        val title: String,
        val body: String,
        /** An older maker's summary: one sentence per change. */
        val details: List<String>,
        val rows: List<String>,
        /** When the change was made (Unix seconds); null from older makers. */
        val time: Long? = null,
        /** A stacked notice: the in-app row's first line (the summary with the group) ... */
        val headline: String? = null,
        /** ... the counts and examples under it ... */
        val stack: List<String> = emptyList(),
        /** ... and its sublist grouped by kind. */
        val lines: List<GroupNoticeLine> = emptyList(),
        /** Over 7 days old: no phone alert, only the in-app list (under its real date). */
        val listOnly: Boolean = false,
    ) : IncomingNotice {
        /** The in-app list's title and text: the summary over the counts and the sublist. */
        val listEntry: Pair<String, String>
            get() = if (headline != null) {
                headline to (stack.take(if (lines.isEmpty()) 2 else 1) + lines.map { if (it.isHeader) it.x else "  ${it.x}" })
                    .joinToString("\n")
            } else if (details.isNotEmpty()) {
                (title.ifEmpty { body }) to details.joinToString("\n") { "• $it" }
            } else {
                body to ""
            }
    }

    /** Show the generic text. */
    data object Generic : IncomingNotice
    /** Already shown on this phone. */
    data object Duplicate : IncomingNotice
    /** A sealed push address for the owner's phone (plan step 7e). */
    data class Address(val box: String) : IncomingNotice
    /** Not a group message. */
    data object Ignore : IncomingNotice
}

object GroupNoticeIncoming {
    const val TYPE_NOTICE = "group-notice"
    const val TYPE_ADDRESS = "group-address"

    /**
     * [text] and [zone]: this phone's language and time zone, for the edit time after line 1
     * ("(yesterday, 10:04 PM)") when the change is over an hour old.
     */
    fun classify(
        data: Map<String, String>, keys: Collection<ByteArray>, shown: ShownNotices, nowSeconds: Long,
        text: GroupActivityText = GroupActivityText.en, zone: java.time.ZoneId = java.time.ZoneId.systemDefault(),
    ): IncomingNotice {
        val box = data["nb"]
        return when (data["type"]) {
            TYPE_ADDRESS -> if (box.isNullOrEmpty()) IncomingNotice.Ignore else IncomingNotice.Address(box)
            TYPE_NOTICE -> {
                val content = box?.let { GroupNoticeBox.openWithAny(it, keys) }
                if (content == null || content.a != null || content.b.isEmpty()) return IncomingNotice.Generic
                if (shown.contains(content.id, nowSeconds)) return IncomingNotice.Duplicate
                shown.record(content.id, content.r, nowSeconds)
                val (title, body) = content.shown(GroupNoticeTime.suffix(content.t, nowSeconds, zone, text))
                val stacked = content.w != null
                IncomingNotice.Show(
                    content.g, content.id, title, body, if (stacked) emptyList() else content.d, content.r,
                    time = content.t, headline = if (stacked) content.b else null, stack = if (stacked) content.d else emptyList(),
                    lines = content.e ?: emptyList(), listOnly = GroupNoticeTime.isStale(content.t, nowSeconds),
                )
            }
            else -> IncomingNotice.Ignore
        }
    }
}

/**
 * The notices this phone already showed (iOS `GroupNoticeShared` shown file): notice id, row keys
 * and time, no text. The app skips its own local notice for those rows, so nothing shows twice.
 */
class ShownNotices(private val load: () -> String?, private val save: (String) -> Unit) {
    data class Shown(val id: String, val rows: List<String>, val at: Long)

    @Suppress("UNCHECKED_CAST")
    fun all(nowSeconds: Long): List<Shown> {
        val list = runCatching { SyncJson.parse(load() ?: return emptyList()) as List<Map<String, Any?>> }.getOrNull() ?: return emptyList()
        return list.mapNotNull { item ->
            runCatching {
                Shown(item["id"] as String, (item["rows"] as List<Any?>).map { it as String }, (item["at"] as Number).toLong())
            }.getOrNull()
        }.filter { nowSeconds - it.at < MEMORY_SECONDS }
    }

    @Synchronized fun contains(id: String, nowSeconds: Long) = all(nowSeconds).any { it.id == id }

    @Synchronized fun record(id: String, rows: List<String>, nowSeconds: Long) {
        val list = (all(nowSeconds).filter { it.id != id } + Shown(id, rows, nowSeconds)).takeLast(LIMIT)
        save(SyncJson.write(list.map { mapOf("id" to it.id, "rows" to it.rows, "at" to it.at) }))
    }

    /** Row keys ("table|id") a shown notice already covered. */
    fun shownRows(nowSeconds: Long): Set<String> = all(nowSeconds).flatMap { it.rows }.toSet()

    companion object {
        /** Shown notices older than this are forgotten (a pull comes long before). */
        const val MEMORY_SECONDS = 3L * 24 * 3600
        const val LIMIT = 300
    }
}
