//
//  WalletMonthIncomeTests.swift
//  FinovaTests
//
//  "Income this month" on the Wallets page: mixed currencies add up in the main currency, transfers
//  are not income, a received income keeps its value of the day, a future one uses today's rate
//  (≈), and a currency with no rate keeps its own figure out of the total.
//

import XCTest

@testable import Finova

final class WalletMonthIncomeTests: XCTestCase {

  private func day(_ month: Int, _ day: Int) -> Int {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = month
    parts.day = day
    parts.hour = 12
    return Int(Calendar.current.date(from: parts)!.timeIntervalSince1970)
  }

  private var december: Int { Date(timeIntervalSince1970: TimeInterval(day(12, 1))).monthAnchor }
  /// 10 December 2026.
  private var now: Int { day(12, 10) }

  private let usd = Wallet(
    uuid: "usd", name: "Higlobe", currency: "USD", openingBalanceMinor: 0, openingDate: 0, sortOrder: 0,
    isArchived: false)
  private let eur = Wallet(
    uuid: "eur", name: "Wise", currency: "EUR", openingBalanceMinor: 0, openingDate: 0, sortOrder: 1,
    isArchived: false)

  /// US$ 1 = R$ 5,00 and € 1 = R$ 6,00 today.
  private let rates = ["USD": 5_000_000, "EUR": 6_000_000]

  private func entry(
    _ uuid: String, wallet: String, kind: WalletEntryKind = .income, amount: Int, date: Int,
    kept: Int? = nil, transfer: String? = nil
  ) -> WalletEntry {
    WalletEntry(
      uuid: uuid, walletUuid: wallet, kind: kind, amountMinor: amount, date: date,
      transferUuid: transfer, counterCurrency: kept == nil ? nil : "BRL", counterAmountMinor: kept)
  }

  private func summary(
    main: Int = 0, wallets: [Wallet]? = nil, _ entries: [WalletEntry], rates: [String: Int]? = nil
  ) -> WalletMonthIncome {
    WalletMonthIncome.summary(
      month: december, mainCurrency: "BRL", mainIncomeMinor: main, wallets: wallets ?? [usd, eur],
      entries: entries, todayRates: rates ?? self.rates, now: now)
  }

  func testMixedCurrenciesAddUpInTheMainCurrency() {
    let s = summary(main: 1_000_000, [
      entry("a", wallet: "usd", amount: 100_000, date: day(12, 5), kept: 520_000),
      entry("b", wallet: "eur", amount: 20_000, date: day(12, 3), kept: 118_000),
    ])
    XCTAssertEqual(s.rows.map(\.walletUuid), [nil, "usd", "eur"])
    XCTAssertEqual(s.rows.map(\.ownMinor), [1_000_000, 100_000, 20_000])
    XCTAssertEqual(s.rows.map(\.mainMinor), [1_000_000, 520_000, 118_000])
    XCTAssertEqual(s.totalMainMinor, 1_638_000)
    XCTAssertFalse(s.isEstimate)
    XCTAssertEqual(s.missingRateCurrencies, [])
  }

  func testAFinalValueCountsBeforePaydayWithNoEstimate() {
    var typed = entry("a", wallet: "usd", amount: 100_000, date: day(12, 20), kept: 545_000)
    typed.marketRateMicros = 5_000_000
    let s = summary([typed])
    XCTAssertEqual(s.totalMainMinor, 545_000)
    XCTAssertFalse(s.isEstimate)
  }

  func testTransfersAndUnlinkedSplitPartsAreNotIncome() {
    var split = entry("s", wallet: "usd", kind: .transferIn, amount: 30_000, date: day(12, 2), transfer: "t2")
    split.splitOfTransactionId = 7
    let s = summary([
      entry("in", wallet: "usd", kind: .transferIn, amount: 50_000, date: day(12, 2), kept: 250_000, transfer: "t1"),
      entry("out", wallet: "eur", kind: .transferOut, amount: 10_000, date: day(12, 2), transfer: "t3"),
      entry("x", wallet: "usd", kind: .expense, amount: 5_000, date: day(12, 2)),
      entry("adj", wallet: "usd", kind: .adjustment, amount: 1_000, date: day(12, 2)),
      split,
    ])
    XCTAssertEqual(s.rows.map(\.ownMinor), [0, 0, 0])
    XCTAssertEqual(s.totalMainMinor, 0)
    XCTAssertTrue(s.isEmpty)
  }

  /// A R$ 10.000 salary split: R$ 6.000 sent to the USD wallet (US$ 1.150 arrived) and R$ 1.000 to
  /// the EUR wallet. Each part shows in its wallet; Main keeps R$ 3.000; the total is still R$ 10.000.
  func testSplitIncomeShowsEachPartInItsWallet() {
    var toUsd = entry("p1", wallet: "usd", kind: .transferIn, amount: 115_000, date: day(12, 5), kept: 600_000, transfer: "t1")
    toUsd.splitOfTransactionId = 42
    var toEur = entry("p2", wallet: "eur", kind: .transferIn, amount: 16_000, date: day(12, 5), kept: 100_000, transfer: "t2")
    toEur.splitOfTransactionId = 42
    // A part of an income from another month stays out.
    var other = entry("p3", wallet: "usd", kind: .transferIn, amount: 9_000, date: day(12, 5), kept: 50_000, transfer: "t3")
    other.splitOfTransactionId = 99
    let s = WalletMonthIncome.summary(
      month: december, mainCurrency: "BRL", mainIncomeMinor: 1_000_000, mainIncomeIds: [42], wallets: [usd, eur],
      entries: [toUsd, toEur, other], todayRates: rates, now: now)
    XCTAssertEqual(s.rows.map(\.ownMinor), [300_000, 115_000, 16_000])
    XCTAssertEqual(s.rows.map(\.mainMinor), [300_000, 600_000, 100_000])
    XCTAssertEqual(s.totalMainMinor, 1_000_000)
    XCTAssertFalse(s.isEstimate)
  }

  func testReceivedIncomeKeepsItsDayValueAndFutureIncomeUsesTodaysRate() {
    let s = summary([
      // Arrived on the 5th at R$ 5,20: keeps R$ 520,00.
      entry("past", wallet: "usd", amount: 100_000, date: day(12, 5), kept: 520_000),
      // Arrives on the 20th: today's R$ 5,00, even though a value was kept at save.
      entry("future", wallet: "usd", amount: 100_000, date: day(12, 20), kept: 530_000),
    ])
    XCTAssertEqual(s.rows[1].mainMinor, 520_000 + 500_000)
    XCTAssertTrue(s.rows[1].isEstimate)
    XCTAssertTrue(s.isEstimate)
    XCTAssertFalse(s.rows[2].isEstimate)
  }

  func testReceivedIncomeWithNoKeptValueUsesTodaysRate() {
    let s = summary([entry("repeat", wallet: "eur", amount: 10_000, date: day(12, 1))])
    XCTAssertEqual(s.rows[2].mainMinor, 60_000)
    XCTAssertTrue(s.rows[2].isEstimate)
  }

  func testMissingRateKeepsOwnFigureOutOfTheTotal() {
    let s = summary(main: 200_000, [
      entry("a", wallet: "usd", amount: 100_000, date: day(12, 5), kept: 520_000),
      entry("b", wallet: "eur", amount: 20_000, date: day(12, 15)),
    ], rates: ["USD": 5_000_000])
    XCTAssertEqual(s.rows[2].ownMinor, 20_000)
    XCTAssertNil(s.rows[2].mainMinor)
    XCTAssertFalse(s.rows[2].isEstimate)
    XCTAssertEqual(s.missingRateCurrencies, ["EUR"])
    XCTAssertEqual(s.totalMainMinor, 720_000)
  }

  func testOtherMonthsAndUnlistedWalletsAreLeftOut() {
    let s = summary(wallets: [usd], [
      entry("nov", wallet: "usd", amount: 100_000, date: day(11, 28), kept: 500_000),
      entry("jan", wallet: "usd", amount: 100_000, date: Int(Calendar.current.date(
        from: DateComponents(year: 2027, month: 1, day: 5, hour: 12))!.timeIntervalSince1970), kept: 500_000),
      entry("eur", wallet: "eur", amount: 100_000, date: day(12, 5), kept: 600_000),
    ])
    XCTAssertEqual(s.rows.count, 2)
    XCTAssertEqual(s.rows[1].ownMinor, 0)
    XCTAssertEqual(s.totalMainMinor, 0)
  }

  func testEmptyMonthStillListsEveryAccount() {
    let s = summary([])
    XCTAssertEqual(s.rows.map(\.walletUuid), [nil, "usd", "eur"])
    XCTAssertEqual(s.rows.map(\.mainMinor), [0, 0, 0])
    XCTAssertTrue(s.isEmpty)
    XCTAssertFalse(s.isEstimate)
    XCTAssertEqual(s.missingRateCurrencies, [])
  }

  func testEmptyMonthNeedsNoRate() {
    let s = summary([], rates: [:])
    XCTAssertEqual(s.missingRateCurrencies, [])
    XCTAssertEqual(s.rows.map(\.mainMinor), [0, 0, 0])
  }
}
