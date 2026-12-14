//
//  GroupCategoryCopies.swift
//  Finova
//
//  Custom categories in a family group (docs/family-groups-build.md "Custom categories").
//
//  A group row names its category by key (`custom_<uuid>`). The category row itself used to be
//  personal only, so the other members had no row for that key and showed "unknown". Now a group
//  has its OWN category rows: same key, `shared_group_id` = the group, `created_by_uid` = the member
//  who made it, and a uuid of its own (every uuid on a phone stays in one space).
//
//  New categories made while a group is on screen are group rows from the start
//  (`CategoryCatalog.create`). This file covers the rows that point at a member's PERSONAL custom
//  category: rows from before this fix, Transparent Mode copies and "Start from my personal data".
//  The member who has that personal row adds a group copy of it. The personal row is only read.
//
//  Safety:
//  - Never before the group's first full pull (the caller checks): the copy uuid is fixed per
//    group and key, so a copy written early could beat a newer edit already in the cloud.
//  - Never over an existing group row, live or deleted: a category the group deleted stays deleted.
//  - Only when this login may add to the group (`GroupRules`, the transactions "add" switch); the
//    other phones check the same through `GroupChangeGuard`.
//

import Foundation

enum GroupCategoryCopies {

    /// The uuid of the group copy of one key. The same on every phone of the maker, so two phones
    /// of one member never make two copies.
    static func copyUuid(groupId: String, key: String) -> String {
        DeterministicIdentity.v5("groupcategory|\(groupId)|\(key)")
    }

    /// Custom keys that live rows of the group use and the group has no category row for.
    static func missingKeys(groupId: String, db: DBHelper) -> [String] {
        db.queryRows("""
            SELECT DISTINCT k FROM (
                SELECT category AS k FROM Transactions
                 WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0)
                UNION SELECT category_key FROM BudgetAllocations
                 WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0)
                UNION SELECT category FROM WalletEntries WHERE shared_group_id = ? AND is_deleted = 0
                UNION SELECT category_key FROM CurrencyBudgetAllocations WHERE shared_group_id = ? AND is_deleted = 0
            )
             WHERE k IS NOT NULL AND k <> ''
               AND NOT EXISTS (SELECT 1 FROM Categories c WHERE c.shared_group_id = ? AND c.key = k)
             ORDER BY k;
            """, [groupId, groupId, groupId, groupId, groupId])
            .compactMap { $0["k"] as? String }
            .filter { BuiltInCategory(rawValue: $0) == nil }
    }

    /// Adds a group copy of each of this login's custom categories that the group uses and does not
    /// have. Returns how many were added. Personal rows are read, never written.
    @discardableResult
    static func ensure(groupId: String, account: String, db: DBHelper,
                       now: Date = Date()) throws -> Int {
        let keys = missingKeys(groupId: groupId, db: db)
        guard !keys.isEmpty, let group = GroupSpaceStore.load(groupId: groupId, db: db),
              GroupRules.decide(.create(.transactions), me: account, in: group, hydrated: true).isAllowed
        else { return 0 }
        let seconds = Int(now.timeIntervalSince1970)
        var added = 0
        for key in keys {
            guard let source = db.queryRows("""
                SELECT name, name_language, icon_asset, color_index, sort_order FROM Categories
                 WHERE key = ? AND user_id = ? AND shared_group_id IS NULL AND is_builtin = 0
                 LIMIT 1;
                """, [key, account]).first else { continue }  // another member's: their phone adds it
            guard db.runStatement("""
                INSERT INTO Categories (key, uuid, is_builtin, name, name_language, icon_asset, color_index,
                                        sort_order, is_hidden, is_deleted, user_id, created_at, updated_at,
                                        shared_group_id, created_by_uid)
                SELECT ?, ?, 0, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?, ?, ?
                 WHERE NOT EXISTS (SELECT 1 FROM Categories WHERE shared_group_id = ? AND key = ?);
                """, [key, copyUuid(groupId: groupId, key: key), source["name"], source["name_language"],
                      source["icon_asset"], source["color_index"], source["sort_order"] ?? 0,
                      account, seconds, seconds, groupId, account, groupId, key])
            else { throw SyncStoreError.writeFailed("group category \(key)") }
            added += db.lastChangeCount > 0 ? 1 : 0
        }
        if added > 0 {
            logInfo("[Groups] \(groupId.prefix(8)): added \(added) group cop\(added == 1 ? "y" : "ies") of custom categories")
        }
        return added
    }
}
