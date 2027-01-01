//
//  BudgetsTabTests.swift
//  FinovaTests
//
//  The Budgets tab's header switch (docs/plans/all-wallets-budget-tab-2.0.md step 7): "All" first,
//  the main currency next, one row per currency; no switch with one currency; the last item used is
//  kept per user; a currency row shows that currency's history.
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class BudgetsTabTests: XCTestCase {
  private typealias Item = AccountSwitcher.BudgetItem

  private var db: DBHelper!
  private var dbPath: URL!
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "budgetsTab_\(UUID().uuidString)"
    dbPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("FinovaBudgetsTab-\(UUID().uuidString).sqlite")
    db = DBHelper(path: dbPath)
    suiteName = "budgetsTab-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    wallets = WalletService(db: db, mainCurrency: { "BRL" }, defaults: defaults)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath.path + suffix))
    }
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  // MARK: - The rows

  func testItemsPutAllFirstThenMainThenOneRowPerCurrency() {
    XCTAssertEqual(
      AccountSwitcher.budgetItems(mainCurrency: "BRL", walletCurrencies: ["USD", "EUR", "USD", "BRL"]),
      [.all, .currency("BRL"), .currency("EUR"), .currency("USD")])
  }

  func testOneCurrencyHasNoAllRow() {
    XCTAssertEqual(AccountSwitcher.budgetItems(mainCurrency: "BRL", walletCurrencies: []), [.currency("BRL")])
    XCTAssertEqual(AccountSwitcher.budgetItems(mainCurrency: "BRL", walletCurrencies: ["BRL"]), [.currency("BRL")])
  }

  func testStorageValueRoundTripsAndChipTitles() {
    for item in [Item.all, .view("view:\(UUID().uuidString)"), .currency("BRL"), .currency("USD")] {
      XCTAssertEqual(Item(storageValue: item.storageValue), item)
    }
    XCTAssertEqual(AccountSwitcher.budgetChipTitle(.all), "budgetsTab.all.short".localized)
    XCTAssertEqual(AccountSwitcher.budgetChipTitle(.currency("USD")), ForeignCurrencyService.symbol(for: "USD"))
    XCTAssertNotEqual("budgetsTab.all".localized, "budgetsTab.all", "string is in the catalog")
  }

  func testALongRowKeepsItsStepOnEveryLine() {
    let font = UIFont.systemFont(ofSize: 17)
    let lines = AccountSwitcher.stepped("Everyday accounts and the shared savings", "\u{2003}", font).components(separatedBy: "\n")
    XCTAssertGreaterThan(lines.count, 1)
    XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("\u{2003}") })
    XCTAssertEqual(
      lines.map { $0.dropFirst() }.joined(separator: " "), "Everyday accounts and the shared savings")
    XCTAssertEqual(AccountSwitcher.stepped("Nubank", "\u{2003}", font), "\u{2003}Nubank")
    XCTAssertEqual(AccountSwitcher.stepped("A long name that the menu wraps itself", "", font), "A long name that the menu wraps itself")
  }

  // MARK: - The screen

  func testOnlyTheMainCurrencyShowsItsHistoryWithNoSwitch() {
    let controller = BudgetsTabViewController(wallets: wallets, defaults: defaults, allCurrenciesAllowed: { true })
    controller.loadViewIfNeeded()
    XCTAssertEqual(controller.items, [.currency("BRL")])
    XCTAssertEqual(controller.selected, .currency("BRL"))
    XCTAssertTrue(controller.children.first is BudgetHistoryViewController)
  }

  /// Free (2.0): "All currencies" is Plus, so a Free user opens on the main currency.
  func testFreeOpensOnTheMainCurrencyNotAll() throws {
    _ = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 10_000)
    let controller = BudgetsTabViewController(wallets: wallets, defaults: defaults, allCurrenciesAllowed: { false })
    controller.loadViewIfNeeded()
    XCTAssertEqual(controller.items, [.all, .currency("BRL"), .currency("USD")], "All stays in the list, locked")
    XCTAssertEqual(controller.selected, .currency("BRL"))
  }

  func testAViewHasItsPageAndAllComesBackWhenItIsGone() throws {
    let wise = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 10_000)
    let view = try XCTUnwrap(wallets.createView(name: "Abroad", accounts: [wise.uuid]))
    let controller = BudgetsTabViewController(wallets: wallets, defaults: defaults, allCurrenciesAllowed: { true })
    controller.loadViewIfNeeded()
    XCTAssertEqual(controller.items, [.all, .currency("BRL"), .currency("USD"), .view(view.id)])
    controller.show(.view(view.id), month: nil)
    XCTAssertEqual(controller.selected, .view(view.id))
    XCTAssertFalse(controller.children.last is BudgetHistoryViewController)

    try wallets.deleteView(view)
    controller.reload()
    XCTAssertEqual(controller.items, [.all, .currency("BRL"), .currency("USD")])
    XCTAssertEqual(controller.selected, .all)
  }

  func testWalletCurrencyAddsAllAndTheLastPickIsKept() throws {
    _ = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 10_000)
    let controller = BudgetsTabViewController(wallets: wallets, defaults: defaults, allCurrenciesAllowed: { true })
    controller.loadViewIfNeeded()
    XCTAssertEqual(controller.items, [.all, .currency("BRL"), .currency("USD")])
    XCTAssertEqual(controller.selected, .all, "All is the default")
    XCTAssertFalse(controller.children.first is BudgetHistoryViewController)

    controller.show(.currency("USD"), month: nil)
    XCTAssertEqual(controller.selected, .currency("USD"))
    let history = controller.children.last as? BudgetHistoryViewController
    XCTAssertEqual(history?.viewModel.currencyCode, "USD")
    XCTAssertTrue(history?.isEmbedded == true)
    XCTAssertNotNil(history?.viewModel.onSetBudget, "the empty state offers the settings")

    let again = BudgetsTabViewController(wallets: wallets, defaults: defaults, allCurrenciesAllowed: { true })
    again.loadViewIfNeeded()
    XCTAssertEqual(again.selected, .currency("USD"), "the last item used comes back")

    controller.show(.currency("JPY"), month: nil)
    XCTAssertEqual(controller.selected, .currency("USD"), "an item not in the list is ignored")
  }
}
