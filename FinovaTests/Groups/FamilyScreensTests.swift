//
//  FamilyScreensTests.swift
//  FinovaTests
//
//  Draws every "what each person sees" screen from the made-up family, checks that nothing private is on a
//  limited member's screen, and writes a picture of each (set FINOVA_SNAPSHOT_DIR to keep them).
//

import UIKit
import XCTest

@testable import Finova

final class FamilyScreensTests: XCTestCase {
    private let size = CGSize(width: 393, height: 852)
    private var window: UIWindow!

    override func setUp() {
        super.setUp()
        ValueVisibilityStore.shared.setHidden(false)
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = .light
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    @discardableResult
    private func draw(_ screen: UIViewController, _ name: String) -> UIView {
        window.rootViewController = GroupsUI.sheet(screen)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        // The amount is a SwiftUI view: it needs a frame to appear.
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] ?? NSTemporaryDirectory()
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        try? image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("family-\(name)-\(language).png"))
        return window
    }

    private func texts(in view: UIView) -> [String] {
        let own = [(view as? UILabel)?.text, (view as? UITextField)?.text, view.accessibilityLabel, view.accessibilityValue]
            .compactMap { $0 }
        return own + view.subviews.flatMap(texts)
    }

    private func setupStore(filled: Bool) -> FamilyStore {
        let plan = FamilyPreview.newPlan(filled: filled)
        return FamilyStore(plan: plan, ledger: FamilyLedger(balance: 0, forecast: 0, allocations: plan.allocations, entries: []))
    }

    func testOnboardingSteps() {
        for (index, step) in FamilyPlan.Step.allCases.enumerated() {
            let view = draw(FamilySetupViewController(store: setupStore(filled: true), step: step), "setup-\(index + 1)-\(step)")
            XCTAssertFalse(texts(in: view).contains { $0.hasPrefix("family.") }, "a text has no translation")
        }
        draw(FamilySetupViewController(store: setupStore(filled: false), step: .people), "setup-people-empty")
    }

    func testDashboards() {
        let store = FamilyPreview.family()
        for person in store.plan.people {
            let view = draw(FamilyDashboardViewController(store: store, personId: person.id), "dashboard-\(person.id)")
            XCTAssertFalse(texts(in: view).contains { $0.hasPrefix("family.") })
        }
    }

    /// The limited member's screen shows their own numbers and none of the group's.
    func testLimitedDashboardShowsNothingPrivate() {
        let store = FamilyPreview.family()
        XCTAssertEqual(store.view(for: FamilyPreview.ana).totalLeft * 100, store.view(for: FamilyPreview.ana).totalLimit * 100 * 137 / 370)
        let all = texts(in: draw(FamilyDashboardViewController(store: store, personId: FamilyPreview.ana), "private-check"))
        let owner = texts(in: draw(FamilyDashboardViewController(store: store, personId: FamilyPreview.dad), "private-check-owner"))
        let digits = { (text: String) in text.filter(\.isNumber) }
        for secret in [store.ledger.balance, store.ledger.forecast] + store.ledger.allocations.map(\.amount)
        where !store.view(for: FamilyPreview.ana).limits.contains(where: { $0.limit == secret }) {
            XCTAssertFalse(all.contains { digits($0) == String(secret) }, "\(secret) is on the limited screen")
        }
        for title in store.ledger.entries.filter({ $0.authorId != FamilyPreview.ana }).map(\.title) {
            XCTAssertFalse(all.contains { $0.contains(title) }, title)
        }
        XCTAssertTrue(owner.contains { $0.contains(TransactionCategory(key: FamilyPreview.housing).displayName) })
        XCTAssertFalse(all.contains { $0.contains(TransactionCategory(key: FamilyPreview.housing).displayName) })
    }

    func testCustomizeAndWhoSeesThis() {
        let store = FamilyPreview.family()
        draw(FamilyAccessViewController(store: store, personId: FamilyPreview.ana), "customize-ana")
        draw(FamilyWhoSeesViewController(store: store, item: .allocation(FamilyPreview.market)), "who-sees-allocation")
        draw(FamilyWhoSeesViewController(store: store, item: .transaction("weekly")), "who-sees-transaction")
        draw(FamilyPreviewMenuViewController(style: .insetGrouped), "menu")
    }
}
