//
//  WalletBalancesDateTests.swift
//  FinovaTests
//
//  The Balances screen reads every balance today by default. Money dated ahead (a split part of
//  next month's salary) is not held yet. A remembered projection reads the end of a month ahead.
//

import XCTest

@testable import Finova

final class WalletBalancesDateTests: XCTestCase {
  private var wallets: WalletService!
  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUp() {
    super.setUp()
    UIDUserDefaultsManager.shared.currentUserUID = "balances_date_\(UUID().uuidString)"
    suiteName = "balances-date-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    wallets = WalletService(db: DBHelper.shared, mainCurrency: { "BRL" }, defaults: defaults)
  }

  override func tearDown() {
    _ = DBHelper.shared.runStatement("DELETE FROM WalletEntries;", [])
    _ = DBHelper.shared.runStatement("DELETE FROM Wallets;", [])
    defaults.removePersistentDomain(forName: suiteName)
    UIDUserDefaultsManager.shared.signOut()
    super.tearDown()
  }

  func testTodayLeavesOutMoneyDatedAhead() throws {
    let w = try wallets.createWallet(name: "Wise", currency: "USD", openingBalanceMinor: 10_000)
    let nextMonth = Calendar.current.date(byAdding: .month, value: 1, to: Date())!
    try wallets.addEntry(walletUuid: w.uuid, kind: .income, amountMinor: 50_000, date: nextMonth,
                         title: "Part", category: nil)

    let today = BalancesViewController.readDate(projectionMonths: nil)
    XCTAssertEqual(wallets.balancesByCurrency(asOf: today).first?.totalMinor, 10_000)
    let ahead = BalancesViewController.readDate(projectionMonths: 1)
    XCTAssertEqual(wallets.balancesByCurrency(asOf: ahead).first?.totalMinor, 60_000)
  }

  func testReadDateIsTheEndOfTheDay() {
    let cal = Calendar.current
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
    let today = BalancesViewController.readDate(projectionMonths: nil, now: now)
    XCTAssertEqual(cal.dateComponents([.year, .month, .day, .hour, .minute], from: today),
                   DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 59))
    let endOfJan = BalancesViewController.readDate(projectionMonths: 1, now: now)
    XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: endOfJan),
                   DateComponents(year: 2027, month: 1, day: 31))
  }
}
