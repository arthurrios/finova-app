//
//  SyncNetworkWaiter.swift
//  Finova
//
//  Sends offline edits when the internet comes back, with the app in the background (RC test
//  2026-12-18: a group edit made in airplane mode waited until the app was opened).
//
//  How: when a run fails because there is no internet and changes are left, one tiny download is
//  handed to a background URLSession. iOS holds it until the network is back, runs it, and then
//  wakes the app (`application(_:handleEventsForBackgroundURLSession:)`). The app then runs the
//  NORMAL sync: pull first, then send, then the group notices. So every safety rule and the order
//  "data first, alert after" stay the same as in any other run.
//
//  Why the download carries no sync data (the first idea was to upload the Drive change files):
//  - An upload handed to iOS goes out unchecked. The run's checks (the space owner, "start the
//    cloud fresh", an account deleted on another phone, the group member rules) only run in app
//    code, before a send.
//  - A Drive request carries an access token that ends after about 1 h. A longer offline time
//    makes the upload fail anyway; only the wake-up stays.
//  - Drive change files are numbered. A queued file that the app also sends itself, or cancels
//    after it already went out, can leave a gap or the same number twice with other changes.
//  - iCloud (CloudKit) can not be handed to a URLSession at all. One wake-up serves both clouds.
//  What is downloaded: Apple's own "is the internet there" page (a few bytes, no login, nothing
//  about the user).
//
//  Limits (iOS rules, no code can change them):
//  - Swiping the app away in the app switcher cancels the wait. The edit then goes out the next
//    time the app opens (or the resume task, which iOS also holds back after a swipe).
//  - iOS gives the woken app about 30 s. A run that does not end in time goes on in the resume
//    task (SyncBackgroundRunner), as before.
//  - A wait started while the app is in the background is "discretionary": iOS may run it later
//    (often on Wi-Fi and power). The wait started while the app is in front (the edit's own run)
//    goes as soon as the network is back.
//

import Foundation

/// The pure rules. Tested in SyncNetworkWaiterTests.
enum SyncNetworkWaitPolicy {
    enum Action: Equatable {
        /// Wait for the network (start the download if none is waiting).
        case arm
        /// Nothing is left to send: drop a waiting download.
        case disarm
        /// Keep what is there (a cloud that waits for its retry time was skipped, for example).
        case keep
    }

    /// After a run: wait only when the run met "no internet" and left changes to send. A run with
    /// nothing left drops the wait. A run that skipped a cloud (its 10 s retry wait) changes nothing.
    static func action(after outcome: SyncBackgroundOutcome) -> Action {
        if !outcome.workLeft { return .disarm }
        return outcome.offline ? .arm : .keep
    }

    /// The least time between two wake-ups. A network that looks up to iOS but does not reach the
    /// clouds (a hotel login page) would otherwise wake the app again at once, in a loop.
    static let minimumGap: TimeInterval = 60

    /// When a new download may start: now, or `minimumGap` after the last wake-up.
    static func earliestStart(lastWake: Date?, now: Date) -> Date? {
        guard let lastWake else { return nil }
        let next = lastWake.addingTimeInterval(minimumGap)
        return next > now ? next : nil
    }

    /// The background session's name. One per app.
    static func sessionIdentifier(bundleID: String) -> String { "\(bundleID).sync.network-wait" }

    /// Apple's "is the internet there" page: tiny, no login, nothing about the user.
    static let probeURL = URL(string: "https://www.apple.com/library/test/success.html")!

    /// How long iOS keeps the download waiting. Past this, the next app open sends the edit.
    static let maxWait: TimeInterval = 7 * 24 * 3600
}

/// What the waiter asks of iOS. The app uses `SystemNetworkWaitSession`; tests use a fake.
protocol SyncNetworkWaitSession: AnyObject {
    /// The number of downloads waiting (any thread, answers on any thread).
    func waitingCount(_ done: @escaping (Int) -> Void)
    func start(earliest: Date?)
    func cancelAll()
}

/// Bookkeeping around the one background download. All state behind one lock.
final class SyncNetworkWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var session: SyncNetworkWaitSession?
    /// True from `arm` until the download ends or is dropped: two runs never start two downloads.
    private var armed = false
    private var lastWake: Date?
    /// iOS's completion for a background wake, called once the wake's run ended (or at a deadline).
    private var eventsCompletion: PushCompletion?
    /// Wake runs started and not yet ended.
    private var runsInFlight = 0
    /// What "last path" shows in the test panel.
    private(set) var lastEvent = "none yet"
    private let now: () -> Date

    /// Called (any thread) when the download ended: the network is back.
    var onNetworkBack: (() -> Void)?

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    func attach(_ session: SyncNetworkWaitSession) {
        lock.withLock { self.session = session }
        // A download left from an earlier launch counts as armed.
        session.waitingCount { [weak self] count in
            guard let self, count > 0 else { return }
            self.lock.withLock { self.armed = true }
        }
    }

    var isArmed: Bool { lock.withLock { armed } }

    /// After each run (sync queue).
    func update(after outcome: SyncBackgroundOutcome) {
        switch SyncNetworkWaitPolicy.action(after: outcome) {
        case .arm: arm()
        case .disarm: disarm()
        case .keep: break
        }
    }

    private func arm() {
        let (session, earliest): (SyncNetworkWaitSession?, Date?) = lock.withLock {
            guard !armed, let session else { return (nil, nil) }
            armed = true
            return (session, SyncNetworkWaitPolicy.earliestStart(lastWake: lastWake, now: now()))
        }
        guard let session else { return }
        // A download from an earlier launch may still wait: never two.
        session.waitingCount { [weak self] count in
            guard count == 0 else { return }
            session.start(earliest: earliest)
            self?.note("waiting for the network" + (earliest == nil ? "" : " (starts after \(earliest!))"))
        }
    }

    private func disarm() {
        let session: SyncNetworkWaitSession? = lock.withLock {
            guard armed else { return nil }
            armed = false
            return self.session
        }
        guard let session else { return }
        session.cancelAll()
        note("dropped: nothing left to send")
    }

    /// The download ended (any thread). `cancelled`: dropped by `disarm`, not the network.
    func downloadEnded(cancelled: Bool) {
        lock.withLock { armed = false }
        guard !cancelled else { return }
        lock.withLock { lastWake = now() }
        note("network back: sync runs")
        onNetworkBack?()
    }

    // MARK: Background wake (iOS launched or resumed the app for the download)

    /// `application(_:handleEventsForBackgroundURLSession:)`. iOS waits for `completion`; it goes
    /// when the wake's run ends, or after `PushCompletion.deadline`.
    func holdEventsCompletion(_ completion: @escaping () -> Void,
                              schedule: (TimeInterval, @escaping () -> Void) -> Void) {
        let held = PushCompletion(completion)
        lock.withLock { eventsCompletion = held }
        schedule(PushCompletion.deadline) { [weak self] in
            if held.finish() { self?.note("wake: \(Int(PushCompletion.deadline)) s passed, iOS told") }
        }
    }

    /// The session delivered every event. With no run going (none was needed), iOS is told now.
    func eventsDelivered() {
        let done: PushCompletion? = lock.withLock { runsInFlight == 0 ? takeCompletion() : nil }
        done?.finish()
    }

    func wakeRunStarted() { lock.withLock { runsInFlight += 1 } }

    func wakeRunEnded() {
        let done: PushCompletion? = lock.withLock {
            runsInFlight = max(0, runsInFlight - 1)
            return runsInFlight == 0 ? takeCompletion() : nil
        }
        done?.finish()
    }

    private func takeCompletion() -> PushCompletion? {
        defer { eventsCompletion = nil }
        return eventsCompletion
    }

    private func note(_ text: String) {
        lock.withLock { lastEvent = text }
        logInfo("[SyncNetworkWait] \(text)")
    }
}

// MARK: - iOS

final class SystemNetworkWaitSession: NSObject, SyncNetworkWaitSession, URLSessionDownloadDelegate {
    private weak var waiter: SyncNetworkWaiter?
    private var session: URLSession!

    init(identifier: String, waiter: SyncNetworkWaiter) {
        self.waiter = waiter
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // iOS wakes (or launches) the app when the download ends.
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.allowsCellularAccess = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.timeoutIntervalForResource = SyncNetworkWaitPolicy.maxWait
        // Nothing of the user goes out: no cookies, no cache.
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func waitingCount(_ done: @escaping (Int) -> Void) {
        session.getAllTasks { tasks in done(tasks.filter { $0.state == .running || $0.state == .suspended }.count) }
    }

    func start(earliest: Date?) {
        var request = URLRequest(url: SyncNetworkWaitPolicy.probeURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.downloadTask(with: request)
        task.earliestBeginDate = earliest
        task.countOfBytesClientExpectsToSend = 200
        task.countOfBytesClientExpectsToReceive = 2_000
        task.resume()
    }

    func cancelAll() {
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The page itself is not used.
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let cancelled = (error as? URLError)?.code == .cancelled
        waiter?.downloadEnded(cancelled: cancelled)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        waiter?.eventsDelivered()
    }
}
