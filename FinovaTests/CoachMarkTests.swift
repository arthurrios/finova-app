//
//  CoachMarkTests.swift
//  FinovaTests
//
//  The promises the guides make: a new user is guided, an existing user is never interrupted, and a
//  replay changes nothing in the ledger.
//

import UIKit
import XCTest

@testable import Finova

final class CoachMarkGatingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var store: CoachMarkStateStore!
    private let suiteName = "CoachMarkGatingTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        store = CoachMarkStateStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var empty: CoachMarkFacts { CoachMarkFacts() }

    private func enrolledState() -> CoachMarkState {
        CoachMarkGating.enrolling(CoachMarkState(), facts: empty)
    }

    // MARK: - New user

    func testNewUserIsEnrolledAndStartsWithSalary() {
        let state = enrolledState()
        XCTAssertEqual(state.isEnrolled, true)
        XCTAssertEqual(
            CoachMarkGating.nextAutomaticGuide(state: state, facts: empty), .salaryAndExpenses)
    }

    func testChainLeadsFromSalaryToBudgetToAllocationsThenEnds() {
        let state = enrolledState()
        var facts = CoachMarkFacts(hasRecurringTransaction: true, hasAnyTransaction: true)
        XCTAssertEqual(CoachMarkGating.nextAutomaticGuide(state: state, facts: facts), .firstBudget)

        facts.hasAnyBudget = true
        XCTAssertEqual(CoachMarkGating.nextAutomaticGuide(state: state, facts: facts), .allocations)

        facts.hasAnyAllocation = true
        XCTAssertNil(CoachMarkGating.nextAutomaticGuide(state: state, facts: facts))
    }

    func testSavingTheFirstBudgetDoesNotEndTheUsersOwnChain() {
        // Enrollment is decided once. Recomputing it on data would treat the new user as an old one.
        let state = enrolledState()
        let afterBudget = CoachMarkGating.enrolling(
            state, facts: CoachMarkFacts(hasAnyBudget: true))
        XCTAssertEqual(afterBudget.isEnrolled, true)
    }

    func testAUserWithABudgetButNoIncomeStillGetsTheSalaryGuide() {
        var state = enrolledState()
        state.completed = [.firstBudget]
        let facts = CoachMarkFacts(hasAnyBudget: true, hasBudgetThisMonth: true)
        XCTAssertEqual(
            CoachMarkGating.nextAutomaticGuide(state: state, facts: facts), .salaryAndExpenses)
    }

    func testSkippingSalaryStillOffersTheBudgetWithNoSuggestionText() {
        var state = enrolledState()
        state.skipped = [.salaryAndExpenses]
        XCTAssertEqual(CoachMarkGating.nextAutomaticGuide(state: state, facts: empty), .firstBudget)
        let form = CoachMarkGuides.steps(for: .firstBudget, facts: empty, mode: .automatic)
            .first { $0.target == .budgetsForm }
        XCTAssertEqual(form?.textKey, "coachMarks.firstBudget.form")
    }

    func testAllocationsGuideWaitsForABudget() {
        var state = enrolledState()
        state.skipped = [.salaryAndExpenses, .firstBudget]
        XCTAssertNil(CoachMarkGating.nextAutomaticGuide(state: state, facts: empty))
    }

    // MARK: - Existing user

    func testExistingUserIsNeverEnrolled() {
        for facts in [
            CoachMarkFacts(hasAnyBudget: true),
            CoachMarkFacts(hasAnyAllocation: true),
            CoachMarkFacts(hasAnyTransaction: true),
            CoachMarkFacts(hasCreditCard: true),
        ] {
            let state = CoachMarkGating.enrolling(CoachMarkState(), facts: facts)
            XCTAssertEqual(state.isEnrolled, false)
            XCTAssertTrue(CoachMarkGating.isPermanentlyQuiet(state))
            XCTAssertNil(CoachMarkGating.nextAutomaticGuide(state: state, facts: facts))
        }
    }

    func testExistingUserStaysQuietEvenIfTheirDataGoesAway() {
        let state = CoachMarkGating.enrolling(
            CoachMarkState(), facts: CoachMarkFacts(hasAnyTransaction: true))
        let later = CoachMarkGating.enrolling(state, facts: empty)
        XCTAssertEqual(later.isEnrolled, false)
        XCTAssertNil(CoachMarkGating.nextAutomaticGuide(state: later, facts: empty))
    }

    // MARK: - New month and reinstall

    func testNewMonthWithoutABudgetDoesNotRestartTheGuide() {
        let lastMonthsBudget = CoachMarkFacts(hasAnyBudget: true, hasBudgetThisMonth: false)
        XCTAssertTrue(CoachMarkGating.isSetupDone(.firstBudget, facts: lastMonthsBudget))

        var state = enrolledState()
        state.completed = [.salaryAndExpenses, .allocations]
        XCTAssertNil(CoachMarkGating.nextAutomaticGuide(state: state, facts: lastMonthsBudget))
    }

    func testReinstallWithDataStartsNoGuide() {
        // A reinstall loses the defaults, so this is a blank state meeting a full ledger.
        let facts = CoachMarkFacts(hasAnyBudget: true, hasAnyTransaction: true)
        store.clear(uid: "user")
        let state = CoachMarkGating.enrolling(store.load(uid: "user"), facts: facts)
        XCTAssertNil(CoachMarkGating.nextAutomaticGuide(state: state, facts: facts))
    }

    func testLosingDataDoesNotRestartACompletedGuide() {
        var state = enrolledState()
        state.completed.insert(.salaryAndExpenses)
        XCTAssertEqual(CoachMarkGating.nextAutomaticGuide(state: state, facts: empty), .firstBudget)
    }

    // MARK: - Skipping

    func testSkipAllStopsEveryAutomaticGuide() {
        var state = enrolledState()
        state.isAutoDisabled = true
        XCTAssertTrue(CoachMarkGating.isPermanentlyQuiet(state))
        XCTAssertNil(CoachMarkGating.nextAutomaticGuide(state: state, facts: empty))
    }

    func testSkipEndsOneGuideAndTheChainGoesOn() {
        var state = enrolledState()
        state.skipped.insert(.salaryAndExpenses)
        XCTAssertEqual(CoachMarkGating.nextAutomaticGuide(state: state, facts: empty), .firstBudget)
    }

    func testAGuideTheUserKeepsLeavingStopsOffering() {
        var state = enrolledState()
        state.autoStarts[.salaryAndExpenses] = CoachMarkGating.maxAutoStarts - 1
        XCTAssertEqual(
            CoachMarkGating.nextAutomaticGuide(state: state, facts: empty), .salaryAndExpenses)

        state.autoStarts[.salaryAndExpenses] = CoachMarkGating.maxAutoStarts
        XCTAssertNotEqual(
            CoachMarkGating.nextAutomaticGuide(state: state, facts: empty), .salaryAndExpenses)
    }

    func testOnlyTheSetupChainIsAutomatic() {
        XCTAssertEqual(
            CoachMarkGuideID.automaticChain, [.salaryAndExpenses, .firstBudget, .allocations])
    }

    // MARK: - Per-user state

    func testStateIsPerUser() {
        var first = CoachMarkState()
        first.isEnrolled = true
        first.isAutoDisabled = true
        first.completed = [.firstBudget]
        store.save(first, uid: "first")

        XCTAssertEqual(store.load(uid: "first"), first)
        XCTAssertEqual(store.load(uid: "second"), CoachMarkState())
    }

    func testStateSurvivesLogOutAndBackIn() {
        var state = enrolledState()
        state.completed = [.firstBudget]
        state.autoStarts = [.firstBudget: 1]
        store.save(state, uid: "user")

        // Signing out removes the local user, not this key. A fresh store reads the same defaults.
        let reloaded = CoachMarkStateStore(defaults: defaults).load(uid: "user")
        XCTAssertEqual(reloaded, state)
    }

    func testCorruptStateIsABlankState() {
        defaults.set(Data("nonsense".utf8), forKey: "coachMarks.state.user")
        XCTAssertEqual(store.load(uid: "user"), CoachMarkState())
    }
}

final class CoachMarkGuideTests: XCTestCase {
    private let everything = CoachMarkFacts(
        hasAnyBudget: true, hasBudgetThisMonth: true, hasAnyAllocation: true,
        hasAllocationThisMonth: true, hasRecurringTransaction: true, hasAnyTransaction: true,
        hasCreditCard: true, hasOtherWallets: true, group: .member)

    private static let saveEvents: [CoachMarkEvent] = [
        .budgetSaved, .allocationSaved, .transactionSaved, .creditCardSaved, .groupCreated,
    ]

    private func writesData(_ step: CoachMarkStep) -> Bool {
        Self.saveEvents.contains { step.kind == .action(until: .event($0)) }
    }

    // MARK: - Replay

    func testReplayOnAUserWithDataNeverAsksThemToSave() {
        for guide in CoachMarkGuideID.allCases {
            let steps = CoachMarkGuides.steps(for: guide, facts: everything, mode: .replay)
            XCTAssertFalse(steps.contains(where: writesData), "\(guide) asks to save")
            XCTAssertFalse(steps.isEmpty)
        }
    }

    func testReplayOnANewUserAsksForTheRealAction() {
        let steps = CoachMarkGuides.steps(
            for: .firstBudget, facts: CoachMarkFacts(), mode: .replay)
        XCTAssertTrue(steps.contains(where: writesData))
    }

    func testAllSetCardOnlyEndsTheAutomaticChain() {
        func lastTarget(_ mode: CoachMarkRunMode) -> CoachMarkTarget? {
            CoachMarkGuides.steps(for: .allocations, facts: CoachMarkFacts(), mode: mode)
                .last?.target
        }
        XCTAssertNil(lastTarget(.automatic))
        XCTAssertNotNil(lastTarget(.replay))
    }

    // MARK: - Groups and the new screens

    private let groupFacts = [
        CoachMarkFacts(canCreateGroup: true), CoachMarkFacts(group: .member),
        CoachMarkFacts(group: .limited), CoachMarkFacts(group: .limited, canAddInGroup: true),
    ]

    private func ids(_ guide: CoachMarkGuideID, _ facts: CoachMarkFacts) -> [String] {
        CoachMarkGuides.steps(for: guide, facts: facts, mode: .replay).map(\.id)
    }

    func testTheGroupGuideFitsWhatThePersonCanDo() {
        XCTAssertEqual(ids(.familyGroup, CoachMarkFacts()), ["open", "createPlan"])
        XCTAssertEqual(
            ids(.familyGroup, CoachMarkFacts(canCreateGroup: true)),
            ["open", "create", "name", "place", "copy", "save", "note"])
        XCTAssertEqual(
            ids(.familyGroup, CoachMarkFacts(group: .member, canCreateGroup: true)),
            ["open", "spaces", "info", "people"])
        XCTAssertEqual(
            ids(.familyGroup, CoachMarkFacts(group: .limited)),
            ["monthFace", "memberCard", "memberLimits", "monthFace", "memberSpace"])
        XCTAssertTrue(ids(.familyGroup, CoachMarkFacts(group: .limited, canAddInGroup: true)).contains("memberAdd"))
        XCTAssertTrue(ids(.familyGroup, CoachMarkFacts(group: .limited, canAddInGroup: true)).contains("memberMoney"))
    }

    func testAllWalletsShowsTheViewOrHowToGetIt() {
        XCTAssertEqual(ids(.allWallets, CoachMarkFacts()), ["open", "new"])
        let steps = CoachMarkGuides.steps(for: .allWallets, facts: CoachMarkFacts(hasOtherWallets: true), mode: .replay)
        XCTAssertEqual(
            steps.map(\.id),
            ["monthFace", "switcher", "card", "transactions", "budget", "add", "count", "views"])
        // The chip's menu opens under the guide, so a touch there would reach nothing.
        XCTAssertTrue(steps.filter { $0.target == .dashboardAccounts }.allSatisfy(\.isLookOnly))
    }

    /// Most people have only the main account, so nothing about wallets may hold these guides up.
    func testStepsAboutWalletsPassWhenThereIsOnlyTheMainAccount() {
        let some: [(CoachMarkGuideID, [String])] = [
            (.dashboardTour, ["hide", "search", "switcher"]), (.budgetHistory, ["switcher"]),
            (.creditCard, ["account"]), (.firstTransaction, ["wallet"]), (.wallets, ["rename", "total", "income", "transfer", "linked"]),
        ]
        for (guide, names) in some {
            let steps = CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(), mode: .replay)
            for name in names {
                XCTAssertEqual(steps.first { $0.id == name }?.skipsWhenAbsent, true, "\(guide) \(name)")
            }
        }
    }

    func testClosingAGroupSheetReturnsToTheNameThatOpensIt() {
        for facts in groupFacts {
            let steps = CoachMarkGuides.steps(for: .familyGroup, facts: facts, mode: .replay)
            for step in steps {
                guard let returnTo = step.returnTo else { continue }
                XCTAssertTrue(steps.contains { $0.id == returnTo }, step.id)
            }
        }
    }

    func testSomeoneWhoSeesPartOfAGroupGetsOnlyTheGuidesThatWorkThere() {
        XCTAssertEqual(CoachMarkGuideID.available(for: CoachMarkFacts(group: .limited)), [.familyGroup])
        XCTAssertEqual(
            CoachMarkGuideID.available(for: CoachMarkFacts(group: .limited, canAddInGroup: true)),
            [.familyGroup, .firstTransaction])
        for facts in [CoachMarkFacts(), everything] {
            XCTAssertEqual(CoachMarkGuideID.available(for: facts), CoachMarkGuideID.allCases)
        }
    }

    func testAStepThatWaitsForATapIsNeverLookOnly() {
        for guide in CoachMarkGuideID.allCases {
            for facts in [CoachMarkFacts(), everything] + groupFacts {
                let stuck = CoachMarkGuides.steps(for: guide, facts: facts, mode: .replay)
                    .filter { $0.isAction && $0.isLookOnly }
                XCTAssertTrue(stuck.isEmpty, "\(guide)")
            }
        }
    }

    // MARK: - Step rules

    func testBudgetFormNamesTheSuggestionOnlyWhenThereIsIncome() {
        func formKey(_ facts: CoachMarkFacts) -> String? {
            CoachMarkGuides.steps(for: .firstBudget, facts: facts, mode: .automatic)
                .first { $0.target == .budgetsForm }?.textKey
        }
        XCTAssertEqual(formKey(CoachMarkFacts()), "coachMarks.firstBudget.form")
        XCTAssertEqual(
            formKey(CoachMarkFacts(hasIncomeThisMonth: true)),
            "coachMarks.firstBudget.formWithIncome")
    }

    func testEverySaveStepAdvancesOnlyOnItsEvent() {
        let steps = CoachMarkGuides.steps(
            for: .firstBudget, facts: CoachMarkFacts(), mode: .automatic)
        var session = CoachMarkSession(guide: .firstBudget, mode: .automatic, steps: steps)
        XCTAssertEqual(session.step.id, "intro")
        XCTAssertTrue(session.advance())
        XCTAssertTrue(session.advance())
        XCTAssertEqual(session.step.id, "form")

        XCTAssertFalse(session.isSatisfied(by: .transactionSaved))
        XCTAssertTrue(session.isSatisfied(by: .budgetSaved))
    }

    func testClosingASheetUnsavedReturnsToTheButtonThatOpenedIt() {
        let steps = CoachMarkGuides.steps(
            for: .allocations, facts: CoachMarkFacts(hasAnyBudget: true), mode: .automatic)
        var session = CoachMarkSession(guide: .allocations, mode: .automatic, steps: steps)
        while session.step.id != "category" { XCTAssertTrue(session.advance()) }

        session.goBack(to: session.step.returnTo ?? "")
        XCTAssertEqual(session.step.id, "add")
    }

    func testAdvancingPastTheLastStepFinishes() {
        var session = CoachMarkSession(
            guide: .budgetHistory, mode: .replay,
            steps: CoachMarkGuides.steps(
                for: .budgetHistory, facts: CoachMarkFacts(), mode: .replay))
        while !session.isLastStep { XCTAssertTrue(session.advance()) }
        XCTAssertFalse(session.advance())
    }

    func testCounterLeavesOutStepsThatWereSkipped() {
        let steps = CoachMarkGuides.steps(
            for: .dashboardTour, facts: CoachMarkFacts(), mode: .replay)
        var session = CoachMarkSession(guide: .dashboardTour, mode: .replay, steps: steps)
        XCTAssertTrue(session.skipStep())
        XCTAssertEqual(session.shownPosition, 1)
        XCTAssertEqual(session.shownTotal, steps.count - 1)

        XCTAssertTrue(session.advance())
        XCTAssertEqual(session.shownPosition, 2)
    }

    // MARK: - Sheets

    private var allSteps: [CoachMarkStep] {
        CoachMarkGuideID.allCases.flatMap { guide in
            CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(), mode: .automatic)
                + CoachMarkGuides.steps(for: guide, facts: everything, mode: .replay)
        }
    }

    func testAControlInsideASheetKeepsItsHighlight() {
        let mode = allSteps.first { $0.target == .transactionMode }
        XCTAssertEqual(mode?.isPlain, false)
    }

    func testNothingElseIsPlain() {
        let others = allSteps.filter { $0.isPlain && !$0.ownsKeyboard }
        XCTAssertTrue(others.isEmpty)
        XCTAssertEqual(allSteps.first { $0.target == .budgetsForm }?.isPlain, false)
    }

    func testOnlyFormStepsOwnTheKeyboard() {
        for guide in CoachMarkGuideID.allCases {
            for step in CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(), mode: .automatic)
            where step.ownsKeyboard {
                XCTAssertTrue(writesData(step) || step.returnTo != nil, "\(guide).\(step.id)")
            }
        }
    }

    // MARK: - Text

    func testEveryFormStepKeepsItsWholeFormReachable() {
        // Save refuses an empty field, so the user must be able to reach every field on the Save step.
        let forms: [(CoachMarkGuideID, CoachMarkTarget)] = [
            (.salaryAndExpenses, .transactionSheet), (.firstTransaction, .transactionSheet),
            (.allocations, .allocationSheet), (.creditCard, .addCardForm),
        ]
        for (guide, form) in forms {
            let steps = CoachMarkGuides.steps(
                for: guide, facts: CoachMarkFacts(hasAnyBudget: true, hasBudgetThisMonth: true), mode: .replay)
                .filter { $0.returnTo == "add" }
            XCTAssertTrue(steps.contains { $0.id == "save" }, "\(guide)")
            for step in steps { XCTAssertEqual(step.touchArea, form, "\(guide).\(step.id)") }
        }
    }

    func testEveryStepHasTextInBothLanguages() throws {
        var keys = CoachMarkGuideID.allCases.flatMap { [$0.titleKey, $0.subtitleKey] }
        keys += ["next", "done", "stop", "start", "notNow", "gotIt"].map { "coachMarks.button.\($0)" }
        keys += ["title", "message", "thisGuide", "allGuides", "cancel"].map { "coachMarks.stop.\($0)" }
        keys.append("coachMarks.badge.yourTurn")
        for guide in CoachMarkGuideID.allCases {
            for facts in [CoachMarkFacts(), CoachMarkFacts(hasIncomeThisMonth: true), everything] + groupFacts {
                for mode in [CoachMarkRunMode.automatic, .replay] {
                    keys += CoachMarkGuides.steps(for: guide, facts: facts, mode: mode).map(\.textKey)
                }
            }
        }

        let bundle = Bundle(for: CoachMarkCenter.self)
        for language in ["en", "pt-BR"] {
            let path = try XCTUnwrap(bundle.path(forResource: language, ofType: "lproj"))
            let localized = try XCTUnwrap(Bundle(path: path))
            for key in Set(keys) {
                let value = localized.localizedString(forKey: key, value: "MISSING", table: nil)
                XCTAssertNotEqual(value, "MISSING", "\(language): \(key)")
            }
        }
    }

    func testNoGuideMentionsWhatThisVersionDoesNotHave() throws {
        let bundle = Bundle(for: CoachMarkCenter.self)
        // Statements come in as PDF only, and no bank connects by itself.
        let forbidden = ["csv", "excel", "open finance"]
        for language in ["en", "pt-BR"] {
            let path = try XCTUnwrap(bundle.path(forResource: language, ofType: "lproj"))
            let localized = try XCTUnwrap(Bundle(path: path))
            for guide in CoachMarkGuideID.allCases {
                for step in CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(), mode: .automatic)
                    + CoachMarkGuides.steps(for: guide, facts: everything, mode: .replay) {
                    let text = localized.localizedString(forKey: step.textKey, value: nil, table: nil)
                        .lowercased()
                    for word in forbidden {
                        XCTAssertFalse(text.contains(word), "\(step.textKey) says \(word)")
                    }
                }
            }
        }
    }
}

final class CoachMarkOverlayTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    private let small = CGRect(x: 0, y: 0, width: 320, height: 568)
    private let safe = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
    private let size = CGSize(width: 370, height: 120)

    // MARK: - Touches

    private func makeOverlay(hole: CGRect?, touchable: Bool) -> CoachMarkOverlayView {
        let overlay = CoachMarkOverlayView(frame: bounds)
        overlay.bubble.configure(
            .init(caption: "Guide · 1/3", message: "Message", nextTitle: nil, stopTitle: "Stop"))
        overlay.isActive = true
        overlay.show(hole: hole, touchable: touchable, keyboardTop: nil, animated: false)
        overlay.layoutIfNeeded()
        return overlay
    }

    func testActionStepLetsOnlyTheTargetTakeTouches() {
        let hole = CGRect(x: 170, y: 700, width: 60, height: 60)
        let overlay = makeOverlay(hole: hole, touchable: true)

        XCTAssertNil(overlay.hitTest(CGPoint(x: hole.midX, y: hole.midY), with: nil))
        XCTAssertTrue(overlay.hitTest(CGPoint(x: 20, y: 300), with: nil) === overlay)
    }

    func testInfoStepHoleTakesNoTouches() {
        let hole = CGRect(x: 170, y: 700, width: 60, height: 60)
        let overlay = makeOverlay(hole: hole, touchable: false)
        XCTAssertTrue(overlay.hitTest(CGPoint(x: hole.midX, y: hole.midY), with: nil) === overlay)
    }

    func testPlainStepDrawsNothingButStillTakesTouches() {
        let sheet = CGRect(x: 0, y: 400, width: 402, height: 474)
        let overlay = CoachMarkOverlayView(frame: bounds)
        overlay.isActive = true
        overlay.show(hole: sheet, touchable: true, keyboardTop: nil, animated: false, plain: true)
        overlay.layoutIfNeeded()

        XCTAssertFalse(overlay.isDimVisible)
        XCTAssertFalse(overlay.isRingVisible)
        XCTAssertNil(overlay.hitTest(CGPoint(x: 200, y: 600), with: nil))
        XCTAssertTrue(overlay.hitTest(CGPoint(x: 20, y: 20), with: nil) === overlay)
    }

    func testNormalStepKeepsDimAndRing() {
        let overlay = makeOverlay(hole: CGRect(x: 170, y: 700, width: 60, height: 60), touchable: true)
        XCTAssertTrue(overlay.isDimVisible)
        XCTAssertTrue(overlay.isRingVisible)
    }

    func testPlainStepCardNeverCoversTheSheet() throws {
        let sheet = CGRect(x: 0, y: 400, width: 402, height: 474)
        let bubble = try XCTUnwrap(
            CoachMarkLayout.bubbleFrame(
                size: size, hole: sheet, bounds: bounds, safeArea: safe, keyboardTop: nil,
                mayCoverHole: false))
        XCTAssertFalse(bubble.intersects(sheet))

        let tall = CGRect(x: 0, y: 90, width: 402, height: 784)
        XCTAssertNil(
            CoachMarkLayout.bubbleFrame(
                size: size, hole: tall, bounds: bounds, safeArea: safe, keyboardTop: nil,
                mayCoverHole: false))
    }

    private func makeTallSheetOverlay(keyboardTop: CGFloat? = nil) -> CoachMarkOverlayView {
        let overlay = CoachMarkOverlayView(frame: bounds)
        overlay.bubble.configure(
            .init(caption: "Guide · 1/3", message: "Message", nextTitle: nil, stopTitle: "Stop"))
        overlay.isActive = true
        overlay.show(
            hole: bounds, touchable: true, keyboardTop: keyboardTop, animated: false, plain: true)
        overlay.layoutIfNeeded()
        return overlay
    }

    func testCardWithNoRoomIsStillShownOnce() {
        let overlay = makeTallSheetOverlay()
        XCTAssertFalse(overlay.bubble.isHidden)
        XCTAssertEqual(overlay.bubble.frame.midY, bounds.midY, accuracy: 60)
        let point = CGPoint(x: overlay.bubble.frame.midX, y: overlay.bubble.frame.midY)
        XCTAssertNotNil(overlay.hitTest(point, with: nil))
    }

    func testGotItClearsTheSheetForTheRestOfTheStep() {
        let overlay = makeTallSheetOverlay()
        let point = CGPoint(x: overlay.bubble.frame.midX, y: overlay.bubble.frame.midY)

        overlay.dismissCard()
        overlay.show(hole: bounds, touchable: true, keyboardTop: nil, animated: false, plain: true)

        XCTAssertTrue(overlay.bubble.isHidden)
        XCTAssertNil(overlay.hitTest(point, with: nil))
    }

    func testNextStepBringsTheCardBack() {
        let overlay = makeTallSheetOverlay()
        overlay.dismissCard()
        overlay.resetCard()
        overlay.layoutBubble(animated: false)
        XCTAssertFalse(overlay.bubble.isHidden)
    }

    func testCardStaysHiddenWhileTypingInASheetWithNoRoom() {
        XCTAssertTrue(makeTallSheetOverlay(keyboardTop: 540).bubble.isHidden)
    }

    private func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { subview -> [UIButton] in
            if let button = subview as? UIButton { return button.isHidden ? [] : [button] }
            return buttons(in: subview)
        }
    }

    private func layOutCard(
        width: CGFloat, stop: String? = "Parar", next: String?, yourTurn: String? = nil
    ) -> CoachMarkBubbleView {
        let bubble = CoachMarkBubbleView()
        bubble.configure(
            .init(caption: "Primeiro orçamento · 1/3", message: "Mensagem", nextTitle: next,
                  stopTitle: stop, yourTurn: yourTurn))
        bubble.frame = CGRect(origin: .zero, size: bubble.fittingSize(width: width))
        bubble.layoutIfNeeded()
        return bubble
    }

    func testEveryCardButtonIsARealButtonWithAFullTapTarget() {
        let bubble = layOutCard(width: 370, next: "Próximo")
        let found = buttons(in: bubble)
        XCTAssertEqual(found.count, 2)
        for button in found {
            XCTAssertNotNil(button.configuration?.baseBackgroundColor)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
    }

    func testNextOutranksTheQuietButtons() {
        let found = buttons(in: layOutCard(width: 370, next: "Próximo"))
        let next = found.first { $0.configuration?.title == "Próximo" }
        let skip = found.first { $0.configuration?.title == "Parar" }
        XCTAssertEqual(next?.configuration?.baseBackgroundColor, Colors.accentFill)
        XCTAssertEqual(skip?.configuration?.baseBackgroundColor, Colors.gray200)
    }

    func testLongestButtonsStayInsideTheCardOnTheNarrowestPhone() {
        let bubble = layOutCard(width: 288, next: "Próximo")
        for button in buttons(in: bubble) {
            let frame = button.convert(button.bounds, to: bubble)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThanOrEqual(frame.maxX, bubble.bounds.width)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
        }
    }

    func testButtonsStackWithoutOverlapWhenARowCannotHoldThem() {
        let bubble = layOutCard(width: 160, stop: "Agora não", next: "Começar")
        let frames = buttons(in: bubble)
            .map { $0.convert($0.bounds, to: bubble) }
            .sorted { $0.minY < $1.minY }
        XCTAssertEqual(frames.count, 2)
        for (upper, lower) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(upper.maxY, lower.minY)
        }
        XCTAssertLessThanOrEqual(frames[1].maxY, bubble.bounds.height)
    }

    func testANearFitLeavesTheRowInsteadOfClipping() {
        XCTAssertTrue(CoachMarkBubbleView.fitsOneRow(buttonWidths: [120, 70, 90], width: 338))
        // 130 + 80 + 110 + 2 gaps is 336, which fits a 338 row only by 2pt.
        XCTAssertFalse(CoachMarkBubbleView.fitsOneRow(buttonWidths: [130, 80, 110], width: 338))
    }

    func testNextKeepsItsTitleWhenAnActionStepLeadsToANote() {
        let bubble = CoachMarkBubbleView()
        bubble.configure(
            .init(caption: "Guide · 2/5", message: "Tap here", nextTitle: nil, stopTitle: "Stop",
                  yourTurn: "Your turn"))
        bubble.frame = CGRect(origin: .zero, size: bubble.fittingSize(width: 370))
        bubble.layoutIfNeeded()

        bubble.configure(
            .init(caption: "Guide · 3/5", message: "Tap here", nextTitle: "Next", stopTitle: "Stop"))
        let size = bubble.fittingSize(width: 370)
        bubble.frame = CGRect(origin: .zero, size: size)
        bubble.layoutIfNeeded()

        let next = buttons(in: bubble).first { $0.configuration?.title == "Next" }
        let fullWidth = next?.sizeThatFits(UIView.layoutFittingExpandedSize).width ?? 0
        XCTAssertGreaterThanOrEqual(next?.frame.width ?? 0, fullWidth - 1)
        XCTAssertEqual(next?.titleLabel?.text, "Next")
    }

    func testASingleButtonCardLooksTheSame() {
        let found = buttons(in: layOutCard(width: 370, next: nil))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.configuration?.baseBackgroundColor, Colors.gray200)
    }

    func testSheetOnTheSmallestPhoneGetsACentredCardWithAWayToClearIt() {
        let phone = CGRect(x: 0, y: 0, width: 320, height: 568)
        let sheet = CGRect(x: 0, y: 60, width: 320, height: 508)
        let overlay = CoachMarkOverlayView(frame: phone)
        overlay.bubble.configure(
            .init(caption: "Salário e despesas principais · 3/4",
                  message: "Preencha nome, categoria, valor e data. Escolha Entrada e salve.",
                  nextTitle: nil, stopTitle: "Parar", yourTurn: "Sua vez 👆"))
        overlay.isActive = true
        overlay.show(hole: sheet, touchable: true, keyboardTop: nil, animated: false, plain: true)
        overlay.layoutIfNeeded()

        XCTAssertFalse(overlay.bubble.isHidden)
        XCTAssertTrue(phone.contains(overlay.bubble.frame))
        let titles = buttons(in: overlay.bubble).compactMap { $0.configuration?.title }
        XCTAssertTrue(titles.contains("Parar"))
        XCTAssertEqual(titles.count, 2)
    }

    func testBubbleIsAlwaysReachable() {
        let overlay = makeOverlay(hole: CGRect(x: 170, y: 700, width: 60, height: 60), touchable: true)
        let center = CGPoint(x: overlay.bubble.frame.midX, y: overlay.bubble.frame.midY)
        let hit = overlay.hitTest(center, with: nil)
        XCTAssertNotNil(hit)
        XCTAssertFalse(hit === overlay)
    }

    func testBetweenStepsEveryTouchGoesThroughSoTheFirstTapOnTheNextControlIsNotLost() {
        let hole = CGRect(x: 170, y: 700, width: 60, height: 60)
        let overlay = makeOverlay(hole: hole, touchable: true)
        overlay.prepareForNextStep()

        XCTAssertNil(overlay.hitTest(CGPoint(x: hole.midX, y: hole.midY), with: nil))
        XCTAssertNil(overlay.hitTest(CGPoint(x: 20, y: 300), with: nil))

        // The next mark landing makes the rule normal again.
        overlay.show(hole: hole, touchable: true, keyboardTop: nil, animated: false)
        XCTAssertTrue(overlay.hitTest(CGPoint(x: 20, y: 300), with: nil) === overlay)
    }

    func testAFormStepLetsEveryFieldOfItsFormTakeTouches() {
        // The Save step rings Save, but a field Save refuses must still be reachable.
        let save = CGRect(x: 16, y: 780, width: 370, height: 48)
        let form = CGRect(x: 0, y: 300, width: 402, height: 574)
        let overlay = CoachMarkOverlayView(frame: bounds)
        overlay.isActive = true
        overlay.show(
            hole: save, touchable: true, keyboardTop: nil, animated: false, area: form, waitsForTap: true)
        overlay.layoutIfNeeded()

        let emptyField = CGPoint(x: 200, y: 420)
        XCTAssertNil(overlay.hitTest(emptyField, with: nil))
        XCTAssertNil(overlay.hitTest(CGPoint(x: save.midX, y: save.midY), with: nil))
        XCTAssertTrue(overlay.hitTest(CGPoint(x: 200, y: 100), with: nil) === overlay)
    }

    private func makeTallActionOverlay() -> CoachMarkOverlayView {
        // The budget form: taller than the room around it, and the step waits for the user's tap.
        let form = CGRect(x: 16, y: 120, width: 370, height: 700)
        let overlay = CoachMarkOverlayView(frame: bounds)
        overlay.bubble.configure(
            .init(caption: "Guide · 2/3", message: "Fill in the budget.", nextTitle: nil, stopTitle: "Stop",
                  yourTurn: "Your turn"))
        overlay.isActive = true
        overlay.show(hole: form, touchable: true, keyboardTop: nil, animated: false, waitsForTap: true)
        overlay.layoutIfNeeded()
        return overlay
    }

    func testACardOnTopOfAnActionTargetOffersGotIt() {
        let overlay = makeTallActionOverlay()
        XCTAssertFalse(overlay.bubble.isHidden)
        XCTAssertTrue(CoachMarkLayout.covers(overlay.bubble.frame, hole: overlay.hole))
        XCTAssertEqual(overlay.bubble.nextButtonTitle, "coachMarks.button.gotIt".localized)
    }

    func testGotItHandsTheWholeTargetBackToTheUser() {
        let overlay = makeTallActionOverlay()
        // A point on the target that the card sits on.
        let shared = overlay.bubble.frame.intersection(overlay.hole ?? .null)
        XCTAssertFalse(shared.isNull)
        let underCard = CGPoint(x: shared.midX, y: shared.midY)
        XCTAssertNotNil(overlay.hitTest(underCard, with: nil))

        overlay.dismissCard()
        XCTAssertTrue(overlay.bubble.isHidden)
        XCTAssertNil(overlay.hitTest(underCard, with: nil))
    }

    func testLayingOutTheGotItCardAgainDoesNotLoop() {
        // Got it used to come off and go back on in each layout pass, and each change asked for one
        // more pass: the app froze.
        let overlay = makeTallActionOverlay()
        overlay.setNeedsLayout()
        overlay.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(overlay.bubble.nextButtonTitle, "coachMarks.button.gotIt".localized)
        XCTAssertFalse(overlay.bubble.isHidden)
    }

    func testAnActionCardBesideItsTargetHasNoGotIt() {
        let overlay = makeOverlay(hole: CGRect(x: 170, y: 700, width: 60, height: 60), touchable: true)
        overlay.show(
            hole: CGRect(x: 170, y: 700, width: 60, height: 60), touchable: true, keyboardTop: nil,
            animated: false, waitsForTap: true)
        XCTAssertFalse(CoachMarkLayout.covers(overlay.bubble.frame, hole: overlay.hole))
        XCTAssertNil(overlay.bubble.nextButtonTitle)
    }

    func testTheOverlayWindowFollowsTheAppWindowSize() throws {
        // Rotation, an iPad window resize or the Duo opening: the hole is in the app window's space.
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = CoachMarkOverlayWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
        window.overlay.frame = window.bounds
        let hole = CGRect(x: 700, y: 300, width: 60, height: 60)
        window.overlay.isActive = true
        window.overlay.show(hole: hole, touchable: true, keyboardTop: nil, animated: false)
        window.isHidden = false
        defer { window.isHidden = true }
        XCTAssertNil(window.hitTest(CGPoint(x: hole.midX, y: hole.midY), with: nil))
    }

    func testAnInactiveOverlayNeverEatsATouch() {
        let overlay = makeOverlay(hole: nil, touchable: false)
        overlay.isActive = false
        XCTAssertNil(overlay.hitTest(CGPoint(x: 100, y: 100), with: nil))
    }

    func testTheWindowPassesATouchInTheHoleToTheAppWindow() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = CoachMarkOverlayWindow(windowScene: scene)
        window.frame = bounds
        window.overlay.frame = bounds
        let hole = CGRect(x: 170, y: 700, width: 60, height: 60)
        window.overlay.isActive = true
        window.overlay.show(hole: hole, touchable: true, keyboardTop: nil, animated: false)
        window.isHidden = false
        defer { window.isHidden = true }

        XCTAssertNil(window.hitTest(CGPoint(x: hole.midX, y: hole.midY), with: nil))
        XCTAssertNotNil(window.hitTest(CGPoint(x: 20, y: 300), with: nil))
        XCTAssertFalse(window.canBecomeKey)
    }

    // MARK: - Glass

    func testHoleReachesAGlassControlThroughRealHitTesting() {
        // The app's own window answers, so the control behind the hole wins the way it does with no
        // overlay. `sendActions` would pass even if the glass had swallowed the touch.
        let host = UIView(frame: bounds)
        let container = UIView(frame: CGRect(x: 170, y: 700, width: 60, height: 60))
        container.applyClearGlass(cornerRadius: 30)
        let button = UIButton(frame: container.bounds)
        container.addSubview(button)
        host.addSubview(container)

        let overlay = makeOverlay(hole: container.frame, touchable: true)
        let point = CGPoint(x: container.frame.midX, y: container.frame.midY)

        XCTAssertNil(overlay.hitTest(point, with: nil))
        XCTAssertTrue(host.hitTest(point, with: nil) === button)
    }

    // MARK: - Layout

    private func frame(
        hole: CGRect?, in bounds: CGRect, keyboardTop: CGFloat? = nil
    ) -> CGRect? {
        CoachMarkLayout.bubbleFrame(
            size: size, hole: hole, bounds: bounds, safeArea: safe, keyboardTop: keyboardTop)
    }

    func testBubbleGoesBelowATargetNearTheTop() throws {
        let hole = CGRect(x: 16, y: 120, width: 370, height: 180)
        let bubble = try XCTUnwrap(frame(hole: hole, in: bounds))
        XCTAssertGreaterThan(bubble.minY, hole.maxY)
    }

    func testBubbleGoesAboveATargetNearTheBottom() throws {
        let hole = CGRect(x: 170, y: 780, width: 60, height: 60)
        let bubble = try XCTUnwrap(frame(hole: hole, in: bounds))
        XCTAssertLessThan(bubble.maxY, hole.minY)
    }

    func testBubbleStaysClearOfTheKeyboard() throws {
        let hole = CGRect(x: 16, y: 120, width: 370, height: 180)
        let bubble = try XCTUnwrap(frame(hole: hole, in: bounds, keyboardTop: 540))
        XCTAssertLessThanOrEqual(bubble.maxY, 540)
    }

    func testBubbleHidesRatherThanCoverAFormBeingTyped() {
        let sheet = CGRect(x: 0, y: 100, width: 402, height: 500)
        XCTAssertNil(frame(hole: sheet, in: bounds, keyboardTop: 600))
    }

    func testBubbleSitsOverATallSheetWhenNothingIsBeingTyped() throws {
        let sheet = CGRect(x: 0, y: 90, width: 402, height: 784)
        let bubble = try XCTUnwrap(frame(hole: sheet, in: bounds))
        XCTAssertEqual(bubble.minY, safe.top + CoachMarkLayout.margin)
    }

    func testCardWithNoTargetIsCentred() throws {
        let bubble = try XCTUnwrap(frame(hole: nil, in: bounds))
        XCTAssertEqual(bubble.midY, (safe.top + bounds.height - safe.bottom) / 2, accuracy: 20)
    }

    func testBubbleFitsOnTheSmallestPhone() throws {
        let hole = CGRect(x: 16, y: 100, width: 288, height: 60)
        let narrow = CGSize(width: 288, height: 150)
        let bubble = try XCTUnwrap(
            CoachMarkLayout.bubbleFrame(
                size: narrow, hole: hole, bounds: small, safeArea: .zero, keyboardTop: nil))
        XCTAssertTrue(small.contains(bubble))
    }

    // MARK: - Finding targets

    func testResolverPicksTheCopyOnScreenAndIgnoresHiddenOnes() {
        let window = UIWindow(frame: bounds)
        let root = UIView(frame: bounds)
        window.addSubview(root)
        let id = CoachMarkTarget.dashboardAdd.rawValue

        let offScreen = UIView(frame: CGRect(x: 500, y: 100, width: 50, height: 50))
        let hidden = UIView(frame: CGRect(x: 10, y: 100, width: 50, height: 50))
        hidden.isHidden = true
        let visible = UIView(frame: CGRect(x: 100, y: 100, width: 50, height: 50))
        [offScreen, hidden, visible].forEach {
            $0.accessibilityIdentifier = id
            root.addSubview($0)
        }

        XCTAssertTrue(
            CoachMarkTargetResolver.find(.dashboardAdd, in: root, within: window) === visible)
        visible.isHidden = true
        XCTAssertNil(CoachMarkTargetResolver.find(.dashboardAdd, in: root, within: window))
    }

    func testResolverSkipsATransparentSubtree() {
        let window = UIWindow(frame: bounds)
        let root = UIView(frame: bounds)
        window.addSubview(root)
        let faded = UIView(frame: bounds)
        faded.alpha = 0
        let child = UIView(frame: CGRect(x: 10, y: 10, width: 50, height: 50))
        child.accessibilityIdentifier = CoachMarkTarget.dashboardAdd.rawValue
        faded.addSubview(child)
        root.addSubview(faded)

        XCTAssertNil(CoachMarkTargetResolver.find(.dashboardAdd, in: root, within: window))
    }

    func testTopScreenIsThePresentedOneNotTheDashboardBehindIt() {
        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        XCTAssertTrue(CoachMarkTargetResolver.topViewController(from: navigation) === root)
    }
}

final class BudgetSuggestionTests: XCTestCase {
    private let month = 1_000
    private let otherMonth = 2_000

    private func transaction(
        amount: Int, type: TransactionType, month: Int, creditCardId: Int? = nil
    ) -> Transaction {
        Transaction(
            data: UITransactionData(
                id: nil, title: "Row", amount: amount, dateTimestamp: month, budgetMonthDate: month,
                isRecurring: nil, hasInstallments: nil, parentTransactionId: nil,
                installmentNumber: nil, totalInstallments: nil, originalAmount: nil,
                creditCardId: creditCardId, category: .salary, type: type))
    }

    func testSumsEveryIncomeOfTheMonth() {
        let rows = [
            transaction(amount: 800_000, type: .income, month: month),
            transaction(amount: 50_000, type: .income, month: month),
        ]
        XCTAssertEqual(BudgetsViewModel.monthlyIncome(of: rows, monthAnchor: month), 850_000)
    }

    func testLeavesOutExpensesOtherMonthsAndCardRefunds() {
        let rows = [
            transaction(amount: 100_000, type: .income, month: month),
            transaction(amount: 30_000, type: .expense, month: month),
            transaction(amount: 900_000, type: .income, month: otherMonth),
            transaction(amount: 20_000, type: .income, month: month, creditCardId: 7),
        ]
        XCTAssertEqual(BudgetsViewModel.monthlyIncome(of: rows, monthAnchor: month), 100_000)
    }

    private func views<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in
            (subview as? T).map { [$0] } ?? views(of: type, in: subview)
        }
    }

    func testHidingValuesAlsoHidesTheSuggestedIncome() throws {
        let wasHidden = ValueVisibilityStore.shared.isHidden
        if wasHidden { ValueVisibilityStore.shared.toggle() }
        defer {
            if ValueVisibilityStore.shared.isHidden != wasHidden {
                ValueVisibilityStore.shared.toggle()
            }
        }

        let view = BudgetsView()
        view.suggestedAmount = { _ in 800_000 }
        view.updateUI(with: [], selectedDate: Date())

        let suggestion = try XCTUnwrap(
            views(of: UIButton.self, in: view).first {
                $0.title(for: .normal)?.contains(800_000.currencyString) == true
            })
        XCTAssertFalse(suggestion.isHidden)

        try XCTUnwrap(views(of: HideValuesButton.self, in: view).first)
            .sendActions(for: .touchUpInside)

        XCTAssertEqual(suggestion.title(for: .normal)?.contains(ValueMask.placeholder), true)
        XCTAssertEqual(suggestion.title(for: .normal)?.contains(800_000.currencyString), false)
    }

    func testNoIncomeSuggestsNothing() {
        XCTAssertEqual(BudgetsViewModel.monthlyIncome(of: [], monthAnchor: month), 0)
    }
}

final class CoachMarkCenterTests: XCTestCase {
    private struct Facts: CoachMarkDataProviding {
        var facts: CoachMarkFacts
        func currentFacts() -> CoachMarkFacts { facts }
    }

    func testTheSetupNeverRemindsInsideAGroup() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "coachMarks.group.\(UUID().uuidString)"))
        let center = CoachMarkCenter(
            store: CoachMarkStateStore(defaults: defaults), dataProvider: GroupFacts(), isInGroup: { true })
        XCTAssertNil(center.setupReminder())
    }

    private struct GroupFacts: CoachMarkDataProviding {
        func currentFacts() -> CoachMarkFacts {
            XCTFail("Inside a group the setup must not even read the ledger")
            return CoachMarkFacts()
        }
    }

    func testEventsWithNoGuideRunningDoNothing() {
        let center = CoachMarkCenter(
            store: CoachMarkStateStore(defaults: UserDefaults(suiteName: "CoachMarkCenterTests")!),
            dataProvider: Facts(facts: CoachMarkFacts()))
        center.post(.budgetSaved)
        XCTAssertNil(center.session)
    }

    func testGotItOnASheetClearsTheCardAndNeverAdvancesTheStep() throws {
        let steps = CoachMarkGuides.steps(
            for: .creditCard, facts: CoachMarkFacts(), mode: .replay)
        let form = try XCTUnwrap(steps.first { $0.target == .addCardSave })
        XCTAssertEqual(CoachMarkCenter.nextButtonEffect(for: form), .dismissCard)

        let note = try XCTUnwrap(steps.last)
        XCTAssertEqual(CoachMarkCenter.nextButtonEffect(for: note), .advance)
    }

    func testAnOptionalNoteStaysUpForAsLongAsItsTargetIsMissing() throws {
        let steps = CoachMarkGuides.steps(for: .creditCard, facts: CoachMarkFacts(), mode: .replay)
        let note = try XCTUnwrap(steps.last)
        XCTAssertTrue(note.isTargetOptional)

        // Any other answer here hides a card that the next tick brings back: the flicker.
        for lostFor in [0, 0.6, 5, 60] as [TimeInterval] {
            XCTAssertEqual(
                CoachMarkCenter.missingTargetResponse(
                    to: note, isShowing: true, lostFor: lostFor, waited: lostFor + 3),
                .show)
        }
    }

    func testAnOptionalNoteWaitsThenShowsWithoutGoingThroughHidden() throws {
        let steps = CoachMarkGuides.steps(for: .creditCard, facts: CoachMarkFacts(), mode: .replay)
        let note = try XCTUnwrap(steps.last)
        let response = { (waited: TimeInterval) in
            CoachMarkCenter.missingTargetResponse(to: note, isShowing: false, lostFor: 0, waited: waited)
        }

        XCTAssertEqual(response(0.1), .wait)
        XCTAssertEqual(response(1), .stepAside)
        XCTAssertEqual(response(3), .show)
        XCTAssertEqual(response(30), .show)
    }

    func testAPickerOpenedFromTheFormDoesNotSendTheGuideBackToPlus() throws {
        let steps = CoachMarkGuides.steps(for: .salaryAndExpenses, facts: CoachMarkFacts(), mode: .replay)
        let category = try XCTUnwrap(steps.first { $0.target == .transactionCategory })
        let save = try XCTUnwrap(steps.first { $0.target == .transactionSave })
        let plus = try XCTUnwrap(steps.first { $0.target == .dashboardAdd })

        XCTAssertTrue(CoachMarkCenter.waitsUnderPicker(category, formIsUnderneath: true))
        XCTAssertTrue(CoachMarkCenter.waitsUnderPicker(save, formIsUnderneath: true))
        // The form was closed: go back to `+` as before.
        XCTAssertFalse(CoachMarkCenter.waitsUnderPicker(save, formIsUnderneath: false))
        // A step outside a form has nothing to wait for.
        XCTAssertFalse(CoachMarkCenter.waitsUnderPicker(plus, formIsUnderneath: true))
    }

    func testStepsThatNeedTheirTargetStillGiveUpOnIt() throws {
        let card = CoachMarkGuides.steps(for: .creditCard, facts: CoachMarkFacts(), mode: .replay)
        let form = try XCTUnwrap(card.first { $0.target == .addCardSave })
        let tour = CoachMarkGuides.steps(for: .dashboardTour, facts: CoachMarkFacts(), mode: .replay)
        let required = try XCTUnwrap(tour.first { $0.target == .dashboardMonthCard })
        let response = CoachMarkCenter.missingTargetResponse

        XCTAssertEqual(response(form, true, 0.1, 1), .wait)
        XCTAssertEqual(response(form, true, 1, 1), .stepAside)
        XCTAssertEqual(response(form, false, 0, 8), .abandon)
        XCTAssertEqual(response(required, true, 1, 1), .stepAside)
        XCTAssertEqual(response(required, false, 0, 3), .skip)
    }

    func testFinishingAGuideIsRememberedHoweverItStarted() {
        let steps = CoachMarkGuides.steps(for: .budgetHistory, facts: CoachMarkFacts(), mode: .replay)
        for mode in [CoachMarkRunMode.automatic, .replay] {
            let session = CoachMarkSession(guide: .budgetHistory, mode: mode, steps: steps)
            let state = CoachMarkCenter.recording(.completed, of: session, in: CoachMarkState())
            XCTAssertTrue(state.completed.contains(.budgetHistory))
        }
    }

    func testLeavingAReplayEarlyRecordsNothing() {
        let steps = CoachMarkGuides.steps(for: .budgetHistory, facts: CoachMarkFacts(), mode: .replay)
        let session = CoachMarkSession(guide: .budgetHistory, mode: .replay, steps: steps)
        for ending in [CoachMarkCenter.Ending.skipped, .skippedAll, .abandoned] {
            XCTAssertEqual(CoachMarkCenter.recording(ending, of: session, in: CoachMarkState()), CoachMarkState())
        }
    }

    func testANoteWaitsWhileItsTargetOpensAnotherScreen() throws {
        let steps = CoachMarkGuides.steps(for: .dashboardTour, facts: CoachMarkFacts(), mode: .replay)
        let note = try XCTUnwrap(steps.first { $0.id == "add" })
        let (home, sheet) = (NSObject(), NSObject())
        let change = { (top: NSObject, left: Bool) in
            CoachMarkCenter.screenChange(
                of: note, shownOn: ObjectIdentifier(home), top: ObjectIdentifier(top), didLeave: left)
        }

        XCTAssertEqual(change(home, false), .same)
        XCTAssertEqual(change(sheet, false), .left)
        XCTAssertEqual(change(sheet, true), .left)
        XCTAssertEqual(change(home, true), .cameBack)
    }

    func testAnActionStepDoesNotTreatItsOwnScreenChangeAsTrying() throws {
        let steps = CoachMarkGuides.steps(for: .firstBudget, facts: CoachMarkFacts(), mode: .replay)
        let action = try XCTUnwrap(steps.first)
        let (home, other) = (NSObject(), NSObject())
        XCTAssertEqual(
            CoachMarkCenter.screenChange(
                of: action, shownOn: ObjectIdentifier(home), top: ObjectIdentifier(other), didLeave: false),
            .same)
    }

    func testTourNotesMoveOnWhenTheUserTriesThem() throws {
        let steps = CoachMarkGuides.steps(for: .dashboardTour, facts: CoachMarkFacts(), mode: .replay)
        var session = CoachMarkSession(guide: .dashboardTour, mode: .replay, steps: steps)
        XCTAssertTrue(session.skipStep())
        XCTAssertEqual(session.step.id, "months")
        XCTAssertTrue(session.isTried(by: .dashboardMonthChanged))
        XCTAssertFalse(session.isTried(by: .dashboardDayChanged))
        XCTAssertFalse(session.isSatisfied(by: .dashboardMonthChanged))
    }

    func testBudgetHistoryGuideCoversTheScreen() {
        let steps = CoachMarkGuides.steps(for: .budgetHistory, facts: CoachMarkFacts(), mode: .replay)
        XCTAssertEqual(
            steps.map(\.id),
            ["open", "switcher", "chart", "filter", "range", "savings", "projected", "projectedCard", "note"])
        // No note may depend on data the user may not have, or it would hold the guide up.
        XCTAssertTrue(steps.dropFirst().dropLast().allSatisfy(\.skipsWhenAbsent))
    }

    /// The history is embedded in the Budgets tab now, so no screen named BudgetHistoryViewController
    /// is pushed: the open step moves on when the history chart shows.
    func testBudgetHistoryOpenStepWaitsForTheChart() throws {
        let steps = CoachMarkGuides.steps(for: .budgetHistory, facts: CoachMarkFacts(), mode: .replay)
        let open = try XCTUnwrap(steps.first)
        XCTAssertEqual(open.kind, .action(until: .targetVisible(.budgetHistoryChart)))
    }

    func testAStepWithNoTargetOnThisScreenPassesAtOnce() throws {
        let steps = CoachMarkGuides.steps(for: .budgetHistory, facts: CoachMarkFacts(), mode: .replay)
        let range = try XCTUnwrap(steps.first { $0.id == "range" })
        XCTAssertEqual(
            CoachMarkCenter.missingTargetResponse(to: range, isShowing: false, lostFor: 0, waited: 0.5),
            .skip)
    }

    /// A new user who stopped each guide, so none would start by itself and the reminder is due.
    private var unfinishedNewUser: CoachMarkState {
        var state = CoachMarkState()
        state.isEnrolled = true
        state.skipped = Set(CoachMarkGuideID.automaticChain)
        return state
    }

    func testReminderNamesTheFirstSetupLeft() {
        let reminder = CoachMarkGating.reminderGuide(
            state: unfinishedNewUser, facts: CoachMarkFacts(), now: Date())
        XCTAssertEqual(reminder, CoachMarkGuideID.automaticChain.first)
    }

    func testReminderNeverReachesAnExistingUser() {
        var state = unfinishedNewUser
        state.isEnrolled = false
        XCTAssertNil(CoachMarkGating.reminderGuide(state: state, facts: CoachMarkFacts(), now: Date()))
    }

    func testReminderWaitsWhileAGuideWouldStartByItself() {
        var state = unfinishedNewUser
        state.skipped = []
        XCTAssertNil(CoachMarkGating.reminderGuide(state: state, facts: CoachMarkFacts(), now: Date()))
    }

    func testTurningOffAllGuidesAlsoHidesTheReminderEvenAfterRelaunch() throws {
        let suite = "CoachMarkReminderTurnOffTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CoachMarkStateStore(defaults: defaults)

        var state = unfinishedNewUser
        XCTAssertNotNil(CoachMarkGating.reminderGuide(state: state, facts: CoachMarkFacts(), now: Date()))

        state.isAutoDisabled = true
        store.save(state, uid: "user")
        // A relaunch reads the saved state again.
        let reloaded = store.load(uid: "user")
        XCTAssertTrue(reloaded.isAutoDisabled)
        XCTAssertNil(CoachMarkGating.reminderGuide(state: reloaded, facts: CoachMarkFacts(), now: Date()))
        XCTAssertNil(CoachMarkGating.reminderGuide(
            state: reloaded, facts: CoachMarkFacts(),
            now: Date().addingTimeInterval(CoachMarkGating.reminderPause * 10)))
    }

    func testTheTurnOffAnswerRecordsWhatHidesTheReminder() throws {
        let steps = CoachMarkGuides.steps(for: .salaryAndExpenses, facts: CoachMarkFacts(), mode: .automatic)
        let session = CoachMarkSession(guide: .salaryAndExpenses, mode: .automatic, steps: steps)
        var state = unfinishedNewUser
        state = CoachMarkCenter.recording(.skippedAll, of: session, in: state)
        XCTAssertNil(CoachMarkGating.reminderGuide(state: state, facts: CoachMarkFacts(), now: Date()))
    }

    func testReminderStaysAwayAfterClosingThenReturns() {
        let closed = Date(timeIntervalSince1970: 1_000_000)
        var state = unfinishedNewUser
        state.reminderDismissals = 1
        state.reminderDismissedAt = closed

        XCTAssertNil(CoachMarkGating.reminderGuide(
            state: state, facts: CoachMarkFacts(),
            now: closed.addingTimeInterval(CoachMarkGating.reminderPause - 1)))
        XCTAssertNotNil(CoachMarkGating.reminderGuide(
            state: state, facts: CoachMarkFacts(),
            now: closed.addingTimeInterval(CoachMarkGating.reminderPause)))
    }

    func testReminderStopsAfterThreeCloses() {
        var state = unfinishedNewUser
        state.reminderDismissals = CoachMarkGating.maxReminderDismissals
        XCTAssertNil(CoachMarkGating.reminderGuide(state: state, facts: CoachMarkFacts(), now: Date()))
    }

    func testReminderEndsWhenEverySetupIsDone() {
        let done = CoachMarkFacts(
            hasAnyBudget: true, hasAnyAllocation: true, hasRecurringTransaction: true,
            hasAnyTransaction: true, hasCreditCard: true)
        XCTAssertNil(CoachMarkGating.reminderGuide(state: unfinishedNewUser, facts: done, now: Date()))
    }

    func testStateSavedBeforeTheReminderStillLoads() throws {
        let saved = #"{"isAutoDisabled":true,"completed":[],"skipped":[],"autoStarts":[]}"#
        let state = try JSONDecoder().decode(CoachMarkState.self, from: Data(saved.utf8))
        XCTAssertTrue(state.isAutoDisabled)
        XCTAssertNil(state.reminderDismissals)
    }

    func testSalaryGuideWalksEveryFieldThenTheSave() {
        let steps = CoachMarkGuides.steps(for: .salaryAndExpenses, facts: CoachMarkFacts(), mode: .replay)
        XCTAssertEqual(
            steps.map(\.id),
            ["monthFace", "add", "mode", "title", "category", "amount", "date", "dateRule", "repeat", "type", "save", "note"])
    }

    func testFillingAFieldMovesItsStepOnButOnlyASaveEndsTheForm() throws {
        let steps = CoachMarkGuides.steps(for: .firstTransaction, facts: CoachMarkFacts(), mode: .replay)
        var session = CoachMarkSession(guide: .firstTransaction, mode: .replay, steps: steps)
        while session.step.id != "title" { XCTAssertTrue(session.advance()) }
        XCTAssertTrue(session.isTried(by: .fieldFilled(.transactionTitle)))
        XCTAssertFalse(session.isTried(by: .fieldFilled(.transactionAmount)))

        while session.step.id != "save" { XCTAssertTrue(session.advance()) }
        XCTAssertTrue(session.step.isAction)
        XCTAssertTrue(session.isSatisfied(by: .transactionSaved))
    }

    func testAFormStepTreatsTheSheetClosingAsLostNotAsTrying() throws {
        let steps = CoachMarkGuides.steps(for: .salaryAndExpenses, facts: CoachMarkFacts(), mode: .replay)
        let field = try XCTUnwrap(steps.first { $0.id == "title" })
        XCTAssertEqual(field.returnTo, "add")
        let (sheet, home) = (NSObject(), NSObject())
        XCTAssertEqual(
            CoachMarkCenter.screenChange(
                of: field, shownOn: ObjectIdentifier(sheet), top: ObjectIdentifier(home), didLeave: false),
            .same)
        XCTAssertEqual(
            CoachMarkCenter.missingTargetResponse(to: field, isShowing: true, lostFor: 1, waited: 1),
            .stepAside)
    }

    func testCategoryAndCardFormsWalkEveryField() {
        let allocation = CoachMarkGuides.steps(
            for: .allocations, facts: CoachMarkFacts(hasAnyBudget: true), mode: .replay)
        XCTAssertEqual(
            allocation.map(\.id),
            ["budgetFace", "add", "category", "amount", "recurring", "save", "note"])

        let card = CoachMarkGuides.steps(for: .creditCard, facts: CoachMarkFacts(), mode: .replay)
        XCTAssertEqual(
            card.map(\.id),
            ["avatar", "row", "add", "name", "account", "lastFour", "brand", "closingDay", "dueDay", "limit", "save", "note"])
    }

    func testEveryFormStepIsOnItsOwnField() {
        let wholeForms: [CoachMarkTarget] = [.allocationSheet, .transactionSheet, .addCardForm]
        let empty = CoachMarkFacts(hasAnyBudget: true)
        for guide in CoachMarkGuideID.allCases {
            for step in CoachMarkGuides.steps(for: guide, facts: empty, mode: .replay)
            where step.returnTo != nil {
                XCTAssertFalse(step.target.map(wholeForms.contains) ?? true, step.id)
            }
        }
    }

    func testTheRepeatStepWaitsSoItsOptionsStayInView() throws {
        let steps = CoachMarkGuides.steps(
            for: .allocations, facts: CoachMarkFacts(hasAnyBudget: true), mode: .replay)
        let repeatStep = try XCTUnwrap(steps.first { $0.id == "recurring" })
        XCTAssertNil(repeatStep.triedBy)
    }

    func testBudgetHistoryNoteHasNoTargetToWaitFor() throws {
        let steps = CoachMarkGuides.steps(for: .budgetHistory, facts: CoachMarkFacts(), mode: .replay)
        XCTAssertNil(try XCTUnwrap(steps.last).target)
    }

    func testEveryCardHasOneStopButtonExceptTheLast() {
        let steps = CoachMarkGuides.steps(for: .dashboardTour, facts: CoachMarkFacts(), mode: .replay)
        for mode in [CoachMarkRunMode.automatic, .replay] {
            var session = CoachMarkSession(guide: .dashboardTour, mode: mode, steps: steps)
            XCTAssertEqual(CoachMarkCenter.content(for: session).stopTitle, "coachMarks.button.stop".localized)
            while session.advance() {}
            XCTAssertNil(CoachMarkCenter.content(for: session).stopTitle)
        }
    }

    // MARK: - Intro, your turn and Stop

    func testEveryAutomaticGuideOpensWithAnIntroThatAsksFirst() throws {
        for guide in CoachMarkGuideID.automaticChain {
            let steps = CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(hasAnyBudget: true), mode: .automatic)
            let intro = try XCTUnwrap(steps.first)
            XCTAssertTrue(intro.isIntro, "\(guide)")
            XCTAssertNil(intro.target)
            XCTAssertEqual(intro.textKey, "coachMarks.\(guide.rawValue).intro")
            XCTAssertEqual(steps.filter(\.isIntro).count, 1)

            let content = CoachMarkCenter.content(
                for: CoachMarkSession(guide: guide, mode: .automatic, steps: steps))
            XCTAssertEqual(content.nextTitle, "coachMarks.button.start".localized)
            XCTAssertEqual(content.stopTitle, "coachMarks.button.notNow".localized)
            XCTAssertNil(content.yourTurn)
        }
    }

    func testAGuideFromSettingsHasNoIntro() {
        for guide in CoachMarkGuideID.allCases {
            let steps = CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(), mode: .replay)
            XCTAssertFalse(steps.contains(where: \.isIntro), "\(guide)")
        }
    }

    func testTheIntroIsNotCountedAsAStep() {
        let steps = CoachMarkGuides.steps(for: .firstBudget, facts: CoachMarkFacts(), mode: .automatic)
        var session = CoachMarkSession(guide: .firstBudget, mode: .automatic, steps: steps)
        XCTAssertTrue(session.advance())
        XCTAssertEqual(session.shownPosition, 1)
        XCTAssertEqual(session.shownTotal, steps.count - 1)
    }

    func testOnlyAStepThatWaitsForTheUserSaysYourTurn() {
        for guide in CoachMarkGuideID.allCases {
            for mode in [CoachMarkRunMode.automatic, .replay] {
                let steps = CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(), mode: mode)
                var session = CoachMarkSession(guide: guide, mode: mode, steps: steps)
                repeat {
                    let content = CoachMarkCenter.content(for: session)
                    XCTAssertEqual(
                        content.yourTurn != nil, session.step.isAction, "\(guide).\(session.step.id)")
                } while session.advance()
            }
        }
    }

    func testEveryStepThatWaitsForATapSaysHowToContinue() throws {
        let bundle = Bundle(for: CoachMarkCenter.self)
        let endings = ["en": "to continue.", "pt-BR": "para continuar."]
        for (language, ending) in endings {
            let path = try XCTUnwrap(bundle.path(forResource: language, ofType: "lproj"))
            let localized = try XCTUnwrap(Bundle(path: path))
            for guide in CoachMarkGuideID.allCases {
                let everything = CoachMarkFacts(
                    hasAnyBudget: true, hasBudgetThisMonth: true, hasAnyAllocation: true,
                    hasAllocationThisMonth: true, hasRecurringTransaction: true, hasAnyTransaction: true,
                    hasCreditCard: true)
                for facts in [CoachMarkFacts(), CoachMarkFacts(hasIncomeThisMonth: true), everything] {
                    for step in CoachMarkGuides.steps(for: guide, facts: facts, mode: .replay)
                    where step.isAction {
                        let text = localized.localizedString(forKey: step.textKey, value: nil, table: nil)
                        XCTAssertTrue(text.hasSuffix(ending), "\(language): \(step.textKey)")
                    }
                }
            }
        }
    }

    func testStopAsksOnlyInAnAutomaticGuidePastItsIntro() {
        let automatic = CoachMarkGuides.steps(for: .salaryAndExpenses, facts: CoachMarkFacts(), mode: .automatic)
        var session = CoachMarkSession(guide: .salaryAndExpenses, mode: .automatic, steps: automatic)
        XCTAssertEqual(CoachMarkCenter.stopEffect(for: session), .end)
        XCTAssertTrue(session.advance())
        XCTAssertEqual(CoachMarkCenter.stopEffect(for: session), .ask)

        let replay = CoachMarkGuides.steps(for: .salaryAndExpenses, facts: CoachMarkFacts(), mode: .replay)
        XCTAssertEqual(
            CoachMarkCenter.stopEffect(
                for: CoachMarkSession(guide: .salaryAndExpenses, mode: .replay, steps: replay)),
            .end)
    }

    func testStoppingOneGuideNeverStartsTheNextOneRightAway() {
        XCTAssertEqual(CoachMarkCenter.chainEffect(after: .completed), .next)
        XCTAssertEqual(CoachMarkCenter.chainEffect(after: .skipped), .waitForRelaunch)
        XCTAssertEqual(CoachMarkCenter.chainEffect(after: .skippedAll), .none)
        XCTAssertEqual(CoachMarkCenter.chainEffect(after: .abandoned), .none)
    }

    private static let saveEvents: [CoachMarkEvent] = [
        .budgetSaved, .allocationSaved, .transactionSaved, .creditCardSaved, .groupCreated,
    ]

    /// Every guide, in every mode, for an empty ledger, an empty ledger with income, and a full one.
    private func everyStepList() -> [(name: String, steps: [CoachMarkStep])] {
        let everything = CoachMarkFacts(
            hasAnyBudget: true, hasBudgetThisMonth: true, hasAnyAllocation: true,
            hasAllocationThisMonth: true, hasRecurringTransaction: true, hasAnyTransaction: true,
            hasCreditCard: true)
        var lists: [(String, [CoachMarkStep])] = []
        for guide in CoachMarkGuideID.allCases {
            for (factsName, facts) in [
                ("empty", CoachMarkFacts()), ("income", CoachMarkFacts(hasIncomeThisMonth: true)),
                ("existing", everything),
            ] {
                for mode in [CoachMarkRunMode.automatic, .replay] {
                    lists.append(("\(guide).\(factsName).\(mode)",
                                  CoachMarkGuides.steps(for: guide, facts: facts, mode: mode)))
                }
            }
        }
        return lists
    }

    private func localized(_ language: String) throws -> Bundle {
        let bundle = Bundle(for: CoachMarkCenter.self)
        let path = try XCTUnwrap(bundle.path(forResource: language, ofType: "lproj"))
        return try XCTUnwrap(Bundle(path: path))
    }

    /// A guide may only say something was saved or added after the user really saved it in this run.
    func testNoStepClaimsASaveThatThisRunDidNotMake() throws {
        let claims = [
            "en": try NSRegularExpression(
                pattern: #"\b(is|was|been) (saved|added)\b|\byour \w+ is here\b"#, options: .caseInsensitive),
            "pt-BR": try NSRegularExpression(
                pattern: #"\b(salv[oa]s?|adicionad[oa]s?)\b"#, options: .caseInsensitive),
        ]
        for (language, claim) in claims {
            let bundle = try localized(language)
            for (name, steps) in everyStepList() {
                var didSave = false
                for step in steps {
                    let text = bundle.localizedString(forKey: step.textKey, value: nil, table: nil)
                    let range = NSRange(text.startIndex..., in: text)
                    if claim.firstMatch(in: text, range: range) != nil {
                        XCTAssertTrue(didSave, "\(language) \(name): \(step.textKey) claims a save")
                    }
                    if Self.saveEvents.contains(where: { step.kind == .action(until: .event($0)) }) {
                        didSave = true
                    }
                }
            }
        }
    }

    /// Only a step that waits for the user may say what to do "to continue". A note has Next.
    func testANoteNeverSaysTheUserMustActToContinue() throws {
        let phrases = ["en": "to continue", "pt-BR": "para continuar"]
        for (language, phrase) in phrases {
            let bundle = try localized(language)
            for (name, steps) in everyStepList() {
                for step in steps where !step.isAction {
                    let text = bundle.localizedString(forKey: step.textKey, value: nil, table: nil)
                    XCTAssertFalse(
                        text.lowercased().contains(phrase), "\(language) \(name): \(step.textKey)")
                }
            }
        }
    }

    func testASavedTextShowsOnlyIfTheSaveFiredInThisRun() throws {
        let cases: [(CoachMarkGuideID, CoachMarkEvent, String, String)] = [
            (.firstBudget, .budgetSaved, "coachMarks.firstBudget.back", "coachMarks.firstBudget.existingBack"),
            (.creditCard, .creditCardSaved, "coachMarks.creditCard.note", "coachMarks.creditCard.noteNeutral"),
        ]
        for (guide, event, claimKey, neutralKey) in cases {
            let steps = CoachMarkGuides.steps(for: guide, facts: CoachMarkFacts(), mode: .replay)
            let claimIndex = try XCTUnwrap(steps.firstIndex { $0.textKey == claimKey })

            // Moved past the save by any route other than the save itself.
            var skipped = CoachMarkSession(guide: guide, mode: .replay, steps: steps)
            while skipped.step.textKey != claimKey { XCTAssertTrue(skipped.advance()) }
            XCTAssertEqual(skipped.shownTextKey, neutralKey, "\(guide)")

            // The real save fired on the save step.
            var saved = CoachMarkSession(guide: guide, mode: .replay, steps: steps)
            while !saved.isSatisfied(by: event) { XCTAssertTrue(saved.advance()) }
            saved.record(event)
            while saved.step.textKey != claimKey { XCTAssertTrue(saved.advance()) }
            XCTAssertEqual(saved.shownTextKey, claimKey, "\(guide)")
            XCTAssertLessThan(steps.firstIndex { $0.kind == .action(until: .event(event)) } ?? .max, claimIndex)
        }
    }

    func testEveryTextThatClaimsASaveIsGuardedAtRuntime() throws {
        let claim = try NSRegularExpression(
            pattern: #"\b(is|was|been) (saved|added)\b|\byour \w+ is here\b"#, options: .caseInsensitive)
        let bundle = try localized("en")
        for (name, steps) in everyStepList() {
            for step in steps {
                let text = bundle.localizedString(forKey: step.textKey, value: nil, table: nil)
                guard claim.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                else { continue }
                XCTAssertNotNil(step.claimsEvent, "\(name): \(step.textKey)")
                let neutral = try XCTUnwrap(step.neutralTextKey, "\(name): \(step.textKey)")
                let neutralText = bundle.localizedString(forKey: neutral, value: nil, table: nil)
                XCTAssertNil(claim.firstMatch(in: neutralText, range: NSRange(neutralText.startIndex..., in: neutralText)))
            }
        }
    }

    func testTheExistingBudgetBranchHasItsOwnWayBack() throws {
        let existing = CoachMarkFacts(hasAnyBudget: true, hasBudgetThisMonth: true)
        for mode in [CoachMarkRunMode.automatic, .replay] {
            let steps = CoachMarkGuides.steps(for: .firstBudget, facts: existing, mode: mode)
            XCTAssertEqual(try XCTUnwrap(steps.last).textKey, "coachMarks.firstBudget.existingBack")
            XCTAssertFalse(steps.contains { $0.textKey == "coachMarks.firstBudget.back" })
        }
    }

    func testAnAlertAtLaunchDelaysTheGuideButNeverForever() {
        XCTAssertTrue(CoachMarkCenter.shouldRetryAutoStart(isAlertOnTop: true, retries: 0))
        XCTAssertFalse(CoachMarkCenter.shouldRetryAutoStart(isAlertOnTop: false, retries: 0))
        XCTAssertFalse(
            CoachMarkCenter.shouldRetryAutoStart(isAlertOnTop: true, retries: CoachMarkCenter.maxAlertRetries))
    }

    func testAnActionStepRingBeatsAndANoteRingDoesNot() {
        let overlay = CoachMarkOverlayView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        overlay.isActive = true
        let hole = CGRect(x: 170, y: 700, width: 60, height: 60)
        overlay.show(hole: hole, touchable: true, keyboardTop: nil, animated: false, pulsing: true)
        XCTAssertEqual(overlay.isRingPulsing, !UIAccessibility.isReduceMotionEnabled)
        overlay.show(hole: hole, touchable: true, keyboardTop: nil, animated: false, pulsing: false)
        XCTAssertFalse(overlay.isRingPulsing)
    }

    func testTheYourTurnBadgeShowsOnlyWhenAsked() {
        let bubble = CoachMarkBubbleView()
        bubble.configure(.init(caption: "c", message: "m", nextTitle: nil, stopTitle: "Stop", yourTurn: "Your turn"))
        XCTAssertTrue(bubble.isYourTurnVisible)
        bubble.configure(.init(caption: "c", message: "m", nextTitle: "Next", stopTitle: "Stop"))
        XCTAssertFalse(bubble.isYourTurnVisible)
    }
}
