//
//  RepeatRule.swift
//  Finova
//
//  How a transaction repeats: every N weeks or months, on which days, until when.
//  Pure: reads and writes no rows. Android has the same rules in domain/series/RepeatRule.kt.
//

import Foundation

/// A calendar day as yyyymmdd (20270115). The same on every device, whatever its time zone.
typealias DayNumber = Int

/// A day of the month a transaction repeats on.
enum RepeatDay: Hashable, Comparable {
  /// 1 to 31. In a shorter month it is that month's last day.
  case day(Int)
  /// The last day of the month that is not on a weekend (`BusinessDayAdjuster`: no holidays).
  case lastWorkday

  var token: String {
    switch self {
    case .day(let day): return String(day)
    case .lastWorkday: return "W"
    }
  }

  init?(token: String) {
    if token == "W" { self = .lastWorkday; return }
    guard let day = Int(token), (1...31).contains(day) else { return nil }
    self = .day(day)
  }

  private var order: Int { if case .day(let day) = self { return day } else { return 32 } }
  static func < (a: RepeatDay, b: RepeatDay) -> Bool { a.order < b.order }
}

/// What the user picks in the form.
struct RepeatPattern: Equatable {
  enum Unit: String { case week = "w", month = "m" }

  var unit: Unit = .month
  var every: Int = 1
  /// Months only, sorted. Empty for weeks: the weekday is the one of the first date.
  var days: [RepeatDay] = []
  /// The last day a row may fall on. Nil: no end.
  var until: DayNumber?

  static let everyRange = 1...12

  /// Every month, one plain day, no end: the repeat Nituva always had. It needs no rule on its rows.
  func isPlainMonthly(on date: Date) -> Bool {
    unit == .month && every == 1 && until == nil && days == [.day(RepeatCalendar.parts(of: date).day)]
  }
}

/// The rule every row of a repeat carries (`Transactions.repeat_rule`, synced as text).
///
/// A repeat with several days is several series ("lanes"), one per day, that share `group`. So each
/// series still has at most one row per month, which is what every clean-up in the app (and every
/// older version of it) relies on. Their first rows have `is_recurring = 0`: older versions, which
/// do not know the rule, then never add months to them by themselves.
///
/// When the user changes the repeat, the later rows get the new rule and the earlier ones keep the old
/// rule, which then ends. Both have the same `group`, so "all" still means all.
///
/// Text: `1|group|m2|15,W|20270115|20271231|15` = version, group, unit + interval, days, first day,
/// last day (may be empty), lane.
struct RepeatRule: Equatable {
  var group: String
  var pattern: RepeatPattern
  var from: DayNumber
  /// Months: the token of the row's day. Weeks: the number of the row inside its month.
  var lane: String

  var text: String {
    let days = pattern.days.map(\.token).joined(separator: ",")
    let until = pattern.until.map(String.init) ?? ""
    return ["1", group, pattern.unit.rawValue + String(pattern.every), days, String(from), until, lane]
      .joined(separator: "|")
  }

  init(group: String, pattern: RepeatPattern, from: DayNumber, lane: String = "") {
    self.group = group
    self.pattern = pattern
    self.from = from
    self.lane = lane
  }

  /// Nil for a rule this version can not read. Such rows are then left as they are.
  init?(text: String?) {
    guard let parts = text?.split(separator: "|", omittingEmptySubsequences: false).map(String.init),
      parts.count == 7, parts[0] == "1", !parts[1].isEmpty,
      let unit = parts[2].first.flatMap({ RepeatPattern.Unit(rawValue: String($0)) }),
      let every = Int(parts[2].dropFirst()), every >= 1, let from = Int(parts[4]), from > 0
    else { return nil }
    let tokens = parts[3].split(separator: ",").map(String.init)
    let days = tokens.compactMap(RepeatDay.init(token:))
    guard days.count == tokens.count, parts[5].isEmpty || Int(parts[5]) != nil else { return nil }
    guard unit == .week || !days.isEmpty else { return nil }
    self.init(
      group: parts[1],
      pattern: RepeatPattern(unit: unit, every: every, days: days, until: Int(parts[5])),
      from: from, lane: parts[6])
  }

  func onLane(_ lane: String) -> RepeatRule {
    var copy = self
    copy.lane = lane
    return copy
  }

  struct Occurrence: Equatable {
    /// The day before any weekend shift. For the last workday it is the month's last day.
    let day: DayNumber
    let lane: String
    var isLastWorkday: Bool { lane == RepeatDay.lastWorkday.token }
  }

  /// The days of this repeat from `first` through `last`, in order.
  func occurrences(from first: DayNumber, through last: DayNumber) -> [Occurrence] {
    let low = max(first, from)
    let high = min(last, pattern.until ?? last)
    guard low <= high, let start = RepeatCalendar.date(from) else { return [] }
    var result: [Occurrence] = []

    switch pattern.unit {
    case .week:
      let step = 7 * pattern.every
      let calendar = RepeatCalendar.calendar
      var index = 0
      while index < 5_000, let date = calendar.date(byAdding: .day, value: step * index, to: start) {
        let day = RepeatCalendar.number(date)
        if day > high { break }
        // Two rows of one lane are never in one month: they are `step` days apart.
        if day >= low { result.append(Occurrence(day: day, lane: String((day % 100 - 1) / step))) }
        index += 1
      }

    case .month:
      var year = from / 10_000
      var month = from / 100 % 100
      for _ in 0..<1_200 {
        guard year * 10_000 + month * 100 <= high else { break }
        let length = HolidayCalendar.daysInMonth(month, year: year)
        for repeatDay in pattern.days {
          let day: Int
          let landing: DayNumber
          switch repeatDay {
          case .day(let picked):
            day = year * 10_000 + month * 100 + min(picked, length)
            landing = day
          case .lastWorkday:
            day = year * 10_000 + month * 100 + length
            landing = RepeatCalendar.lastWorkday(day)
          }
          if landing >= low, landing <= high {
            result.append(Occurrence(day: day, lane: repeatDay.token))
          }
        }
        month += pattern.every
        year += (month - 1) / 12
        month = (month - 1) % 12 + 1
      }
      result.sort { ($0.day, $0.lane) < ($1.day, $1.lane) }
    }
    return result
  }
}

/// Day numbers and dates in the phone's own time zone, like every date the user picks.
enum RepeatCalendar {
  static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone.current
    return calendar
  }

  static func parts(of date: Date) -> (year: Int, month: Int, day: Int) {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return (parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
  }

  static func number(_ date: Date) -> DayNumber {
    let parts = parts(of: date)
    return parts.year * 10_000 + parts.month * 100 + parts.day
  }

  /// Noon, as `OccurrenceDateCalculator` does: midnight is one clock change from the day before.
  static func date(_ day: DayNumber) -> Date? {
    calendar.date(from: DateComponents(year: day / 10_000, month: day / 100 % 100, day: day % 100, hour: 12))
  }

  /// The date a row is saved with. Each day of a repeat gets its own second, so two of them that land
  /// on one date (the 30th and the 31st, in February) are not equal: the duplicate clean-up removes
  /// rows with the same name, amount and exact time.
  static func date(_ occurrence: RepeatRule.Occurrence) -> Date? {
    guard let noon = date(occurrence.day) else { return nil }
    let second = occurrence.isLastWorkday ? 32 : Int(occurrence.lane) ?? 0
    return calendar.date(byAdding: .second, value: second, to: noon)
  }

  static func dayBefore(_ day: DayNumber) -> DayNumber {
    guard let date = date(day), let before = calendar.date(byAdding: .day, value: -1, to: date) else { return day }
    return number(before)
  }

  static func lastWorkday(_ monthEnd: DayNumber) -> DayNumber {
    guard let date = date(monthEnd) else { return monthEnd }
    return number(BusinessDayAdjuster.adjust(date, rule: .previousBusinessDay, calendar: calendar))
  }
}
