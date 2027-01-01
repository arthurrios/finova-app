package com.arthurrios.finova.data.sync

import android.content.Context
import android.util.Log
import androidx.room.InvalidationTracker
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.AppContainer
import com.arthurrios.finova.data.db.SyncDeviceId
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.sync.DriveFileCache
import com.arthurrios.finova.domain.sync.DriveSeqStore
import com.arthurrios.finova.domain.sync.DriveAccountEraser
import com.arthurrios.finova.domain.sync.DriveSyncCloud
import com.arthurrios.finova.domain.sync.FreshStart
import com.arthurrios.finova.domain.sync.HybridLogicalClockGenerator
import com.arthurrios.finova.domain.sync.SyncJoinChoice
import com.arthurrios.finova.domain.sync.SyncNotificationPlan
import com.arthurrios.finova.domain.sync.SyncPlusGate
import com.arthurrios.finova.domain.sync.SyncPlusRecord
import com.arthurrios.finova.domain.sync.SyncProgress
import com.arthurrios.finova.domain.sync.SyncRunOptions
import com.arthurrios.finova.domain.sync.SyncRunStatus
import com.arthurrios.finova.domain.sync.SyncSession
import com.arthurrios.finova.domain.sync.SyncSpaceGeneration
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import java.io.File
import java.text.DateFormat
import java.util.Date

/**
 * Runs Google Drive sync for the signed-in account. The Android side of the iOS `SyncController`,
 * smaller: one cloud (Drive). Release builds sync the signed-in login once the user connects Drive
 * (2.0, Arthur 2026-12-11). Debug builds sync test logins (`sync-test…`) only: no real account in tests.
 *
 * Runs happen in `SyncWorker` (WorkManager), one at a time. A run starts when the app comes to the
 * front, a few seconds after a local edit, and from Settings → Sync → Sync now.
 */
class SyncController(private val context: Context, private val container: AppContainer) {
    val auth = GoogleDriveAuth(context)
    private val notification = SyncProgressNotification(context)
    private val prefs = context.getSharedPreferences("sync_drive_state", Context.MODE_PRIVATE)
    /** Own file numbers: never cleared, not even by a disconnect (a number taken twice is skipped by readers). */
    private val seqPrefs = context.getSharedPreferences("sync_drive_seq", Context.MODE_PRIVATE)

    data class Status(
        val running: Boolean = false,
        val progress: SyncProgress? = null,
        val lastResult: String? = null,
        val lastError: String? = null,
        val deletesWaiting: Int = 0,
        /** No Nituva Plus: sync is paused ([SyncPlusGate]). Local data and the Drive copy stay. */
        val needsPlus: Boolean = false,
        /** This phone has its own data and Drive has this login's data: the Sync screen asks what to keep. */
        val needsJoinChoice: Boolean = false,
    )

    private val _status = MutableStateFlow(Status(lastResult = prefs.getString(KEY_LAST_RESULT, null)))
    val status: StateFlow<Status> = _status.asStateFlow()

    /** The account sync runs for: the signed-in login (Debug builds: a test login only). */
    fun syncAccount(): String? {
        val user = container.authRepository.currentUser() ?: return null
        if (!com.arthurrios.finova.BuildConfig.DEBUG) return user.firebaseUid
        return user.firebaseUid.takeIf { user.email.lowercase().startsWith(TEST_LOGIN_PREFIX) }
    }

    /** The signed-in login may sync on this device. */
    val loginMaySync: Boolean get() = syncAccount() != null

    // ---- Plus gate (sync is part of Nituva Plus, plan 5f) ----------------------------------------

    /**
     * Ongoing sync may run. Without it, Drive downloads once (restore), then pauses. Debug builds keep
     * test logins syncing unless the test tools turn the gate on.
     */
    val plusAllowsSync: Boolean
        get() {
            val user = container.authRepository.currentUser()
            val debugTestLogin = com.arthurrios.finova.BuildConfig.DEBUG &&
                user?.email?.lowercase()?.startsWith(TEST_LOGIN_PREFIX) == true
            return SyncPlusGate.allows(container.entitlements.canSync, debugTestLogin, enforcePlusInDebug)
        }

    /** Debug test tools: test logins obey the Plus gate too, to try it. */
    var enforcePlusInDebug: Boolean
        get() = prefs.getBoolean(KEY_ENFORCE_PLUS, false)
        set(value) {
            prefs.edit().putBoolean(KEY_ENFORCE_PLUS, value).apply()
            plusMayHaveChanged()
        }

    private var lastPlusAllowed: Boolean? = null
    /** When a paused run last read the "plus until" records. */
    @Volatile private var lastPlusRecordRead: Long? = null

    /** Reads (and, when this phone's own Plus changed, writes) the records. Never stops a run. True when read. */
    private fun refreshPlusRecord(cloud: DriveSyncCloud): Boolean = runCatching {
        container.entitlements.applySyncSpacePlusUntil(cloud.refreshPlusRecord(container.entitlements.syncSpacePlusUntilToWrite))
    }.onFailure { Log.w(TAG, "Drive plus record: ${it.message}") }.isSuccess
    private val plusScope = kotlinx.coroutines.MainScope()

    init {
        // Plus came back (purchase, restore, a valid "plus until"): sync starts again by itself.
        plusScope.launch { container.entitlements.state.collect { plusMayHaveChanged() } }
    }

    private fun plusMayHaveChanged() {
        val allowed = plusAllowsSync
        val before = lastPlusAllowed ?: allowed
        lastPlusAllowed = allowed
        _status.update { it.copy(needsPlus = !allowed) }
        if (SyncPlusGate.resumes(before, allowed)) {
            Log.i(TAG, "Plus is back: sync starts again")
            requestSync("plus")
        }
    }

    /**
     * The morning reminder job: one run (with a time limit) BEFORE the reminders are planned, so a
     * transaction deleted or edited on another device since the app was last opened does not send a
     * reminder from the old copy. Without sync, or offline, it returns at once. Background thread.
     */
    fun pullBeforeReminders(timeoutMillis: Long, isStopped: () -> Boolean) {
        if (syncAccount() == null || !auth.isConnected) return
        val deadline = System.currentTimeMillis() + timeoutMillis
        runCatching {
            runOnce(
                reason = "reminders", confirmDeletes = false,
                shouldStop = { isStopped() || System.currentTimeMillis() > deadline },
                foreground = {},
            )
        }.onFailure { Log.w(TAG, "Sync before reminders failed", it) }
    }

    /** Asks for a run (it waits for the one going on, if any). Returns the run's id; null when this login does not sync. */
    fun requestSync(reason: String, confirmDeletes: Boolean = false): java.util.UUID? {
        if (syncAccount() == null || !auth.isConnected) return null
        return SyncWorker.enqueue(context, reason, confirmDeletes)
    }

    private var watched: Pair<String, InvalidationTracker.Observer>? = null

    /** Launch and foreground runs wait until the user is past the login screen. */
    val loginGate = SyncLoginGate()

    /** A signed-in screen is showing: the user is in. The first time, this is the launch's sync. */
    fun onUnlocked() {
        if (loginGate.open()) onAppForeground()
    }

    /** The login screen is showing: no sync starts on its own until the user is in again. */
    fun onLocked() = loginGate.close()

    /** The app came to the front: watch local edits of this account and sync. */
    fun onAppForeground() {
        if (!loginGate.isOpen) return
        val account = syncAccount() ?: return
        if (!auth.isConnected) return
        if (watched?.first != account) {
            val db = container.databases.forUser(account)
            val watchedTables = SyncFieldClocks.watchedRoomTables
            val observer = object : InvalidationTracker.Observer(watchedTables.toTypedArray()) {
                override fun onInvalidated(tables: Set<String>) {
                    if (SyncEditTrigger.schedules(_status.value.running) { editedDuringRun(db) }) {
                        SyncWorker.enqueueAfterEdit(context)
                    }
                }
            }
            db.invalidationTracker.addObserver(observer)
            watched = account to observer
        }
        requestSync("foreground")
    }

    /** The sync clock when the current run started: a field stamped later is an edit made during it. */
    @Volatile private var runStartClock = ""

    private fun clock(db: FinovaDatabase): String =
        db.openHelper.readableDatabase.query(SyncEditTrigger.CLOCK_NOW)
            .use { if (it.moveToFirst()) it.getString(0) else "" }

    private fun editedDuringRun(db: FinovaDatabase): Boolean =
        db.openHelper.readableDatabase.query(SyncEditTrigger.EDITED_AFTER, arrayOf<Any?>(runStartClock))
            .use { it.moveToFirst() && it.getInt(0) > 0 }

    /** When the app last came to the front, epoch milliseconds (`MainActivity.onResume`). */
    @Volatile var openedAt = 0L
    @Volatile private var lastRunEnd = 0L

    /**
     * Waits for the first run that ends after the app came to the front, 20 seconds at most. No wait
     * when this login does not sync. No run starts at the login screen, so the time counts from the
     * moment the user is in (10 minutes at most). iOS `SyncController.waitForRun`.
     */
    suspend fun waitForOpenRun() {
        val opened = openedAt
        val syncs = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { syncAccount() != null && auth.isConnected }
        if (!syncs) return
        kotlinx.coroutines.withTimeoutOrNull(600_000) { while (!loginGate.isOpen) kotlinx.coroutines.delay(500) }
        kotlinx.coroutines.withTimeoutOrNull(20_000) { while (lastRunEnd < opened) kotlinx.coroutines.delay(250) }
    }

    /**
     * One run. Called by `SyncWorker` on a background thread. [foreground] is called with the progress
     * notification when the run becomes big (the worker keeps the process alive with it).
     */
    fun runOnce(
        reason: String,
        confirmDeletes: Boolean,
        shouldStop: () -> Boolean,
        foreground: (android.app.Notification) -> Unit,
    ): Boolean =
        try {
            run(reason, confirmDeletes, shouldStop, foreground)
        } finally {
            lastRunEnd = System.currentTimeMillis()
        }

    private fun run(
        reason: String,
        confirmDeletes: Boolean,
        shouldStop: () -> Boolean,
        foreground: (android.app.Notification) -> Unit,
    ): Boolean {
        val account = syncAccount() ?: return true
        if (!auth.isConnected) return true
        synchronized(this) {
            _status.update { it.copy(running = true, progress = null, lastError = null) }
            val plan = SyncNotificationPlan()
            try {
                val db = container.databases.forUser(account)
                runStartClock = clock(db)
                val store = personalStore(db, account)
                val device = SyncDeviceId.current(context)
                val api = driveApi(shouldStop)
                val cloud = driveCloud(api, account, device)
                // Sync is part of Nituva Plus. Without it, Drive downloads once (restore) and then
                // pauses: no sync call to Drive (only the small plus-record read below), nothing deleted
                // here or there, unsent changes wait for Plus.
                val plusAllowed = plusAllowsSync
                lastPlusAllowed = plusAllowed
                val mode = SyncPlusGate.mode(plusAllowed, store.firstPullDone)
                if (mode == SyncPlusGate.Mode.PAUSED) {
                    Log.i(TAG, "Sync paused: no Nituva Plus ($reason)")
                    _status.update { it.copy(running = false, progress = null, needsPlus = true) }
                    // The only Drive call while paused: another device (an iPhone with Plus) may have
                    // written a "plus until" record. Found valid, sync starts again by itself.
                    val nowMillis = System.currentTimeMillis()
                    if (SyncPlusRecord.pausedReadDue(lastPlusRecordRead, nowMillis, reason in USER_STARTED)) {
                        lastPlusRecordRead = nowMillis
                        // Still notice an account deleted on another device: sync stops and the app signs out.
                        if (runCatching { DriveAccountEraser.accountWasDeleted(api, account) }.getOrDefault(false)) {
                            onAccountDeletedElsewhere(account)
                            return true
                        }
                        refreshPlusRecord(cloud)
                    }
                    return true
                }
                // The account was deleted on another device: nothing is pulled or sent (a phone
                // before its first full download, or with pending rows, would rebuild the copy).
                if (DriveAccountEraser.accountWasDeleted(api, account)) {
                    onAccountDeletedElsewhere(account)
                    return true
                }
                // "Start the cloud fresh" on some device (2026-12-12): wait for its copy, or take it.
                val freshCopy = when (val gate = FreshStart.gate(cloud.readGeneration(), store, device)) {
                    FreshStart.Gate.Wait -> {
                        Log.w(TAG, "Sync waits: another device is starting Google Drive fresh")
                        _status.update { it.copy(running = false, progress = null, lastError = context.getString(com.arthurrios.finova.R.string.sync_fresh_waits)) }
                        return true
                    }
                    is FreshStart.Gate.TakeCopy -> gate.generation
                    FreshStart.Gate.Proceed -> null
                }
                if (freshCopy != null) {
                    Log.w(TAG, "Google Drive was started fresh by another device: taking its copy")
                    DriveDiskCache.removeAll(context.cacheDir)
                } else {
                    FreshStart.finishWipe(cloud, store) // this phone's own fresh start, stopped in the middle
                }
                // "Plus until": read on every run, the free first download included, so a new phone
                // can sync on another device's Plus; written when this phone's own Plus changed.
                refreshPlusRecord(cloud)
                val clock = HybridLogicalClockGenerator(device)
                store.currentLocalClock()?.let(clock::observe)
                // Each applied page: reminders in the shade for rows that arrived deleted or edited go.
                val session = SyncSession(store, cloud, clock, onApplied = {
                    // Wallets and the person's own account choices are read by hand, not observed.
                    container.wallets.markChanged()
                    runCatching { runBlocking { container.reminderSweep.run() } }
                        .onFailure { Log.w(TAG, "Reminder sweep after sync failed", it) }
                })
                session.onProgress = { progress ->
                    if (!session.receivingOwnUploads) {
                        _status.update { it.copy(progress = progress) }
                        when (val action = plan.progress(progress)) {
                            is SyncNotificationPlan.Action.Show -> foreground(notification.build(action.content)).also { notification.show(action.content) }
                            is SyncNotificationPlan.Action.End -> notification.showEnd(action.content)
                            null -> Unit
                        }
                    }
                }
                val started = System.currentTimeMillis()
                val report = session.run(SyncRunOptions(
                    confirmDeletes = confirmDeletes, shouldStop = shouldStop,
                    pullOnly = mode == SyncPlusGate.Mode.RESTORE_ONLY, freshCopy = freshCopy,
                ))
                if (report.status == SyncRunStatus.Ok && plusAllowed && FreshStart.markReadyIfComplete(cloud, store, device)) {
                    Log.i(TAG, "Fresh copy complete: the other devices may take it")
                }
                if (report.status == SyncRunStatus.Ok && store.skippedRows.isEmpty() && report.changed.isNotEmpty()) {
                    // Card statement totals are a local cache: bring them up to date for what arrived.
                    runBlocking { container.financeRepository(com.arthurrios.finova.data.db.DataSpace.PERSONAL).settle() }
                }
                val line = "${DateFormat.getTimeInstance(DateFormat.SHORT).format(Date())} · ${report.status.wire} · " +
                    "received ${report.pulledChanges}, sent ${report.pushedChanges}" +
                    (if (store.skippedRows.isNotEmpty()) ", skipped ${store.skippedRows.size}" else "") +
                    " · ${(System.currentTimeMillis() - started) / 1000}s ($reason)"
                Log.i(TAG, "Sync: $line")
                prefs.edit().putString(KEY_LAST_RESULT, line).apply()
                _status.update {
                    it.copy(
                        running = false, progress = null, lastResult = line, needsPlus = !plusAllowed,
                        deletesWaiting = if (report.status == SyncRunStatus.NeedsConfirmation) report.deletesAwaitingConfirmation else 0,
                        needsJoinChoice = report.status == SyncRunStatus.NeedsJoinChoice,
                        lastError = if (report.status == SyncRunStatus.AccountMismatch) "This Drive space belongs to another account. Nothing was read or sent." else null,
                    )
                }
                return report.status != SyncRunStatus.Interrupted
            } catch (error: Throwable) {
                Log.e(TAG, "Sync failed ($reason)", error)
                plan.failed()?.let { if (it is SyncNotificationPlan.Action.End) notification.showEnd(it.content) }
                _status.update { it.copy(running = false, progress = null, lastError = error.message ?: error.toString()) }
                return false
            }
        }
    }

    private fun personalStore(db: FinovaDatabase, account: String) = RoomSyncStore(
        db, account, backup = { tag -> container.backupService().createBackup(db, tag) },
        currency = object : RoomSyncStore.CurrencySetting {
            override val effective get() = container.settings.currencyCode
            override val stored get() = container.settings.currencySetting
            override fun adopt(code: String) { container.settings.currencySetting = code }
        },
    )

    /** This login's own hidden app folder, when Personal is kept in Google Drive. */
    fun personalFiles(): com.arthurrios.finova.domain.sync.DriveApi? = if (auth.isConnected) driveApi() else null

    private fun driveApi(shouldStop: () -> Boolean = { false }) =
        DriveRestClient(token = auth::accessToken, shouldKeepWaiting = { !shouldStop() }, onRejected = auth::rejected)

    private fun driveCloud(api: DriveRestClient, account: String, device: String) =
        DriveSyncCloud(api, account, device, DriveDiskCache(context.cacheDir, account), PrefsSeqStore(seqPrefs, account, device))

    // ---- Joining a space that already has data (iOS `chooseJoin`) --------------------------------

    /** The user's answer. Sync goes on at once. Background thread. */
    fun chooseJoin(choice: SyncJoinChoice) {
        val account = syncAccount() ?: return
        synchronized(this) { personalStore(container.databases.forUser(account), account).setJoinChoice(choice) }
        _status.update { it.copy(needsJoinChoice = false) }
        requestSync("join ${choice.wire}")
    }

    // ---- Start the cloud fresh (iOS `startFresh`) ------------------------------------------------

    /**
     * Empties this login's Drive space and sends this phone's data as the new copy. The user said yes
     * twice on the screen. A backup is taken first. Returns the message to show. Background thread.
     */
    fun startFresh(): Int {
        val account = syncAccount() ?: return com.arthurrios.finova.R.string.sync_fresh_unreachable
        // It sends this phone's data: ongoing sync, so Plus (the screen shows the paywall first).
        if (!plusAllowsSync) return com.arthurrios.finova.R.string.sync_plus_paused_title
        synchronized(this) {
            _status.update { it.copy(running = true, progress = null, lastError = null) }
            try {
                val db = container.databases.forUser(account)
                val store = personalStore(db, account)
                val device = SyncDeviceId.current(context)
                val api = driveApi()
                val cloud = driveCloud(api, account, device)
                val usable = runCatching {
                    val owner = cloud.accountMarker()
                    (owner == null || owner == account) && !DriveAccountEraser.accountWasDeleted(api, account)
                }.onFailure { Log.w(TAG, "Start fresh: Drive not reachable", it) }.getOrDefault(false)
                if (!auth.isConnected || !usable) return com.arthurrios.finova.R.string.sync_fresh_unreachable
                try {
                    store.takeBackup("pre-start-fresh")
                } catch (error: Exception) {
                    Log.e(TAG, "Start fresh: no backup, nothing deleted", error)
                    return com.arthurrios.finova.R.string.sync_fresh_no_backup
                }
                val generation = SyncSpaceGeneration(java.util.UUID.randomUUID().toString().uppercase(), device, ready = false)
                try {
                    FreshStart.start(cloud, store, generation)
                } catch (error: Exception) {
                    Log.e(TAG, "Start fresh stopped in the middle", error)
                    // Before the marker nothing was deleted; after it the next run goes on.
                    if (store.knownGeneration != generation.id) return com.arthurrios.finova.R.string.sync_fresh_unreachable
                }
                DriveDiskCache.removeAll(context.cacheDir)
                Log.w(TAG, "Google Drive started fresh from this phone")
            } finally {
                _status.update { it.copy(running = false, progress = null, needsJoinChoice = false) }
            }
        }
        requestSync("start fresh")
        return com.arthurrios.finova.R.string.sync_fresh_started
    }

    /** Test screen: what the Drive space holds. Background thread. */
    fun fileSummary(): String {
        val account = syncAccount() ?: return "this login does not sync"
        val device = SyncDeviceId.current(context)
        val cloud = DriveSyncCloud(DriveRestClient(auth::accessToken, onRejected = auth::rejected), account, device)
        val store = RoomSyncStore(container.databases.forUser(account), account)
        return cloud.fileSummary() + "\nnot sent here: ${store.dirtyFieldCount()} fields, read position ${store.pullToken ?: "none"}"
    }

    /** Test screen: plays a fake big sync in the notification (like the iOS `-syncLiveActivityDemo`). */
    fun playDemoNotification(scope: kotlinx.coroutines.CoroutineScope) {
        scope.launch(kotlinx.coroutines.Dispatchers.Default) {
            val plan = SyncNotificationPlan(minUpdateMillis = 0)
            val steps = buildList {
                add(SyncProgress.Started(firstSync = true))
                for (i in 0..5) add(SyncProgress.Downloading(i * 1_000))
                for (i in 0..10) add(SyncProgress.Saving(i * 520, 5_200))
                for (i in 0..4) add(SyncProgress.Sending(i * 30, 120))
                add(SyncProgress.Finished)
            }
            for (step in steps) {
                when (val action = plan.progress(step)) {
                    is SyncNotificationPlan.Action.Show -> notification.show(action.content)
                    is SyncNotificationPlan.Action.End -> notification.showEnd(action.content)
                    null -> Unit
                }
                kotlinx.coroutines.delay(1_200)
            }
        }
    }

    private val pendingErase = context.getSharedPreferences("account_delete", Context.MODE_PRIVATE)

    /** Old uids whose Drive copy is not deleted yet (never the login signed in now). */
    private fun pendingUids(): Set<String> = pendingErase.getStringSet(KEY_PENDING_UIDS, emptySet()).orEmpty()

    /**
     * Account delete: deletes [uid]'s own Drive space (never another login's or a group's). Call it
     * after the Firebase account is gone, so no sync run here can find the login. Other phones still
     * signed in find the "deleted" marker and stop. Blocking: background thread. A failure is kept
     * with the Google account seen now, and tried again at the next app start.
     */
    fun eraseCloudCopy(uid: String): DriveAccountEraser.Outcome {
        val pending = pendingUids()
        // This phone used Drive for this login when Drive is connected here (Drive sync is the only
        // sync on Android), or when an earlier try already found it.
        val used = auth.isConnected || uid in pending
        if (used) {
            val edit = pendingErase.edit().putStringSet(KEY_PENDING_UIDS, pending + uid)
            if (pendingErase.getString(KEY_EMAIL_PREFIX + uid, null) == null) edit.putString(KEY_EMAIL_PREFIX + uid, auth.connectedEmail)
            edit.commit()
        }
        _status.update { Status() }
        DriveAccountEraser.deleteOwnedGroupSpaces(null, uid)
        val outcome = DriveAccountEraser.erase(
            api = DriveRestClient(token = auth::accessToken, onRejected = auth::rejected),
            space = uid,
            connected = auth.isConnected,
            used = used,
            isSignedOut = { it is GoogleDriveAuth.DriveNotConnected },
        )
        Log.i(TAG, "Account delete: Drive copy $outcome")
        if (outcome !is DriveAccountEraser.Outcome.Failed) {
            pendingErase.edit().putStringSet(KEY_PENDING_UIDS, pendingUids() - uid).remove(KEY_EMAIL_PREFIX + uid).commit()
            if (outcome == DriveAccountEraser.Outcome.Erased) {
                DriveDiskCache.removeAll(context.cacheDir)
                seqPrefs.edit().apply { seqPrefs.all.keys.filter { it.startsWith("nextSeq.$uid.") }.forEach(::remove) }.apply()
            }
        }
        return outcome
    }

    /**
     * A Drive delete left from an account delete, tried again quietly. Only stored OLD uids, never
     * the login signed in now, and only when the same Google account is connected. Background thread.
     */
    fun retryPendingCloudErase() {
        val current = container.authRepository.currentUser()?.firebaseUid
        for (uid in pendingUids()) {
            if (uid == current) continue
            val email = pendingErase.getString(KEY_EMAIL_PREFIX + uid, null)
            if (email != null && email != auth.connectedEmail) continue
            eraseCloudCopy(uid)
        }
    }

    /** Another device deleted this account (its marker is on Drive): sync stops and the app signs out. Local data stays. */
    private fun onAccountDeletedElsewhere(account: String) {
        Log.w(TAG, "Account deleted on another device: sync off, signing out")
        _status.update { it.copy(running = false, progress = null, lastError = "This Nituva account was deleted on another device. Sync is off.") }
        if (container.authRepository.currentUser()?.firebaseUid == account) container.authRepository.signOut()
        _accountDeletedElsewhere.value = true
    }

    private val _accountDeletedElsewhere = MutableStateFlow(false)
    /** True once a run found this account deleted on another device; the app shows the login. */
    val accountDeletedElsewhere: StateFlow<Boolean> = _accountDeletedElsewhere.asStateFlow()
    fun clearAccountDeletedElsewhere() { _accountDeletedElsewhere.value = false }

    /**
     * Stops syncing with Drive. Local data and the Drive copy stay. This phone forgets its read
     * position, so a later connect (maybe with another Google account) reads Drive from the start and
     * sends what it lacks (iOS `disconnect`).
     */
    fun disconnect() {
        auth.disconnect()
        val account = syncAccount()
        plusScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            runCatching { if (account != null) synchronized(this@SyncController) { personalStore(container.databases.forUser(account), account).forgetPlace() } }
                .onFailure { Log.e(TAG, "Disconnect: the read position was not cleared", it) }
        }
        DriveDiskCache.removeAll(context.cacheDir)
        _status.update { Status() }
        prefs.edit().remove(KEY_LAST_RESULT).apply()
    }

    companion object {
        private const val TAG = "NituvaSync"
        const val TEST_LOGIN_PREFIX = "sync-test"
        private const val KEY_LAST_RESULT = "last_result"
        private const val KEY_ENFORCE_PLUS = "debug_enforce_plus"
        /** Runs the user asked for: a paused phone reads the plus record at once for these. */
        private val USER_STARTED = setOf("connect", "sync-now", "confirm-deletes")
        private const val KEY_PENDING_UIDS = "pending_cloud_erase"
        private const val KEY_EMAIL_PREFIX = "pending_email."
    }
}

/** Downloaded change files, one file each, in the app's cache folder (Android may empty it). */
class DriveDiskCache(root: File, space: String) : DriveFileCache {
    private val folder: File

    init {
        val safe = space.map { if (it.isLetterOrDigit() || it == '-' || it == '_') it else '_' }.joinToString("")
        val parent = File(root, "sync-drive")
        folder = File(parent, safe)
        // Copies of another login's files are of no use here.
        parent.listFiles()?.filter { it.name != safe }?.forEach { it.deleteRecursively() }
    }

    private fun file(device: String, seq: Int, id: String) = File(folder, "$device~$seq~$id")

    override fun data(device: String, seq: Int, id: String): ByteArray? = file(device, seq, id).takeIf { it.exists() }?.readBytes()

    @Synchronized
    override fun store(data: ByteArray, device: String, seq: Int, id: String) {
        folder.mkdirs()
        val target = file(device, seq, id)
        val temp = File(folder, target.name + ".tmp")
        temp.writeBytes(data)
        temp.renameTo(target)
    }

    @Synchronized
    override fun dropApplied(applied: Map<String, Int>) {
        folder.listFiles()?.forEach { file ->
            val parts = file.name.split("~", limit = 3)
            val seq = parts.getOrNull(1)?.toIntOrNull() ?: return@forEach
            if (seq <= (applied[parts[0]] ?: 0)) file.delete()
        }
    }

    companion object {
        fun removeAll(root: File) = File(root, "sync-drive").deleteRecursively()
    }
}

/** The next number for this device's change files, per space and device (iOS: UserDefaults). */
class PrefsSeqStore(private val prefs: android.content.SharedPreferences, space: String, device: String) : DriveSeqStore {
    private val key = "nextSeq.$space.$device"
    override fun load(): Int? = prefs.getInt(key, 0).takeIf { it > 0 }
    override fun save(next: Int) { prefs.edit().putInt(key, next).commit() }
}
