//
//  WalletScreensMaskTests.swift
//  FinovaTests
//
//  Every wallet screen (Balances, Wallets list, a wallet, an entry) hides its amounts while values
//  are hidden and redraws when the eye is toggled; a hidden big amount is read as "value hidden".
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class WalletScreensMaskTests: XCTestCase {
    private var wasHidden = false
    private var db: DBHelper!
    private var dbPath: URL!
    private var wallets: WalletService!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        wasHidden = ValueVisibilityStore.shared.isHidden
        UIDUserDefaultsManager.shared.currentUserUID = "walletMask_\(UUID().uuidString)"
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaWalletMask-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
        TransactionRepository.invalidateCache()
        suiteName = "walletMask-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults)
    }

    override func tearDown() {
        ValueVisibilityStore.shared.setHidden(wasHidden)
        defaults.removePersistentDomain(forName: suiteName)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
        }
        TransactionRepository.invalidateCache()
        UIDUserDefaultsManager.shared.signOut()
        super.tearDown()
    }

    // MARK: - Real screens

    /// Amounts made of one repeated digit, so any leak shows as "777", "333", "888" or "555".
    private static let leaks = ["777", "333", "888", "555"]

    /// A USD wallet opened with 7,777.77, an income of 3,333.33 worth R$ 18,888.88 then, and an
    /// expense of 5,555.55 (balance 5,555.55).
    private func makeWallet() throws -> (wallet: Wallet, income: WalletEntry) {
        let day = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let w = try wallets.createWallet(
            name: "Wise", currency: "USD", openingBalanceMinor: 777_777,
            date: Calendar.current.date(byAdding: .day, value: -2, to: Date())!)
        let income = try wallets.addEntry(
            walletUuid: w.uuid, kind: .income, amountMinor: 333_333, date: day, title: "Freela",
            category: nil, rateMicros: 5_000_000, counterAmountMinor: 1_888_888)
        _ = try wallets.addEntry(
            walletUuid: w.uuid, kind: .expense, amountMinor: 555_555, date: day, title: "Hotel", category: nil)
        return (w, income)
    }

    private func texts(in view: UIView) -> [String] {
        var out: [String] = []
        if let l = view as? UILabel { out += [l.text, l.attributedText?.string].compactMap { $0 } }
        if let b = view as? UIButton { out += [b.title(for: .normal)].compactMap { $0 } }
        for v in view.subviews { out += texts(in: v) }
        return out
    }

    private func leaks(in screen: UIViewController) -> [String] {
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 393, height: 2000)
        screen.view.layoutIfNeeded()
        return texts(in: screen.view).filter { t in Self.leaks.contains { t.contains($0) } }
    }

    func testHiddenValuesLeaveNoAmountOnTheWalletScreens() throws {
        let (w, income) = try makeWallet()
        ValueVisibilityStore.shared.setHidden(true)
        XCTAssertEqual(leaks(in: WalletsListViewController(service: wallets)), [], "Wallets list")
        XCTAssertEqual(leaks(in: WalletViewController(walletUuid: w.uuid, service: wallets)), [], "Wallet")
        XCTAssertEqual(leaks(in: WalletEntryDetailsViewController(entryUuid: income.uuid, service: wallets)), [], "Entry")
    }

    func testShownValuesAppearOnTheWalletScreens() throws {
        // The check above would pass on an empty screen too: here the same screens do show the amounts.
        let (w, income) = try makeWallet()
        ValueVisibilityStore.shared.setHidden(false)
        XCTAssertFalse(leaks(in: WalletsListViewController(service: wallets)).isEmpty, "Wallets list")
        XCTAssertFalse(leaks(in: WalletViewController(walletUuid: w.uuid, service: wallets)).isEmpty, "Wallet")
        XCTAssertFalse(leaks(in: WalletEntryDetailsViewController(entryUuid: income.uuid, service: wallets)).isEmpty, "Entry")
    }

    private final class CountingScreen: WalletScreenViewController {
        var reloads = 0
        override func reload() { reloads += 1 }
    }

    func testEveryWalletScreenRedrawsWhenValuesAreHiddenOrShown() {
        ValueVisibilityStore.shared.setHidden(false)
        let screen = CountingScreen()
        screen.loadViewIfNeeded()
        // Wallet changes of the tests before this one can still be on their way: let them arrive first.
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let afterLoad = screen.reloads
        ValueVisibilityStore.shared.setHidden(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(screen.reloads, afterLoad + 1)
        ValueVisibilityStore.shared.setHidden(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(screen.reloads, afterLoad + 2)
    }

    func testHiddenBigAmountIsReadAsHidden() {
        let label = WalletViews.big(WalletText.shown("US$ 1.240,00", hidden: true))
        XCTAssertEqual(label.text, ValueMask.placeholder)
        XCTAssertEqual(label.accessibilityLabel, ValueMask.accessibilityLabel)
    }

    func testVisibleBigAmountIsReadAsIs() {
        let label = WalletViews.big(WalletText.shown("US$ 1.240,00", hidden: false))
        XCTAssertEqual(label.text, "US$ 1.240,00")
        XCTAssertNotEqual(label.accessibilityLabel, ValueMask.accessibilityLabel)
    }
}
