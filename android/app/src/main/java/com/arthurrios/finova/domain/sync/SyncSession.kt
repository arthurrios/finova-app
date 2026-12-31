package com.arthurrios.finova.domain.sync

/**
 * One sync run of one device: pull every page, check, apply, then send (cloud sync plan step 4).
 * Port of the iOS `SyncSession.swift`. Pure code over two interfaces: the local store (the Room
 * database in the app, memory in tests) and the cloud (Google Drive: `DriveSyncCloud`; a fake in
 * tests).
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
    /**
     * After the FIRST full pull: the newest clock the cloud showed per field. A field marked "not sent"
     * that the cloud holds already is not sent back.
     */
    fun noteHeld(held: Map<SyncRowKey, Map<String, HybridLogicalClock>>) {}
    fun takeBackup(reason: String)
    /** After a local restore to all devices: every field gets a new clock and is sent; the next pull starts over. */
    fun restampAll(newClock: () -> HybridLogicalClock)
    /**
     * The fields of one row this store's cloud does not hold yet ("*" = the whole row is new to it).
     * Null when the store can not tell. Read BEFORE a push: [dirtyChanges] sends whole rows.
     * Family group notices use it (iOS `SyncLocalStore.unsentFields`).
     */
    fun unsentFields(key: SyncRowKey): Set<String>? = null
    /** The delete notes this device already holds (`DeleteActCover`). */
    fun deleteNotes(): List<DeleteActCover> = emptyList()

    /** The user's answer for joining a space that already has data; null before they answer. */
    val joinChoice: SyncJoinChoice? get() = null
    fun setJoinChoice(choice: SyncJoinChoice?) {}
    /** This device holds data the user made (transactions, budgets, cards, wallet entries). */
    val hasOwnData: Boolean get() = false
    /**
     * The cloud's copy takes the place of this device's: in ONE transaction removes this login's
     * synced rows and their clocks (no delete to send), forgets the pull position, and notes the
     * join question as answered. [generation]: the fresh copy this device takes, if that is why.
     * Built-in categories and settings stay (settings lose their clocks: the cloud's win).
     */
    fun dropLocalDataForCloud(generation: String?): Set<SyncRowKey> = emptySet()
}

/** The answer to "This device already has data" (asked once per device; iOS `SyncJoinChoice`). */
enum class SyncJoinChoice(val wire: String) {
    /** This device takes the cloud's data. Its own rows go (after a backup), none of them is sent. */
    UseCloud("cloud"),
    /** This device's rows are added to the cloud's (the merge). */
    AddMine("merge"),
    /** [UseCloud] was applied. Later runs are normal runs. */
    Done("done"),
}

enum class SyncRunStatus(val wire: String) {
    Ok("ok"),
    /** The app stopped in the middle (test hook). The next run goes on from where it stopped. */
    Interrupted("interrupted"),
    /** Too many inbound deletes: a backup was taken and nothing was applied. */
    NeedsConfirmation("needsConfirmation"),
    /** The cloud space belongs to another account: nothing was read or sent. */
    AccountMismatch("accountMismatch"),
    /**
     * This device has its own data and joins a space that already holds this login's data. The user
     * picks first. Nothing was written or sent (Arthur, 2026-12-11).
     */
    NeedsJoinChoice("needsJoinChoice"),
}

data class SyncRunOptions(
    /** The user said yes to "Another device deleted N items. Apply this?". */
    val confirmDeletes: Boolean = false,
    /** Test hooks: act as if the app stopped after this many applied pages / sent batches. */
    val stopAfterPages: Int? = null,
    val stopAfterPushBatches: Int? = null,
    /** The system is about to stop the work. The run ends at the next batch edge (iOS `shouldStop`). */
    val shouldStop: () -> Boolean = { false },
    /** Download only: nothing is sent and Drive is not claimed ([SyncPlusGate.Mode.RESTORE_ONLY]). */
    val pullOnly: Boolean = false,
    /** Take another device's fresh copy ([FreshStart.Gate.TakeCopy]): its generation. */
    val freshCopy: String? = null,
)

/** Where a run is, for the progress notification (iOS `SyncProgress`). */
sealed interface SyncProgress {
    /** Started; [firstSync] = before the first full pull of this device. */
    data class Started(val firstSync: Boolean) : SyncProgress
    data class Downloading(val received: Int) : SyncProgress
    data class Saving(val saved: Int, val total: Int) : SyncProgress
    data class Sending(val sent: Int, val total: Int) : SyncProgress
    data object Finished : SyncProgress
}

/**
 * When the big progress shows (iOS `SyncProgressScreen`): a device's first sync, or a run that brings
 * in more than 1,000 records. Day-to-day syncs show nothing.
 */
object SyncProgressScreen {
    const val MIN_INCOMING = 1_000

    fun shows(firstSync: Boolean, incoming: Int?): Boolean = firstSync || (incoming ?: 0) > MIN_INCOMING
}

data class SyncRunReport(
    var status: SyncRunStatus = SyncRunStatus.Ok,
    var pulledChanges: Int = 0,
    var pulledPages: Int = 0,
    var pushedChanges: Int = 0,
    var deletesAwaitingConfirmation: Int = 0,
    /** This device's own files read back right after the upload (iOS step 6). */
    var ownUploadsReceived: Int = 0,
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
    /** Called on the sync thread as the run moves on. */
    var onProgress: (SyncProgress) -> Unit = {}

    /** True while step 6 runs: its download is part of the upload, not news for the user. */
    @Volatile var receivingOwnUploads = false
        private set

    fun run(options: SyncRunOptions = SyncRunOptions()): SyncRunReport {
        val report = SyncRunReport()

        val marker = cloud.accountMarker()
        if (marker != null && marker != store.account) {
            report.status = SyncRunStatus.AccountMismatch
            return report
        }

        onProgress(SyncProgress.Started(firstSync = !store.firstPullDone || options.freshCopy != null))
        try {
            runSteps(options, marker, report)
        } finally {
            onProgress(SyncProgress.Finished)
        }
        return report
    }

    private fun runSteps(options: SyncRunOptions, marker: String?, report: SyncRunReport) {
        // 1. Fetch every page first, so the checks below see the whole inbound batch.
        val pages = mutableListOf<SyncPullPage>()
        // A fresh copy is read from the start. This device's old position stays until it is all here.
        var token = if (options.freshCopy != null) null else store.pullToken
        var received = 0
        do {
            val page = cloud.pull(token, pageSize)
            pages += page
            token = page.nextToken
            received += page.changes.size
            onProgress(SyncProgress.Downloading(received))
            if (page.hasMore && options.shouldStop()) {
                // Nothing saved yet: the pull position stays, the next run fetches these again.
                report.status = SyncRunStatus.Interrupted
                return
            }
        } while (page.hasMore)
        report.pulledPages = pages.size
        report.pulledChanges = received

        // A device that never synced, with its own data, joins a space whose download holds user data
        // (not only built-in categories or settings): ask first. A download that stopped half saved
        // has a pull position: its rows came from the cloud, so nothing is asked.
        val joining = !store.firstPullDone && store.pullToken == null
        val cloudHasData = joining && pages.any { page -> page.changes.any(::isUserData) }
        if (cloudHasData && options.freshCopy == null && store.joinChoice == null && store.hasOwnData) {
            report.status = SyncRunStatus.NeedsJoinChoice
            return
        }
        // This device's rows give way to the cloud's. Only now: the whole copy is downloaded, so a
        // lost connection never leaves the device empty (iOS drops before the download).
        var dropped = false
        if (options.freshCopy != null) {
            store.takeBackup("pre-fresh-cloud")
            report.changed += store.dropLocalDataForCloud(options.freshCopy)
            dropped = true
        } else if (cloudHasData && store.joinChoice == SyncJoinChoice.UseCloud) {
            store.takeBackup("pre-use-cloud")
            report.changed += store.dropLocalDataForCloud(null)
            dropped = true
        } else if (joining && store.joinChoice == SyncJoinChoice.UseCloud) {
            // The cloud was emptied after the question: nothing takes the place of this device's data.
            store.setJoinChoice(SyncJoinChoice.Done)
        }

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
        val deletedKeys = working.mapNotNull { (key, row) ->
            val old = before[key]
            if (row.isDeleted && old != null && !old.isDeleted) key to old else null
        }
        // Deletes a person made on purpose come with a note that covers exactly them (same device,
        // clock inside the note's range). Only deletes no note covers can stop the run.
        val notes = working.mapNotNull { (key, row) ->
            if (key.table == DeleteActCover.WIRE && !row.isDeleted) DeleteActCover.of(row.values) else null
        } + store.deleteNotes()
        val unexplained = deletedKeys.filter { (key, _) ->
            val clock = working[key]?.clocks?.get(SYNC_DELETED_FIELD)
            notes.none { it.covers(clock) }
        }
        val deletes = SyncDeleteBrake.deleteUnits(unexplained)
        if (!options.confirmDeletes && unexplained.isNotEmpty() &&
            SyncDeleteBrake.mustAsk(deletes, liveRows, rawDeletes = unexplained.size)
        ) {
            store.takeBackup("pre-sync-deletes")
            report.status = SyncRunStatus.NeedsConfirmation
            report.deletesAwaitingConfirmation = deletes
            return
        }
        val changedRows = pageChanged.flatten().toSet().size
        if (dropped) {
            // A backup with the real data was taken just now.
        } else if (!store.firstPullDone && liveRows > 0) {
            store.takeBackup("pre-first-sync")
        } else if (SyncBigChange.needsBackup(changedRows, liveRows)) {
            store.takeBackup("pre-big-change")
        }

        val joiningPlace = !store.firstPullDone
        // 4. Apply, one transaction per page, each with its pull position.
        var saved = 0
        for ((index, page) in pages.withIndex()) {
            val isLast = index == pages.lastIndex
            store.commit(pageWrites[index], page.nextToken, store.firstPullDone || isLast)
            report.changed += pageChanged[index]
            saved += page.changes.size
            onProgress(SyncProgress.Saving(saved, received))
            val testStop = options.stopAfterPages?.let { index + 1 >= it } ?: false
            if (!isLast && (testStop || options.shouldStop())) {
                onApplied(report.changed.toSet())
                report.status = SyncRunStatus.Interrupted
                return
            }
        }
        if (joiningPlace && store.firstPullDone) store.noteHeld(held(pages, pageWrites))
        if (report.changed.isNotEmpty()) onApplied(report.changed.toSet())

        // 5. Send. Only now: the first full pull is done.
        if (!store.firstPullDone || options.pullOnly) return
        if (marker == null) cloud.claim(store.account)
        val outbound = store.dirtyChanges()
        var batchCount = 0
        for (batch in outbound.chunked(pushBatchSize)) {
            cloud.push(batch, clock.device)
            store.markSent(batch)
            report.pushedChanges += batch.size
            onProgress(SyncProgress.Sending(report.pushedChanges, outbound.size))
            batchCount += 1
            val testStop = options.stopAfterPushBatches?.let { batchCount >= it } ?: false
            if ((testStop || options.shouldStop()) && report.pushedChanges < outbound.size) {
                report.status = SyncRunStatus.Interrupted
                return
            }
        }

        // 6. Drive lists this device's own files too. Take them now, inside the upload step, so the
        //    next run does not download what this device just wrote (iOS `takeOwnUploads`).
        if (report.pushedChanges > 0 && !options.shouldStop()) {
            receivingOwnUploads = true
            try {
                takeOwnUploads(report)
            } finally {
                receivingOwnUploads = false
            }
        }
    }

    /** The newest clock per field in [pages], without the fields this device must send again. */
    private fun held(pages: List<SyncPullPage>, writes: List<List<SyncRowWrite>>): Map<SyncRowKey, Map<String, HybridLogicalClock>> {
        val out = mutableMapOf<SyncRowKey, MutableMap<String, HybridLogicalClock>>()
        for (change in pages.flatMap { it.changes }) {
            val fields = out.getOrPut(SyncRowKey(change.table, change.id)) { mutableMapOf() }
            for ((field, clock) in change.clocks) if (fields[field]?.let { it < clock } != false) fields[field] = clock
        }
        for (write in writes.flatten()) out[write.key]?.keys?.removeAll(write.dirty)
        return out
    }

    /** A live row the user made: the tables [SyncLocalStore.hasOwnData] counts. */
    private fun isUserData(change: SyncChange): Boolean =
        change.table in USER_DATA_TABLES && !SyncRowState(change.values, change.clocks).isDeleted

    /**
     * Pulls what the cloud holds after this run's upload and keeps only pages that change nothing
     * here. A page with a real change from another device is left unsaved, so the next run takes it
     * with every check (delete brake, backups, follow-up jobs).
     */
    private fun takeOwnUploads(report: SyncRunReport) {
        var token = store.pullToken
        while (true) {
            val page = cloud.pull(token, pageSize)
            val writes = mutableListOf<SyncRowWrite>()
            for (change in page.changes) {
                val key = SyncRowKey(change.table, change.id)
                val local = store.row(key)
                val outcome = SyncFieldMerge.merge(local, change)
                if (outcome.changesLocalRow || outcome.resend.isNotEmpty() || outcome.stampAndResend.isNotEmpty() ||
                    outcome.rejected.isNotEmpty()
                ) {
                    return
                }
                if (outcome.adoptClock.isNotEmpty()) {
                    writes += SyncRowWrite(key, SyncFieldMerge.applying(outcome, local, clock::next), emptySet(), emptySet())
                }
            }
            page.changes.forEach { change -> change.clocks.values.forEach(clock::observe) }
            store.commit(writes, page.nextToken, true)
            report.ownUploadsReceived += page.changes.size
            token = page.nextToken
            if (!page.hasMore) return
        }
    }

    /** After the user restored a backup and chose "All devices": the restored rows win everywhere. */
    fun prepareRestoreForAllDevices() = store.restampAll(clock::next)

    private companion object {
        val USER_DATA_TABLES = setOf("transactions", "budgets", "credit_cards", "budget_allocations", "wallet_entries")
    }
}
