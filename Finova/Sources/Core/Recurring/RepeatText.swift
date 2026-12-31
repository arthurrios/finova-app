//
//  RepeatText.swift
//  Finova
//
//  A repeat in words: "Every month · day 15 and last workday · until 12/31/2027".
//

import UIKit

extension RepeatDay {
  var title: String {
    switch self {
    case .day(let day): return "repeat.day".localized(day)
    case .lastWorkday: return "repeat.lastWorkday".localized
    }
  }
}

extension RepeatPattern {
  /// The first day of this repeat on or after `date`: where it starts. Nil when it has none.
  func firstDate(from date: Date) -> Date? {
    let day = RepeatCalendar.number(date)
    return RepeatRule(group: "first", pattern: self, from: day).occurrences(from: day, through: day + 40_000).first
      .flatMap { RepeatCalendar.date($0.isLastWorkday ? RepeatCalendar.lastWorkday($0.day) : $0.day) }
  }

  /// `date` gives a weekly repeat its weekday. An allocation by months has no day to name.
  func summary(from date: Date, showsDays: Bool = true) -> String {
    var parts: [String] = []
    switch unit {
    case .week:
      parts.append(every == 1 ? "repeat.everyWeek".localized : "repeat.everyWeeks".localized(every))
      parts.append(Self.weekday(of: date))
    case .month:
      parts.append(every == 1 ? "repeat.everyMonth".localized : "repeat.everyMonths".localized(every))
      if showsDays, !days.isEmpty { parts.append(Self.list(days)) }
    }
    if let until, let last = RepeatCalendar.date(until) {
      parts.append("repeat.until".localized(DateFormatter.fullDateFormatter.string(from: last)))
    }
    return parts.joined(separator: " · ")
  }

  static func weekday(of date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    formatter.dateFormat = "EEEE"
    return formatter.string(from: date)
  }

  private static func list(_ days: [RepeatDay]) -> String {
    let numbers = days.compactMap { day -> String? in
      if case .day(let number) = day { return String(number) } else { return nil }
    }
    var words: [String] = []
    if numbers.count == 1 { words.append("repeat.day".localized(Int(numbers[0]) ?? 1)) }
    if numbers.count > 1 {
      words.append("repeat.days".localized(join(numbers)))
    }
    if days.contains(.lastWorkday) { words.append("repeat.lastWorkday".localized) }
    return join(words)
  }

  private static func join(_ words: [String]) -> String {
    guard words.count > 1, let last = words.last else { return words.first ?? "" }
    return words.dropLast().joined(separator: ", ") + " " + "repeat.and".localized + " " + last
  }
}

extension RepeatSeries {
  /// "Day 15, this one and later", for a row of a repeat with several days a month. Nil otherwise:
  /// then "this and future" says the same.
  static func oneDayTitle(for id: Int?, deleting: Bool, db: DBHelper = .shared) -> String? {
    guard let id, let rule = rule(of: id, db: db), rule.pattern.unit == .month, rule.pattern.days.count > 1,
      let day = RepeatDay(token: rule.lane)
    else { return nil }
    let name = day.title.prefix(1).uppercased() + day.title.dropFirst()
    return (deleting ? "repeat.delete.thisDay" : "repeat.edit.thisDay").localized(name)
  }
}
