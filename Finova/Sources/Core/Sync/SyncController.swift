//
//  SyncController.swift
//  Finova
//
//  Runs cloud sync (iCloud and Google Drive) in every build since 2.0 (Arthur, 2026-12-11: TestFlight
//  builds must sync). Release builds sync the signed-in login once the user connects a cloud in
//  Settings → Sync. The command file and the one-real-login opt-in below are Debug only.
//
//  Both clouds at once (Arthur, 2026-12-11): a device syncs with every connected cloud (`places`),
//  one after the other on the sync queue. Each cloud has its own pull position and "sent" marks
//  (`DatabaseSyncStore(place:)`), its own health (`SyncCloudHealth`). One toast covers the whole pass (`SyncPassToast`). A cloud that
//  fails waits for its retry time; the other cloud goes on. All of it runs off the main thread.
//
//  Safety (docs/cloud-sync-e2e-test-plan.md section 1):
//  - Off until the user connects a cloud (Settings → Sync, or the `enable` command).
//  - Debug builds: runs only for a test login (email starts with `sync-test`) or the one real
//    login allowed on this device. Release builds: the signed-in login.
//  - Debug builds use CloudKit Development (`Finova/FinovaDebug.entitlements`); Release and
//    TestFlight use CloudKit Production (`Finova/Finova.entitlements`).
//
//  Test commands: a script writes one line into `Documents/sync-debug/command.txt`, for example
//  `edit?table=transactions&uuid=…&field=amount&value=5000`. The app reads it within a second,
//  runs it, and writes `result.json` (and `dump.json` / `cloud-dump.json`) next to it.
//

import BackgroundTasks
import CloudKit
import CryptoKit
import FirebaseAuth
import FirebaseCore
import Foundation
import UIKit

final class SyncController {
    static let shared = SyncController()

    enum Status: String {
        case off, idle, working, paused, error, needsConfirmation, accountMismatch, iCloudOff, notTestLogin, signedOut,
             needsJoinChoice, accountDeleted,
             /// No Nituva Plus: sync is paused (SyncPlusGate). Local data and the cloud copy stay.
             needsPlus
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
            // A group notice tapped before home showed (cold launch, Face ID): its pull starts now.
            if newValue, sessionLock.withLock({ () -> Bool in defer { _groupTapWaiting = false }; return _groupTapWaiting }) {
                syncGroupsFromAlertTap()
            }
        }
    }

    private let queue = DispatchQueue(label: "com.finova.sync", qos: .utility)
    private let defaults = UserDefaults.standard
    private let enabledKey = "debug.cloudSync.enabled"
    private let pausedKey = "debug.cloudSync.paused"
    private let testLoginPrefix = "sync-test"
    /// The one real login allowed to sync on this device (its uid), set only by the
    /// `allow-real-account` debug command (Arthur's first real-account test, 2026-12-11). Wipe, seed
    /// and edit commands stay test-login only.
    private let realAccountOptInKey = "debug.cloudSync.realAccountUid"
    /// Debug only (`plus-gate on`): test logins obey the Plus gate too, to try it.
    private let enforcePlusKey = "debug.cloudSync.enforcePlus"
    /// The gate's last answer, to start sync again when Plus comes back. Sync queue only.
    private var lastPlusAllowed: Bool?
    /// When a paused run last read the "plus until" records on Drive. Sync queue only.
    private var lastPlusRecordRead: Date?
    private let sessionWasOpenKey = "debug.cloudSync.sessionWasOpen"
    /// The app came to the front in this launch while no signed-in screen showed (splash waiting
    /// for Face ID, the login). A resume task must not run then. Guarded by `sessionLock`.
    private var _screenShownWithoutSession = false
    /// True only inside a resume task run (`handleResumeTask`), on the sync queue.
    private var inResumeTask = false
    /// True only inside a run that a push woke (`handlePush`, `handleRelayWake`), on the sync queue.
    /// A push may launch the app in the background, before any screen: then `sessionOpen` is false.
    private var inPushRun = false
    /// A group notice was tapped before a signed-in screen showed. Guarded by `sessionLock`.
    private var _groupTapWaiting = false
    /// Keeps runs going after the app closes (SyncBackgroundRunner).
    private let backgroundTasks: SystemSyncBackgroundTasks
    private let backgroundRunner: SyncBackgroundRunner
    /// What the last run left behind, for the background runner. Sync queue only.
    private var lastOutcome = SyncBackgroundOutcome()
    /// Waits for the internet after an offline run, then wakes the app to run (SyncNetworkWaiter).
    let networkWaiter = SyncNetworkWaiter()

    private(set) var status: Status = .off
    private(set) var lastError: String?
    private(set) var lastReport: SyncRunReport?
    /// The last 40 cloud runs, newest last, for the `runs` debug command: why each ran and what it
    /// moved. Sync queue only.
    /// Each line also goes to the system log (NSLog), so a Mac run can be read with `log show`
    /// (the app's own log is print only, and the Mac's app container is not readable from outside).
    private var runLog: [String] = [] {
        didSet { if let last = runLog.last, runLog.count >= oldValue.count, last != oldValue.last { NSLog("[SyncRun] %@", last) } }
    }
    /// Sync queue only.
    private var clouds: [SyncPlace: any SyncTransport] = [:]
    private let placesKey = "debug.cloudSync.places"

    /// The clouds this device syncs with, in run order (iCloud first). Devices from before
    /// both-at-once sync keep the one place they had.
    var places: [SyncPlace] {
        guard let raw = defaults.stringArray(forKey: placesKey) else { return [SyncPlace.legacy] }
        return SyncPlace.allCases.filter { raw.contains($0.rawValue) }
    }

    private func setPlaces(_ list: [SyncPlace]) {
        defaults.set(SyncPlace.allCases.filter(list.contains).map(\.rawValue), forKey: placesKey)
    }

    /// For the dump and the test panel: "icloud", "drive" or "icloud+drive".
    var place: String { places.isEmpty ? "none" : places.map(\.rawValue).joined(separator: "+") }

    private func makeCloud(_ place: SyncPlace, account: String) -> any SyncTransport {
        switch place {
        case .drive: return DriveSyncCloud(api: DriveRESTClient(), space: account, device: DBHelper.shared.syncDeviceId)
        case .icloud:
            #if DEMO
            return DemoNoICloudCloud()
            #else
            return CloudKitSyncCloud(systemFields: SyncSystemFieldsCache(db: .shared), account: account)
            #endif
        }
    }

    /// The real iCloud space, for the debug dumps. The Demo build has none.
    private func realICloud(account: String) throws -> CloudKitSyncCloud {
        #if DEMO
        throw DemoNoICloud.error
        #else
        return CloudKitSyncCloud(systemFields: SyncSystemFieldsCache(db: .shared), account: account)
        #endif
    }

    private func currentCloud(_ place: SyncPlace, account: String) -> any SyncTransport {
        if let cloud = clouds[place] { return cloud }
        let made = makeCloud(place, account: account)
        clouds[place] = made
        return made
    }

    // MARK: - Cloud health (Settings → Sync)

    /// Sync queue only. Read from other threads through `healthSnapshot`.
    private var health: [SyncPlace: SyncCloudHealth] = [:]
    private let healthLock = NSLock()
    private var healthCopy: [SyncPlace: SyncCloudHealth] = [:]
    /// Test hook (`fail` command): the next runs of a cloud fail with this, without calling it.
    private var simulatedFailure: [SyncPlace: SyncCloudProblem] = [:]
    /// A cloud waits this long at most on "slow down" when another cloud is also connected.
    static let twoCloudWaitBudget: TimeInterval = 20

    /// The health of every cloud, safe from any thread.
    var healthSnapshot: [SyncPlace: SyncCloudHealth] { healthLock.withLock { healthCopy } }

    private func lastSyncKey(_ place: SyncPlace) -> String { "debug.cloudSync.lastSync.\(place.rawValue)" }

    private func updateHealth(_ place: SyncPlace, _ change: (inout SyncCloudHealth) -> Void) {
        var entry = health[place] ?? SyncCloudHealth(
            lastSync: (defaults.object(forKey: lastSyncKey(place)) as? Double).map(Date.init(timeIntervalSince1970:)))
        change(&entry)
        health[place] = entry
        if let last = entry.lastSync { defaults.set(last.timeIntervalSince1970, forKey: lastSyncKey(place)) }
        publishHealth()
    }

    private func publishHealth() {
        var copy = health
        for place in SyncPlace.allCases where copy[place] == nil {
            copy[place] = SyncCloudHealth(
                lastSync: (defaults.object(forKey: lastSyncKey(place)) as? Double).map(Date.init(timeIntervalSince1970:)))
        }
        healthLock.withLock { healthCopy = copy }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .syncStatusChanged, object: nil) }
    }

    // MARK: - The user's own requests (Settings → Sync)

    private let requestsLock = NSLock()
    private var requests = UserSyncRequests()
    /// Called once when the personal clouds of the user's run ended, before the groups. Sync queue only.
    private var onCloudsEnded: (() -> Void)?

    /// What the user waits for. Safe from any thread, never waits on the sync.
    var userRequests: UserSyncRequests { requestsLock.withLock { requests } }

    @discardableResult
    private func changeRequests<T>(_ change: (inout UserSyncRequests) -> T) -> T {
        let result = requestsLock.withLock { change(&requests) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .syncStatusChanged, object: nil) }
        return result
    }

    /// Marks that family groups run, so a waiting screen can say so. Sync queue only.
    private func runningGroups<T>(_ work: () -> T) -> T {
        changeRequests { $0.groupsRun = true }
        defer { changeRequests { $0.groupsRun = false } }
        return work()
    }

    /// A run the user asked for. The tap shows at once, also while another run holds the queue.
    /// `cloudsEnded` is called once, when the personal clouds ended.
    private func userRun(reason: String, connecting place: SyncPlace?, prepare: @escaping () -> Void = {},
                         cloudsEnded: @escaping () -> Void = {}, done: @escaping () -> Void = {}) {
        let id = changeRequests { $0.add(connecting: place) }
        queue.async { [weak self] in
            guard let self else { return }
            prepare()
            self.changeRequests { $0.start(id) }
            self.pendingRun?.cancel()
            self.pendingRun = nil
            self.onCloudsEnded = { [weak self] in
                self?.onCloudsEnded = nil
                self?.changeRequests { $0.end(id) }
                cloudsEnded()
            }
            self.runNow(reason: reason)
            // A run that stopped before its clouds (paused, signed out).
            self.onCloudsEnded?()
            done()
        }
    }

    /// True when the last run left nothing to tell the user. A question has its own alert.
    private var lastRunWasFine: Bool {
        [.idle, .needsPlus, .needsJoinChoice, .needsConfirmation].contains(status)
    }

    private var pendingRun: DispatchWorkItem?
    private var commandTimer: DispatchSourceTimer?
    private var pollTimer: DispatchSourceTimer?
    private var confirmDeletesOnce = false
    /// The arguments of the command running now (sync queue only).
    private var currentArgs: [String: String] = [:]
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
            self.sessionLock.withLock {
                if !self._sessionOpen { self._screenShownWithoutSession = true }
                self._appIsActive = true
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionLock.withLock { self._appIsActive = false }
            self.startPendingEditRun()
        }
        queue.async { [weak self] in self?.publishHealth() }
    }

    // MARK: - Start

    /// Called once at launch. Starts the command channel; syncs only when the switch is on.
    func start() {
        guard commandTimer == nil else { return }
        SyncLiveActivityObserver.shared.register()
        // Google Drive sync needs the Google account back after a launch (the access token).
        // It also lets a cloud delete left from an account delete try again (needs the token).
        DriveRESTClient.restore { [weak self] in self?.retryPendingCloudErase() }
        // Test runs: launched with `-syncTestStartOff`, the app starts with sync off, so a device
        // holding old test data sends nothing before the test resets it (wipe-local).
        if ProcessInfo.processInfo.arguments.contains("-syncTestStartOff") {
            defaults.set(false, forKey: enabledKey)
        }
        // Before any screen loads: a device whose first download has not ended holds the passes
        // from the first screen on, not only once the run starts 2 s later.
        markFirstDownloadIfPending()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        #if DEBUG
        // Test command channel (Debug only): a script writes Documents/sync-debug/command.txt.
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.readCommandFile() }
        #endif
        timer.resume()
        commandTimer = timer

        // No push yet (step 6): look for changes every 30 seconds while the app runs.
        let poll = DispatchSource.makeTimerSource(queue: queue)
        poll.schedule(deadline: .now() + 30, repeating: 30)
        poll.setEventHandler { [weak self] in self?.requestSync(reason: "poll", delay: 0) }
        poll.resume()
        pollTimer = poll

        // Any local change (a stamped clock, from any screen or service) starts a run soon.
        DBHelper.onLocalEdit = { [weak self] helper in
            guard helper === DBHelper.shared else { return }
            self?.noteLocalEdit()
        }
        for name: Notification.Name in [.transactionDataChanged, .budgetDataChanged, .creditCardDataChanged,
                     .walletDataChanged, .allocationDataChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self, Date() > self.applyingUntil else { return }
                self.requestSync(reason: "local edit", delay: 1)
            }
        }
        // Back in front: SceneDelegate.sceneDidBecomeActive asks for a run.
        // Screen locked or app left: send what is waiting before iOS pauses the app.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.syncBeforeSuspend()
        }
        // Plus came back (purchase, restore, a valid "plus until"): sync starts again by itself.
        NotificationCenter.default.addObserver(forName: Entitlements.didChange, object: nil, queue: nil) {
            [weak self] _ in self?.plusMayHaveChanged()
        }
        // Silent pushes need a device token even when the user said no to alerts.
        DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        requestSync(reason: "launch", delay: 2)
    }

    /// An iCloud push: another device changed the data. Pull at once. iOS also wakes a suspended
    /// app for this and gives it about 30 s: `done` goes when the run ends, or after
    /// `PushCompletion.deadline` if the run is still going (it waits behind another run, or a
    /// cloud call is slow). Not answering in time made iOS end the app.
    func handlePush(userInfo: [AnyHashable: Any] = [:], done: @escaping () -> Void) {
        notePushEvent("iCloud push received")
        let completion = Self.startPushCompletion(done, what: "iCloud push")
        queue.async { [weak self] in
            defer { DispatchQueue.main.async { completion.finish() } }
            guard let self else { return }
            self.inPushRun = true
            defer { self.inPushRun = false }
            guard self.isEnabled || self.groupsRunAlone else { return }
            // A group this login joined changed (shared database): only the groups run.
            if GroupSyncController.isSharedDatabasePush(userInfo), self.sessionOpen || self.mayRunWithoutScreen,
               let account = self.syncAccount() {
                self.runGroupsForPush(account: account, refreshList: true, completion: completion)
                return
            }
            self.pendingRun?.cancel()
            self.pendingRun = nil
            self.runNow(reason: "push")
        }
    }

    /// A push from the wake-up relay (Google Drive can not push): a Drive group or this login's
    /// personal Drive space changed on another phone. Pull at once, like an iCloud push.
    func handleRelayWake(_ wake: GroupWake, done: @escaping () -> Void) {
        notePushEvent("relay wake received")
        let completion = Self.startPushCompletion(done, what: "relay wake")
        queue.async { [weak self] in
            defer { DispatchQueue.main.async { completion.finish() } }
            guard let self else { return }
            self.inPushRun = true
            defer { self.inPushRun = false }
            guard self.sessionOpen || self.mayRunWithoutScreen, let account = self.syncAccount() else { return }
            switch wake {
            case .group:
                guard self.isEnabled || self.groupsRunAlone else { return }
                self.runGroupsForPush(account: account, refreshList: false, completion: completion)
            case .account:
                guard self.isEnabled else { return }
                self.pendingRun?.cancel()
                self.pendingRun = nil
                self.runNow(reason: "relay")
            }
        }
    }

    /// A group notice was tapped: pull every group now, with the "Syncing…" pill until the pull
    /// ends ("Synced", or "Not synced" when a group failed). Before a signed-in screen (a cold
    /// launch, Face ID), it waits for one: `sessionOpen` starts it.
    func syncGroupsFromAlertTap() {
        guard sessionOpen else {
            sessionLock.withLock { _groupTapWaiting = true }
            return
        }
        DispatchQueue.main.async { SyncToastWindow.shared.show(.syncing) }
        queue.async { [weak self] in
            guard let self, let account = self.syncAccount() else {
                DispatchQueue.main.async { SyncToastWindow.shared.dismiss() }
                return
            }
            let started = Date()
            _ = self.runningGroups { GroupSyncController.shared.runAll(account: account, refreshList: true) }
            let state = Self.groupTapToast(statuses: GroupSyncController.shared.statuses, since: started)
            DispatchQueue.main.async { SyncToastWindow.shared.show(state) }
        }
    }

    /// The pill after a tap's pull: failed when a group ran in it and ended with an error.
    static func groupTapToast(statuses: [String: GroupSyncStatus], since start: Date) -> SyncToastState {
        let failed = statuses.values.contains { status in
            guard let run = status.lastRun, run >= start else { return false }
            return status.lastError != nil
        }
        return failed ? .failed : .synced
    }

    /// The push completion, with its deadline already set on the main queue.
    private static func startPushCompletion(_ done: @escaping () -> Void, what: String) -> PushCompletion {
        let completion = PushCompletion(done)
        DispatchQueue.main.asyncAfter(deadline: .now() + PushCompletion.deadline) {
            if completion.finish() {
                logWarning("[SyncRun] \(what): \(Int(PushCompletion.deadline)) s passed, iOS told the run ended; it stops at its next group")
            }
        }
        return completion
    }

    /// The groups of a push, with background time of their own (a short task, and its expiry
    /// stops the run), and a stop once the push deadline passed. Groups not reached go to the
    /// resume task.
    private func runGroupsForPush(account: String, refreshList: Bool, completion: PushCompletion) {
        let runner = backgroundRunner
        let outcome = runner.protect(title: "Nituva groups", userStarted: false) {
            let started = Date()
            _ = self.runningGroups {
                GroupSyncController.shared.runAll(account: account, refreshList: refreshList, shouldStop: {
                    runner.shouldStop || completion.isFinished || self.userRequests.connectWaits
                })
            }
            let stopped = runner.shouldStop || completion.isFinished
            let found = Self.groupFailures(statuses: GroupSyncController.shared.statuses, since: started)
            let unsent = GroupSyncController.shared.hasUnsentChanges(account: account)
            return SyncBackgroundOutcome(stoppedEarly: stopped, failed: found.failed, offline: found.offline,
                                         workLeft: stopped || unsent)
        }
        // Only groups ran: this run can start a network wait, never drop one (the personal ledger
        // may still wait for the network).
        if outcome.offline { networkWaiter.update(after: outcome) }
    }

    /// The relay's push address for this phone: once, and again when the token, the Drive groups
    /// or the personal Drive switch change (the relay keeps the last one it sent).
    private func registerWakeRelay(account: String, personalDrive: Bool) {
        let groups = GroupSyncController.shared.driveRelayGroups(account: account)
        guard personalDrive || !groups.isEmpty else { return }
        GroupSyncController.shared.relay.registerDevice(account: personalDrive, groups: groups)
    }

    /// Runs at once (no 3 s wait) inside the extra time iOS gives an app that just went to the
    /// background, about 30 s. If that time runs out mid-run, iOS pauses the app; nothing is lost:
    /// unsent changes stay marked and the next run sends them.
    private func syncBeforeSuspend() {
        runInBackgroundTask(name: "Nituva sync") { [weak self] in
            guard let self, self.isEnabled || self.groupsRunAlone else { return }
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

    /// The short background time for work that a screen started outside the sync queue.
    func holdBackgroundTime(name: String) -> () -> Void { backgroundRunner.hold(name: name) }

    /// Registers the resume task. Call from `application(_:didFinishLaunchingWithOptions:)`:
    /// iOS requires it before the app finishes launching.
    func registerBackgroundTasks() {
        backgroundTasks.registerResume { [weak self] task in self?.handleResumeTask(task) }
        // The background session must exist from launch: iOS delivers a finished wait to it.
        networkWaiter.onNetworkBack = { [weak self] in self?.handleNetworkBack() }
        let identifier = SyncNetworkWaitPolicy.sessionIdentifier(bundleID: Bundle.main.bundleIdentifier ?? "nituva")
        networkWaiter.attach(SystemNetworkWaitSession(identifier: identifier, waiter: networkWaiter))
    }

    /// `application(_:handleEventsForBackgroundURLSession:completionHandler:)`. iOS launched or woke
    /// the app because the network came back. The completion goes when the run ends.
    func handleBackgroundSessionEvents(identifier: String, completion: @escaping () -> Void) {
        let ours = SyncNetworkWaitPolicy.sessionIdentifier(bundleID: Bundle.main.bundleIdentifier ?? "nituva")
        guard identifier == ours else { completion(); return }
        networkWaiter.holdEventsCompletion(completion) { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// The internet is back after an offline run: run now, like a resume task (no screen needed
    /// when the app last showed a signed-in one). With the app in front, this only runs sooner
    /// than the next 30 s check.
    private func handleNetworkBack() {
        networkWaiter.wakeRunStarted()
        let release = backgroundRunner.hold(name: "Nituva sync · network back")
        runScreenless(reason: "network back") { [weak self] _ in
            release()
            self?.networkWaiter.wakeRunEnded()
        }
    }

    /// iOS launched (or woke) the app to finish a run that did not end. The run itself goes to the sync queue.
    private func handleResumeTask(_ task: BGTask) {
        task.expirationHandler = { [weak self] in self?.backgroundRunner.requestStop() }
        runScreenless(reason: "resume task") { outcome in
            task.setTaskCompleted(success: outcome.map { !$0.failed && !$0.stoppedEarly } ?? false)
        }
    }

    /// A run with no screen of its own (resume task, network back): the Google account first (the
    /// access token, refreshed by the run itself when it is old), then one run on the sync queue.
    /// `done` gets nil when the controller is gone.
    private func runScreenless(reason: String, done: @escaping (SyncBackgroundOutcome?) -> Void) {
        DispatchQueue.main.async {
            DriveRESTClient.restoreIfNeeded { [weak self] in
                guard let self else { done(nil); return }
                self.queue.async {
                    self.inResumeTask = true
                    defer { self.inResumeTask = false }
                    self.pendingRun?.cancel()
                    self.pendingRun = nil
                    done(self.runNow(reason: reason))
                }
            }
        }
    }

    /// Runs the user asked for. Only these may keep running after the app closes on iOS 26.
    static let userStartedReasons: Set<String> = ["enable", "resume", "command", "confirm deletes", "connect", "sync now"]

    /// Read and written on `queue` only. Opened by the dashboard, closed by the login screen.
    private var loginGate = SyncLoginGate() {
        didSet { let open = loginGate.isOpen; runEndLock.withLock { _isPastLogin = open } }
    }

    /// The dashboard is on screen: the user is in. The first time, this is the launch's run.
    func userPassedLogin() {
        queue.async { [weak self] in
            guard let self, self.loginGate.open() else { return }
            self.requestSync(reason: "past login", delay: 0)
        }
    }

    /// The login screen is on screen: no run starts on its own until the user is in again.
    func userIsAtLogin() {
        queue.async { [weak self] in self?.loginGate.close() }
    }

    /// The app is in front (sessionLock). An edit's run started while it is may ask iOS 26 to keep
    /// going after the app closes, like "Sync now" (Arthur chose this 2026-12-14).
    private var _appIsActive = false

    /// Set (sync queue) while the edit's run starts early because the app is leaving.
    private var leavingWithEdit = false
    /// The reason of the run waiting in `pendingRun` (sync queue only).
    private var pendingReason: String?

    private func mayContinueInBackground(reason: String) -> Bool {
        SyncBackgroundPolicy.mayContinue(reason: reason, userStartedReasons: Self.userStartedReasons,
                                         appActive: sessionLock.withLock { _appIsActive } || leavingWithEdit)
    }

    /// The app is leaving the front (home, app switcher, screen lock). An edit's run that is still
    /// waiting its 1 s starts now, while iOS still counts the app as in front, so it can ask for the
    /// continued task. Without this, the "background" run takes its place with the short time only.
    private func startPendingEditRun() {
        queue.async { [weak self] in
            guard let self, self.pendingReason == "local edit", let item = self.pendingRun else { return }
            item.cancel()
            self.pendingRun = nil
            self.pendingReason = nil
            self.leavingWithEdit = true
            defer { self.leavingWithEdit = false }
            self.runNow(reason: "local edit")
        }
    }

    /// One signal per burst: a bulk change (an import, a series) stamps hundreds of rows.
    private let localEditLock = NSLock()
    private var lastLocalEditSignal = Date.distantPast
    /// Thread key set while a run works: a run's own local writes never start another run.
    private static let runThreadKey = "nituva.sync.running"

    /// A local edit stamped a clock (DBHelper's hook, any thread). Starts a run about 1 s later.
    private func noteLocalEdit() {
        if Thread.current.threadDictionary[Self.runThreadKey] != nil { return }
        let now = Date()
        let send = localEditLock.withLock { () -> Bool in
            guard now.timeIntervalSince(lastLocalEditSignal) > 0.3 else { return false }
            lastLocalEditSignal = now
            return true
        }
        if send { requestSync(reason: "local edit", delay: 1) }
    }

    func requestSync(reason: String, delay: TimeInterval = 1) {
        queue.async { [weak self] in
            guard let self, self.isEnabled || self.groupsRunAlone else { return }
            guard self.loginGate.allows(reason: reason) else { return }
            // New data found by this run is told on screen (`SyncUpdatedPill`).
            if Self.opensTheApp(reason) { self.openNotTold = true }
            self.pendingRun?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.pendingReason = nil
                // The user's own run is next and does the same work: do not make them wait for two.
                if self?.userRequests.isWaiting == true { return }
                self?.runNow(reason: reason)
                self?.openNotTold = false
                self?.runEndLock.withLock { self?._lastRunEnd = Date() }
            }
            self.pendingRun = item
            self.pendingReason = reason
            self.queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private let runEndLock = NSLock()
    private var _lastRunEnd = Date.distantPast
    private var _isPastLogin = false

    /// Waits for the first run that ends after `opened`, at most `seconds`. The exchange rate pass at
    /// app open comes after it: a final value typed on another device must arrive before this device
    /// may lock the same row with the market rate. No wait when nothing syncs.
    func waitForRun(since opened: Date, atMost seconds: TimeInterval = 20) async {
        guard (isEnabled && !isPaused) || groupsRunAlone else { return }
        // No run starts at the login screen: count from the moment the user is in (10 minutes at most).
        while !runEndLock.withLock({ _isPastLogin }), Date().timeIntervalSince(opened) < 600 {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let start = Date()
        while Date().timeIntervalSince(start) < seconds,
              runEndLock.withLock({ _lastRunEnd }) < opened {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Runs asked because the user just opened the app.
    static func opensTheApp(_ reason: String) -> Bool { reason == "foreground" || reason == "past login" }

    /// Whether these pulled rows change something the person can see. A member row alone (a push
    /// address, a permission) is not new money data.
    static func showsAsUpdate(_ changed: Set<SyncRowKey>) -> Bool {
        changed.contains { $0.table != GroupWire.membersTable }
    }

    /// Set from an app open until that run told about new data, or ended. Sync queue only.
    private var openNotTold = false

    private func tellUpdated(_ changed: Set<SyncRowKey>) {
        guard openNotTold, Self.showsAsUpdate(changed) else { return }
        openNotTold = false
        DispatchQueue.main.async { NotificationCenter.default.post(name: .syncDataUpdated, object: nil) }
    }

    /// Push diagnostics for the `runs` log (2026-12-11: a change took a 30 s check to arrive, and
    /// no run was started by a push). Lines start with "push:".
    func notePushEvent(_ text: String) {
        queue.async { [weak self] in
            guard let self else { return }
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            self.runLog.append("\(stamp) push: \(text)")
            if self.runLog.count > 40 { self.runLog.removeFirst(self.runLog.count - 40) }
        }
    }

    // MARK: - Plus gate (sync is part of Nituva Plus, plan 5f)

    /// Ongoing sync may run for the signed-in login. Without it a cloud may still download once
    /// (restore), then pauses. Debug builds keep test logins syncing. Any thread.
    var plusAllowsSync: Bool {
        #if DEBUG
        let debugTestLogin = testAccount() != nil
        #else
        let debugTestLogin = false
        #endif
        return SyncPlusGate.allows(canSync: Entitlements.shared.canSync, isDebugTestLogin: debugTestLogin,
                                   enforceInDebug: defaults.bool(forKey: enforcePlusKey))
    }

    private func plusMayHaveChanged() {
        queue.async { [weak self] in
            guard let self else { return }
            let allowed = self.plusAllowsSync
            let before = self.lastPlusAllowed ?? allowed
            self.lastPlusAllowed = allowed
            if SyncPlusGate.resumes(before: before, after: allowed) {
                logInfo("[Sync] Plus is back: sync starts again")
                self.requestSync(reason: "plus", delay: 1)
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: .syncStatusChanged, object: nil) }
        }
    }

    /// Reads (and, when this device's own Plus changed, writes) the Drive "plus until" records, and
    /// gives the result to Entitlements. A failure only logs: the record never stops a run.
    private func refreshPlusRecord(_ cloud: any SyncTransport) {
        guard let drive = cloud as? DriveSyncCloud else { return }
        do {
            let best = try drive.refreshPlusRecord(wanted: Entitlements.shared.syncSpacePlusUntilToWrite)
            Entitlements.shared.applySyncSpacePlusUntil(best)
        } catch {
            logWarning("[Sync] Drive plus record: \(error)")
        }
    }

    // MARK: - Run

    /// The account sync runs for: a test login, or the one real login opted in on this device.
    private func syncAccount() -> String? {
        #if DEBUG
        if let test = testAccount() { return test }
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser,
              let allowed = defaults.string(forKey: realAccountOptInKey), allowed == user.uid,
              let uid = UIDUserDefaultsManager.shared.currentUserUID, uid == user.uid
        else { return nil }
        return uid
        #else
        // Release and TestFlight: the signed-in login syncs (after the user connects a cloud).
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser,
              let uid = UIDUserDefaultsManager.shared.currentUserUID, uid == user.uid
        else { return nil }
        return uid
        #endif
    }

    private func testAccount() -> String? {
        // Test runs and checkouts without GoogleService-Info.plist never configure Firebase
        // (AppDelegate). Auth.auth() would then crash the app, so no Firebase means no login.
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser,
              user.email?.lowercased().hasPrefix(testLoginPrefix) == true,
              let uid = UIDUserDefaultsManager.shared.currentUserUID, uid == user.uid
        else { return nil }
        return uid
    }

    /// One run, kept alive in the background by SyncBackgroundRunner. Sync queue only.
    @discardableResult
    private func runNow(reason: String) -> SyncBackgroundOutcome {
        let title = "Nituva sync · " + places.map(\.displayName).joined(separator: " + ")
        let outcome = backgroundRunner.protect(title: title, userStarted: mayContinueInBackground(reason: reason)) {
            Thread.current.threadDictionary[Self.runThreadKey] = true
            defer { Thread.current.threadDictionary[Self.runThreadKey] = nil }
            lastOutcome = SyncBackgroundOutcome()
            runOnce(reason: reason)
            return lastOutcome
        }
        // Offline with changes left: wait for the network. Nothing left: stop waiting.
        networkWaiter.update(after: outcome)
        return outcome
    }

    /// Runs every group and notes on `lastOutcome` any group that failed (offline or not), so the
    /// resume task and the network wait cover group edits too (before 2026-12-18 a group that
    /// failed offline left `failed` false: no resume task, nothing until the app opened).
    @discardableResult
    private func runAllGroups(account: String, refreshList: Bool = false,
                              shouldStop: @escaping () -> Bool) -> [String: SyncRunReport] {
        let started = Date()
        // A waiting Connect goes before the groups not started yet; its own run takes them after it.
        let reports = runningGroups {
            GroupSyncController.shared.runAll(account: account, refreshList: refreshList,
                                              shouldStop: { shouldStop() || self.userRequests.connectWaits })
        }
        let found = Self.groupFailures(statuses: GroupSyncController.shared.statuses, since: started)
        if found.failed { lastOutcome.failed = true }
        if found.offline { lastOutcome.offline = true }
        return reports
    }

    /// Groups that ran since `start` and failed; `offline` when one failed for lack of internet.
    static func groupFailures(statuses: [String: GroupSyncStatus], since start: Date) -> (failed: Bool, offline: Bool) {
        let failed = statuses.values.filter { status in
            guard let run = status.lastRun, run >= start else { return false }
            return status.lastError != nil
        }
        return (!failed.isEmpty, failed.contains { $0.lastProblem == .offline })
    }

    /// A resume task or a push run has no screen: it may run when the app last showed a signed-in
    /// screen. `syncAccount()` also checks that the saved uid is the Firebase login.
    private var mayRunWithoutScreen: Bool {
        SyncBackgroundPolicy.resumeMayRun(
            inResumeTask: SyncBackgroundPolicy.isScreenlessRun(inResumeTask: inResumeTask, inPushRun: inPushRun),
            lastScreenWasSignedIn: defaults.bool(forKey: sessionWasOpenKey),
            screenShownWithoutSession: sessionLock.withLock { _screenShownWithoutSession })
    }

    /// Groups have work of their own when the personal sync is off or has no cloud.
    private var groupsRunAlone: Bool {
        #if DEBUG
        // A test launch with sync off sends nothing at all before it resets the device.
        if ProcessInfo.processInfo.arguments.contains("-syncTestStartOff") { return false }
        #endif
        guard let account = syncAccount() else { return false }
        return GroupSyncController.runsWithoutPersonalSync(
            holdsGroup: GroupSyncController.shared.holdsGroup(account: account), syncPaused: isPaused)
    }

    /// The user just opened the app on a family group: that group comes first, not after the
    /// personal ledger or the other groups.
    private func runShownGroupFirst(reason: String, account: String) {
        guard Self.opensTheApp(reason), let groupId = ActiveSpace.shared.groupId else { return }
        tellUpdated(runningGroups { GroupSyncController.shared.runShownGroup(groupId: groupId, account: account) })
    }

    private func runGroupsAlone(reason: String) {
        guard groupsRunAlone, sessionOpen || mayRunWithoutScreen, let account = syncAccount() else { return }
        let runner = backgroundRunner
        runShownGroupFirst(reason: reason, account: account)
        let reports = runAllGroups(account: account, shouldStop: { runner.shouldStop })
        reports.values.forEach { tellUpdated($0.changed) }
        lastOutcome.workLeft = GroupSyncController.shared.hasUnsentChanges(account: account)
    }

    private func runOnce(reason: String) {
        guard isEnabled else { status = .off; runGroupsAlone(reason: reason); return }
        guard !isPaused else { status = .paused; return }
        guard sessionOpen || mayRunWithoutScreen else { status = .signedOut; return }
        guard let account = syncAccount() else {
            status = .notTestLogin
            lastError = "Sync runs only with a test login (\(testLoginPrefix)…)"
            return
        }
        let targets = places
        guard !targets.isEmpty else {
            status = .off
            lastError = "No cloud is connected (Settings → Sync)."
            runGroupsAlone(reason: reason)
            return
        }
        runShownGroupFirst(reason: reason, account: account)
        let db = DBHelper.shared
        // Sync is part of Nituva Plus. Without it, a cloud downloads once (restore) and then pauses:
        // only the small Drive plus-record read, nothing deleted here or there, unsent changes wait.
        let plusAllowed = plusAllowsSync
        lastPlusAllowed = plusAllowed
        func plusMode(_ place: SyncPlace) -> SyncPlusGate.Mode {
            SyncPlusGate.mode(canSync: plusAllowed,
                              firstPullDone: DatabaseSyncStore(db: db, account: account, place: place).firstPullDone)
        }
        let modes = Dictionary(uniqueKeysWithValues: targets.map { ($0, plusMode($0)) })
        let userStarted = Self.userStartedReasons.contains(reason)
        if modes.values.allSatisfy({ $0 == .paused }) {
            status = .needsPlus
            lastError = nil
            // The only cloud call while paused: another device (an Android phone with Plus) may have
            // written a "plus until" record. Found valid, Entitlements changes and sync starts again.
            if SyncPlusRecord.pausedReadDue(lastRead: lastPlusRecordRead, now: Date(), userStarted: userStarted) {
                lastPlusRecordRead = Date()
                // Still notice an account deleted on another device: sync stops and the app signs out.
                for place in targets {
                    if (try? DeletedAccountGuard.accountWasDeleted(eraser: spaceEraser(place, account: account))) == true {
                        accountWasDeletedElsewhere(account: account)
                        status = .accountDeleted
                        return
                    }
                }
                if targets.contains(.drive) { refreshPlusRecord(currentCloud(.drive, account: account)) }
            }
            // The gate is for this login's own ledger, not for its groups.
            runGroupsAlone(reason: reason)
            return
        }
        let runner = backgroundRunner
        var skippedByStop = false
        defer {
            // Unsent changes, an unfinished first download, or a cloud this run did not reach
            // because iOS asked it to stop: a later run (resume task) has work to do. A cloud that
            // only waits for its retry time does not count: it has nothing to send, and a resume
            // task would skip it again; the next app run or poll reaches it. A paused cloud (no
            // Plus) does not count either: its changes wait for Plus, not for a run.
            lastOutcome.workLeft = isEnabled && !isPaused && (skippedByStop
                || GroupSyncController.shared.hasUnsentChanges(account: account) || places.contains { place in
                let store = DatabaseSyncStore(db: db, account: account, place: place)
                return SyncPlusGate.workLeft(mode: plusMode(place), firstPullDone: store.firstPullDone,
                                             unsentFields: store.dirtyFieldCount())
            })
        }
        status = .working
        // Settings this device had before sync get their row now, with no clock.
        SyncedSettings.backfill(uid: account, db: db,
                                includeCurrency: DatabaseSyncStore(db: db, account: account).anyPlacePulled)
        // Until the first full download from ANY cloud ends, the repeat generator and the repairs
        // wait (LegacySyncState.isFirstDownloadRunning): they must not decide on half the ledger.
        let device = DatabaseSyncStore(db: db, account: account)
        let wasDownloading = !device.anyPlacePulled
        setFirstDownloadRunning(wasDownloading)
        defer {
            let stillDownloading = !device.anyPlacePulled
            setFirstDownloadRunning(stillDownloading)
            if wasDownloading, !stillDownloading {
                // The whole ledger is here now. The dashboard reload runs the repeat and wallet
                // top-ups (DashboardViewModel.loadMonthlyCards); the FX pass runs only at launch and
                // on return to the front, so start it here.
                DispatchQueue.main.async { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
                Task { await ForeignCurrencyService.shared.refresh() }
            }
        }

        let confirmDeletes = confirmDeletesOnce
        confirmDeletesOnce = false
        var results: [(place: SyncPlace, status: Status, error: String?)] = []
        var lastReports: [SyncRunReport] = []
        // A cloud that failed waits for its own retry time; "Sync now" does not wait.
        let now = Date()
        let runList = targets.filter { place in
            if modes[place] == .paused { return false }
            guard !userStarted, let entry = health[place], entry.isWaiting(now: now) else { return true }
            logInfo("[Sync] \(place.displayName) waits until \(entry.retryAt.map { "\($0)" } ?? "?") (\(entry.problem?.code ?? "?"))")
            return false
        }
        // Settings → Sync and the Live Activity show every cloud of the pass, the waiting one too.
        SyncActivityHub.shared.plan(runList.map(\.displayName))
        defer { SyncActivityHub.shared.finishPlan() }
        // "Syncing…" stays up until the last cloud ends, then "Synced" shows once.
        let passToast = SyncPassToast()
        defer {
            switch passToast.finish(stoppedEarly: skippedByStop) {
            case .none: break
            case .show(let shown): DispatchQueue.main.async { SyncToastWindow.shared.show(shown) }
            case .hide: DispatchQueue.main.async { SyncToastWindow.shared.dismiss() }
            }
        }
        for place in runList {
            // iOS asked the background run to stop: the next cloud waits for the resume task.
            if runner.shouldStop { lastOutcome.stoppedEarly = true; skippedByStop = true; break }
            let result = runPlace(place, account: account, reason: reason, userStarted: userStarted,
                                  multi: targets.count > 1, confirmDeletes: confirmDeletes, toast: passToast,
                                  pullOnly: modes[place] == .restoreOnly)
            results.append((place, result.status, result.error))
            if let report = result.report {
                lastReports.append(report)
                tellUpdated(report.changed)
            }
            // Google Drive can not push: the relay wakes this login's other phones.
            if place == .drive, (result.report?.pushedChanges ?? 0) > 0 { GroupSyncController.shared.relay.accountChanged() }
            if result.status == .accountDeleted { break }
        }
        lastReport = lastReports.last
        if let combined = Self.combine(lastReports) { lastReport = combined }
        let failed = results.filter { $0.status != .idle }
        if failed.isEmpty {
            status = plusAllowed ? .idle : .needsPlus
            lastError = nil
        } else {
            status = failed[0].status
            lastError = failed.map { "\($0.place.displayName): \($0.error ?? $0.status.rawValue)" }.joined(separator: "\n")
        }
        // The user waited for their clouds, not for the groups below (a first download takes minutes).
        onCloudsEnded?()
        // Family groups: each group zone syncs as its own space, after the personal pass.
        if !skippedByStop {
            let reports = runAllGroups(account: account, shouldStop: { runner.shouldStop })
            reports.values.forEach { tellUpdated($0.changed) }
        }
        registerWakeRelay(account: account, personalDrive: runList.contains(.drive))
    }

    /// One report for a run over several clouds, for the `sync-now` line.
    private static func combine(_ reports: [SyncRunReport]) -> SyncRunReport? {
        guard reports.count > 1, var total = reports.first else { return nil }
        for report in reports.dropFirst() {
            if report.status != .ok { total.status = report.status }
            total.pulledChanges += report.pulledChanges
            total.pulledPages += report.pulledPages
            total.pushedChanges += report.pushedChanges
            total.ownUploadsReceived += report.ownUploadsReceived
            total.changed.formUnion(report.changed)
            total.seconds.download += report.seconds.download
            total.seconds.merge += report.seconds.merge
            total.seconds.save += report.seconds.save
            total.seconds.send += report.seconds.send
        }
        return total
    }

    /// One cloud's run. Never throws: a failure is recorded on that cloud only.
    private func runPlace(_ place: SyncPlace, account: String, reason: String, userStarted: Bool, multi: Bool,
                          confirmDeletes: Bool, toast: SyncPassToast,
                          pullOnly: Bool = false) -> (status: Status, error: String?, report: SyncRunReport?) {
        let db = DBHelper.shared
        let cloud = currentCloud(place, account: account)
        let runner = backgroundRunner
        let allowedWithoutScreen = mayRunWithoutScreen
        // One wait budget per run; a wait ends early when sync is turned off, paused, or the app
        // shows its login screen. With two clouds the wait is short: the other cloud goes on.
        cloud.beginRun()
        cloud.waitBudget = multi ? Self.twoCloudWaitBudget : CloudKitSyncCloud.defaultThrottleBudget
        cloud.shouldKeepWaiting = { [weak self] in
            guard let self else { return false }
            return self.isEnabled && !self.isPaused && (self.sessionOpen || allowedWithoutScreen) && !runner.shouldStop
        }
        updateHealth(place) { $0.running = true }
        let store = DatabaseSyncStore(db: db, account: account, place: place)
        var failed = true
        var failure: String?
        var problemToast: String?
        let runKind = SyncActivityState.Kind.forRun(placePulled: store.firstPullDone, anyPlacePulled: store.anyPlacePulled)
        let activity = SyncActivityRun(state: SyncActivityState(
            place: cloud.placeName,
            kind: runKind,
            userStarted: userStarted))
        // The run and CloudKit's fetch callbacks report from different threads.
        var presenter = SyncProgressPresenter(place: cloud.placeName, check: runKind == .check)
        let presenterLock = NSLock()
        defer {
            updateHealth(place) { $0.running = false }
            if let shown = toast.cloudEnded(failed: failed, problem: problemToast) {
                DispatchQueue.main.async { SyncToastWindow.shared.show(shown) }
            }
            activity.finish(failure: failed ? (failure ?? "failed") : nil)
        }
        do {
            if let simulated = simulatedFailure[place] {
                throw SimulatedCloudFailure(problem: simulated)
            }
            guard try cloud.isReachable() else {
                failure = place == .icloud
                    ? "iCloud is off on this device. Local data stays."
                    : "Google Drive is not connected on this device (Settings → Sync). Local data stays."
                if updateFailure(place, .signedOut, userStarted: userStarted) {
                    problemToast = SyncCloudProblem.signedOut.message(place: place)
                }
                runLog.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(reason) \(place.rawValue): FAILED (not reachable)")
                return (.iCloudOff, failure, nil)
            }
            // The account was deleted on another device: nothing is pulled or sent (a device
            // before its first full download, or with pending rows, would rebuild the copy).
            if try DeletedAccountGuard.accountWasDeleted(eraser: spaceEraser(place, account: account)) {
                failure = "This Nituva account was deleted on another device. Sync is off."
                accountWasDeletedElsewhere(account: account)
                return (.accountDeleted, failure, nil)
            }
            // Real-time: iCloud pushes this device when another device changes the data.
            // A failure only means changes wait for the 30 s check.
            do {
                try cloud.ensureRealtime()
            } catch {
                logWarning("[Sync] Push subscription failed: \(error)")
                notePushEvent("\(place.rawValue) push subscription FAILED: \(String(describing: error).prefix(200))")
            }
            // "Start the cloud fresh" on some device (2026-12-12). Read before the "space deleted"
            // check: a device that takes the new copy must not send its own rows into it.
            var remote = try cloud.readGeneration()
            // The zone was just deleted and no marker yet: a reset may be between its delete and
            // its marker. Look once more before sending every row back into it.
            if remote == nil, cloud.spaceWasReset {
                Thread.sleep(forTimeInterval: Self.freshMarkerGrace)
                remote = try cloud.readGeneration()
            }
            func nowText() -> String { DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium) }
            switch try FreshStart.gate(remote: remote, store: store, deviceId: db.syncDeviceId,
                                       storeFor: { DatabaseSyncStore(db: db, account: account, place: $0) }) {
            case .proceed:
                break
            case .wait:
                runLog.append("\(nowText()) \(reason) \(place.rawValue): waits (another device is starting the cloud fresh)")
                failed = false
                return (.idle, "Another device is starting \(cloud.placeName) fresh. Sync waits until it ends. If it never ends, tap \"Start the cloud fresh\" on the device whose data is right.", nil)
            case .leftOut:
                // A reset on some device left this cloud out: its old copy must not come back.
                runLog.append("\(nowText()) \(reason) \(place.rawValue): disconnected (not part of the fresh start)")
                failed = false
                disconnect(place)
                return (.idle, "\(cloud.placeName) still holds the old copy: it was not started fresh with your other cloud. It was disconnected so the old data does not come back. To use it again, tap \"Start the cloud fresh\" with it connected.", nil)
            case .adopted(let dropped):
                logWarning("[Sync] \(cloud.placeName) was started fresh by device \(remote?.device ?? "?"): took its copy")
                if place == .drive { DriveDiskCache.removeAll() }
                cloud.clearFlags()
                afterApply(dropped, db: db)
            }
            // After the fresh-start check, so nothing is written into a space being reset.
            // "Plus until" (Drive): read on every run, the free first download included, so a new
            // phone can sync on another device's Plus; written when this device's own Plus changed.
            refreshPlusRecord(cloud)
            if cloud.spaceWasReset {
                logWarning("[Sync] The \(cloud.placeName) space was deleted; sending every row to it again")
                try store.markAllForResend()
                cloud.clearFlags()
            }
            // Each login has its own iCloud zone (2026-12-11). A login that synced into another zone
            // before (the shared "FinovaSync") sends every row to its own zone once and reads it
            // from the start. Nothing is deleted anywhere.
            if let icloud = cloud as? CloudKitSyncCloud {
                let zoneKey = "debug.cloudSync.icloudZone.\(account)"
                if defaults.string(forKey: zoneKey) != icloud.zoneName {
                    if store.firstPullDone || store.pullToken != nil {
                        logWarning("[Sync] iCloud space is now per login (\(icloud.zoneName)); sending every row to it")
                        try store.markAllForResend()
                    }
                    defaults.set(icloud.zoneName, forKey: zoneKey)
                }
            }
            let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
            if let local = store.currentLocalClock() { clock.observe(local) }
            let session = SyncSession(store: store, cloud: cloud, clock: clock) { [weak self] changed in
                self?.afterApply(changed, db: db)
            }
            let showProgress: (SyncProgress) -> Void = { progress in
                let display = presenterLock.withLock { presenter.handle(progress) }
                let toastState = toast.handle(progress, screenVisible: display != nil)
                DispatchQueue.main.async {
                    SyncProgressWindow.shared.update(display)
                    if let toastState { SyncToastWindow.shared.show(toastState) }
                }
            }
            // The count shown is the run's total, never one page's count (it fell back every page).
            var downloadCount = SyncDownloadCounter()
            let downloadLock = NSLock()
            session.onProgress = { progress in
                if case .downloading(let total) = progress {
                    guard let shown = downloadLock.withLock({ downloadCount.pageDone(total: total) }) else { return }
                    activity.handle(.downloading(received: shown))
                    showProgress(.downloading(received: shown))
                    return
                }
                activity.handle(progress)
                showProgress(progress)
            }
            cloud.onFetched = { inPage in
                // The cloud sending back this run's own upload is part of the upload: no download screen.
                guard !session.receivingOwnUploads,
                      let shown = downloadLock.withLock({ downloadCount.fetched(inPage: inPage) }) else { return }
                activity.handle(.downloading(received: shown))
                showProgress(.downloading(received: shown))
            }
            defer { cloud.onFetched = nil }
            var options = SyncRunOptions()
            options.confirmDeletes = confirmDeletes
            options.shouldStop = { runner.shouldStop }
            options.pullOnly = pullOnly
            let report = try session.run(options)
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            runLog.append("\(stamp) \(reason) \(place.rawValue): pulled \(report.pulledChanges), sent \(report.pushedChanges), own back \(report.ownUploadsReceived), rows changed here \(Dictionary(grouping: report.changed, by: \.table).mapValues(\.count).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
            if runLog.count > 40 { runLog.removeFirst(runLog.count - 40) }
            if report.status == .interrupted { lastOutcome.stoppedEarly = true }
            failed = cloud.accountChanged || report.status == .accountMismatch
            if store.longestWriteHold > 0.2 {
                logWarning("[Sync] \(cloud.placeName): a write held the database \(Int(store.longestWriteHold * 1000)) ms")
            }
            logInfo("[Sync] \(cloud.placeName) run (\(reason)): \(report.status.rawValue), pulled \(report.pulledChanges), sent \(report.pushedChanges) (\(report.seconds.summary))")
            if cloud.accountChanged {
                failure = "The iCloud account changed. Sync stopped. Local data stays."
                runLog.append("\(stamp) \(reason) \(place.rawValue): FAILED (account changed)")
                if updateFailure(place, .signedOut, userStarted: userStarted) {
                    problemToast = SyncCloudProblem.signedOut.message(place: place)
                }
                return (.iCloudOff, failure, report)
            }
            var result: (Status, String?)
            switch report.status {
            case .ok, .interrupted:
                result = (.idle, nil)
                updateHealth(place) { $0.succeeded(at: Date()) }
                // This device started the space fresh and every row is there now: the other
                // devices may take the copy.
                if report.status == .ok, !pullOnly, !freshHooks.neverReady {
                    do {
                        if try FreshStart.markReadyIfComplete(cloud: cloud, store: store, deviceId: db.syncDeviceId) {
                            logInfo("[Sync] \(cloud.placeName) fresh copy complete; other devices may take it")
                        }
                    } catch {
                        logWarning("[Sync] \(cloud.placeName) fresh copy: could not mark it ready: \(error)")
                    }
                }
            case .needsConfirmation:
                result = (.needsConfirmation,
                          "Another device deleted \(report.deletesAwaitingConfirmation) items. A backup was taken. Send `confirm-deletes` to apply.")
                updateHealth(place) { $0.lastSync = Date() }
            case .needsJoinChoice:
                result = (.needsJoinChoice, "This device has its own data. Waiting for the user's choice.")
                askJoinChoice(place)
            case .accountMismatch:
                failure = "This \(cloud.placeName) sync space belongs to another Nituva account. Nothing was read or sent."
                runLog.append("\(stamp) \(reason) \(place.rawValue): FAILED (space belongs to another account)")
                result = (.accountMismatch, failure)
                _ = updateFailure(place, .other("account mismatch"), userStarted: userStarted)
            }
            if !store.skippedRows.isEmpty {
                result.1 = "Skipped \(store.skippedRows.count) rows: " +
                    store.skippedRows.prefix(3).map { "\($0.key.table) \($0.key.id): \($0.reason)" }.joined(separator: "; ")
            }
            return (result.0, result.1, report)
        } catch {
            let problem = (error as? SimulatedCloudFailure)?.problem ?? SyncCloudProblem.classify(error)
            failure = "\(error)"
            lastOutcome.failed = true
            if problem == .offline { lastOutcome.offline = true }
            logError("[Sync] \(cloud.placeName) run (\(reason)) failed (\(problem.code)): \(error)")
            // Failed runs go to the `runs` log too: a Live Activity that showed "failed" for a moment
            // (real app, first iCloud upload, 2026-12-11) left no trace there.
            let failStamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            runLog.append("\(failStamp) \(reason) \(place.rawValue): FAILED (\(problem.code)) \(String(describing: error).prefix(300))")
            if runLog.count > 40 { runLog.removeFirst(runLog.count - 40) }
            if updateFailure(place, problem, userStarted: userStarted) {
                problemToast = problem.message(place: place)
            }
            return (.error, failure, nil)
        }
    }

    /// Records a failure on one cloud. True when its toast should show.
    private func updateFailure(_ place: SyncPlace, _ problem: SyncCloudProblem, userStarted: Bool) -> Bool {
        var show = false
        updateHealth(place) { show = $0.failed(problem, at: Date(), userStarted: userStarted) }
        return show
    }

    // MARK: - Real login opt-in (Debug builds; Release lets the signed-in login sync)

    /// The signed-in login may sync on this device (a test login, or a real one allowed here).
    var loginMaySync: Bool { syncAccount() != nil }

    /// Same as the `allow-real-account` command, from the Sync screen (the Mac blocks the command
    /// file of an iPad app, 2026-12-11). The user taps "Allow" first.
    func allowSignedInLogin() {
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser else { return }
        defaults.set(user.uid, forKey: realAccountOptInKey)
    }

    // MARK: - Joining a space that already has data

    /// Every waiting run asks; the Sync screen shows the question when it is on screen and no other
    /// alert is up. Opening the screen again runs again, so the question comes back.
    private func askJoinChoice(_ place: SyncPlace) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .syncJoinChoiceNeeded, object: nil, userInfo: ["place": place.rawValue])
        }
    }

    /// The user's answer. Sync goes on at once.
    func chooseJoin(_ choice: SyncJoinChoice) {
        queue.async { [weak self] in
            guard let self, let account = self.syncAccount() else { return }
            try? DatabaseSyncStore(db: .shared, account: account).setJoinChoice(choice)
            for place in self.places { self.updateHealth(place) { $0.retryAt = nil; $0.problem = nil; $0.failuresInARow = 0 } }
            self.runNow(reason: "join \(choice.rawValue)")
        }
    }

    /// "Cancel" on the question: the cloud is disconnected; nothing was read or sent.
    func cancelJoin(_ place: SyncPlace) {
        disconnect(place)
    }

    // MARK: - Start the cloud fresh (Settings → Sync)

    /// How long a device waits, after seeing its zone deleted with no marker, before it treats the
    /// delete as one made outside the app (the reset writes its marker right after the delete).
    static let freshMarkerGrace: TimeInterval = 10

    /// Empties this login's space in every cloud this device can reach, and sends this device's
    /// data as the new copy (2026-12-12: a device on another currency had written wrong amounts
    /// into both clouds). A backup is taken first; the user confirmed on the screen. Other devices
    /// that synced before take the new copy once it is complete (`SyncSpaceGeneration`). A cloud
    /// that is not reachable here is not touched, and the message says so.
    func startFresh(done: @escaping (Bool, String) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let (ok, lines) = self.startFreshNow()
            let text = lines.joined(separator: "\n")
            DispatchQueue.main.async { done(ok, text) }
        }
    }

    /// Test hooks for the simulator runs (`start-fresh` command): wait between the delete and the
    /// marker (the race case), or never mark the copy ready (the stuck case).
    struct FreshTestHooks {
        var pauseAfterDelete: TimeInterval = 0
        var neverReady = false
    }
    private var freshHooks = FreshTestHooks()

    /// On the sync queue.
    private func startFreshNow(hooks: FreshTestHooks = FreshTestHooks()) -> (Bool, [String]) {
            freshHooks = hooks
            func finish(_ ok: Bool, _ lines: [String]) -> (Bool, [String]) { (ok, lines) }
            guard let account = self.syncAccount() else { return finish(false, ["Sign in first."]) }
            // It sends this device's data: ongoing sync, so Plus (the screen shows the paywall first).
            guard self.plusAllowsSync else { return finish(false, ["cloudSync.plus.paused.title".localized]) }
            let db = DBHelper.shared
            do {
                try DatabaseSyncStore(db: db, account: account).takeBackup(reason: "pre-start-fresh")
            } catch {
                return finish(false, ["The backup failed, so nothing was deleted."])
            }
            // Every cloud this device syncs with must be reset, or none: a cloud left out would bring
            // its old copy back on the next run.
            var targets: [SyncPlace] = []
            for place in SyncPlace.allCases {
                let cloud = self.currentCloud(place, account: account)
                cloud.beginRun()
                let reachable = (try? cloud.isReachable()) ?? false
                let owner = reachable ? (try? cloud.accountMarker()) ?? nil : nil
                let ownedByOther = owner != nil && owner != account
                if self.places.contains(place), !reachable || ownedByOther {
                    return finish(false, ["\(cloud.placeName) is connected but cannot be started fresh now (\(reachable ? "it belongs to another account" : "not reachable")). Nothing was deleted. Connect it again or disconnect it, then try again."])
                }
                if reachable, !ownedByOther { targets.append(place) }
            }
            guard !targets.isEmpty else { return finish(false, ["No cloud is reachable on this device. Nothing was deleted."]) }
            let generationID = UUID().uuidString
            var lines: [String] = []
            var reset: [SyncPlace] = []
            for place in targets {
                let cloud = self.currentCloud(place, account: account)
                do {
                    let generation = SyncSpaceGeneration(id: generationID, device: db.syncDeviceId, ready: false)
                    let store = DatabaseSyncStore(db: db, account: account, place: place)
                    try FreshStart.reset(cloud: cloud, store: store, account: account, generation: generation,
                                         pauseAfterDelete: hooks.pauseAfterDelete)
                    if place == .drive { DriveDiskCache.removeAll() }
                    reset.append(place)
                    lines.append("\(cloud.placeName): emptied. This device's data is being sent.")
                    logWarning("[Sync] \(cloud.placeName) started fresh from this device (generation \(generation.id))")
                } catch {
                    let problem = SyncCloudProblem.classify(error)
                    lines.append("\(cloud.placeName): failed (\(problem.code)). \(error)")
                    logError("[Sync] Start fresh on \(cloud.placeName) failed: \(error)")
                }
            }
            guard !reset.isEmpty else { return finish(false, lines) }
            // A cloud not reset here keeps its old copy: this device reads it again only once it holds
            // this generation (a later "Start the cloud fresh" with it connected).
            for place in SyncPlace.allCases where !reset.contains(place) {
                try? DatabaseSyncStore(db: db, account: account, place: place).setRequiredGeneration(generationID)
                if self.places.contains(place) {
                    lines.append("\(place.displayName) failed, so it was disconnected. Its old copy does not come back.")
                    self.disconnect(place)
                }
            }
            var list = self.places
            for place in reset where !list.contains(place) { list.append(place) }
            self.setPlaces(list)
            for place in reset { self.updateHealth(place) { $0.retryAt = nil; $0.problem = nil; $0.failuresInARow = 0 } }
            self.defaults.set(true, forKey: self.enabledKey)
            self.pendingRun?.cancel()
            self.pendingRun = nil
            self.runNow(reason: "start fresh")
            return finish(true, lines)
    }

    // MARK: - Connect and disconnect (Settings → Sync)

    /// Adds a cloud and syncs with it now. Sync turns on with the first cloud. Google Drive needs
    /// the Google permission first (`DriveRESTClient.connect`, on the screen). `done` is called when
    /// the clouds ended; the family groups still run after it.
    func connect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void = { _, _ in }) {
        userRun(reason: "connect", connecting: place, prepare: { [weak self] in
            guard let self else { return }
            var list = self.places
            if !list.contains(place) { list.append(place) }
            self.setPlaces(list)
            self.updateHealth(place) { $0.retryAt = nil; $0.problem = nil; $0.failuresInARow = 0 }
            self.defaults.set(true, forKey: self.enabledKey)
            self.markFirstDownloadIfPending()
        }, cloudsEnded: { [weak self] in
            guard let self else { return }
            let (ok, message) = (self.lastRunWasFine, self.lastError ?? self.status.rawValue)
            DispatchQueue.main.async { done(ok, message) }
        })
    }

    /// Stops syncing with a cloud. Local data stays, and so does the cloud's copy. This device
    /// forgets what it sent there, so a later connect reads it again and sends what it lacks.
    /// Sync turns off with the last cloud.
    func disconnect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void = { _, _ in }) {
        queue.async { [weak self] in
            guard let self else { return }
            self.setPlaces(self.places.filter { $0 != place })
            self.clouds[place] = nil
            self.health[place] = nil
            self.defaults.removeObject(forKey: self.lastSyncKey(place))
            if place == .drive { DriveDiskCache.removeAll() }
            var message = "\(place.displayName) disconnected"
            if let account = self.syncAccount() {
                do { try DatabaseSyncStore(db: .shared, account: account, place: place).forgetPlace() } catch {
                    message += " (could not forget its state: \(error))"
                }
            }
            if self.places.isEmpty {
                self.defaults.set(false, forKey: self.enabledKey)
                self.setFirstDownloadRunning(false)
                self.status = .off
            }
            self.publishHealth()
            DispatchQueue.main.async { done(true, message) }
        }
    }

    /// "Sync now" from Settings → Sync: every connected cloud, even one that waits. `done` is called
    /// after the groups too (pull to refresh reloads the screen then).
    func syncNow(done: @escaping (Bool, String) -> Void = { _, _ in }) {
        userRun(reason: "sync now", connecting: nil, done: { [weak self] in
            guard let self else { return }
            let (ok, message) = (self.lastRunWasFine, self.lastError ?? self.status.rawValue)
            DispatchQueue.main.async { done(ok, message) }
        })
    }

    // MARK: - Account delete

    /// The clouds this device synced with for `account`: on now, or holding sync state for it.
    /// Sync queue only.
    private func placesInUse(account: String) -> Set<SyncPlace> {
        var used = isEnabled ? Set(places) : []
        for place in SyncPlace.allCases {
            let store = DatabaseSyncStore(db: .shared, account: account, place: place)
            if store.firstPullDone || store.pullToken != nil { used.insert(place) }
        }
        return used
    }

    /// True when this device synced `account` with iCloud. Never call it on the sync queue.
    func usesICloud(account: String) -> Bool {
        queue.sync { placesInUse(account: account).contains(.icloud) }
    }

    /// Account delete: turns sync off, deletes the groups `account` owns and leaves the ones it
    /// joined (`OwnedGroupSpaces`), then deletes `account`'s own space in iCloud and Google Drive
    /// (never another login's space). Runs on the sync queue, so a run in progress ends
    /// first. Call it after the Firebase account is gone: no later run can find the login. Other
    /// devices still signed in find the "deleted" marker and stop (`DeletedAccountGuard`).
    /// `done` is called on the main queue. A failure is kept and tried again at the next launch.
    func eraseCloudCopy(account: String, done: @escaping (CloudEraseResult) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let pending = PendingCloudErase()
            var entry = pending.all[account] ?? PendingCloudErase.Entry(places: self.placesInUse(account: account))
            entry.waitingForAccountDelete = nil
            pending.set(account, entry)
            self.turnSyncOff(account: account)
            let result = self.runErase(account: account, entry: entry, isRetry: false)
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Sync queue only.
    private func turnSyncOff(account: String) {
        pendingRun?.cancel()
        pendingRun = nil
        defaults.set(false, forKey: enabledKey)
        if defaults.string(forKey: realAccountOptInKey) == account {
            defaults.removeObject(forKey: realAccountOptInKey)
        }
        setPlaces([])
        clouds = [:]
        health = [:]
        status = .off
        setFirstDownloadRunning(false)
        publishHealth()
    }

    /// The account-delete side of one cloud. iCloud only when this device synced with it: a build
    /// whose entitlements lack the sync container crashes on `CKContainer(identifier:)`. The Demo
    /// build has no container and gets `DemoNoICloudEraser`.
    private func spaceEraser(_ place: SyncPlace, account: String) -> CloudSpaceEraser {
        switch place {
        case .icloud:
            #if DEMO
            return DemoNoICloudEraser()
            #else
            return CloudKitSpaceEraser(account: account)
            #endif
        case .drive:
            return DriveSpaceEraser(api: DriveRESTClient(), space: account,
                                    connected: { DriveRESTClient.connectedEmail != nil },
                                    identity: { DriveRESTClient.connectedEmail })
        }
    }

    /// Just BEFORE the Firebase delete: the cloud delete job is stored (synced keychain), waiting
    /// for Firebase's answer, so a crash right after the delete still leaves it. Not on the sync queue.
    func armCloudErase(account: String) {
        queue.sync {
            let pending = PendingCloudErase()
            guard pending.all[account] == nil else { return }
            pending.set(account, .init(places: placesInUse(account: account), waitingForAccountDelete: true))
        }
    }

    /// Firebase deleted the account: the job may now delete. No sync queue wait (main thread).
    func confirmCloudErase(account: String) {
        let pending = PendingCloudErase()
        guard var entry = pending.all[account], entry.waitingForAccountDelete == true else { return }
        entry.waitingForAccountDelete = nil
        pending.set(account, entry)
    }

    /// Firebase refused the delete: the waiting job goes (the account is still there).
    func disarmCloudErase(account: String) {
        let pending = PendingCloudErase()
        guard pending.all[account]?.waitingForAccountDelete == true else { return }
        pending.remove(account)
    }

    /// Sync queue only.
    private func runErase(account: String, entry: PendingCloudErase.Entry, isRetry: Bool) -> CloudEraseResult {
        let erasers = (entry.places.contains(.icloud) ? [SyncPlace.icloud, .drive] : [.drive]).map { spaceEraser($0, account: account) }
        // Groups first. A group not done counts as iCloud still holding data, so it is tried again.
        let groupProblem = OwnedGroupSpaces.deleteOwnedGroupSpaces(account: account)
        var result = CloudAccountEraser.erase(account: account, erasers: erasers, usedPlaces: entry.places,
                                              expectedIdentities: isRetry ? entry.identities : [:])
        if let groupProblem {
            result.failed[.icloud] = result.failed[.icloud] ?? groupProblem
            result.skipped.removeAll { $0 == .icloud }
        }
        for place in result.erased {
            try? DatabaseSyncStore(db: .shared, account: account, place: place).forgetPlace()
            switch place {
            case .icloud:
                SyncSystemFieldsCache(db: .shared).removeAll(zone: CKRecordZone.ID(zoneName: SyncCloudRecordFormat.zoneName(account: account)))
            case .drive:
                DriveDiskCache.removeAll()
                UserDefaultsDriveSeqStore(space: account, device: DBHelper.shared.syncDeviceId).save(0)
            }
        }
        let pending = PendingCloudErase()
        if result.succeeded {
            pending.remove(account)
        } else {
            // Only the clouds still to do are tried next time, against the same cloud accounts.
            var identities = entry.identities
            for (place, identity) in result.identities where identities[place] == nil { identities[place] = identity }
            pending.set(account, .init(places: Set(result.failed.keys), identities: identities))
        }
        logInfo("[AccountDelete] cloud copy: erased \(result.erased.map(\.rawValue)), skipped \(result.skipped.map(\.rawValue)), failed \(result.failed.keys.map(\.rawValue))")
        return result
    }

    /// A cloud delete that failed during an account delete, tried again quietly at launch. Only the
    /// stored OLD uid's space, never the login signed in now.
    private func retryPendingCloudErase() {
        queue.async { [weak self] in
            guard let self else { return }
            // Firebase's user, not the remembered uid: a deleted account stays remembered when the
            // user left at the failure dialog, and its cloud copy must still go.
            let pending = PendingCloudErase()
            let entries = pending.all
            let plan = PendingCloudErase.retryPlan(entries, firebaseUid: Auth.auth().currentUser?.uid)
            for account in plan.drop { pending.remove(account) }
            for account in plan.run {
                guard let entry = entries[account] else { continue }
                _ = self.runErase(account: account, entry: entry, isRetry: true)
            }
        }
    }

    /// Another device deleted this account: its marker is in the cloud. Sync stops at once and the
    /// app signs out. Local data stays (a remote signal never deletes local data). Sync queue only.
    private func accountWasDeletedElsewhere(account: String) {
        runLog.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) account deleted on another device: sync off, signing out")
        turnSyncOff(account: account)
        status = .accountDeleted
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .syncAccountDeletedElsewhere, object: nil, userInfo: ["account": account])
        }
    }

    /// On when sync is on for a test login and this device's first full download has not ended.
    /// Off otherwise: a device that will not sync must not hold the passes forever.
    private func markFirstDownloadIfPending() {
        guard isEnabled, !places.isEmpty, let account = syncAccount() else { setFirstDownloadRunning(false); return }
        setFirstDownloadRunning(!DatabaseSyncStore(db: .shared, account: account).anyPlacePulled)
    }

    private func setFirstDownloadRunning(_ running: Bool) {
        defaults.set(running, forKey: LegacySyncState.firstDownloadRunningKey)
    }

    /// The same follow-up jobs as a local edit: caches, screens and reminders.
    private func afterApply(_ changed: Set<SyncRowKey>, db: DBHelper) {
        TransactionRepository.invalidateCache()
        let txUuids = changed.filter { $0.table == "transactions" }.map(\.id)
        let tables = Set(changed.map(\.table))
        DispatchQueue.main.async { [weak self] in
            self?.applyingUntil = Date().addingTimeInterval(2)
            // Live rows and deleted ones: a row deleted on another device loses its reminder too.
            SyncNotificationPlan.apply(uuids: txUuids, db: db)
            if tables.contains("settings") {
                // A reminder switch may have changed on another phone (`SpaceReminders`).
                ReminderRebuild.run(db: db)
            } else if !txUuids.isEmpty {
                ReminderSweep.run(db: db)
            }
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
            var text = "status \(self.status.rawValue), background \(self.backgroundRunner.lastPath), network wait \(self.networkWaiter.lastEvent), places \(self.place)"
            if let account = self.syncAccount() {
                let store = DatabaseSyncStore(db: .shared, account: account)
                let rows = self.dumpRows(store)
                let unsent = self.places.map {
                    "\($0.rawValue) \(DatabaseSyncStore(db: .shared, account: account, place: $0).dirtyFieldCount())"
                }.joined(separator: ", ")
                text += ", unsent [\(unsent)], rows \(rows.count), fp \(Self.fingerprint(rows))"
            }
            for place in self.places {
                if let problem = self.health[place]?.problem { text += "\n\(place.rawValue): \(problem.code)" }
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
        // A Drive group invite link pasted into the panel: opens the same Join screen as a tap.
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("join#"), let url = URL(string: trimmed), DriveGroupInvite(url: url) != nil {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .driveGroupInviteOpened, object: url) }
            return (true, "invite opened")
        }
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
        case "plus-gate":
            // plus-gate?on=1|0 — Debug: test logins obey the Plus gate (to try it), or skip it (default).
            defaults.set(args["on"] == "1", forKey: enforcePlusKey)
            plusMayHaveChanged()
            return (true, "plus gate \(args["on"] == "1" ? "on" : "off") for test logins, sync allowed: \(plusAllowsSync)")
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
        case "join":
            // join?choice=cloud|merge — the same as the answer on the Sync screen.
            guard let raw = args["choice"], let choice = SyncJoinChoice(rawValue: raw), choice != .done else {
                return (false, "join?choice=cloud|merge")
            }
            chooseJoin(choice)
            return (true, "join \(raw)")
        case "confirm-deletes":
            confirmDeletesOnce = true
            runNow(reason: "confirm deletes")
            return (status == .idle, lastError ?? status.rawValue)
        case "dump":
            return writeDump()
        case "cloud-dump":
            currentArgs = args
            return writeCloudDump()
        case "wipe-cloud":
            // Debug builds use CloudKit Development (FinovaDebug.entitlements), so this never
            // reaches the users' data. It deletes only the new sync zone.
            guard testAccount() != nil else { return (false, "not a test login") }
            do {
                guard let account = testAccount() else { return (false, "not a test login") }
                guard let where_ = argPlace(args) else { return (false, "wipe-cloud?place=icloud|drive") }
                let target = currentCloud(where_, account: account)
                try target.deleteSpace()
                return (true, "\(target.placeName) space deleted")
            } catch { return (false, "\(error)") }
        case "start-fresh":
            // start-fresh[?pauseAfterDelete=20][&neverReady=1] — the Sync screen button, test login only.
            guard testAccount() != nil else { return (false, "not a test login") }
            var hooks = FreshTestHooks()
            hooks.pauseAfterDelete = TimeInterval(args["pauseAfterDelete"] ?? "") ?? 0
            hooks.neverReady = args["neverReady"] == "1"
            let (ok, lines) = startFreshNow(hooks: hooks)
            return (ok, lines.joined(separator: " | ") + " | " + (lastError ?? status.rawValue))
        case "generation":
            guard let account = syncAccount(), let target = argPlace(args) ?? places.first else { return (false, "generation?place=icloud|drive") }
            let store = DatabaseSyncStore(db: .shared, account: account, place: target)
            let remote = try? currentCloud(target, account: account).readGeneration()
            return (true, "remote \(remote?.text ?? "none"), known \(store.knownGeneration ?? "none"), required \(store.requiredGeneration ?? "none"), pending \(store.freshUploadPending)")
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
            // Moving to ONE other cloud: like a user moving. Sync must be off; the sync state is
            // forgotten so every row goes to the new place.
            guard let to = args["to"].flatMap(SyncPlace.init(rawValue:)) else { return (false, "place?to=drive or place?to=icloud") }
            if places == [to] { return (true, "already \(to.rawValue)") }
            let forgot = forgetSync()
            guard forgot.0 else { return forgot }
            setPlaces([to])
            clouds = [:]
            return (true, "place is \(to.rawValue) now; sync state forgotten (data kept)")
        case "runs":
            return (true, runLog.isEmpty ? "no runs yet" : runLog.joined(separator: "\n"))
        case "places":
            let lines = SyncPlace.allCases.map { place -> String in
                let entry = health[place]
                var line = "\(place.rawValue): \(places.contains(place) ? "on" : "off")"
                if let last = entry?.lastSync { line += ", last \(Int(Date().timeIntervalSince(last))) s ago" }
                if let problem = entry?.problem { line += ", \(problem.code)" }
                if let retry = entry?.retryAt, retry > Date() { line += ", retry in \(Int(retry.timeIntervalSinceNow)) s" }
                if simulatedFailure[place] != nil { line += ", SIMULATED FAILURE" }
                return line
            }
            return (true, lines.joined(separator: "\n"))
        case "connect":
            // Adds a cloud next to the ones already on (both-at-once sync). No state is forgotten.
            guard let target = argPlace(args) else { return (false, "connect?place=icloud|drive") }
            var list = places
            if !list.contains(target) { list.append(target) }
            setPlaces(list)
            health[target] = nil
            publishHealth()
            return (true, "places \(place)")
        case "disconnect":
            guard let target = argPlace(args) else { return (false, "disconnect?place=icloud|drive") }
            setPlaces(places.filter { $0 != target })
            clouds[target] = nil
            health[target] = nil
            if let account = syncAccount() {
                do { try DatabaseSyncStore(db: .shared, account: account, place: target).forgetPlace() } catch {
                    return (false, "\(error)")
                }
            }
            publishHealth()
            return (true, "places \(place)")
        case "fail":
            // Test hook: `fail?place=icloud&kind=rateLimited&seconds=120` makes every run of that
            // cloud fail like that, without calling it; `fail?place=icloud&kind=none` ends it.
            guard let target = argPlace(args) else { return (false, "fail?place=icloud|drive&kind=…") }
            let seconds = TimeInterval(args["seconds"] ?? "") ?? 120
            switch args["kind"] ?? "rateLimited" {
            case "none":
                simulatedFailure[target] = nil
                updateHealth(target) { $0.retryAt = nil }
                return (true, "\(target.rawValue) works again")
            case "rateLimited": simulatedFailure[target] = .rateLimited(retryAfter: seconds)
            case "signedOut": simulatedFailure[target] = .signedOut
            case "storageFull": simulatedFailure[target] = .storageFull
            case "offline": simulatedFailure[target] = .offline
            default: return (false, "kind = rateLimited | signedOut | storageFull | offline | none")
            }
            return (true, "\(target.rawValue) fails with \(args["kind"] ?? "rateLimited") until fail?kind=none")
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
        case "whoami":
            // Read only: who Firebase says is signed in, and how that matches what sync checks.
            guard FirebaseApp.app() != nil else { return (false, "Firebase not configured") }
            let saved = UIDUserDefaultsManager.shared.currentUserUID
            let allowed = defaults.string(forKey: realAccountOptInKey)
            func short(_ text: String?) -> String { text.map { "\($0.prefix(6))…" } ?? "nil" }
            guard let user = Auth.auth().currentUser else {
                return (true, "firebase user: nil; saved uid \(short(saved)); allowed uid \(short(allowed))")
            }
            let providers = user.providerData.map(\.providerID).joined(separator: ",")
            return (true, "firebase user \(short(user.uid)) \(user.email ?? "no email") [\(providers)]; "
                + "saved uid \(short(saved)) match \(saved == user.uid); allowed uid \(short(allowed)) match \(allowed == user.uid); "
                + "syncAccount \(syncAccount() == nil ? "nil" : "ok")")
        case "allow-real-account":
            // Lets the signed-in REAL login sync on this device. Back up this device's data first.
            guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser else { return (false, "no login") }
            defaults.set(user.uid, forKey: realAccountOptInKey)
            return (true, "real login allowed to sync on this device (uid \(user.uid.prefix(6))…)")
        case "deny-real-account":
            defaults.removeObject(forKey: realAccountOptInKey)
            return (true, "only test logins sync on this device")
        default:
            return (false, "unknown command \(name)")
        }
    }

    /// `place=icloud|drive`, or the first connected cloud when not given.
    private func argPlace(_ args: [String: String]) -> SyncPlace? {
        if let raw = args["place"] { return SyncPlace(rawValue: raw) }
        return places.first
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
                db.runStatement("DELETE FROM SyncSent;", [])
                db.runStatement("DELETE FROM SyncState WHERE key LIKE ?;", ["sync_%:\(account)"])
            }
        } catch {
            return (false, "\(error)")
        }
        clouds = [:]
        health = [:]
        publishHealth()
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
                db.runStatement("DELETE FROM SyncSent;", [])
                db.runStatement("DELETE FROM SyncState WHERE key LIKE ?;", ["sync_%:\(account)"])
            }
        } catch {
            return (false, "\(error)")
        }
        clouds = [:]
        health = [:]
        publishHealth()
        TransactionRepository.invalidateCache()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
        return (true, "local data of the test account removed (backup taken)")
    }

    /// Fills the test account with the full demo data set (every table: transactions, budgets,
    /// allocations, cards, statements, wallets). Replaces the account's local data: only while sync
    /// is off, so nothing is sent until the test turns sync on.
    private func seedDemo() -> (Bool, String) {
        #if !DEBUG
        return (false, "Debug builds only")
        #else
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
        #endif
    }

    /// Per table: live rows and a fingerprint of their values only (no clocks). The same report
    /// before and after a sync proves the device lost or changed nothing; the same report on two
    /// devices proves they hold the same data.
    private func report() -> (Bool, String) {
        guard let account = syncAccount() else { return (false, "not a test login") }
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
        if let status = try? realICloud(account: account).accountStatus() {
            icloud = status == .available ? "available" : "not available (\(status.rawValue))"
        }
        let dump: [String: Any] = [
            "device": DBHelper.shared.syncDeviceId,
            "status": status.rawValue,
            "lastError": lastError ?? NSNull(),
            "dirtyFields": Dictionary(uniqueKeysWithValues: places.map {
                ($0.rawValue, DatabaseSyncStore(db: .shared, account: account, place: $0).dirtyFieldCount())
            }),
            "firstPullDone": Dictionary(uniqueKeysWithValues: SyncPlace.allCases.map {
                ($0.rawValue, DatabaseSyncStore(db: .shared, account: account, place: $0).firstPullDone)
            }),
            "health": Dictionary(uniqueKeysWithValues: SyncPlace.allCases.map { place -> (String, Any) in
                let entry = health[place]
                return (place.rawValue, [
                    "lastSync": entry?.lastSync?.timeIntervalSince1970 ?? NSNull(),
                    "problem": entry?.problem?.code ?? NSNull(),
                    "retryAt": entry?.retryAt?.timeIntervalSince1970 ?? NSNull(),
                ] as [String: Any])
            }),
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
        do {
            guard let account = syncAccount() else { return (false, "not a test login") }
            let target = argPlace(currentArgs) ?? .icloud
            if target == .drive, let drive = currentCloud(.drive, account: account) as? DriveSyncCloud {
                let token = DatabaseSyncStore(db: .shared, account: account, place: .drive).pullToken ?? "none"
                return (true, "\(try drive.fileSummary())\nread up to: \(token)")
            }
            let records = try realICloud(account: account).allRecords()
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
/// A failure the `fail` test command asked for.
private struct SimulatedCloudFailure: Error, CustomStringConvertible {
    let problem: SyncCloudProblem
    var description: String { "simulated \(problem.code)" }
}

import Foundation

extension Notification.Name {
    /// A cloud's sync state changed (connected, synced, failed). Posted on the main thread.
    static let syncStatusChanged = Notification.Name("syncStatusChanged")
    /// The run asked on app open brought new data to this phone.
    static let syncDataUpdated = Notification.Name("syncDataUpdated")
    /// A device with its own data joins a space that has data: ask "use the cloud's data or add
    /// this device's?". userInfo["place"] is the SyncPlace raw value. Posted on the main thread.
    static let syncJoinChoiceNeeded = Notification.Name("syncJoinChoiceNeeded")
    /// Another device deleted the signed-in account (userInfo "account" = its uid): sign out.
    static let syncAccountDeletedElsewhere = Notification.Name("syncAccountDeletedElsewhere")
}

/// Runs that start on their own wait until the user is past the login screen. Without Face ID the
/// app asks for the login at each start while the Firebase session stays, and these runs synced
/// from behind the login screen (seen on Android, 2026-12-12; iOS had the same path).
struct SyncLoginGate {
    static let waitForLogin: Set<String> = ["launch", "foreground", "poll"]

    private(set) var isOpen = false

    func allows(reason: String) -> Bool { isOpen || !Self.waitForLogin.contains(reason) }

    /// True only the first time: that is the launch's run.
    mutating func open() -> Bool {
        guard !isOpen else { return false }
        isOpen = true
        return true
    }

    mutating func close() { isOpen = false }
}

extension Notification.Name {
    /// A Drive group invite link given to the app another way (the test panel); `object` is the URL.
    static let driveGroupInviteOpened = Notification.Name("driveGroupInviteOpened")
}
