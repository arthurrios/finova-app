//
//  RepeatRuleTests.swift
//  FinovaTests
//

import XCTest

@testable import Finova

final class RepeatRuleTests: XCTestCase {
  private func rule(_ unit: RepeatPattern.Unit = .month, _ every: Int = 1, _ days: [RepeatDay] = [],
                    until: Int? = nil, from: Int) -> RepeatRule {
    RepeatRule(group: "g", pattern: RepeatPattern(unit: unit, every: every, days: days, until: until), from: from)
  }

  private func days(_ rule: RepeatRule, _ from: Int, _ to: Int) -> [Int] {
    rule.occurrences(from: from, through: to).map(\.day)
  }

  func testTheTextGoesThereAndBack() {
    let all = [
      rule(.month, 1, [.day(15), .lastWorkday], from: 20270115).onLane("W"),
      rule(.month, 2, [.day(5)], until: 20281231, from: 20270205).onLane("5"),
      rule(.week, 2, until: 20270630, from: 20270108).onLane("0"),
    ]
    for one in all { XCTAssertEqual(RepeatRule(text: one.text), one) }
    XCTAssertEqual(all[0].text, "1|g|m1|15,W|20270115||W")
    XCTAssertEqual(all[2].text, "1|g|w2||20270108|20270630|0")
  }

  func testARuleOfANewerVersionIsNotGuessed() {
    for text in ["2|g|m1|15|20270115||15", "1|g|y1|15|20270115||15", "1|g|m1|15,X|20270115||15",
                 "1|g|m0|15|20270115||15", "1|g|m1||20270115||15", "", "1|g|m1|15|20270115|soon|15"] {
      XCTAssertNil(RepeatRule(text: text), text)
    }
    XCTAssertNil(RepeatRule(text: nil))
  }

  func testTwoDaysAMonthClampInShortMonths() {
    XCTAssertEqual(
      days(rule(.month, 1, [.day(15), .day(31)], from: 20270115), 20270101, 20270430),
      [20270115, 20270131, 20270215, 20270228, 20270315, 20270331, 20270415, 20270430])
  }

  func testEveryTwoMonths() {
    XCTAssertEqual(
      days(rule(.month, 2, [.day(10)], from: 20270210), 20270101, 20271231),
      [20270210, 20270410, 20270610, 20270810, 20271010, 20271210])
    // The months stay the same when only a later part is asked for.
    XCTAssertEqual(days(rule(.month, 2, [.day(10)], from: 20270210), 20270501, 20270831), [20270610, 20270810])
    XCTAssertEqual(days(rule(.month, 5, [.day(1)], from: 20261101), 20261101, 20271231), [20261101, 20270401, 20270901])
  }

  func testEveryTwoWeeksNeverPutsTwoRowsOfALaneInOneMonth() {
    for every in 1...6 {
      let list = rule(.week, every, from: 20270101).occurrences(from: 20270101, through: 20291231)
      XCTAssertEqual(Set(list.map { "\($0.day / 100)|\($0.lane)" }).count, list.count)
    }
    XCTAssertEqual(
      days(rule(.week, 2, from: 20270108), 20270101, 20270228), [20270108, 20270122, 20270205, 20270219])
  }

  func testTheEndDateIsTheLastDay() {
    XCTAssertEqual(
      days(rule(.month, 1, [.day(10)], until: 20270310, from: 20270110), 20270101, 20271231),
      [20270110, 20270210, 20270310])
    XCTAssertEqual(days(rule(.month, 1, [.day(10)], until: 20270309, from: 20270110), 20270101, 20271231).count, 2)
  }

  func testTheLastWorkdayIsNeverOnAWeekend() {
    // 31 January 2027 is a Sunday, 28 February 2027 too.
    XCTAssertEqual(RepeatCalendar.lastWorkday(20270131), 20270129)
    XCTAssertEqual(RepeatCalendar.lastWorkday(20270228), 20270226)
    XCTAssertEqual(RepeatCalendar.lastWorkday(20270331), 20270331)
    // It counts by the day the money moves, not by the last day of the month.
    XCTAssertEqual(days(rule(.month, 1, [.lastWorkday], until: 20270129, from: 20270101), 20270101, 20271231), [20270131])
    XCTAssertEqual(days(rule(.month, 1, [.lastWorkday], from: 20270130), 20270101, 20270228), [20270228])
  }

  func testOnlyThePlainMonthlyRepeatNeedsNoRule() {
    let date = RepeatCalendar.date(20270115)!
    XCTAssertTrue(RepeatPattern(days: [.day(15)]).isPlainMonthly(on: date))
    XCTAssertFalse(RepeatPattern(days: [.day(16)]).isPlainMonthly(on: date))
    XCTAssertFalse(RepeatPattern(days: [.day(15), .day(27)]).isPlainMonthly(on: date))
    XCTAssertFalse(RepeatPattern(every: 2, days: [.day(15)]).isPlainMonthly(on: date))
    XCTAssertFalse(RepeatPattern(days: [.day(15)], until: 20271231).isPlainMonthly(on: date))
    XCTAssertFalse(RepeatPattern(unit: .week).isPlainMonthly(on: date))
  }
}
