//
//  MicroInteractionsTests.swift
//  FinovaTests
//
//  Which moment buzzes how, the calm rules (throttle, outcome wins, typing never shakes), the
//  Reduce Motion switch and the tour's catalog.
//

import XCTest
@testable import Finova

private final class SpyHapticEngine: HapticEngine {
    var played: [HapticPattern] = []
    func play(_ pattern: HapticPattern) { played.append(pattern) }
}

private final class SpyAddFlow: AddTransactionModalFlowDelegate {
    var added = 0
    var updated = 0
    var cards = 0
    func didAddTransaction() { added += 1 }
    func didUpdateTransaction() { updated += 1 }
    func didTapCreateCreditCard() { cards += 1 }
}

final class MicroInteractionsTests: XCTestCase {
    private var spy: SpyHapticEngine!
    private var savedEngine: HapticEngine!
    private var savedClock: (() -> TimeInterval)!
    private var clock: TimeInterval = 1_000

    override func setUp() {
        super.setUp()
        spy = SpyHapticEngine()
        savedEngine = Haptics.engine
        savedClock = Haptics.now
        Haptics.engine = spy
        Haptics.now = { [unowned self] in self.clock }
        Haptics.resetThrottle()
    }

    override func tearDown() {
        Haptics.engine = savedEngine
        Haptics.now = savedClock
        Haptics.resetThrottle()
        super.tearDown()
    }

    // MARK: Folding

    /// A tap on the folded Wallet card's slim bar opens it with one tick.
    func testWalletSlimBarTapTicksOnce() {
        let view = WalletAccountView(walletUuid: "test-wallet-\(UUID().uuidString)", month: 0)
        view.setFolded(true, animated: false)
        XCTAssertTrue(spy.played.isEmpty, "a fold by itself stays silent")
        let bar = try? XCTUnwrap(firstSubview(of: CollapsedCardBar.self, in: view))
        bar?.sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.played, [.selection])
        XCTAssertFalse(view.isFolded)
    }

    /// The arrow on a notification row ("show more" / "show less") gives one tick.
    func testNotificationExpandArrowTicks() {
        let cell = NotificationHistoryCell(style: .default, reuseIdentifier: nil)
        let arrow = firstSubview(of: UIButton.self, in: cell.contentView)
        XCTAssertNotNil(arrow)
        arrow?.sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.played, [.selection])
    }

    private func firstSubview<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        for sub in root.subviews {
            if let match = sub as? T { return match }
            if let match = firstSubview(of: type, in: sub) { return match }
        }
        return nil
    }

    // MARK: Event → feel

    func testEveryEventHasItsPattern() {
        XCTAssertEqual(HapticEvent.selection.pattern, .selection)
        XCTAssertEqual(HapticEvent.tap.pattern, .impact(.light, intensity: 0.7))
        XCTAssertEqual(HapticEvent.longPress.pattern, .impact(.medium, intensity: 1))
        XCTAssertEqual(HapticEvent.saved.pattern, .notification(.success))
        XCTAssertEqual(HapticEvent.deleted.pattern, .impact(.rigid, intensity: 0.8))
        XCTAssertEqual(HapticEvent.invalidInput.pattern, .notification(.error))
        XCTAssertEqual(HapticEvent.warning.pattern, .notification(.warning))
    }

    func testOnlyResultsAreOutcomes() {
        let outcomes = HapticEvent.allCases.filter(\.isOutcome)
        XCTAssertEqual(Set(outcomes), [.saved, .deleted, .invalidInput, .warning])
    }

    // MARK: Calm rules

    func testTheSameEventTwiceInARowPlaysOnce() {
        Haptics.play(.selection)
        clock += 0.05
        Haptics.play(.selection)
        XCTAssertEqual(spy.played, [.selection])

        clock += 0.05  // 0.1 s after the first
        Haptics.play(.selection)
        XCTAssertEqual(spy.played, [.selection, .selection])
    }

    func testThreeInvalidFieldsOnOneSaveBuzzOnce() {
        let fields = (0..<3).map { _ in Input(type: .normal, placeholder: "x") }
        fields.forEach { $0.setError(true, nudge: true) }
        XCTAssertEqual(spy.played, [.notification(.error)])
    }

    func testAnOutcomeIsNotBlurredByATapRightAfterIt() {
        Haptics.play(.saved)
        clock += 0.1
        Haptics.play(.selection)
        XCTAssertEqual(spy.played, [.notification(.success)])

        clock += 0.2  // 0.3 s after the outcome
        Haptics.play(.selection)
        XCTAssertEqual(spy.played, [.notification(.success), .selection])
    }

    func testAnOutcomeRightAfterATapStillPlays() {
        Haptics.play(.tap)
        Haptics.play(.saved)
        XCTAssertEqual(spy.played, [.impact(.light, intensity: 0.7), .notification(.success)])
    }

    func testPlayFromABackgroundThreadLandsOnMain() {
        let done = expectation(description: "played")
        DispatchQueue.global().async { Haptics.play(.deleted) }
        DispatchQueue.main.async {
            DispatchQueue.main.async { done.fulfill() }
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(spy.played, [.impact(.rigid, intensity: 0.8)])
    }

    // MARK: Components

    func testAnErrorSetWhileTypingNeverBuzzes() {
        let input = Input(type: .normal, placeholder: "x")
        input.setError(true)
        input.setError(false)
        input.setError(true)
        XCTAssertTrue(spy.played.isEmpty)
    }

    func testClearingAnErrorWithNudgeIsQuiet() {
        let input = Input(type: .normal, placeholder: "x")
        input.setError(false, nudge: true)
        XCTAssertTrue(spy.played.isEmpty)
    }

    func testTheTypeChipTicksOnlyWhenItChanges() {
        let chip = TransactionTypeSelector(transactionType: .income)
        chip.simulateTap()
        XCTAssertEqual(spy.played, [.selection])

        chip.variant = .selected
        clock += 1
        chip.simulateTap()
        XCTAssertEqual(spy.played, [.selection], "tapping the chip already chosen stays quiet")
    }

    func testTheEyeGivesALightTap() {
        HideValuesButton(style: .onCard).playToggleFeedback()
        XCTAssertEqual(spy.played, [.impact(.light, intensity: 0.7)])
    }

    // MARK: Saved

    func testTheSaveSheetBuzzesOnlyAfterTheWriteLanded() {
        let flow = SpyAddFlow()
        let sheet = ViewControllersFactory().makeAddTransactionModalViewController(flowDelegate: flow)
        XCTAssertTrue(spy.played.isEmpty, "opening the sheet is quiet")

        sheet.flowDelegate?.didAddTransaction()
        XCTAssertEqual(spy.played, [.notification(.success)])
        XCTAssertEqual(flow.added, 1)

        clock += 1
        sheet.flowDelegate?.didUpdateTransaction()
        XCTAssertEqual(flow.updated, 1)

        sheet.flowDelegate?.didTapCreateCreditCard()
        XCTAssertEqual(flow.cards, 1)
        XCTAssertEqual(spy.played.count, 2, "opening the card form is not a save")
    }

    func testInstallingTwiceWrapsOnce() {
        let flow = SpyAddFlow()
        let sheet = ViewControllersFactory().makeAddTransactionModalViewController(flowDelegate: flow)
        SaveFeedbackFlowDelegate.install(on: sheet)
        sheet.flowDelegate?.didAddTransaction()
        XCTAssertEqual(spy.played.count, 1)
        XCTAssertEqual(flow.added, 1)
    }

    // MARK: Reduce Motion

    func testReduceMotionPicksTheCalmStyle() {
        XCTAssertEqual(MotionStyle.current(reduceMotion: true), .reduced)
        XCTAssertEqual(MotionStyle.current(reduceMotion: false), .full)
    }

    func testReducedPressLeavesTheViewWhereItIs() {
        let view = UIView()
        view.alpha = 0.6
        view.microPressDown(style: .reduced)
        XCTAssertEqual(view.transform, .identity)
        XCTAssertEqual(view.alpha, 0.6, accuracy: 0.001, "alpha belongs to the caller")
    }

    func testMotionsStayShort() {
        XCTAssertLessThanOrEqual(MicroInteraction.shakeDuration, 0.3)
        XCTAssertEqual(MicroInteraction.shakeOffsets.last, 0, "the shake ends where it started")
    }

    // MARK: Tour

    func testTheTourOnlyShowsOnInternalBuilds() {
        XCTAssertTrue(InternalBuild.isTestFlight(receiptURL: URL(fileURLWithPath: "/a/StoreKit/sandboxReceipt")))
        XCTAssertFalse(InternalBuild.isTestFlight(receiptURL: URL(fileURLWithPath: "/a/StoreKit/receipt")))
        XCTAssertFalse(InternalBuild.isTestFlight(receiptURL: nil))
    }

    func testEveryTourPageHasWordsInBothLanguages() throws {
        let items = MicroInteractionCatalog.items
        XCTAssertEqual(Set(items.map(\.id)).count, items.count, "ids are unique")

        var keys = items.flatMap { [$0.titleKey, $0.descriptionKey, $0.whereKey] }
        keys += HapticEvent.allCases.map { MicroInteractionCatalog.hapticKey($0) }
        keys.append(MicroInteractionCatalog.hapticKey(nil))

        for language in ["en", "pt-BR"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "<missing>", table: nil)
                XCTAssertNotEqual(value, "<missing>", "\(key) in \(language)")
            }
        }
    }
}
