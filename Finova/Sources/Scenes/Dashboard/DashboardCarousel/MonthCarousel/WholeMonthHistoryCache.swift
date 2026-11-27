//
//  WholeMonthHistoryCache.swift
//  Finova
//

import Foundation

/// The whole-month budget history for the wide-screen dashboard's history preview.
///
/// `BudgetHistoryService.history(includeWholeMonth: true)` runs the full balance pass and reads every
/// transaction and allocation, so it must never run while a month page draws. This computes it once
/// per ledger on a background queue, keeps the result until the ledger's data changes, and hands it
/// back on the main thread. Each month page only takes its six-month slice of the cached series.
final class WholeMonthHistoryCache {
  static let shared = WholeMonthHistoryCache()

  private let queue = DispatchQueue(label: "finova.wholeMonthHistory", qos: .userInitiated)
  /// Main-thread state.
  private var cache: [String: BudgetHistorySeries] = [:]
  private var waiting: [String: [(BudgetHistorySeries) -> Void]] = [:]
  private var generation = 0

  private init() {
    for name in [
      Notification.Name.transactionDataChanged, .allocationDataChanged, .budgetDataChanged,
      .creditCardDataChanged,
    ] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(dataChanged), name: name, object: nil)
    }
  }

  /// Calls `completion` on the main thread with the whole-month series for `scope`: at once when it
  /// is cached, otherwise after one background read shared by every caller waiting on that ledger.
  func series(for scope: LedgerScope, completion: @escaping (BudgetHistorySeries) -> Void) {
    assert(Thread.isMainThread)
    let key = Self.key(for: scope)
    if let cached = cache[key] {
      completion(cached)
      return
    }
    if waiting[key] != nil {
      waiting[key]?.append(completion)
      return
    }
    waiting[key] = [completion]
    let started = generation
    queue.async { [weak self] in
      let series = BudgetHistoryService().history(in: scope, includeWholeMonth: true).wholeMonth
      DispatchQueue.main.async {
        guard let self else { return }
        let callbacks = self.waiting.removeValue(forKey: key) ?? []
        // Data changed while reading: hand back what was read, but do not keep it.
        if started == self.generation {
          self.cache[key] = series
        }
        callbacks.forEach { $0(series) }
      }
    }
  }

  /// Drops the cached series, so the next page that asks reads the ledger again. The dashboard calls
  /// this when it reloads its data: some writes (the Demo seed, a sync, an import) reach the database
  /// without one of the change notifications above, and a series read before them would otherwise
  /// stay until the app restarts.
  func invalidate() {
    assert(Thread.isMainThread)
    generation += 1
    cache.removeAll()
  }

  @objc private func dataChanged() {
    DispatchQueue.main.async { [weak self] in
      self?.generation += 1
      self?.cache.removeAll()
    }
  }

  private static func key(for scope: LedgerScope) -> String {
    (scope.groupId ?? "personal") + "|" + (scope.localUid ?? "")
  }
}
