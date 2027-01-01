//
//  DateFormatter.swift
//  FinanceApp
//
//  Created by Arthur Rios on 11/05/25.
//

import Foundation

extension DateFormatter {

  static let yyyyMMdd: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.locale = Locale.current
    formatter.timeZone = TimeZone.current
    return formatter
  }()

  static let monthYearFormatter: DateFormatter = {
    let fmt = DateFormatter()
    fmt.dateFormat = DateFormatter.dateFormat(
      fromTemplate: "MM/yyyy",
      options: 0,
      locale: Locale.current
    )
    fmt.locale = Locale.current
    fmt.timeZone = TimeZone.current  // Use user's timezone instead of UTC
    return fmt
  }()

  /// Day only ("26"), for lists where the month and year are already on screen.
  static let dayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "dd"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone.current
    return formatter
  }()

  /// The date text of date FIELDS, written and read back with this same formatter, in the user's
  /// own order: "12/20/2026" in en-US, "20/12/2026" in pt-BR (as before). Views and view models
  /// pass date strings made by it, so both sides must keep using it. It never touches storage:
  /// dates are saved as `Date`s.
  static let fullDateFormatter: DateFormatter = fullDate(locale: .current)

  static func fullDate(locale: Locale) -> DateFormatter {
    localized(template: "ddMMyyyy", locale: locale)
  }

  // MARK: Display only

  /// A date as the user reads it, in their own order: "20/12/2026" in pt-BR, "12/20/2026" in
  /// en-US. DISPLAY ONLY: never parse with it and never store or compare its output. Text that is
  /// read back (date fields, view-model date strings) uses `fullDateFormatter`: same order.
  static let displayDate: DateFormatter = displayDate(locale: .current)

  /// Day and month in the user's own order: "20/12" in pt-BR, "12/20" in en-US. Display only.
  static let displayDayMonth: DateFormatter = displayDayMonth(locale: .current)

  /// Day and short month: "Dec 28" in en-US, "28 de dez." in pt-BR. Display only.
  static let displayMonthDay: DateFormatter = localized(template: "MMMd", locale: .current)

  static func displayDate(locale: Locale) -> DateFormatter {
    localized(template: "ddMMyyyy", locale: locale)
  }

  static func displayDayMonth(locale: Locale) -> DateFormatter {
    localized(template: "ddMM", locale: locale)
  }

  private static func localized(template: String, locale: Locale) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = locale
    // Gregorian always, like the fixed formatter before it: same years for every user.
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone.current
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter
  }

  // Debug formatter for troubleshooting
  static let debugDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "dd/MM/yyyy"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone.current
    return formatter
  }()

  static let monthFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MMM"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone.current  // Use user's timezone instead of UTC
    return formatter
  }()

  static let yearFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("yyyy")
    formatter.locale = Locale.current
    formatter.timeZone = TimeZone.current
    return formatter
  }()

  static let keyFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.timeZone = TimeZone.current  // Use user's timezone instead of UTC
    df.dateFormat = "yyyy-MM"
    return df
  }()

  static let keyToDate: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM"
    return formatter
  }()

  /// Compact month + two-digit year, e.g. "Jan/27". Used where a list row has to name a billing
  /// month without crowding out the amount beside it.
  static let monthYearShortFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MMM/yy"
    formatter.locale = Locale.current
    formatter.timeZone = TimeZone.current
    return formatter
  }()

  static let debugTimestampFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter
  }()
}
