//
//  SyncController.swift
//  Finova
//
//  Runs iCloud sync in Debug builds only (cloud sync plan step 5). Not in Release: the whole file
//  is inside `#if DEBUG`.
//
//  Safety (docs/cloud-sync-e2e-test-plan.md section 1):
//  - Off until the hidden switch is turned on (`enable` command).
//  - Runs only when the signed-in Nituva login is a test login (email starts with `sync-test`).
//    A real account never syncs from a Debug build.
//  - Debug builds use CloudKit Development (`Finova/FinovaDebug.entitlements`).
//
//  Test commands: a script writes one line into `Documents/sync-debug/command.txt`, for example
//  `edit?table=transactions&uuid=…&field=amount&value=5000`. The app reads it within a second,
//  runs it, and writes `result.json` (and `dump.json` / `cloud-dump.json`) next to it.
//

#if DEBUG
import BackgroundTasks
import CloudKit
import CryptoKit
import FirebaseAuth
import Foundation
import UIKit

final class SyncController {
    static let shared = SyncController()

    enum Status: String {
        case off, idle, working, paused, error, needsConfirmation, accountMismatch, iCloudOff, notTestLogin, signedOut
    }

    /// True only while the app shows a signed-in screen. A Firebase session survives on the device
    /// while the app shows its login screen (a new install, Face ID not passed, a logout in
    /// progress), and sync must not run there: no screen over the login, and nothing written while
    /// someone else may be signing in (real run, 2026-12-11: the sync screen showed on the login).
    private let sessionLock = NSLock()
    private var _sessionOpen = false
    var sessionOpen: Bool {
        get { sessionLock.withLock { _sessionOpen } }
        set {
            sessionLock.withLock {
                _sessionOpen = newValue
                if newValue { _screenShownWithoutSession = false }
            }
            // Kept for a resume task that launches the app in the background: no screen there, so
            // it may run only if the app last showed a signed-in screen (not the login).
            defaults.set(newValue, forKey: sessionWasOpenKey)
            if newValue { requestSync(reason: "signed in") }
        }
    }

    private let queue = DispatchQueue(label: "com.finova.sync", qos: .utility)
    private let defaults = UserDefaults.standard
    private let enabledKey = "debug.cloudSync.enabled"
    private let pausedKey = "debug.cloudSync.paused"
    private let testLoginPrefix = "sync-test"
    private let sessionWasOpenKey = "debug.cloudSync.sessionWasOpen"
    /// The app came to the front in this launch while no signed-in screen showed (splash waiting
    /// for Face ID, the login). A resume task must not run then. Guarded by `sessionLock`.
    private var _screenShownWithoutSession = false
    /// True only inside a resume task run (`handleResumeTask`), on the sync queue.
    private var inResumeTask = false
    /// Keeps runs going after the app closes (SyncBackgroundRunner).
    private let backgroundTasks: SystemSyncBackgroundTasks
    private let backgroundRunner: SyncBackgroundRunner
    /// What the last run left behind, for the background runner. Sync queue only.
    private var lastOutcome = SyncBackgroundOutcome()

    private(set) var status: Status = .off
    private(set) var lastError: String?
    private(set) var lastReport: SyncRunReport?
    private var cloud: (any SyncTransport)?
    private let placeKey = "debug.cloudSync.place"

    /// Where this test device syncs: "icloud" (default) or "drive". One place at a time.
    var place: String { defaults.string(forKey: placeKey) == "drive" ? "drive" : "icloud" }

    private func makeCloud(account: String) -> any SyncTransport {
        if place == "drive" {
            return DriveSyncCloud(api: DriveRESTClient(), space: account, device: DBHelper.shared.syncDeviceId)
        }
        return CloudKitSyncCloud(systemFields: SyncSystemFieldsCache(db: .shared))
    }

    /// The cloud for this run: rebuilt when the place changed.
    private func currentCloud(account: String) -> any SyncTransport {
        if let cloud, cloud.placeName == (place == "drive" ? "Google Drive" : "iCloud") { return cloud }
        let made = makeCloud(account: account)
        cloud = made
        return made
    }
    private var pendingRun: DispatchWorkItem?
    private var commandTimer: DispatchSourceTimer?
    private var pollTimer: DispatchSourceTimer?
    private var confirmDeletesOnce = false
    private var applyingUntil = Date.distantPast

    var isEnabled: Bool { defaults.bool(forKey: enabledKey) }
    var isPaused: Bool { defaults.bool(forKey: pausedKey) }

    private init() {
        let tasks = SystemSyncBackgroundTasks()
        backgroundTasks = tasks
        backgroundRunner = SyncBackgroundRunner(system: tasks)
        // A launch in the background (resume task) may still connect a scene and call `start()`,
        // so "a screen is up" is known only when the app really comes to the front.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionLock.withLock { if !self._sessionOpen { self._screenShownWithoutSession = true } }
        }
    }

    // MARK: - Start

    /// Called once at launch. Starts the command channel; syncs only when the switch is on.
    func start() {
        guard commandTimer == nil else { return }
        SyncLiveActivityObserver.shared.register()
        // Google Drive sync needs the Google account back after a launch (the access token).
        DriveRESTClient.restore()
        // Test runs: launched with `-syncTestStartOff`, the app starts with sync off, so a device
        // holding old test data sends nothing before the test resets it (wipe-local).
        if ProcessInfo.processInfo.arguments.contains("-syncTestStartOff") {
            defaults.set(false, forKey: enabledKey)
        }
        // Before any screen loads: a device whose first download has not ended holds the passes
        // from the first screen on, not only once the run starts 2 s later.
        markFirstDownloadIfPending()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.readCommandFile() }
        timer.resume()
        commandTimer = timer

        // No push yet (step 6): look for changes every 30 seconds while the app runs.
        let poll = DispatchSource.makeTimerSource(queue: queue)
        poll.schedule(deadline: .now() + 30, repeating: 30)
        poll.setEventHandler { [weak self] in self?.requestSync(reason: "poll", delay: 0) }
        poll.resume()
        pollTimer = poll

        for name: Notification.Name in [.transactionDataChanged, .budgetDataChanged, .creditCardDataChanged,
                     .walletDataChanged, .allocationDataChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self, Date() > self.applyingUntil else { return }
                self.requestSync(reason: "local edit", delay: 3)
            }
        }
        // Back in front: SceneDelegate.sceneDidBecomeActive asks for a run.
        // Screen locked or app left: send what is waiting before iOS pauses the app.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.syncBeforeSuspend()
        }
        // Silent pushes need a device token even when the user said no to alerts.
        DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        requestSync(reason: "launch", delay: 2)
    }

    /// A silent iCloud push: another device changed the data. Pull at once. iOS also wakes a
    /// suspended app for this and gives it about 30 s; `done` tells iOS the run ended.
    func handlePush(done: @escaping () -> Void) {
        queue.async { [weak self] in
            defer { DispatchQueue.main.async(execute: done) }
            guard let self, self.isEnabled else { return }
            self.pendingRun?.cancel()
            self.pendingRun = nil
            self.runNow(reason: "push")
        }
    }

    /// Runs at once (no 3 s wait) inside the extra time iOS gives an app that just went to the
    /// background, about 30 s. If that time runs out mid-run, iOS pauses the app; nothing is lost:
    /// unsent changes stay marked and the next run sends them.
    private func syncBeforeSuspend() {
        runInBackgroundTask(name: "Nituva sync") { [weak self] in
            guard let self, self.isEnabled else { return }
            self.pendingRun?.cancel()
            self.pendingRun = nil
            self.runNow(reason: "background")
        }
    }

    /// Runs `work` on the sync queue while iOS lets the app run in the background. The short time
    /// starts now, so the app stays awake until `work` reaches the queue. Each run inside `work`
    /// (`runNow`) is protected by SyncBackgroundRunner: user-started runs get iOS 26's continued
    /// task, the rest resume later through a BGProcessingTask if they do not end.
    func runInBackgroundTask(name: String, _ work: @escaping () -> Void) {
        let release = backgroundRunner.hold(name: name)
        queue.async {
            defer { release() }
            work()
        }
    }

    /// Registers the resume task. Call from `application(_:didFinishLaunchingWithOptions:)`:
    /// iOS requires it before the app finishes launching.
    func registerBackgroundTasks() {
        backgroundTasks.registerResume { [weak self] task in self?.handleResumeTask(task) }
    }

    /// iOS launched (or woke) the app to finish a run that did not end. The run itself goes to the sync queue.
    private func handleResumeTask(_ task: BGTask) {
        task.expirationHandler = { [weak self] in self?.backgroundRunner.requestStop() }
        // Google Drive needs the Google account back first (the access token).
        DispatchQueue.main.async {
            DriveRESTClient.restore { [weak self] in
                guard let self else { task.setTaskCompleted(success: false); return }
                self.queue.async {
                    self.inResumeTask = true
                    defer { self.inResumeTask = false }
                    self.pendingRun?.cancel()
                    self.pendingRun = nil
                    let outcome = self.runNow(reason: "resume task")
                    task.setTaskCompleted(success: !outcome.failed && !outcome.stoppedEarly)
                }
            }
        }
    }

    /// Runs the user asked for. Only these may keep running after the app closes on iOS 26.
    static let userStartedReasons: Set<String> = ["enable", "resume", "command", "confirm deletes"]

    func requestSync(reason: String, delay: TimeInterval = 1) {
        queue.async { [weak self] in
            guard let self, self.isEnabled else { return }
            self.pendingRun?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.runNow(reason: reason) }
            self.pendingRun = item
            self.queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    // MARK: - Run

    private func testAccount() -> String? {
        guard let user = Auth.auth().currentUser,
              user.email?.lowercased().hasPrefix(testLoginPrefix) == true,
              let uid = UIDUserDefaultsManager.shared.currentUserUID, uid == user.uid
        else { return nil }
        return uid
    }

    /// One run, kept alive in the background by SyncBackgroundRunner. Sync queue only.
    @discardableResult
    private func runNow(reason: String) -> SyncBackgroundOutcome {
        let title = "Nituva sync · " + (place == "drive" ? "Google Drive" : "iCloud")
        return backgroundRunner.protect(title: title, userStarted: Self.userStartedReasons.contains(reason)) {
            lastOutcome = SyncBackgroundOutcome()
            runOnce(reason: reason)
            return lastOutcome
        }
    }

    /// A resume task has no screen: it may run when the app last showed a signed-in screen.
    private var mayRunWithoutScreen: Bool {
        SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: inResumeTask,
            lastScreenWasSignedIn: defaults.bool(forKey: sessionWasOpenKey),
            screenShownWithoutSession: sessionLock.withLock { _screenShownWithoutSession })
    }

    private func runOnce(reason: String) {
        guard isEnabled else { status = .off; return }
        guard !isPaused else { status = .paused; return }
        guard sessionOpen || mayRunWithoutScreen else { status = .signedOut; return }
        guard let account = testAccount() else {
            status = .notTestLogin
            lastError = "Sync runs only with a test login (\(testLoginPrefix)…)"
            return
        }
        let db = DBHelper.shared
        let runner = backgroundRunner
        let allowedWithoutScreen = mayRunWithoutScreen
        defer {
            // Unsent changes or an unfinished first download: a later run has work to do.
            let store = DatabaseSyncStore(db: db, account: account)
            lastOutcome.workLeft = isEnabled && !isPaused && (!store.firstPullDone || store.dirtyFieldCount() > 0)
        }
        var cloud = currentCloud(account: account)
        // One wait budget per run; a wait for iCloud ends early when sync is turned off, paused,
        // or the app shows its login screen.
        cloud.beginRun()
        cloud.shouldKeepWaiting = { [weak self] in
            guard let self else { return false }
            return self.isEnabled && !self.isPaused && (self.sessionOpen || allowedWithoutScreen) && !runner.shouldStop
        }
        status = .working
        do {
            guard try cloud.isReachable() else {
                status = .iCloudOff
                lastError = cloud.placeName == "iCloud"
                    ? "iCloud is off on this device. Local data stays."
                    : "Google Drive is not connected on this device (test panel: connect-drive). Local data stays."
                return
            }
            // Settings this device had before sync get their row now, with no clock.
            SyncedSettings.backfill(uid: account, db: db)
            // Real-time: iCloud pushes this device when another device changes the data.
            // A failure only means changes wait for the 30 s check.
            do { try cloud.ensureRealtime() } catch { logWarning("[Sync] Push subscription failed: \(error)") }
            let store = DatabaseSyncStore(db: db, account: account)
            // Until the first full download ends, the repeat generator and the repairs wait
            // (LegacySyncState.isFirstDownloadRunning): they must not decide on half the ledger.
            let wasDownloading = !store.firstPullDone
            setFirstDownloadRunning(wasDownloading)
            defer {
                let stillDownloading = !store.firstPullDone
                setFirstDownloadRunning(stillDownloading)
                if wasDownloading, !stillDownloading {
                    // The whole ledger is here now. The dashboard reload runs the repeat and wallet
                    // top-ups (DashboardViewModel.loadMonthlyCards); the FX pass runs only at launch and
                    // on return to the front, so start it here.
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
                    Task { await ForeignCurrencyService.shared.refresh() }
                }
            }
            if cloud.spaceWasReset {
                logWarning("[Sync] The iCloud zone was deleted; sending every row again")
                try store.markAllForResend()
                cloud.clearFlags()
            }
            let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
            if let local = store.currentLocalClock() { clock.observe(local) }
            let session = SyncSession(store: store, cloud: cloud, clock: clock) { [weak self] changed in
                self?.afterApply(changed, db: db)
            }
            // The run and CloudKit's fetch callbacks report from different threads.
            var presenter = SyncProgressPresenter(place: cloud.placeName)
            var toast = SyncToastTracker()
            let presenterLock = NSLock()
            let showProgress: (SyncProgress) -> Void = { progress in
                let (display, toastState) = presenterLock.withLock {
                    let display = presenter.handle(progress)
                    return (display, toast.handle(progress, screenVisible: display != nil))
                }
                DispatchQueue.main.async {
                    SyncProgressWindow.shared.update(display)
                    if let toastState { SyncToastWindow.shared.show(toastState) }
                }
            }
            var failed = true
            let activity = SyncActivityRun(state: SyncActivityState(
                place: cloud.placeName, kind: wasDownloading ? .first : .catchUp,
                userStarted: Self.userStartedReasons.contains(reason)))
            defer {
                if let end = presenterLock.withLock({ toast.finish(failed: failed) }) {
                    DispatchQueue.main.async { SyncToastWindow.shared.show(end) }
                }
                activity.finish(failure: failed ? (lastError ?? "failed") : nil)
            }
            session.onProgress = { progress in
                activity.handle(progress)
                showProgress(progress)
            }
            cloud.onFetched = { received in
                // The cloud sending back this run's own upload is part of the upload: no download screen.
                if !session.receivingOwnUploads {
                    activity.handle(.downloading(received: received))
                    showProgress(.downloading(received: received))
                }
            }
            defer { cloud.onFetched = nil }
            var options = SyncRunOptions()
            options.confirmDeletes = confirmDeletesOnce
            options.shouldStop = { runner.shouldStop }
            confirmDeletesOnce = false
            let report = try session.run(options)
            lastReport = report
            lastOutcome.stoppedEarly = report.status == .interrupted
            failed = cloud.accountChanged || report.status == .accountMismatch
            if cloud.accountChanged {
                status = .iCloudOff
                lastError = "The iCloud account changed. Sync stopped. Local data stays."
                return
            }
            switch report.status {
            case .ok, .interrupted: status = .idle; lastError = nil
            case .needsConfirmation:
                status = .needsConfirmation
                lastError = "Another device deleted \(report.deletesAwaitingConfirmation) items. A backup was taken. Send `confirm-deletes` to apply."
            case .accountMismatch:
                status = .accountMismatch
                lastError = "This \(cloud.placeName) sync space belongs to another Nituva account. Nothing was read or sent."
            }
            if !store.skippedRows.isEmpty {
                lastError = "Skipped \(store.skippedRows.count) rows: " +
                    store.skippedRows.prefix(3).map { "\($0.key.table) \($0.key.id): \($0.reason)" }.joined(separator: "; ")
            }
            logInfo("[Sync] Run (\(reason)): \(report.status.rawValue), pulled \(report.pulledChanges), sent \(report.pushedChanges) (\(report.seconds.summary))")
        } catch {
            status = .error
            lastError = "\(error)"
            lastOutcome.failed = true
            logError("[Sync] Run (\(reason)) failed: \(error)")
        }
    }

    /// On when sync is on for a test login and this device's first full download has not ended.
    /// Off otherwise: a device that will not sync must not hold the passes forever.
    private func markFirstDownloadIfPending() {
        guard isEnabled, let account = testAccount() else { setFirstDownloadRunning(false); return }
        setFirstDownloadRunning(!DatabaseSyncStore(db: .shared, account: account).firstPullDone)
    }

    private func setFirstDownloadRunning(_ running: Bool) {
        defaults.set(running, forKey: LegacySyncState.firstDownloadRunningKey)
    }

    /// The same follow-up jobs as a local edit: caches, screens and reminders.
    private func afterApply(_ changed: Set<SyncRowKey>, db: DBHelper) {
        TransactionRepository.invalidateCache()
        let txUuids = changed.filter { $0.table == "transactions" }.map(\.id)
        let ids = txUuids.compactMap {
            db.queryRows("SELECT id FROM Transactions WHERE uuid = ? AND is_deleted = 0;", [$0]).first?["id"] as? Int
        }
        let tables = Set(changed.map(\.table))
        DispatchQueue.main.async { [weak self] in
            self?.applyingUntil = Date().addingTimeInterval(2)
            let repo = TransactionRepository(db: db)
            for id in ids { repo.reconcileNotifications(forLocalId: id) }
            if !txUuids.isEmpty { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
            if tables.contains("budgets") { NotificationCenter.default.post(name: .budgetDataChanged, object: nil) }
            if tables.contains("credit_cards") || tables.contains("credit_card_statements") {
                NotificationCenter.default.post(name: .creditCardDataChanged, object: nil)
                StatementNotificationManager.shared.rescheduleAllNotifications()
            }
            if tables.contains("wallets") || tables.contains("wallet_entries") || tables.contains("currency_budgets") {
                NotificationCenter.default.post(name: .walletDataChanged, object: nil)
            }
            if tables.contains("budget_allocations") || tables.contains("currency_budget_allocations") {
                NotificationCenter.default.post(name: .allocationDataChanged, object: nil)
            }
        }
    }

    // MARK: - Commands

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sync-debug", isDirectory: true)
    }

    private func readCommandFile() {
        let file = Self.folder.appendingPathComponent("command.txt")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: file)
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        let (ok, message) = run(command: line)
        write(["command": line, "ok": ok, "message": message, "at": Date().timeIntervalSince1970],
              to: "result.json")
    }

    /// The same commands as the file channel, for the on-screen panel of the Nituva Sync app
    /// (`SyncTestPanel`). Runs on the sync queue; `done` is called on the main queue.
    func perform(command line: String, done: @escaping (Bool, String) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let (ok, message) = self.run(command: line)
            DispatchQueue.main.async { done(ok, message) }
        }
    }

    /// One line for the panel: status, dirty fields, rows and the row fingerprint.
    func summary(done: @escaping (String) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            var text = "status \(self.status.rawValue), background \(self.backgroundRunner.lastPath)"
            if let account = self.testAccount() {
                let store = DatabaseSyncStore(db: .shared, account: account)
                let rows = self.dumpRows(store)
                text += ", dirty \(store.dirtyFieldCount()), rows \(rows.count), fp \(Self.fingerprint(rows))"
            }
            if let error = self.lastError { text += "\nerror: \(error)" }
            DispatchQueue.main.async { done(text) }
        }
    }

    /// Short hash of the rows (table, id, values, clocks, deleted). Two devices with the same
    /// fingerprint hold the same rows: the same check as `compare.py`, readable on screen.
    static func fingerprint(_ rows: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]) else { return "?" }
        return SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    private func dumpRows(_ store: DatabaseSyncStore) -> [[String: Any]] {
        store.allRows().sorted { ($0.key.table, $0.key.id) < ($1.key.table, $1.key.id) }.map { key, row in
            Self.json(table: key.table, id: key.id, row: row)
        }
    }

    private func run(command line: String) -> (Bool, String) {
        let parts = URLComponents(string: "x:" + line)
        let name = parts?.path ?? line
        var args: [String: String] = [:]
        for item in parts?.queryItems ?? [] { args[item.name] = item.value ?? "" }

        switch name {
        case "enable":
            defaults.set(true, forKey: enabledKey)
            markFirstDownloadIfPending()
            runNow(reason: "enable")
            return (true, status.rawValue)
        case "disable":
            defaults.set(false, forKey: enabledKey)
            setFirstDownloadRunning(false)
            status = .off
            return (true, "off")
        case "pause":
            defaults.set(true, forKey: pausedKey)
            status = .paused
            return (true, "paused")
        case "resume":
            defaults.set(false, forKey: pausedKey)
            runNow(reason: "resume")
            return (true, status.rawValue)
        case "sync-now":
            lastReport = nil
            runNow(reason: "command")
            let numbers = lastReport.map {
                ", \($0.status.rawValue), pulled \($0.pulledChanges), sent \($0.pushedChanges), own back \($0.ownUploadsReceived) (\($0.seconds.summary))"
            } ?? ", no run"
            return (status == .idle, (lastError ?? status.rawValue) + numbers)
        case "confirm-deletes":
            confirmDeletesOnce = true
            runNow(reason: "confirm deletes")
            return (status == .idle, lastError ?? status.rawValue)
        case "dump":
            return writeDump()
        case "cloud-dump":
            return writeCloudDump()
        case "wipe-cloud":
            // Debug builds use CloudKit Development (FinovaDebug.entitlements), so this never
            // reaches the users' data. It deletes only the new sync zone.
            guard testAccount() != nil else { return (false, "not a test login") }
            do {
                guard let account = testAccount() else { return (false, "not a test login") }
                let target = currentCloud(account: account)
                try target.deleteSpace()
                return (true, "\(target.placeName) space deleted")
            } catch { return (false, "\(error)") }
        case "edit", "delete":
            return edit(args, delete: name == "delete")
        case "backup":
            guard testAccount() != nil else { return (false, "not a test login") }
            let info = BackupService.shared.createBackup(tag: "debug")
            return (info != nil, info?.url.lastPathComponent ?? "backup failed")
        case "seed":
            return seed(rows: Int(args["rows"] ?? "") ?? 100)
        case "wipe-local":
            return wipeLocal()
        case "forget-sync":
            return forgetSync()
        case "place":
            // Switching place: like a user moving to another cloud. Sync must be off; the sync state
            // is forgotten so every row goes to the new place.
            guard let to = args["to"], to == "drive" || to == "icloud" else { return (false, "place?to=drive or place?to=icloud") }
            if to == place { return (true, "already \(to)") }
            let forgot = forgetSync()
            guard forgot.0 else { return forgot }
            defaults.set(to, forKey: placeKey)
            cloud = nil
            return (true, "place is \(to) now; sync state forgotten (data kept)")
        case "connect-drive":
            DispatchQueue.main.async {
                guard let top = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController else { return }
                var presenting = top
                while let next = presenting.presentedViewController { presenting = next }
                DriveRESTClient.connect(presenting: presenting) { result in
                    switch result {
                    case .success(let email): logInfo("[Sync] Google Drive connected: \(email)")
                    case .failure(let error): logWarning("[Sync] Google Drive not connected: \(error)")
                    }
                }
            }
            return (true, "Google sign-in opened on screen (now: \(DriveRESTClient.connectedEmail ?? "not connected"))")
        case "seed-demo":
            return seedDemo()
        case "report":
            return report()
        default:
            return (false, "unknown command \(name)")
        }
    }

    /// Changes one field like a user edit would: through SQL, so the triggers stamp a clock.
    private func edit(_ args: [String: String], delete: Bool) -> (Bool, String) {
        guard let account = testAccount() else { return (false, "not a test login") }
        guard let wire = args["table"], let table = SyncFieldClocks.tables.first(where: { $0.wire == wire }),
              let uuid = args["uuid"] else { return (false, "need table and uuid") }
        let column = delete ? "is_deleted" : (args["field"] ?? "")
        guard table.columns.contains(column) else { return (false, "\(column) does not travel") }
        let raw = delete ? "1" : (args["value"] ?? "")
        let value: Any? = raw == "null" ? nil : (Int(raw).map { $0 as Any } ?? raw)
        let db = DBHelper.shared
        guard db.runStatement("UPDATE \(table.local) SET \(column) = ? WHERE uuid = ? AND user_id = ?;",
                              [value, uuid, account]), db.lastChangeCount == 1 else {
            return (false, "no row \(wire) \(uuid)")
        }
        TransactionRepository.invalidateCache()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
        }
        return (true, "changed")
    }

    /// Adds made-up transactions (test data only), spread over the last 12 months.
    private func seed(rows: Int) -> (Bool, String) {
        guard testAccount() != nil else { return (false, "not a test login") }
        guard (1...5_000).contains(rows) else { return (false, "rows must be 1…5000") }
        let repo = TransactionRepository(db: .shared)
        let categories = ["market", "food", "transport", "utilities", "salary"]
        let now = Date()
        var added = 0
        do {
            try DBHelper.shared.inTransaction {
                for index in 0..<rows {
                    let date = Calendar.current.date(byAdding: .day, value: -(index % 365), to: now) ?? now
                    let category = categories[index % categories.count]
                    try repo.insertTransaction(TransactionModel(
                        title: "Seed \(index + 1)", category: category,
                        amount: 1_000 + (index * 37) % 50_000,
                        type: category == "salary" ? "income" : "expense",
                        dateTimestamp: Int(date.timeIntervalSince1970),
                        budgetMonthDate: date.monthAnchor))
                    added += 1
                }
            }
        } catch {
            return (false, "seed failed after \(added): \(error)")
        }
        TransactionRepository.invalidateCache()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
        return (true, "\(added) rows")
    }

    /// Debug only: keeps the test account's data and forgets everything about syncing it: clocks,
    /// cloud records, pull token. With the cloud wiped too, the next run is a device's very first
    /// upload. SyncExtraFields and SyncCloudRecords have no account column; only test logins sync,
    /// so on a test device they hold only test-account rows (wipeLocal clears them the same way).
    private func forgetSync() -> (Bool, String) {
        guard let account = testAccount() else { return (false, "not a test login") }
        guard !isEnabled else { return (false, "turn sync off first") }
        guard BackupService.shared.createBackup(tag: "pre-forget-sync") != nil else { return (false, "backup failed") }
        let db = DBHelper.shared
        do {
            try db.inTransaction {
                for table in SyncFieldClocks.tables {
                    db.runStatement("""
                        DELETE FROM SyncFieldState WHERE tbl = ? AND uuid IN (SELECT uuid FROM \(table.local) WHERE user_id = ?);
                        """, [table.wire, account])
                }
                db.runStatement("DELETE FROM SyncExtraFields;", [])
                db.runStatement("DELETE FROM SyncCloudRecords;", [])
                db.runStatement("DELETE FROM SyncState WHERE key LIKE ?;", ["sync_%:\(account)"])
            }
        } catch {
            return (false, "\(error)")
        }
        cloud = nil
        return (true, "sync state of the test account forgotten (data kept, backup taken)")
    }

    /// Debug only: removes this test account's synced rows and their sync state from THIS device,
    /// after a backup, without writing a delete clock (so nothing is sent as a delete).
    private func wipeLocal() -> (Bool, String) {
        guard let account = testAccount() else { return (false, "not a test login") }
        guard BackupService.shared.createBackup(tag: "pre-wipe-local") != nil else { return (false, "backup failed") }
        let db = DBHelper.shared
        do {
            try db.inTransaction {
                db.runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", [])
                defer { db.runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
                for table in SyncFieldClocks.tables {
                    db.runStatement("""
                        DELETE FROM SyncFieldState WHERE tbl = ? AND uuid IN (SELECT uuid FROM \(table.local) WHERE user_id = ?);
                        """, [table.wire, account])
                    db.runStatement("DELETE FROM \(table.local) WHERE user_id = ?;", [account])
                }
                db.runStatement("DELETE FROM SyncExtraFields;", [])
                db.runStatement("DELETE FROM SyncCloudRecords;", [])
                db.runStatement("DELETE FROM SyncState WHERE key LIKE ?;", ["sync_%:\(account)"])
            }
        } catch {
            return (false, "\(error)")
        }
        cloud = nil
        TransactionRepository.invalidateCache()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
        return (true, "local data of the test account removed (backup taken)")
    }

    /// Fills the test account with the full demo data set (every table: transactions, budgets,
    /// allocations, cards, statements, wallets). Replaces the account's local data: only while sync
    /// is off, so nothing is sent until the test turns sync on.
    private func seedDemo() -> (Bool, String) {
        guard let account = testAccount() else { return (false, "not a test login") }
        guard !isEnabled else { return (false, "turn sync off first (disable)") }
        // The demo seeder empties whole tables. Refuse when any row of another account is on
        // this device, so only test data can ever be replaced.
        let db = DBHelper.shared
        // The same list DemoSeedGenerator.clearAll() empties. A table with no account column can not
        // tell whose rows it holds, so any row there refuses too.
        for table in DemoSeedGenerator.clearedTables {
            let hasAccount = db.queryRows("SELECT 1 AS x FROM pragma_table_info(?) WHERE name = 'user_id';", [table])
                .isEmpty == false
            let sql = hasAccount
                ? "SELECT COUNT(*) AS n FROM \(table) WHERE user_id IS NOT ?;"
                : "SELECT COUNT(*) AS n FROM \(table);"
            let others = db.queryRows(sql, hasAccount ? [account] : []).first?["n"] as? Int ?? 0
            if others > 0 {
                return (false, "\(table) has \(others) rows \(hasAccount ? "of another account" : "with no account"): refused")
            }
        }
        // Backup first, and clear this account's sync state, so the device starts as a device
        // that never synced (the same clean-up as wipe-local).
        let (wiped, why) = wipeLocal()
        guard wiped else { return (false, "wipe-local failed: \(why)") }
        let done = DispatchSemaphore(value: 0)
        DemoSeedGenerator.seed(for: account) { done.signal() }
        guard done.wait(timeout: .now() + 300) == .success else { return (false, "seed timed out") }
        return report()
    }

    /// Per table: live rows and a fingerprint of their values only (no clocks). The same report
    /// before and after a sync proves the device lost or changed nothing; the same report on two
    /// devices proves they hold the same data.
    private func report() -> (Bool, String) {
        guard let account = testAccount() else { return (false, "not a test login") }
        let store = DatabaseSyncStore(db: .shared, account: account)
        var byTable: [String: [[String: Any]]] = [:]
        for row in dumpRows(store) where (row["deleted"] as? Bool) != true {
            byTable[row["t"] as? String ?? "?", default: []].append(["id": row["id"] ?? "", "v": row["v"] ?? [:]])
        }
        let all = byTable.keys.sorted().map { [$0: byTable[$0]!] as [String: Any] }
        // The value the app reads (UserDefaults). The synced row is in the `settings` line; the
        // two must agree, so a test sees it when the copy to UserDefaults failed.
        let offset = UIDUserDefaultsManager.shared.getCurrentUserBalanceOffset()
        // The balance the dashboard shows for today, and the start it counts from, so two devices
        // can be compared as text (real run, 2026-12-11: same data, different balance on screen).
        let start = UserDefaults.standard.object(forKey: BalanceHistoryStart.key(uid: account)) as? Int
        let ledger = TransactionLedgerService()
        let balance = ledger.balanceAsOf()
        // The same rows balanceAsOf counts, net per month, card bills apart from the rest.
        let counted = start.flatMap { $0 == BalanceHistoryStart.allHistory ? nil : $0 }
        let cutoff = Calendar.current.startOfDay(for: Date())
        var byMonth: [Int: (rows: Int, bills: Int, n: Int)] = [:]
        for tx in ledger.cashTransactionsForBalance() {
            let day = Date(timeIntervalSince1970: TimeInterval(tx.dateTimestamp))
            guard Calendar.current.startOfDay(for: day) <= cutoff,
                  BalanceHistoryStart.counts(transactionMonthAnchor: day.monthAnchor, from: counted) else { continue }
            let net = tx.type == .income ? tx.amount : -tx.amount
            var m = byMonth[day.monthAnchor] ?? (0, 0, 0)
            if tx.isCreditCardStatement == true { m.bills += net } else { m.rows += net }
            m.n += 1
            byMonth[day.monthAnchor] = m
        }
        let months = byMonth.keys.sorted().map { key -> String in
            let m = byMonth[key]!
            return "\(FxDay.string(from: Date(timeIntervalSince1970: TimeInterval(key))).prefix(7)) \(m.rows)/\(m.bills)/\(m.n)"
        }
        var lines = ["all \(byTable.values.map(\.count).reduce(0, +)) rows, values fp \(Self.fingerprint(all))",
                     "balanceOffset \(offset)",
                     "balanceHistoryStart \(start.map(String.init) ?? "none")",
                     "balanceToday \(balance)",
                     "balanceMonths rows/bills/count: " + months.joined(separator: ", ")]
        for table in byTable.keys.sorted() {
            lines.append("\(table) \(byTable[table]!.count) fp \(Self.fingerprint(byTable[table]!))")
        }
        let text = lines.joined(separator: "\n")
        write(["report": lines], to: "report.json")
        return (true, text)
    }

    private func writeDump() -> (Bool, String) {
        guard let account = testAccount() else { return (false, "not a test login") }
        let store = DatabaseSyncStore(db: .shared, account: account)
        let rows = dumpRows(store)
        var icloud = "unknown"
        if let status = try? CloudKitSyncCloud(systemFields: SyncSystemFieldsCache(db: .shared)).accountStatus() {
            icloud = status == .available ? "available" : "not available (\(status.rawValue))"
        }
        let dump: [String: Any] = [
            "device": DBHelper.shared.syncDeviceId,
            "status": status.rawValue,
            "lastError": lastError ?? NSNull(),
            "dirtyFields": store.dirtyFieldCount(),
            "firstPullDone": store.firstPullDone,
            "icloud": icloud,
            "place": place,
            "drive": DriveRESTClient.connectedEmail ?? "not connected",
            "liveRows": store.liveRowCount(),
            "skippedRows": store.skippedRows.map { "\($0.key.table) \($0.key.id): \($0.reason)" },
            "backups": BackupService.shared.list().map {
                ["tag": $0.tag, "date": $0.date.timeIntervalSince1970, "transactions": $0.transactionCount ?? -1]
            },
            "rows": rows,
        ]
        write(dump, to: "dump.json")
        return (true, "\(rows.count) rows, fp \(Self.fingerprint(rows))")
    }

    private func writeCloudDump() -> (Bool, String) {
        guard testAccount() != nil else { return (false, "not a test login") }
        do {
            if let account = testAccount(), let drive = currentCloud(account: account) as? DriveSyncCloud {
                let token = DatabaseSyncStore(db: .shared, account: account).pullToken ?? "none"
                return (true, "\(try drive.fileSummary())\nread up to: \(token)")
            }
            let records = try CloudKitSyncCloud(systemFields: SyncSystemFieldsCache(db: .shared)).allRecords()
            let rows = records.sorted { ($0.table, $0.id) < ($1.table, $1.id) }.map {
                Self.json(table: $0.table, id: $0.id, row: SyncRowState(values: $0.values, clocks: $0.clocks))
            }
            write(["rows": rows], to: "cloud-dump.json")
            return (true, "\(rows.count) records, fp \(Self.fingerprint(rows))")
        } catch {
            return (false, "\(error)")
        }
    }

    private static func json(table: String, id: String, row: SyncRowState) -> [String: Any] {
        func plain(_ value: SyncValue) -> Any {
            switch value {
            case .int(let i): return i
            case .text(let s): return s
            case .bool(let b): return b
            case .null: return NSNull()
            }
        }
        return [
            "t": table, "id": id,
            "v": row.values.mapValues(plain),
            "c": row.clocks.mapValues(\.description),
            "deleted": row.isDeleted,
        ]
    }

    private func write(_ object: [String: Any], to name: String) {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: Self.folder.appendingPathComponent(name), options: .atomic)
    }
}
#endif
