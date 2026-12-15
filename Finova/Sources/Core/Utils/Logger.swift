//
//  Logger.swift
//  FinanceApp
//
//  Created by Cursor on 27/01/25.
//

import Foundation
import os
import CloudKit

/// Centralized logging system for performance optimization
enum LogLevel: Int, CaseIterable {
  case debug = 0
  case info = 1
  case warning = 2
  case error = 3

  var emoji: String {
    switch self {
    case .debug: return "🔍"
    case .info: return "ℹ️"
    case .warning: return "⚠️"
    case .error: return "❌"
    }
  }
}

class Logger {
  static let shared = Logger()

  private let currentLogLevel: LogLevel
  private static let system = os.Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nituva", category: "Nituva")

  private init() {
    #if DEBUG
      // In debug mode, show all logs
      self.currentLogLevel = .debug
    #else
      // In production, only show warnings and errors
      self.currentLogLevel = .warning
    #endif
  }

  /// Public in the system log: only the error's domain and code (for a CKError also its partial
  /// errors' codes), never its text. Enough to tell "cloudkit.share not in Production" (code 15,
  /// serverRejectedRequest) from an iCloud account problem (code 9, notAuthenticated).
  static func errorCode(_ context: String, _ error: Error) {
    let ns = error as NSError
    var codes = "\(ns.domain)/\(ns.code)"
    if let partial = ns.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error] {
      codes += " partial " + Set(partial.values.map { "\(($0 as NSError).code)" }).sorted().joined(separator: ",")
    }
    system.error("\(context, privacy: .public) \(codes, privacy: .public)")
  }

  /// Public in the system log, in every build: a fixed context and a detail made only of names,
  /// numbers and error codes (the caller builds it; never ids, tokens, text or amounts).
  static func publicNote(_ context: String, _ detail: String) {
    system.warning("\(context, privacy: .public) \(detail, privacy: .public)")
  }

  func log(
    _ message: String, level: LogLevel = .info, file: String = #file, function: String = #function,
    line: Int = #line
  ) {
    guard level.rawValue >= currentLogLevel.rawValue else { return }

    let fileName = URL(fileURLWithPath: file).lastPathComponent
    let logMessage = "\(level.emoji) [\(fileName):\(line)] \(function): \(message)"

    #if DEBUG
      print(logMessage)
    #else
      // Release: print() goes nowhere on a phone, so warnings and errors also go to the unified log
      // (Console.app, filter "Nituva"). Only the place in the code is public; the message can hold
      // record names, ids or row values, so it stays private (<private> without a logging profile).
      // `Logger.errorCode` adds a public error domain and code where an alert needs one.
      if level.rawValue >= LogLevel.warning.rawValue {
        print(logMessage)
        let place = "\(fileName):\(line) \(function)"
        if level == .error {
          Self.system.error("\(place, privacy: .public): \(message, privacy: .private)")
        } else {
          Self.system.warning("\(place, privacy: .public): \(message, privacy: .private)")
        }
      }
    #endif
  }

  func debug(
    _ message: String, file: String = #file, function: String = #function, line: Int = #line
  ) {
    log(message, level: .debug, file: file, function: function, line: line)
  }

  func info(
    _ message: String, file: String = #file, function: String = #function, line: Int = #line
  ) {
    log(message, level: .info, file: file, function: function, line: line)
  }

  func warning(
    _ message: String, file: String = #file, function: String = #function, line: Int = #line
  ) {
    log(message, level: .warning, file: file, function: function, line: line)
  }

  func error(
    _ message: String, file: String = #file, function: String = #function, line: Int = #line
  ) {
    log(message, level: .error, file: file, function: function, line: line)
  }
}

// Convenience global functions for easier migration
func logDebug(
  _ message: String, file: String = #file, function: String = #function, line: Int = #line
) {
  Logger.shared.debug(message, file: file, function: function, line: line)
}

func logInfo(
  _ message: String, file: String = #file, function: String = #function, line: Int = #line
) {
  Logger.shared.info(message, file: file, function: function, line: line)
}

func logWarning(
  _ message: String, file: String = #file, function: String = #function, line: Int = #line
) {
  Logger.shared.warning(message, file: file, function: function, line: line)
}

func logError(
  _ message: String, file: String = #file, function: String = #function, line: Int = #line
) {
  Logger.shared.error(message, file: file, function: function, line: line)
}
