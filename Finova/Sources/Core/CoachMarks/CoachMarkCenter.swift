//
//  CoachMarkCenter.swift
//  Finova
//

import UIKit

/// What the engine needs from navigation.
protocol CoachMarkNavigating: AnyObject {
    var isDashboardOnTop: Bool { get }
    /// Brings the dashboard to the front on the current month, showing every wallet added up or the
    /// main account. Every other guide is about the main account: "+" and the gear ask for a wallet
    /// first anywhere else. The person's own choice of account stays saved.
    func prepareDashboardForGuide(showingAllWallets: Bool)
    /// The guide is over: back to the account the person had open.
    func guideDidEnd()
}

/// Runs the guides: decides what starts, shows one mark at a time, and moves on when the user acts.
///
/// It only ever watches. Nothing here writes to the ledger or presses a control, so a guide cannot
/// create, change or delete anything; the worst it can do is end early, which it does quietly
/// whenever the screen stops matching what it expected. Everything happens on the main thread.
final class CoachMarkCenter {
    static let shared = CoachMarkCenter()

    weak var navigator: CoachMarkNavigating?

    /// How long a step waits for its target. Measured only while nothing else explains the absence.
    private static let actionTargetTimeout: TimeInterval = 8
    private static let infoTargetTimeout: TimeInterval = 3
    /// A sheet can be gone for a moment during a transition. Only a real absence goes back a step.
    private static let lostTargetGrace: TimeInterval = 0.5
    private static let dimWhileWaiting: TimeInterval = 0.6
    /// The dashboard fades in and may raise its own alert just after it appears.
    private static let autoStartDelay: TimeInterval = 1.2
    /// How long a rect must hold still before a mark lands on it.
    private static let settleDuration: TimeInterval = 0.12
    /// A step with no target on a finished screen. Long enough to rule out a screen still loading.
    private static let absentTargetTimeout: TimeInterval = 0.4
    /// After the user tries something: time to see what it did before the next step takes over.
    private static let triedPause: TimeInterval = 0.8

    private let store: CoachMarkStateStore
    private let dataProvider: CoachMarkDataProviding
    private let isInGroup: () -> Bool
    private(set) var session: CoachMarkSession?

    private var overlayWindow: CoachMarkOverlayWindow?
    private var displayLink: CADisplayLink?
    private var keyboardFrame: CGRect?
    private var autoStartWork: DispatchWorkItem?

    private var stepStartedAt = Date()
    private var missingSince: Date?
    private var settlingRect: CGRect?
    private var settlingSince: Date?
    private var didScrollForStep = false
    private var isShowingStep = false
    private var isFadingOut = false
    private var hasAnnouncedStep = false
    private var stepScreen: ObjectIdentifier?
    private var didLeaveStepScreen = false
    private var triedAdvanceAt: Date?
    /// The user stopped an automatic guide. The next one waits for the next launch, so stopping
    /// one never makes another appear a moment later. Only in memory, so a relaunch clears it.
    private var isAutoStartPausedUntilRelaunch = false
    /// Tries made while an app alert covered the dashboard, since it last appeared.
    private var alertRetries = 0
    static let maxAlertRetries = 20
    #if DEMO
    private var didStartDemoReplay = false
    #endif

    init(
        store: CoachMarkStateStore = CoachMarkStateStore(),
        dataProvider: CoachMarkDataProviding = CoachMarkDataProvider(),
        isInGroup: @escaping () -> Bool = { ActiveSpace.shared.groupId != nil }
    ) {
        self.isInGroup = isInGroup
        self.store = store
        self.dataProvider = dataProvider

        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(
            self, selector: #selector(keyboardWillHide),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    private var currentUID: String? {
        UserDefaultsManager.getUser()?.firebaseUID ?? UIDUserDefaultsManager.shared.currentUserUID
    }

    // MARK: - Entry points

    /// The dashboard is the only place an automatic guide can begin.
    func dashboardDidAppear() {
        #if DEMO
        if session == nil, !didStartDemoReplay, let guide = CoachMarkFreshUserMode.replayGuide {
            didStartDemoReplay = true
            startReplay(guide)
            return
        }
        #endif
        alertRetries = 0
        scheduleAutoStart(after: Self.autoStartDelay)
    }

    /// A scene reports that the user really did something.
    func post(_ event: CoachMarkEvent) {
        guard var session else { return }
        if session.isSatisfied(by: event) {
            session.record(event)
            return moveOn(&session)
        }
        if session.isTried(by: event), isShowingStep, triedAdvanceAt == nil {
            triedAdvanceAt = Date().addingTimeInterval(Self.triedPause)
        }
    }

    /// Settings. Works for every user at any time, and whatever is running gives way to it.
    func startReplay(_ guide: CoachMarkGuideID) {
        endSession(.abandoned)
        navigator?.prepareDashboardForGuide(showingAllWallets: guide == .allWallets)
        begin(guide, mode: .replay, facts: dataProvider.currentFacts())
    }

    /// Sign out. Nothing is remembered about the run that was cut off.
    func stop() {
        autoStartWork?.cancel()
        isAutoStartPausedUntilRelaunch = false
        endSession(.abandoned)
    }

    /// For the guides list.
    func isSetupDone(_ guide: CoachMarkGuideID) -> Bool {
        if CoachMarkGating.isSetupDone(guide, facts: dataProvider.currentFacts()) { return true }
        return currentUID.map { store.load(uid: $0).completed.contains(guide) } ?? false
    }

    /// For the guides list: the ones that fit the space on screen.
    func availableGuides() -> [CoachMarkGuideID] {
        CoachMarkGuideID.available(for: dataProvider.currentFacts())
    }

    // MARK: - Reminder

    /// The setup the dashboard should remind the user of. Never while a guide is running.
    func setupReminder(now: Date = Date()) -> CoachMarkGuideID? {
        guard session == nil, !isInGroup(), let uid = currentUID else { return nil }
        let state = store.load(uid: uid)
        // Stops here for every existing user, as the automatic start does.
        guard state.isEnrolled == true else { return nil }
        return CoachMarkGating.reminderGuide(
            state: state, facts: dataProvider.currentFacts(), now: now)
    }

    func dismissSetupReminder(now: Date = Date()) {
        guard let uid = currentUID else { return }
        var state = store.load(uid: uid)
        state.reminderDismissals = (state.reminderDismissals ?? 0) + 1
        state.reminderDismissedAt = now
        store.save(state, uid: uid)
    }

    // MARK: - Automatic start

    private func scheduleAutoStart(after delay: TimeInterval) {
        autoStartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.startAutomaticGuideIfDue() }
        autoStartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startAutomaticGuideIfDue() {
        // The setup is for the person's own money. Someone invited before they had any data would be
        // asked for a salary and a budget inside the family's group, and the group's rows would
        // decide for good whether they are a new user. It waits for Personal.
        guard session == nil, !isAutoStartPausedUntilRelaunch, !isInGroup(), let uid = currentUID else { return }
        guard navigator?.isDashboardOnTop == true else {
            // An app alert, such as the one about notifications, can sit on the dashboard at launch.
            // It goes away by itself, so try again rather than lose this launch's guide.
            if Self.shouldRetryAutoStart(isAlertOnTop: isAlertOnTop(), retries: alertRetries) {
                alertRetries += 1
                scheduleAutoStart(after: 1)
            }
            return
        }

        #if DEMO
        CoachMarkFreshUserMode.applyIfNeeded(uid: uid, store: store)
        #endif

        var state = store.load(uid: uid)
        // Stops here for every existing user, so they pay for one defaults read and no ledger read.
        guard !CoachMarkGating.isPermanentlyQuiet(state) else { return }

        let facts = dataProvider.currentFacts()
        let enrolled = CoachMarkGating.enrolling(state, facts: facts)
        if enrolled != state {
            state = enrolled
            store.save(state, uid: uid)
        }

        guard let guide = CoachMarkGating.nextAutomaticGuide(state: state, facts: facts) else { return }
        state.autoStarts[guide, default: 0] += 1
        store.save(state, uid: uid)
        // The facts describe this month, so the steps must run on it, as a replay does.
        navigator?.prepareDashboardForGuide(showingAllWallets: guide == .allWallets)
        begin(guide, mode: .automatic, facts: facts)
    }

    /// Only while an alert covers the dashboard, and never for long: an alert the user leaves up
    /// costs this launch's guide, not a timer that runs forever. A try never counts as a start.
    static func shouldRetryAutoStart(isAlertOnTop: Bool, retries: Int) -> Bool {
        isAlertOnTop && retries < maxAlertRetries
    }

    // MARK: - Session

    enum Ending {
        case completed
        case skipped
        case skippedAll
        /// Cut off by something outside the guide. Not the user's decision, so it is not recorded.
        case abandoned
    }

    private func begin(_ guide: CoachMarkGuideID, mode: CoachMarkRunMode, facts: CoachMarkFacts) {
        let steps = CoachMarkGuides.steps(for: guide, facts: facts, mode: mode)
        guard !steps.isEmpty else { return }
        session = CoachMarkSession(guide: guide, mode: mode, steps: steps)
        resetStepTracking()
        startTicking()
    }

    private func moveOn(_ session: inout CoachMarkSession, skipping: Bool = false) {
        guard skipping ? session.skipStep() : session.advance() else {
            self.session = session
            endSession(.completed)
            return
        }
        self.session = session
        resetStepTracking()
        overlayWindow?.overlay.prepareForNextStep()
    }

    private func resetStepTracking() {
        stepStartedAt = Date()
        missingSince = nil
        settlingRect = nil
        settlingSince = nil
        didScrollForStep = false
        isShowingStep = false
        hasAnnouncedStep = false
        stepScreen = nil
        didLeaveStepScreen = false
        triedAdvanceAt = nil
    }

    private func endSession(_ ending: Ending) {
        guard let finished = session else { return }
        session = nil
        navigator?.guideDidEnd()
        stopTicking()
        fadeOut(removingWindow: true)

        if let uid = currentUID {
            store.save(Self.recording(ending, of: finished, in: store.load(uid: uid)), uid: uid)
        }
        guard finished.mode == .automatic else { return }
        switch Self.chainEffect(after: ending) {
        case .next: scheduleAutoStart(after: 0.4)
        case .waitForRelaunch: isAutoStartPausedUntilRelaunch = true
        case .none: break
        }
    }

    enum ChainEffect: Equatable {
        /// Each setup leads into the next: the chain carries on as soon as the dashboard is back.
        case next
        /// The user said stop. The next guide may come on another day, never a moment later.
        case waitForRelaunch
        case none
    }

    static func chainEffect(after ending: Ending) -> ChainEffect {
        switch ending {
        case .completed: return .next
        case .skipped: return .waitForRelaunch
        case .skippedAll, .abandoned: return .none
        }
    }

    // MARK: - Tick

    private func startTicking() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopTicking() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        guard var session, let window = appWindow() else { return }
        guard UIApplication.shared.applicationState == .active,
              let top = CoachMarkTargetResolver.topViewController(from: window.rootViewController)
        else { return suspend() }

        // An alert or a keyboard that is not this step's: step aside and wait for as long as it
        // takes. The user may read an alert for a minute, and that is not a missing target.
        let step = session.step
        if top is UIAlertController {
            stepStartedAt = Date()
            missingSince = nil
            return suspend()
        }

        if isTransitioning(top) { return }

        if isShowingStep, stepScreen == nil { stepScreen = ObjectIdentifier(top) }
        switch Self.screenChange(
            of: step, shownOn: stepScreen, top: ObjectIdentifier(top), didLeave: didLeaveStepScreen)
        {
        case .same:
            break
        case .left:
            didLeaveStepScreen = true
            missingSince = nil
            // Back on the dashboard, the step's own screen is closed and will not come back.
            if navigator?.isDashboardOnTop == true {
                return endSession(session.isLastStep ? .completed : .abandoned)
            }
            return suspend()
        case .cameBack:
            return moveOn(&session)
        }

        if isKeyboardUp(in: window) && !step.ownsKeyboard {
            stepStartedAt = Date()
            missingSince = nil
            return suspend()
        }

        // The user already did what the step asked and is watching the result. A target that went
        // away with it, as a card's other face does, is not a lost target.
        if let advanceAt = triedAdvanceAt {
            if Date() >= advanceAt { moveOn(&session) }
            return
        }
        if isShowingStep, case .targetVisible(let target)? = step.triedBy,
           CoachMarkTargetResolver.find(target, in: top.navigationController?.view ?? top.view, within: window) != nil {
            triedAdvanceAt = Date().addingTimeInterval(Self.triedPause)
            return
        }

        // First, so a step that was never shown leaves the counter on the card.
        if !isShowingStep, let skip = step.skipIfVisible,
           CoachMarkTargetResolver.find(skip, in: top.navigationController?.view ?? top.view, within: window) != nil {
            return moveOn(&session, skipping: true)
        }
        if case .action(.targetVisible(let target)) = step.kind,
           CoachMarkTargetResolver.find(target, in: top.navigationController?.view ?? top.view, within: window) != nil {
            return moveOn(&session)
        }
        if case .action(.screen(let name)) = step.kind, String(describing: type(of: top)) == name {
            return moveOn(&session)
        }

        guard let target = step.target else {
            return present(hole: nil, in: window)
        }
        guard let view = CoachMarkTargetResolver.find(target, in: top.navigationController?.view ?? top.view, within: window) else {
            // A picker opened from the form, such as the category list, covers it for a while. The
            // form is still open: wait for it like for an alert, never go back to `+`.
            if Self.waitsUnderPicker(step, formIsUnderneath: isForm(of: step, under: top, in: window)) {
                stepStartedAt = Date()
                missingSince = nil
                return suspend()
            }
            return handleMissingTarget(of: step, session: &session, in: window)
        }

        missingSince = nil
        if !didScrollForStep {
            didScrollForStep = true
            if CoachMarkTargetResolver.scrollIntoView(view) { return }
        }

        let rect = view.convert(view.bounds, to: window)
        if isShowingStep {
            // Already landed, so follow it. A sheet rises with the keyboard.
            present(hole: rect, in: window)
        } else if rect != settlingRect {
            settlingRect = rect
            settlingSince = Date()
        } else if let since = settlingSince, Date().timeIntervalSince(since) >= Self.settleDuration {
            present(hole: rect, in: window)
        }
    }

    private func handleMissingTarget(
        of step: CoachMarkStep, session: inout CoachMarkSession, in window: UIWindow
    ) {
        let now = Date()
        let lostSince = missingSince ?? now
        let wasShowing = isShowingStep
        if wasShowing { missingSince = lostSince }

        switch Self.missingTargetResponse(
            to: step, isShowing: wasShowing, lostFor: now.timeIntervalSince(lostSince),
            waited: now.timeIntervalSince(stepStartedAt))
        {
        case .wait:
            break
        case .show:
            missingSince = nil
            present(hole: nil, in: window)
        case .stepAside:
            if wasShowing, let returnTo = step.returnTo {
                session.goBack(to: returnTo)
                self.session = session
                resetStepTracking()
            }
            suspend()
        case .skip:
            moveOn(&session, skipping: true)
        case .abandon:
            // Cannot be done from here, so end rather than leave the user stuck.
            endSession(.abandoned)
        }
    }

    enum MissingTargetResponse: Equatable {
        case wait
        case show
        case stepAside
        case skip
        case abandon
    }

    /// What a step does while its target is not on screen. Runs on every tick, so an answer of
    /// `stepAside` for a card that the next tick shows again repeats many times a second: a note
    /// that can do without its target must stay `show` once it is up.
    static func missingTargetResponse(
        to step: CoachMarkStep, isShowing: Bool, lostFor: TimeInterval, waited: TimeInterval
    ) -> MissingTargetResponse {
        let showsWithoutTarget = step.isTargetOptional && !step.isAction
        if isShowing {
            if showsWithoutTarget { return .show }
            return lostFor >= lostTargetGrace ? .stepAside : .wait
        }

        let timeout = step.isAction
            ? actionTargetTimeout
            : (step.skipsWhenAbsent ? absentTargetTimeout : infoTargetTimeout)
        guard waited >= timeout else {
            // A step that is slow to arrive should not sit on top of the app in the meantime.
            return waited >= dimWhileWaiting ? .stepAside : .wait
        }
        if showsWithoutTarget { return .show }
        return step.isAction ? .abandon : .skip
    }

    /// Finishing a guide is worth remembering however it was started: it is the checkmark in the
    /// guides list. Leaving one early from Settings says nothing, so a replay records nothing else.
    static func recording(
        _ ending: Ending, of session: CoachMarkSession, in state: CoachMarkState
    ) -> CoachMarkState {
        var state = state
        switch (ending, session.mode) {
        case (.completed, _): state.completed.insert(session.guide)
        case (.skipped, .automatic): state.skipped.insert(session.guide)
        case (.skippedAll, .automatic): state.isAutoDisabled = true
        default: break
        }
        return state
    }

    enum ScreenChange: Equatable {
        case same
        case left
        case cameBack
    }

    /// A live target can open another screen. That is the user trying it, not a lost target: the
    /// note waits out of the way for as long as they stay, then moves on when they return.
    static func screenChange(
        of step: CoachMarkStep, shownOn screen: ObjectIdentifier?, top: ObjectIdentifier, didLeave: Bool
    ) -> ScreenChange {
        // A step inside a sheet has `returnTo`: its screen going away means the sheet was closed.
        guard !step.isAction, step.returnTo == nil, let screen else { return .same }
        if top != screen { return .left }
        return didLeave ? .cameBack : .same
    }

    private func isAlertOnTop() -> Bool {
        guard let window = appWindow() else { return false }
        return CoachMarkTargetResolver.topViewController(from: window.rootViewController) is UIAlertController
    }

    static func waitsUnderPicker(_ step: CoachMarkStep, formIsUnderneath: Bool) -> Bool {
        step.touchArea != nil && step.returnTo != nil && formIsUnderneath
    }

    /// True when a screen on top was presented over the step's form, and the form is still there.
    private func isForm(of step: CoachMarkStep, under top: UIViewController, in window: UIWindow) -> Bool {
        guard let area = step.touchArea else { return false }
        var presenter = top.presentingViewController
        while let screen = presenter {
            if CoachMarkTargetResolver.find(area, in: screen.view, within: window) != nil { return true }
            presenter = screen.presentingViewController
        }
        return false
    }

    private func isTransitioning(_ top: UIViewController) -> Bool {
        top.transitionCoordinator != nil || top.navigationController?.transitionCoordinator != nil
    }

    private func isKeyboardUp(in window: UIWindow) -> Bool {
        keyboardTop(in: window) != nil
    }

    private func keyboardTop(in window: UIWindow) -> CGFloat? {
        guard let frame = keyboardFrame, frame.height > 0, frame.minY < window.bounds.maxY else {
            return nil
        }
        return frame.minY
    }

    // MARK: - Presentation

    private func appWindow() -> UIWindow? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.windows.first { !($0 is CoachMarkOverlayWindow) && $0.rootViewController != nil }
    }

    private func present(hole: CGRect?, in window: UIWindow) {
        guard let session else { return }
        let keyboardTop = keyboardTop(in: window)

        // The form's own fields are what a VoiceOver user needs, and the announcement carries the
        // message, so the overlay stays out of the way entirely.
        if UIAccessibility.isVoiceOverRunning, session.step.ownsKeyboard {
            if !hasAnnouncedStep {
                hasAnnouncedStep = true
                UIAccessibility.post(notification: .announcement, argument: session.shownTextKey.localized)
            }
            isShowingStep = true
            suspend()
            return
        }

        guard let overlayWindow = makeOverlayWindowIfNeeded(for: window) else { return }
        let overlay = overlayWindow.overlay
        // The hole is in the app window's space. A rotation, an iPad window resize or the Duo
        // opening changes that window; the overlay must still lie exactly on top of it.
        if overlayWindow.frame != window.frame { overlayWindow.frame = window.frame }
        let area = touchAreaRect(for: session.step, in: window)

        if isShowingStep {
            overlay.show(
                hole: hole, touchable: !session.step.isLookOnly, keyboardTop: keyboardTop, animated: false,
                plain: session.step.isPlain, pulsing: session.step.isAction, area: area,
                waitsForTap: session.step.isAction)
            return
        }

        let wasVisible = !overlayWindow.isHidden && overlay.alpha > 0 && !isFadingOut
        isFadingOut = false
        isShowingStep = true
        configureBubble(overlay, for: session)
        overlay.resetCard()
        overlay.isActive = true
        overlayWindow.isHidden = false
        overlay.show(
            hole: hole, touchable: !session.step.isLookOnly, keyboardTop: keyboardTop, animated: wasVisible,
            plain: session.step.isPlain, pulsing: session.step.isAction, area: area,
            waitsForTap: session.step.isAction)

        if wasVisible {
            crossfadeBubble(overlay)
        } else {
            overlay.layer.removeAllAnimations()
            overlay.bubble.alpha = 1
            overlay.alpha = 0
            UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState]) {
                overlay.alpha = 1
            }
        }
        announce(session, overlay: overlay)
    }

    /// The form around a form step's field, in window coordinates.
    private func touchAreaRect(for step: CoachMarkStep, in window: UIWindow) -> CGRect? {
        guard let area = step.touchArea,
              let top = CoachMarkTargetResolver.topViewController(from: window.rootViewController),
              let view = CoachMarkTargetResolver.find(area, in: top.navigationController?.view ?? top.view, within: window)
        else { return nil }
        return view.convert(view.bounds, to: window).intersection(window.bounds)
    }

    private func crossfadeBubble(_ overlay: CoachMarkOverlayView) {
        overlay.bubble.alpha = 0
        UIView.animate(withDuration: 0.25, delay: 0.1, options: []) { overlay.bubble.alpha = 1 }
    }

    private func announce(_ session: CoachMarkSession, overlay: CoachMarkOverlayView) {
        guard !hasAnnouncedStep else { return }
        hasAnnouncedStep = true
        // Info steps hold the user here, so VoiceOver stays with the card. In an action step it must
        // be able to leave the card and reach the target, which sits in the window underneath.
        overlay.accessibilityViewIsModal = !session.step.isAction
        UIAccessibility.post(notification: .screenChanged, argument: overlay.bubble)
    }

    private func makeOverlayWindowIfNeeded(for window: UIWindow) -> CoachMarkOverlayWindow? {
        if let overlayWindow { return overlayWindow }
        guard let scene = window.windowScene else { return nil }

        let newWindow = CoachMarkOverlayWindow(windowScene: scene)
        newWindow.frame = window.frame
        let bubble = newWindow.overlay.bubble
        bubble.onNext = { [weak self] in self?.nextTapped() }
        bubble.onStop = { [weak self] in self?.stopTapped() }
        newWindow.overlay.onDimTapped = { [weak self] in
            self?.appWindow()?.endEditing(true)
        }
        overlayWindow = newWindow
        return newWindow
    }

    private func nextTapped() {
        guard var session else { return }
        switch Self.nextButtonEffect(for: session.step) {
        case .dismissCard: overlayWindow?.overlay.dismissCard()
        case .advance: moveOn(&session)
        }
    }

    enum NextButtonEffect: Equatable {
        case advance
        case dismissCard
    }

    /// On an action step this button only exists to clear a card that has no free space. Only the
    /// user's real action may move such a step on.
    static func nextButtonEffect(for step: CoachMarkStep) -> NextButtonEffect {
        step.isAction ? .dismissCard : .advance
    }

    enum StopEffect: Equatable {
        /// Ends the guide at once.
        case end
        /// Asks whether to stop this guide or every automatic guide.
        case ask
    }

    /// A guide from Settings was the user's own choice, so Stop just ends it. The intro's Not now
    /// already says which guide. Anywhere else in an automatic guide, Stop asks how far to go.
    static func stopEffect(for session: CoachMarkSession) -> StopEffect {
        session.mode == .automatic && !session.step.isIntro ? .ask : .end
    }

    private func stopTapped() {
        guard let session else { return }
        switch Self.stopEffect(for: session) {
        case .end: endSession(.skipped)
        case .ask: askHowToStop()
        }
    }

    private func askHowToStop() {
        guard let window = appWindow(),
              let top = CoachMarkTargetResolver.topViewController(from: window.rootViewController)
        else { return }
        // The mark steps aside while the question is up, and comes back on Cancel.
        suspend()
        let alert = UIAlertController(
            title: "coachMarks.stop.title".localized, message: "coachMarks.stop.message".localized,
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "coachMarks.stop.thisGuide".localized, style: .default) {
            [weak self] _ in self?.endSession(.skipped)
        })
        alert.addAction(UIAlertAction(title: "coachMarks.stop.allGuides".localized, style: .destructive) {
            [weak self] _ in self?.endSession(.skippedAll)
        })
        alert.addAction(UIAlertAction(title: "coachMarks.stop.cancel".localized, style: .cancel))
        top.present(alert, animated: true)
    }

    private func configureBubble(_ overlay: CoachMarkOverlayView, for session: CoachMarkSession) {
        overlay.bubble.configure(Self.content(for: session))
    }

    static func content(for session: CoachMarkSession) -> CoachMarkBubbleView.Content {
        let step = session.step
        let title = session.guide.titleKey.localized
        if step.isIntro {
            return CoachMarkBubbleView.Content(
                caption: title,
                message: step.textKey.localized,
                nextTitle: "coachMarks.button.start".localized,
                stopTitle: "coachMarks.button.notNow".localized)
        }

        let caption = String(
            format: "coachMarks.caption".localized, title, session.shownPosition, session.shownTotal)
        let isFinalNote = session.isLastStep && !step.isAction

        return CoachMarkBubbleView.Content(
            caption: caption,
            message: session.shownTextKey.localized,
            nextTitle: step.isAction
                ? nil
                : (session.isLastStep ? "coachMarks.button.done" : "coachMarks.button.next").localized,
            stopTitle: isFinalNote ? nil : "coachMarks.button.stop".localized,
            yourTurn: step.isAction ? "coachMarks.badge.yourTurn".localized : nil)
    }

    /// Steps aside without ending the session. The next tick brings it back.
    private func suspend() {
        isShowingStep = false
        settlingRect = nil
        settlingSince = nil
        fadeOut(removingWindow: false)
    }

    private func fadeOut(removingWindow: Bool) {
        guard let overlayWindow else { return }
        let overlay = overlayWindow.overlay
        // Immediately, not after the fade: a mark leaving must not eat the next touch.
        overlay.isActive = false

        let finish = { [weak self, weak overlayWindow] in
            guard let self, let overlayWindow else { return }
            self.isFadingOut = false
            overlayWindow.isHidden = true
            if removingWindow, self.session == nil, self.overlayWindow === overlayWindow {
                self.overlayWindow = nil
            }
        }
        guard !overlayWindow.isHidden, !isFadingOut else {
            if overlayWindow.isHidden { finish() }
            return
        }
        isFadingOut = true
        UIView.animate(
            withDuration: 0.2, delay: 0, options: [.beginFromCurrentState],
            animations: { overlay.alpha = 0 },
            completion: { _ in
                // A new mark may have landed during the fade. It owns the window now.
                if overlay.isActive { return }
                finish()
            })
    }

    // MARK: - Keyboard

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    }

    @objc private func keyboardWillHide() {
        keyboardFrame = nil
    }
}
