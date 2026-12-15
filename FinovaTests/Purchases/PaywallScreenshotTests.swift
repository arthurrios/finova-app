//
//  PaywallScreenshotTests.swift
//  FinovaTests
//
//  Subscriptions (2.0): draws the paywall and the Founder sheet to PNG files for review. Runs only
//  when NITUVA_SHOTS_DIR is set (pass TEST_RUNNER_NITUVA_SHOTS_DIR=<folder> to xcodebuild, plus
//  -testLanguage/-testRegion for the language). Prices come from the local Nituva.storekit file.
//

import StoreKitTest
import UIKit
import XCTest
@testable import Finova

@MainActor
final class PaywallScreenshotTests: XCTestCase {
    private var folder: URL!
    private var session: SKTestSession!
    private var window: UIWindow!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["NITUVA_SHOTS_DIR"], !path.isEmpty else {
            throw XCTSkip("Set NITUVA_SHOTS_DIR to take screenshots.")
        }
        folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // pt: a copy of the local store with the Brazil prices (R$), so the shot matches the store.
        let file = Locale.current.language.languageCode?.identifier == "pt" ? "Nituva-BR" : "Nituva"
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: file, withExtension: "storekit"))
        session = try SKTestSession(contentsOf: url)
        Entitlements.shared.founderForTests = false
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        if Locale.current.language.languageCode?.identifier == "pt" { session.storefront = "BRA" }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.overrideUserInterfaceStyle = .light
        let root = UIViewController()
        root.view.backgroundColor = Colors.gray100
        window.rootViewController = root
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        Entitlements.shared.familyOfferForTests = nil
        Entitlements.shared.founderForTests = nil
        window?.rootViewController?.dismiss(animated: false)
        window?.isHidden = true
        window = nil
        session?.clearTransactions()
        session = nil
    }

    private var language: String { Locale.current.language.languageCode?.identifier ?? "en" }

    private func save(_ name: String) throws {
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let file = folder.appendingPathComponent("\(name)-ios-\(language).png")
        try XCTUnwrap(image.pngData()).write(to: file)
        print("SHOT \(file.path)")
    }

    func testPaywallShot() async throws {
        // Load the products once first: the first load from the local store can take several seconds.
        let products = try await Entitlements.shared.loadProducts()
        XCTAssertFalse(products.isEmpty, "the local store gave no products")
        PaywallViewController.present(for: .extraWallet, from: try XCTUnwrap(window.rootViewController))
        try await Task.sleep(nanoseconds: 4_000_000_000)
        try save("paywall")
    }

    func testFamilyPaywallShot() async throws {
        Entitlements.shared.familyOfferForTests = true
        let products = try await Entitlements.shared.loadProducts()
        XCTAssertFalse(products.isEmpty, "the local store gave no products")
        PaywallViewController.present(for: .familyGroup, from: try XCTUnwrap(window.rootViewController))
        try await Task.sleep(nanoseconds: 4_000_000_000)
        try save("paywall-family")
    }

    func testFounderSheetShot() async throws {
        let sheet = FounderWelcomeViewController()
        sheet.modalPresentationStyle = .pageSheet
        if let controller = sheet.sheetPresentationController {
            controller.detents = [.medium(), .large()]
            controller.prefersGrabberVisible = true
        }
        try XCTUnwrap(window.rootViewController).present(sheet, animated: false)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        try save("founder")
    }
}
