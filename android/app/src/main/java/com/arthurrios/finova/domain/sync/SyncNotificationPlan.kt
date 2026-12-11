package com.arthurrios.finova.domain.sync

/**
 * When the sync progress notification shows, and what it says. The Android twin of the iOS
 * `SyncLiveActivityPlan`; pure, so the rule is easy to test.
 *
 * Big = a first sync, or a catch-up that brings in more than `SyncProgressScreen.MIN_INCOMING`
 * changes. Small syncs show nothing (iOS: the toast only).
 */
class SyncNotificationPlan(
    private val now: () -> Long = System::currentTimeMillis,
    /** Android limits how often a notification may change. Steps always go through; counts at most this often. */
    private val minUpdateMillis: Long = 1_000,
) {
    enum class Kind { FIRST, CATCH_UP }

    enum class Step { CONNECTING, RECEIVING, SAVING, SENDING, DONE, FAILED }

    data class Content(val kind: Kind, val step: Step, val count: Int = 0, val total: Int = 0) {
        /** 0…100 while the total is known, null while receiving (the total is not known yet). */
        val percent: Int?
            get() = when (step) {
                Step.SAVING, Step.SENDING -> if (total > 0) (count * 100L / total).toInt().coerceIn(0, 100) else 0
                Step.DONE -> 100
                else -> null
            }
        val isEnd: Boolean get() = step == Step.DONE || step == Step.FAILED
    }

    sealed interface Action {
        data class Show(val content: Content) : Action
        data class End(val content: Content) : Action
    }

    var isLive = false
        private set
    private var kind = Kind.CATCH_UP
    private var last: Content? = null
    private var lastAt = 0L

    /** The run moved on. Null: nothing to change on screen. */
    fun progress(progress: SyncProgress): Action? = when (progress) {
        is SyncProgress.Started -> {
            isLive = false
            last = null
            if (progress.firstSync) start(Kind.FIRST, Content(Kind.FIRST, Step.CONNECTING)) else null
        }
        is SyncProgress.Downloading -> {
            if (!isLive && progress.received > SyncProgressScreen.MIN_INCOMING) {
                start(Kind.CATCH_UP, Content(Kind.CATCH_UP, Step.RECEIVING, progress.received))
            } else {
                update(Content(kind, Step.RECEIVING, progress.received))
            }
        }
        is SyncProgress.Saving -> {
            if (!isLive && progress.total > SyncProgressScreen.MIN_INCOMING) {
                start(Kind.CATCH_UP, Content(Kind.CATCH_UP, Step.SAVING, progress.saved, progress.total))
            } else {
                update(Content(kind, Step.SAVING, progress.saved, progress.total))
            }
        }
        is SyncProgress.Sending -> update(Content(kind, Step.SENDING, progress.sent, progress.total))
        SyncProgress.Finished -> finish(failed = false)
    }

    /** The run threw. */
    fun failed(): Action? = finish(failed = true)

    private fun start(kind: Kind, content: Content): Action {
        isLive = true
        this.kind = kind
        return send(content)
    }

    private fun update(content: Content): Action? {
        if (!isLive) return null
        val previous = last
        val stepChanged = previous == null || previous.step != content.step
        if (!stepChanged && now() - lastAt < minUpdateMillis) return null
        if (content == previous) return null
        return send(content)
    }

    private fun send(content: Content): Action {
        last = content
        lastAt = now()
        return Action.Show(content)
    }

    private fun finish(failed: Boolean): Action? {
        if (!isLive) return null
        isLive = false
        val end = Content(kind, if (failed) Step.FAILED else Step.DONE, last?.count ?: 0, last?.total ?: 0)
        last = end
        return Action.End(end)
    }
}
