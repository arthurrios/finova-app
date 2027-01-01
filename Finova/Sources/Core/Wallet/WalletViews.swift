//
//  WalletViews.swift
//  Finova
//
//  A person's own views (all-wallets/rules.md, 12): a name and the accounts chosen for it, shown on
//  the same dashboard as "All wallets" with only those added up. The accounts IN it are kept, so a new
//  wallet joins no view by itself, and an account may be in several.
//
//  One `SyncSettings` row for each view, in the person's own settings, also for a group's wallets. A
//  row's `name` does not travel, so its uuid is random and the value says what it is ("view:" + JSON).
//  Builds from before this keep the rows and send them on.
//

import Foundation

struct WalletView: Equatable {
  let uuid: String
  var name: String
  /// Wallet uuids, `WalletService.mainAccountId` for the main account. May name wallets that are gone.
  var accounts: Set<String>
  var order = 0

  /// The id the wallet picker and the dashboard use. Also its total's plan key.
  var id: String { BudgetKey.view(uuid) }

  fileprivate struct Stored: Codable {
    var accounts: [String]
    var group: String?
    var name: String
    var order: Int?
  }
  fileprivate static let prefix = "view:"
}

extension BudgetKey {
  private static let viewPrefix = "view:"
  static func view(_ uuid: String) -> String { viewPrefix + uuid }
  static func viewUuid(_ key: String) -> String? {
    key.hasPrefix(viewPrefix) ? String(key.dropFirst(viewPrefix.count)) : nil
  }
  /// A plan over several accounts: no spending of its own, only an amount.
  static func isTotal(_ key: String) -> Bool { key == total || viewUuid(key) != nil }
}

extension WalletService {
  /// This space's views with at least one account that still exists and is open, in the person's order.
  var views: [WalletView] {
    let open = Set(wallets().map(\.uuid) + [Self.mainAccountId])
    return storedViews().filter { !$0.accounts.isDisjoint(with: open) }
  }

  func view(id: String) -> WalletView? { views.first { $0.id == id } }

  private func storedViews() -> [WalletView] {
    guard let user else { return [] }
    return db.queryRows("""
      SELECT uuid, CAST(value AS TEXT) AS text FROM SyncSettings
       WHERE user_id = ? AND is_deleted = 0 AND value LIKE 'view:%';
      """, [user]).compactMap { row -> WalletView? in
      guard let uuid = row["uuid"] as? String, let text = row["text"] as? String,
            let stored = try? JSONDecoder().decode(
              WalletView.Stored.self, from: Data(text.dropFirst(WalletView.prefix.count).utf8)),
            stored.group == groupId else { return nil }
      return WalletView(uuid: uuid, name: stored.name, accounts: Set(stored.accounts), order: stored.order ?? 0)
    }.sorted { ($0.order, $0.name, $0.uuid) < ($1.order, $1.name, $1.uuid) }
  }

  /// Makes a view, last in the list. Nil with no name, no account or no signed-in person.
  @discardableResult
  func createView(name: String, accounts: Set<String>) -> WalletView? {
    let view = WalletView(
      uuid: UUID().uuidString, name: name, accounts: accounts, order: (storedViews().last?.order ?? -1) + 1)
    return saveView(view)
  }

  /// Saves the whole view. The name is cut to `SyncedSettings.maxNameLength`.
  @discardableResult
  func saveView(_ view: WalletView) -> WalletView? {
    var view = view
    view.name = String(view.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SyncedSettings.maxNameLength))
    guard let user, !view.name.isEmpty, !view.accounts.isEmpty else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let json = try? encoder.encode(WalletView.Stored(
      accounts: view.accounts.sorted(), group: groupId, name: view.name, order: view.order)) else { return nil }
    let text = WalletView.prefix + String(decoding: json, as: UTF8.self)
    let exists = !db.queryRows(
      "SELECT 1 AS x FROM SyncSettings WHERE uuid = ? AND user_id = ?;", [view.uuid, user]).isEmpty
    guard exists
      ? db.runStatement(
        "UPDATE SyncSettings SET value = ?, is_deleted = 0 WHERE uuid = ? AND user_id = ?;", [text, view.uuid, user])
      : db.runStatement(
        "INSERT INTO SyncSettings (uuid, user_id, name, value) VALUES (?, ?, 'walletView', ?);", [view.uuid, user, text])
    else { return nil }
    notifyChanged()
    return view
  }

  /// Deletes the view and its own totals. Wallets, their plans and "All wallets" stay as they are.
  func deleteView(_ view: WalletView) throws {
    guard let user else { return }
    try DeleteAct.run(account: DeleteAct.currentAccount, db: db) {
      guard db.runStatement("UPDATE SyncSettings SET is_deleted = 1 WHERE uuid = ? AND user_id = ?;", [view.uuid, user]),
            deletePlan(key: view.id, now: Int(nowDate.timeIntervalSince1970)) else { throw WalletError.writeFailed }
    }
    notifyChanged()
  }

  /// Everyone who is not in the view, archived wallets too.
  func accountsLeftOut(of view: WalletView) -> Set<String> {
    Set(wallets(includeArchived: true).map(\.uuid) + [Self.mainAccountId]).subtracting(view.accounts)
  }
}
