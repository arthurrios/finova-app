//
//  DBHelper+SyncIdentity.swift
//  Finova
//
//  Sync plan step 3b: links and identities that travel. Nothing here sends data anywhere.
//

import Foundation

extension DBHelper {

    /// `WalletEntries.split_of_tx_uuid`: the uuid twin of the local integer `split_of_tx_id`
    /// (docs/sync-wire-format.md section 5, gap 1). Runs on each launch, before the clock triggers
    /// are built, so they see the column.
    ///
    /// Two triggers keep the twin in step with the integer, the same way the uuid backstop works:
    /// every path that writes `split_of_tx_id` (split, re-split, unlink) gets the uuid with no edit.
    func migrateSplitOfTransactionUuid() {
        let columns = Set(queryRows("SELECT name FROM pragma_table_info('WalletEntries');", [])
            .compactMap { $0["name"] as? String })
        guard !columns.isEmpty else { return }
        if !columns.contains("split_of_tx_uuid") {
            runStatement("ALTER TABLE WalletEntries ADD COLUMN split_of_tx_uuid TEXT;", [])
        }
        runStatement("""
            UPDATE WalletEntries
               SET split_of_tx_uuid = (SELECT t.uuid FROM Transactions t WHERE t.id = WalletEntries.split_of_tx_id)
             WHERE split_of_tx_id IS NOT NULL AND split_of_tx_uuid IS NULL;
            """, [])
        let mirror = """
            UPDATE WalletEntries
               SET split_of_tx_uuid = (SELECT t.uuid FROM Transactions t WHERE t.id = NEW.split_of_tx_id)
             WHERE id = NEW.id;
            """
        runStatement("""
            CREATE TRIGGER IF NOT EXISTS trg_walletentries_split_uuid_ins AFTER INSERT ON WalletEntries
            WHEN NEW.split_of_tx_id IS NOT NULL
            BEGIN \(mirror) END;
            """, [])
        runStatement("""
            CREATE TRIGGER IF NOT EXISTS trg_walletentries_split_uuid_upd AFTER UPDATE OF split_of_tx_id ON WalletEntries
            WHEN NEW.split_of_tx_id IS NOT OLD.split_of_tx_id
            BEGIN \(mirror) END;
            """, [])
    }

    /// Gives every existing budget and live currency budget the uuid every device derives for its
    /// natural key (`DeterministicIdentity.budget` / `.currencyBudget`). Runs once.
    ///
    /// These rows have a unique natural key and no other row points at their uuid, so re-keying them
    /// is safe. Without it, two devices that each set January would bring two different uuids for
    /// one unique (account, month) into the first sync. Runs with `applying = 1`: a migration is not
    /// a user edit, so it stamps no clocks.
    ///
    /// A derived uuid that another row already holds is not taken: that row keeps its uuid and this
    /// one keeps its own (the unique index would refuse it anyway). Version 2 runs again on databases
    /// that ran version 1, whose month key depended on the phone's zone.
    func rekeyNaturalKeyRowsIfNeeded() {
        let doneKey = "natural_key_uuids_v2"
        guard queryRows("SELECT 1 AS done FROM SyncState WHERE key = ?;", [doneKey]).isEmpty else { return }

        var changes: [(sql: String, bindings: [Any?])] = []
        for row in queryRows("SELECT rowid AS rid, uuid, user_id, shared_group_id, month_date FROM Budgets;", []) {
            guard let rid = row["rid"] as? Int, let month = row["month_date"] as? Int else { continue }
            let derived = DeterministicIdentity.budget(
                userId: row["user_id"] as? String ?? "",
                sharedGroupId: row["shared_group_id"] as? String ?? "", monthDate: month)
            if row["uuid"] as? String != derived {
                changes.append((
                    "UPDATE Budgets SET uuid = ? WHERE rowid = ? AND NOT EXISTS (SELECT 1 FROM Budgets WHERE uuid = ?);",
                    [derived, rid, derived]))
            }
        }
        for row in queryRows("""
            SELECT id, uuid, user_id, currency, month_date FROM CurrencyBudgets WHERE is_deleted = 0;
            """, []) {
            guard let id = row["id"] as? Int, let currency = row["currency"] as? String,
                  let month = row["month_date"] as? Int else { continue }
            let derived = DeterministicIdentity.currencyBudget(
                userId: row["user_id"] as? String ?? "", currency: currency, monthDate: month)
            if row["uuid"] as? String != derived {
                changes.append((
                    "UPDATE CurrencyBudgets SET uuid = ? WHERE id = ? AND NOT EXISTS (SELECT 1 FROM CurrencyBudgets WHERE uuid = ?);",
                    [derived, id, derived]))
            }
        }
        // Plan step 3, risk fix: a copy of the database before a migration rewrites user rows.
        if !changes.isEmpty { snapshotDatabase(tag: "pre-sync-identity") }

        do {
            try inTransaction {
                runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", [])
                defer { runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
                for change in changes { runStatement(change.sql, change.bindings) }
                runStatement("INSERT OR REPLACE INTO SyncState (key, value) VALUES (?, '1');", [doneKey])
            }
        } catch {
            logError("[Sync] Could not give budgets their derived uuids: \(error)")
        }
    }

    /// Local id → uuid of every transaction. Duplicate cleanup keeps the row with the smallest uuid,
    /// which is the same answer on every device; the local id is not.
    func transactionUuidsById() -> [Int: String] {
        var result: [Int: String] = [:]
        for row in queryRows("SELECT id, uuid FROM Transactions WHERE uuid IS NOT NULL;", []) {
            if let id = row["id"] as? Int, let uuid = row["uuid"] as? String { result[id] = uuid }
        }
        return result
    }
}
