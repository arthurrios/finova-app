package com.arthurrios.finova.domain.sync

/**
 * One sync run of one device: pull every page, check, apply, then send (cloud sync plan step 4).
 * Port of the iOS `SyncSession.swift`. Pure code over two interfaces: the local store (the Room
 * database in the app, memory in tests) and the cloud (Google Drive in a later step, a fake in
 * tests). Not wired to anything yet.
 *
 * - R2: nothing is sent before the first full pull is done; a stop in the middle of the pull
 *   resumes from the last applied page.
 * - 3.4: an inbound batch that deletes many rows stops, takes a backup and asks.
 * - 3.5: a first sync on a device with data, or a big inbound change, takes a backup first.
 * - A cloud space that belongs to another account is never read into or written to.
 */

data class SyncRowKey(val table: String, val id: String)

/** One page of inbound changes. [nextToken] is where the next pull starts. */
data class SyncPullPage(val changes: List<SyncChange>, val nextToken: String, val hasMore: Boolean)

interface SyncCloud {
    /** The account the cloud space belongs to, or null when no device has sent anything yet. */
    fun accountMarker(): String?
    /** Marks the cloud space as this account's. Called once, before the first send. */
    fun claim(account: String)
    fun pull(after: String?, limit: Int): SyncPullPage
    fun push(changes: List<SyncChange>, device: String)
}

/** The new state of one row after a merge, and which of its fields must (not) be sent. */
data class SyncRowWrite(val key: SyncRowKey, val row: SyncRowState, val dirty: Set<String>, val clean: Set<String>)

interface SyncLocalStore {
    val account: String
    val firstPullDone: Boolean
    val pullToken: String?

    fun row(key: SyncRowKey): SyncRowState?
    /** Rows not marked deleted, in all synced tables. */
    fun liveRowCount(): Int
    /** Writes the rows and the new pull position in ONE transaction. */
    fun commit(writes: List<SyncRowWrite>, pullToken: String, firstPullDone: Boolean)
    /** One change per row that has fields not sent yet. */
    fun dirtyChanges(): List<SyncChange>
    /** The cloud has these changes. Clears a field's dirty mark only if its clock did not change since. */
    fun markSent(changes: List<SyncChange>)
    fun takeBackup(reason: String)
    /** After a local restore to all devices: every field gets a new clock and is sent; the next pull starts over. */
    fun restampAll(newClock: () -> HybridLogicalClock)
}

enum class SyncRunStatus(val wire: String) {
    Ok("ok"),
    /** The app stopped in the middle (test hook). The next run goes on from where it stopped. */
    Interrupted("interrupted"),
    /** Too many inbound deletes: a backup was taken and nothing was applied. */
    NeedsConfirmation("needsConfirmation"),
    /** The cloud space belongs to another account: nothing was read or sent. */
    AccountMismatch("accountMismatch"),
}

data class SyncRunOptions(
    /** The user said yes to "Another device deleted N items. Apply this?". */
    val confirmDeletes: Boolean = false,
    /** Test hooks: act as if the app stopped after this many applied pages / sent batches. */
    val stopAfterPages: Int? = null,
    val stopAfterPushBatches: Int? = null,
)

data class SyncRunReport(
    var status: SyncRunStatus = SyncRunStatus.Ok,
    var pulledChanges: Int = 0,
    var pulledPages: Int = 0,
    var pushedChanges: Int = 0,
    var deletesAwaitingConfirmation: Int = 0,
    /** Rows an inbound change wrote. The follow-up jobs (notifications, caches) ran for them. */
    val changed: MutableSet<SyncRowKey> = mutableSetOf(),
)

class SyncSession(
    val store: SyncLocalStore,
    val cloud: SyncCloud,
    val clock: HybridLogicalClockGenerator,
    val pageSize: Int = 500,
    val pushBatchSize: Int = 100,
    /** Runs the same follow-up jobs as a local edit: notification reconcile, cache reset, balances. */
    val onApplied: (Set<SyncRowKey>) -> Unit = {},
) {
    fun run(options: SyncRunOptions = SyncRunOptions()): SyncRunReport {
        val report = SyncRunReport()

        val marker = cloud.accountMarker()
        if (marker != null && marker != store.account) {
            report.status = SyncRunStatus.AccountMismatch
            return report
        }

        // 1. Fetch every page first, so the checks below see the whole inbound batch.
        val pages = mutableListOf<SyncPullPage>()
        var token = store.pullToken
        do {
            val page = cloud.pull(token, pageSize)
            pages += page
            token = page.nextToken
        } while (page.hasMore)
        report.pulledPages = pages.size
        report.pulledChanges = pages.sumOf { it.changes.size }

        // 2. Merge in memory, page by page.
        val working = mutableMapOf<SyncRowKey, SyncRowState>()
        val before = mutableMapOf<SyncRowKey, SyncRowState?>()
        val pageWrites = mutableListOf<List<SyncRowWrite>>()
        val pageChanged = mutableListOf<Set<SyncRowKey>>()
        for (page in pages) {
            val writes = mutableListOf<SyncRowWrite>()
            val changed = mutableSetOf<SyncRowKey>()
            for (change in page.changes) {
                change.clocks.values.forEach(clock::observe)
                val key = SyncRowKey(change.table, change.id)
                if (key !in before) before[key] = store.row(key)
                val local = working[key] ?: store.row(key)
                val outcome = SyncFieldMerge.merge(local, change)
                val dirty = outcome.resend + outcome.stampAndResend
                if (!outcome.changesLocalRow && dirty.isEmpty() && outcome.adoptClock.isEmpty()) continue
                val merged = SyncFieldMerge.applying(outcome, local, clock::next)
                working[key] = merged
                writes += SyncRowWrite(key, merged, dirty, outcome.apply.keys)
                if (outcome.changesLocalRow) changed += key
            }
            pageWrites += writes
            pageChanged += changed
        }

        // 3. Checks before anything is written.
        val liveRows = store.liveRowCount()
        val deletes = working.count { (key, row) -> row.isDeleted && before[key]?.isDeleted == false }
        if (!options.confirmDeletes && SyncDeleteBrake.mustAsk(deletes, liveRows)) {
            store.takeBackup("pre-sync-deletes")
            report.status = SyncRunStatus.NeedsConfirmation
            report.deletesAwaitingConfirmation = deletes
            return report
        }
        val changedRows = pageChanged.flatten().toSet().size
        if (!store.firstPullDone && liveRows > 0) {
            store.takeBackup("pre-first-sync")
        } else if (SyncBigChange.needsBackup(changedRows, liveRows)) {
            store.takeBackup("pre-big-change")
        }

        // 4. Apply, one transaction per page, each with its pull position.
        for ((index, page) in pages.withIndex()) {
            val isLast = index == pages.lastIndex
            store.commit(pageWrites[index], page.nextToken, store.firstPullDone || isLast)
            report.changed += pageChanged[index]
            val stop = options.stopAfterPages
            if (!isLast && stop != null && index + 1 >= stop) {
                onApplied(report.changed.toSet())
                report.status = SyncRunStatus.Interrupted
                return report
            }
        }
        if (report.changed.isNotEmpty()) onApplied(report.changed.toSet())

        // 5. Send. Only now: the first full pull is done.
        if (!store.firstPullDone) return report
        if (marker == null) cloud.claim(store.account)
        val outbound = store.dirtyChanges()
        var batchCount = 0
        for (batch in outbound.chunked(pushBatchSize)) {
            cloud.push(batch, clock.device)
            store.markSent(batch)
            report.pushedChanges += batch.size
            batchCount += 1
            val stop = options.stopAfterPushBatches
            if (stop != null && batchCount >= stop && report.pushedChanges < outbound.size) {
                report.status = SyncRunStatus.Interrupted
                return report
            }
        }
        return report
    }

    /** After the user restored a backup and chose "All devices": the restored rows win everywhere. */
    fun prepareRestoreForAllDevices() = store.restampAll(clock::next)
}
