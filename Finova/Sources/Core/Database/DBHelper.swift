//
//  DBHelper.swift
//  FinanceApp
//
//  Created by Arthur Rios on 21/05/25.
//

import Foundation
import SQLite3

enum DBError: Error {
    case openDatabaseFailed
    case prepareFailed(message: String)
    case stepFailed(message: String)
}

/// SQLITE_TRANSIENT tells SQLite to make its own copy of the string
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

class DBHelper {
    static let shared = DBHelper()

    private var db: OpaquePointer?
    private(set) var isInitialized = false
    /// Why the last open failed (nil when it worked).
    private(set) var initializationError: Error?

    /// Where this instance's SQLite file lives. `nil` means the app's real database.
    /// Only tests pass a value, so they can stand up genuinely independent "devices".
    private let overridePath: URL?

    /// The id this database stamps into its sync clocks (`SyncDeviceId`). Tests give each
    /// simulated device its own; the app uses the Keychain id of this install.
    private(set) var syncDeviceId: String

    /// Serial queue to ensure thread-safe database access
    private let dbQueue = DispatchQueue(label: "com.finova.dbhelper", qos: .userInitiated)

    private init() {
        self.overridePath = nil
        self.syncDeviceId = SyncDeviceId.current()
        // A restore the user chose is applied here, before the file is opened, so no connection
        // ever sees the swap. It saves the current database as a "pre-restore" backup first.
        BackupService.shared.applyPendingRestoreIfNeeded()
        initializeDatabase()
    }

    /// Creates an isolated database at `path`, fully migrated, sharing no state with `.shared`.
    ///
    /// This exists so two `DeviceSimulator`s in the test suite are actually two devices. Until now
    /// `DBHelper` was a singleton on one fixed file, so both "devices" in the cross-device tests
    /// read and wrote the SAME database as the SAME user — which is why `testCreateOnA_SyncToB`
    /// passed: the row had never left. Those tests would pass with sync entirely disabled.
    init(path: URL, syncDeviceId: String? = nil) {
        self.overridePath = path
        self.syncDeviceId = syncDeviceId.flatMap { SyncDeviceId.isValid($0) ? $0 : nil } ?? SyncDeviceId.random()
        initializeDatabase()
    }

    /// The indexes `createTransactionsTable` and `createCreditCardStatementsTable` meant to create.
    ///
    /// Both put `CREATE TABLE` and their `CREATE INDEX` lines in one string passed to
    /// `sqlite3_prepare_v2`, which compiles only the first statement, so the indexes never existed on
    /// any device and every date, category, parent and statement lookup scanned the whole table.
    /// `sqlite3_exec` runs every statement in the string. Idempotent, so it runs on each launch.
    private func createMissingIndexes() {
        let sql = """
            CREATE INDEX IF NOT EXISTS idx_tx_date              ON Transactions(date);
            CREATE INDEX IF NOT EXISTS idx_tx_category          ON Transactions(category);
            CREATE INDEX IF NOT EXISTS idx_tx_budget_month_date ON Transactions(budget_month_date);
            CREATE INDEX IF NOT EXISTS idx_tx_parent_id         ON Transactions(parent_transaction_id);
            CREATE INDEX IF NOT EXISTS idx_tx_recurring         ON Transactions(is_recurring);
            CREATE INDEX IF NOT EXISTS idx_stmt_card_id         ON CreditCardStatements(credit_card_id);
            CREATE INDEX IF NOT EXISTS idx_stmt_due_date        ON CreditCardStatements(due_date);
            """
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            logError("[DB] Could not create indexes: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    private func initializeDatabase() {
        do {
            try openDatabase()
            try createBudgetsTable()
            try createTransactionsTable()
            try migrateTransactionsTable()
            try createCreditCardsTable()
            try createCreditCardStatementsTable()
            try migrateCreditCardColumns()
            try migrateCreditCardsTable()
            try migrateCreditCardStatementsTable()
            try createBudgetGroupsTable()
            try createGroupMembersTable()
            try createGroupInvitationsTable()
            try createSyncMetadataTable()
            try migrateExistingTablesForSync()
            try migrateUserIdColumns()
            try migrateSyncColumnsV2()
            try createBudgetAllocationsTable()
            try migrateSyncColumnsV3()
            try migrateSyncColumnsV4()
            try migrateSyncColumnsV5()
            try migrateBudgetGroupsAddZoneOwner()
            try migrateCreatedByUidColumns()
            try migrateRevColumns()
            try migrateUuidColumnsV1()
            try migrateEarlyPaymentColumns()
            try migrateStatementPaymentColumns()
            try migrateBusinessDayColumns()
            try migrateImportColumns()
            try migrateForeignCurrencyColumns()
            try migrateWalletTables()
            try migrateAllocationRepeatColumns()
            try migrateCategoriesTable()
            try createFamilyGroupTables()
            createMissingIndexes()
            isInitialized = true
            performUuidBackfillV1()
            rebuildBudgetsTableV2()
            createProjectionSyncStateV3()
            dedupeLegacyCKRecordIdsV4()
            performSyncFixMigration()
            performParentIdFixMigration()
            performPendingModifiedAtMigration()
            performUpdatedAtBackfill()
            createImportTablesV5()
            // After the CREATE above: on a fresh install the table does not exist any earlier.
            try? migrateImportRowsAddedColumn()
            createImportMatchedRowsTable()
            migrateSplitOfTransactionUuid()
            if sqlite3_exec(db, DeleteAct.createSQL, nil, nil, nil) != SQLITE_OK {
                logError("[Sync] Delete notes table not made: \(String(cString: sqlite3_errmsg(db)))")
            }
            // Last: the steps above may rebuild a table, and a rebuild drops its triggers.
            installSyncFieldClocks()
            installDeleteActCounting()
            installGroupChangeLog()
            installParentUuidFill()
            rekeyNaturalKeyRowsIfNeeded()
            //            print("✅ Database initialized successfully")
        } catch {
            // Don't crash the app, but say why: a silent failure here shows an empty app.
            initializationError = error
            logError("Database initialization failed: \(error)")
            isInitialized = false
        }
    }
    
    private func openDatabase() throws {
        let fileURL = try overridePath ?? FileManager.default
            .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("AppFinance.sqlite")

        // Use sqlite3_open_v2 with SQLITE_OPEN_FULLMUTEX for thread-safe serialized mode
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(fileURL.path, &db, flags, nil) != SQLITE_OK {
            throw DBError.openDatabaseFailed
        }

        // PERFORMANCE: WAL lets readers proceed without blocking the single writer (fewer
        // main-thread stalls during background generation), and synchronous=NORMAL removes a
        // per-commit fsync. Combined with wrapping bulk generation in one transaction (see
        // `inTransaction`), creating a 36-month recurring series goes from ~36 fsyncs to ~1.
        // Both are safe on an existing database file.
        sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(db, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        watchLocalEdits()
    }

    // MARK: - Local edits start a sync

    /// Called (on the writing thread, inside SQLite) after a local edit stamped a sync clock.
    /// Must be cheap and must not touch the database. Set by `SyncController.start`.
    static var onLocalEdit: ((DBHelper) -> Void)?

    /// The local-edit triggers bump `SyncLocalEdit` (`SyncFieldClocks.localEditSQL`); this hook sees it.
    private func watchLocalEdits() {
        guard let db else { return }
        sqlite3_update_hook(db, { context, _, _, table, _ in
            guard let context, let table, strcmp(table, "SyncLocalEdit") == 0 else { return }
            let helper = Unmanaged<DBHelper>.fromOpaque(context).takeUnretainedValue()
            DBHelper.onLocalEdit?(helper)
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Runs `work` inside a single SQLite transaction so a batch of inserts/updates commits once
    /// (one fsync) instead of per-row. Re-entrant safe: if a transaction is already open on this
    /// connection, it just runs `work` inline (no nested BEGIN, which SQLite rejects). Rolls back
    /// and rethrows on error, so a partial batch never lands.
    func inTransaction(_ work: () throws -> Void) throws {
        guard isInitialized, let db = db else { try work(); return }
        // Serialize transactions: writes now run on several background queues (recurring
        // generation, allocation CRUD), and two threads interleaving BEGIN/COMMIT on this single
        // shared connection would nest incorrectly and commit each other's work. Recursive so a
        // nested inTransaction on the SAME thread just runs inline.
        Self.noteWaiter(+1)
        Self.transactionLock.lock()
        Self.noteWaiter(-1)
        defer { Self.transactionLock.unlock() }

        // sqlite3_get_autocommit == 0 means a transaction is already active.
        if sqlite3_get_autocommit(db) == 0 {
            try work()
            return
        }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        do {
            try work()
            sqlite3_exec(db, "COMMIT", nil, nil, nil)
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private static let transactionLock = NSRecursiveLock()

    /// Threads waiting for `transactionLock` now. The lock is not fair: a thread that writes in
    /// many short transactions (a sync download) takes it back before a waiting UI write wakes up.
    private static var waitingWriters = 0
    private static let waitingWritersLock = NSLock()

    private static func noteWaiter(_ change: Int) {
        waitingWritersLock.lock(); waitingWriters += change; waitingWritersLock.unlock()
    }

    /// Between two transactions of a long job: lets every thread that waits for the database have
    /// its turn first (at most `limit` seconds). Does nothing inside an open transaction.
    func yieldToWaitingWriters(limit: TimeInterval = 0.05) {
        guard let db, sqlite3_get_autocommit(db) != 0 else { return }
        let deadline = Date().addingTimeInterval(limit)
        while Date() < deadline {
            Self.waitingWritersLock.lock()
            let waiting = Self.waitingWriters
            Self.waitingWritersLock.unlock()
            if waiting == 0 { return }
            usleep(500)
        }
    }
    
    private func createBudgetsTable() throws {
        let createTableQuery = """
      CREATE TABLE IF NOT EXISTS Budgets (
          month_date INTEGER PRIMARY KEY,
          amount     INTEGER NOT NULL
      );
      """
        
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, createTableQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    /// - Parameter sharedGroupId: which scope this budget belongs to; `nil` is personal.
    ///   Part of the row's natural key since Stage 2 — a month can hold a personal budget and one
    ///   per group, and they are distinguished by nothing else.
    func insertBudget(monthDate: Int, amount: Int, sharedGroupId: String? = nil) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping budget insert")
            return
        }

        let uid = UIDUserDefaultsManager.shared.currentUserUID

        // A deleted budget for this month is a tombstone that still holds the month's unique key,
        // so setting the month again brings that row back instead of inserting a second one.
        let nowSeconds = Int(Date().timeIntervalSince1970)
        // A group has ONE budget per month, whoever set it: an existing row of the month (live or
        // a tombstone, any member's) takes the new amount, and a new one gets the group's uuid.
        if let groupId = sharedGroupId, !groupId.isEmpty {
            let updated = runStatement("""
                UPDATE Budgets SET amount = ?, is_deleted = 0, sync_status = 'pending', updated_at = ?, ck_modified_at = ?
                 WHERE month_date = ? AND shared_group_id = ?;
                """, [amount, nowSeconds, nowSeconds, monthDate, groupId])
            if updated && lastChangeCount > 0 { return }
        }
        let revived = runStatement("""
            UPDATE Budgets SET amount = ?, is_deleted = 0, sync_status = 'pending', updated_at = ?, ck_modified_at = ?
             WHERE month_date = ? AND COALESCE(user_id, '') = ? AND COALESCE(shared_group_id, '') = ?
               AND is_deleted = 1;
            """, [amount, nowSeconds, nowSeconds, monthDate, uid ?? "", sharedGroupId ?? ""])
        if revived && lastChangeCount > 0 { return }

        let insertQuery = "INSERT INTO Budgets (month_date, amount, user_id, ck_modified_at, updated_at, created_by_uid, shared_group_id, uuid) VALUES (?, ?, ?, ?, ?, ?, ?, ?);"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, insertQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }

        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int64(statement, 1, Int64(monthDate))
        sqlite3_bind_int64(statement, 2, Int64(amount))
        if let uid = uid {
            sqlite3_bind_text(statement, 3, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 4, now)
        sqlite3_bind_int64(statement, 5, now)
        if let uid = uid {
            sqlite3_bind_text(statement, 6, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 6)
        }
        if let sharedGroupId = sharedGroupId, !sharedGroupId.isEmpty {
            sqlite3_bind_text(statement, 7, sharedGroupId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 7)
        }
        let isGroup = !(sharedGroupId ?? "").isEmpty
        let derivedUuid = DeterministicIdentity.budget(
            userId: isGroup ? "" : (uid ?? ""), sharedGroupId: sharedGroupId ?? "", monthDate: monthDate)
        // The derived uuid is held only if another month got it (a row keyed before the month key
        // was zone-stable). The save must still work: this month then keeps a random uuid.
        let uuid = uuidIsHeld(derivedUuid, in: "Budgets") ? UUID().uuidString : derivedUuid
        sqlite3_bind_text(statement, 8, uuid, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    /// Sets the amount of one month's budget in one space. Personal: this login's untagged row.
    /// Group: the group's row of the month, whoever set it.
    func updateBudget(monthDate: Int, amount: Int, scope: LedgerScope) throws {
        guard isInitialized else { return }
        let filter = scope.sqlFilter()
        let now = Int(Date().timeIntervalSince1970)
        guard runStatement("""
            UPDATE Budgets SET amount = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ?
             WHERE month_date = ? AND \(filter.sql) AND (is_deleted IS NULL OR is_deleted = 0);
            """, [amount, now, now, monthDate] + filter.bindings) else {
            throw DBError.stepFailed(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Deletes one month's budget in one space with a tombstone (`is_deleted = 1`).
    func softDeleteBudget(monthDate: Int, scope: LedgerScope) throws {
        guard isInitialized else { return }
        let filter = scope.sqlFilter()
        guard runStatement("""
            UPDATE Budgets SET is_deleted = 1, sync_status = 'pending', updated_at = ?
             WHERE month_date = ? AND \(filter.sql) AND (is_deleted IS NULL OR is_deleted = 0);
            """, [Int(Date().timeIntervalSince1970), monthDate] + filter.bindings) else {
            throw DBError.stepFailed(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    func updateBudget(monthDate: Int, amount: Int) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping budget update")
            return
        }

        let updateQuery: String
        if let uid = UIDUserDefaultsManager.shared.currentUserUID {
            updateQuery = "UPDATE Budgets SET amount = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE month_date = ? AND user_id = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, updateQuery, -1, &statement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            defer { sqlite3_finalize(statement) }
            let now = Int64(Date().timeIntervalSince1970)
            sqlite3_bind_int64(statement, 1, Int64(amount))
            sqlite3_bind_int64(statement, 2, now)
            sqlite3_bind_int64(statement, 3, now)
            sqlite3_bind_int64(statement, 4, Int64(monthDate))
            sqlite3_bind_text(statement, 5, uid, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        } else {
            updateQuery = "UPDATE Budgets SET amount = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE month_date = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, updateQuery, -1, &statement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            defer { sqlite3_finalize(statement) }
            let now = Int64(Date().timeIntervalSince1970)
            sqlite3_bind_int64(statement, 1, Int64(amount))
            sqlite3_bind_int64(statement, 2, now)
            sqlite3_bind_int64(statement, 3, now)
            sqlite3_bind_int64(statement, 4, Int64(monthDate))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        }
    }
    
    func getBudgets() throws -> [BudgetModel] {
        guard isInitialized else {
            logWarning("Database not initialized, returning empty budget list")
            return []
        }
        
        let getBudgetsQuery = "SELECT month_date, amount FROM Budgets WHERE (is_deleted IS NULL OR is_deleted = 0);"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, getBudgetsQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        var results: [BudgetModel] = []
        
        while sqlite3_step(statement) == SQLITE_ROW {
            let monthDate = Int(sqlite3_column_int64(statement, 0))
            let budget = Int(sqlite3_column_int64(statement, 1))
            results.append(BudgetModel(monthDate: monthDate, amount: budget))
        }
        
        return results
    }
    
    func exists(monthDate: Int) throws -> Bool {
        guard isInitialized else {
            logWarning("Database not initialized, returning false for exists check")
            return false
        }
        
        let existsQuery = "SELECT COUNT(*) FROM Budgets WHERE month_date = ? AND (is_deleted IS NULL OR is_deleted = 0);"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, existsQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        sqlite3_bind_int64(statement, 1, Int64(monthDate))
        
        guard sqlite3_step(statement) == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
        
        let resultCount = sqlite3_column_int(statement, 0)
        return resultCount != 0
    }
    
    func deleteBudget(monthDate: Int) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping budget delete")
            return
        }

        if let uid = UIDUserDefaultsManager.shared.currentUserUID {
            let deleteQuery = "UPDATE Budgets SET is_deleted = 1, updated_at = CAST(strftime('%s', 'now') AS INTEGER) WHERE month_date = ? AND user_id = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, deleteQuery, -1, &statement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(monthDate))
            sqlite3_bind_text(statement, 2, uid, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        } else {
            let deleteQuery = "UPDATE Budgets SET is_deleted = 1, updated_at = CAST(strftime('%s', 'now') AS INTEGER) WHERE month_date = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, deleteQuery, -1, &statement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(monthDate))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        }
    }
    
    private func createTransactionsTable() throws {
        let createTransactionsTableQuery = """
      CREATE TABLE IF NOT EXISTS Transactions (
          id                    INTEGER PRIMARY KEY AUTOINCREMENT,
          title                 TEXT NOT NULL,
          category              TEXT NOT NULL,
          type                  TEXT NOT NULL,
          amount                INTEGER NOT NULL,
          date                  INTEGER NOT NULL,
          budget_month_date     INTEGER,
          is_recurring          INTEGER DEFAULT 0,
          has_installments      INTEGER DEFAULT 0,
          parent_transaction_id INTEGER,
          installment_number    INTEGER,
          total_installments    INTEGER,
          original_amount       INTEGER,
          FOREIGN KEY(budget_month_date)
              REFERENCES Budgets(month_date)
              ON UPDATE CASCADE
              ON DELETE SET NULL
          FOREIGN KEY(parent_transaction_id)
              REFERENCES Transactions(id)
              ON DELETE CASCADE
      );
      
      CREATE INDEX IF NOT EXISTS idx_tx_date              ON Transactions(date);
      CREATE INDEX IF NOT EXISTS idx_tx_category          ON Transactions(category);
      CREATE INDEX IF NOT EXISTS idx_tx_budget_month_date ON Transactions(budget_month_date);
      CREATE INDEX IF NOT EXISTS idx_tx_parent_id         ON Transactions(parent_transaction_id);
      CREATE INDEX IF NOT EXISTS idx_tx_recurring         ON Transactions(is_recurring);
      """
        
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, createTransactionsTableQuery, -1, &statement, nil) == SQLITE_OK
        else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        if sqlite3_step(statement) != SQLITE_DONE {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    private func migrateTransactionsTable() throws {
        let checkQuery = "PRAGMA table_info(Transactions);"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, checkQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        var existingColumns: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columnName = String(cString: sqlite3_column_text(statement, 1))
            existingColumns.insert(columnName)
        }
        
        let requiredColumns = [
            "is_recurring",
            "has_installments",
            "parent_transaction_id",
            "installment_number",
            "total_installments",
            "original_amount",
        ]
        
        let missingColumns = requiredColumns.filter { !existingColumns.contains($0) }
        
        if !missingColumns.isEmpty {
            try addNewColumns(missingColumns)
        }
    }
    
    private func addNewColumns(_ columns: [String]) throws {
        let alterQueries = [
            "is_recurring": "ALTER TABLE Transactions ADD COLUMN is_recurring INTEGER DEFAULT 0;",
            "has_installments": "ALTER TABLE Transactions ADD COLUMN has_installments INTEGER DEFAULT 0;",
            "parent_transaction_id": "ALTER TABLE Transactions ADD COLUMN parent_transaction_id INTEGER;",
            "installment_number": "ALTER TABLE Transactions ADD COLUMN installment_number INTEGER;",
            "total_installments": "ALTER TABLE Transactions ADD COLUMN total_installments INTEGER;",
            "original_amount": "ALTER TABLE Transactions ADD COLUMN original_amount INTEGER;",
        ]
        
        for column in columns {
            guard let query = alterQueries[column] else { continue }
            
            var statement: OpaquePointer?
            
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            
            defer { sqlite3_finalize(statement) }
            
            guard sqlite3_step(statement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        }
    }
    
    func insertTransaction(_ transaction: TransactionModel) throws -> Int {
        guard isInitialized else {
            logWarning("Database not initialized, skipping transaction insert")
            return 0
        }
        
        let insertQuery = """
          INSERT INTO Transactions (
              title,
              category,
              type,
              amount,
              date,
              budget_month_date,
              is_recurring,
              has_installments,
              parent_transaction_id,
              installment_number,
              total_installments,
              original_amount,
              credit_card_id,
              statement_id,
              is_credit_card_statement,
              user_id,
              ck_modified_at,
              updated_at,
              created_by_uid,
              business_day_rule,
              unadjusted_date,
              series_period,
              fx_currency, fx_amount, fx_rate_micros, fx_rate_date, fx_locked_at,
              fx_entry_rate_micros, fx_entry_rate_date, fx_is_received, fx_rate_source, fx_fee_bps,
              fx_spread_micros,
              shared_group_id
              ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
                        ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """
        
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, insertQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        sqlite3_bind_text(statement, 1, transaction.data.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, transaction.data.category, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, transaction.data.type, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 4, Int64(transaction.data.amount))
        sqlite3_bind_int64(statement, 5, Int64(transaction.data.dateTimestamp))
        sqlite3_bind_int64(statement, 6, Int64(transaction.data.budgetMonthDate))
        
        if let isRecurring = transaction.data.isRecurring {
            sqlite3_bind_int(statement, 7, isRecurring ? 1 : 0)
        } else {
            sqlite3_bind_null(statement, 7)
        }
        
        if let hasInstallments = transaction.data.hasInstallments {
            sqlite3_bind_int(statement, 8, hasInstallments ? 1 : 0)
        } else {
            sqlite3_bind_null(statement, 8)
        }
        
        if let parentId = transaction.data.parentTransactionId {
            sqlite3_bind_int64(statement, 9, Int64(parentId))
        } else {
            sqlite3_bind_null(statement, 9)
        }
        
        if let installmentNumber = transaction.data.installmentNumber {
            sqlite3_bind_int(statement, 10, Int32(installmentNumber))
        } else {
            sqlite3_bind_null(statement, 10)
        }
        
        if let totalInstallments = transaction.data.totalInstallments {
            sqlite3_bind_int(statement, 11, Int32(totalInstallments))
        } else {
            sqlite3_bind_null(statement, 11)
        }
        
        if let originalAmount = transaction.data.originalAmount {
            sqlite3_bind_int64(statement, 12, Int64(originalAmount))
        } else {
            sqlite3_bind_null(statement, 12)
        }

        if let creditCardId = transaction.data.creditCardId {
            sqlite3_bind_int64(statement, 13, Int64(creditCardId))
        } else {
            sqlite3_bind_null(statement, 13)
        }

        if let statementId = transaction.data.statementId {
            sqlite3_bind_int64(statement, 14, Int64(statementId))
        } else {
            sqlite3_bind_null(statement, 14)
        }

        if let isCreditCardStatement = transaction.data.isCreditCardStatement {
            sqlite3_bind_int(statement, 15, isCreditCardStatement ? 1 : 0)
        } else {
            sqlite3_bind_null(statement, 15)
        }

        if let uid = UIDUserDefaultsManager.shared.currentUserUID {
            sqlite3_bind_text(statement, 16, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 16)
        }

        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 17, now)
        sqlite3_bind_int64(statement, 18, now)

        if let uid = UIDUserDefaultsManager.shared.currentUserUID {
            sqlite3_bind_text(statement, 19, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 19)
        }

        // Bound here rather than at each call site so every batch insert - the 36-row recurring
        // horizon, an installment series, a rebuilt series - carries them without knowing they exist.
        sqlite3_bind_text(
            statement, 20, transaction.data.businessDayRule.rawValue, -1, SQLITE_TRANSIENT)
        // Falls back to the row's own date, so the column is never null for a row we wrote and
        // regeneration always has an anchor to re-derive from.
        sqlite3_bind_int64(
            statement, 21,
            Int64(transaction.data.unadjustedDateTimestamp ?? transaction.data.dateTimestamp))
        // Defaults to the accounting month, which is correct for everything that never shifts.
        sqlite3_bind_int64(
            statement, 22,
            Int64(transaction.data.seriesPeriod ?? transaction.data.budgetMonthDate))
        // Foreign-currency income: bound here so a recurring occurrence copied from a foreign
        // template keeps its currency without every generation site knowing the columns.
        bindForeign(transaction.data.foreign, to: statement, from: 23)
        // Family groups: a row made while a group is the active space belongs to that group.
        if let groupId = activeWriteGroupId {
            sqlite3_bind_text(statement, 34, groupId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 34)
        }

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }

        return Int(sqlite3_last_insert_rowid(db))
    }

    func getTransactions() throws -> [Transaction] {
        guard isInitialized else {
            logWarning("Database not initialized, returning empty transaction list")
            return []
        }
        
        let getTransactionsQuery = """
      SELECT
        id,
        title,
        category,
        type,
        amount,
        date,
        budget_month_date,
        is_recurring,
        has_installments,
        parent_transaction_id,
        installment_number,
        total_installments,
        original_amount,
        credit_card_id,
        statement_id,
        is_credit_card_statement,
        created_by_uid,
        business_day_rule,
        COALESCE(unadjusted_date, date),
        COALESCE(series_period, budget_month_date)
      FROM Transactions
      WHERE (is_deleted IS NULL OR is_deleted = 0);
      """
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, getTransactionsQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        var results: [Transaction] = []
        
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let title = String(cString: sqlite3_column_text(statement, 1))
            let catKey = String(cString: sqlite3_column_text(statement, 2))
            let typeKey = String(cString: sqlite3_column_text(statement, 3))
            let amount = Int(sqlite3_column_int64(statement, 4))
            let ts = Int(sqlite3_column_int64(statement, 5))
            let monthAnchor = Int(sqlite3_column_int64(statement, 6))
            
            let isRecurring: Bool? = {
                if sqlite3_column_type(statement, 7) == SQLITE_NULL {
                    return nil
                }
                return sqlite3_column_int(statement, 7) == 1
            }()
            
            let hasInstallments: Bool? = {
                if sqlite3_column_type(statement, 8) == SQLITE_NULL {
                    return nil
                }
                return sqlite3_column_int(statement, 8) == 1
            }()
            
            let parentTransactionId: Int? = {
                if sqlite3_column_type(statement, 9) == SQLITE_NULL {
                    return nil
                }
                return Int(sqlite3_column_int64(statement, 9))
            }()
            
            let installmentNumber: Int? = {
                if sqlite3_column_type(statement, 10) == SQLITE_NULL {
                    return nil
                }
                return Int(sqlite3_column_int64(statement, 10))
            }()
            
            let totalInstallments: Int? = {
                if sqlite3_column_type(statement, 11) == SQLITE_NULL {
                    return nil
                }
                return Int(sqlite3_column_int64(statement, 11))
            }()
            
            let originalAmount: Int? = {
                if sqlite3_column_type(statement, 12) == SQLITE_NULL {
                    return nil
                }
                return Int(sqlite3_column_int64(statement, 12))
            }()

            let creditCardId: Int? = sqlite3_column_type(statement, 13) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 13))
            let statementId: Int? = sqlite3_column_type(statement, 14) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 14))
            let isCreditCardStatement: Bool? = sqlite3_column_type(statement, 15) == SQLITE_NULL
                ? nil : (sqlite3_column_int(statement, 15) == 1)

            let createdByUid: String? = sqlite3_column_type(statement, 16) == SQLITE_NULL
                ? nil : String(cString: sqlite3_column_text(statement, 16))

            let businessDayRule = BusinessDayRule.fromStored(
                sqlite3_column_type(statement, 17) == SQLITE_NULL
                    ? nil : String(cString: sqlite3_column_text(statement, 17)))
            // Already COALESCEd to `date` in the query, so this is never null for an existing row.
            let unadjustedDate = Int(sqlite3_column_int64(statement, 18))
            let seriesPeriod = Int(sqlite3_column_int64(statement, 19))

            // Default empty type to "expense" to handle corrupt data
            let sanitizedTypeKey = typeKey.isEmpty ? "expense" : typeKey

            let dbData = DBTransactionData(
                id: id,
                title: title,
                amount: amount,
                dateTimestamp: ts,
                budgetMonthDate: monthAnchor,
                isRecurring: isRecurring,
                hasInstallments: hasInstallments,
                parentTransactionId: parentTransactionId,
                installmentNumber: installmentNumber,
                totalInstallments: totalInstallments,
                originalAmount: originalAmount,
                creditCardId: creditCardId,
                statementId: statementId,
                isCreditCardStatement: isCreditCardStatement,
                createdByUid: createdByUid,
                businessDayRule: businessDayRule,
                unadjustedDateTimestamp: unadjustedDate,
                seriesPeriod: seriesPeriod,
                category: catKey,
                type: sanitizedTypeKey
            )

            do {
                let uiData = try UITransactionData(from: dbData)
                let tx = Transaction(data: uiData)
                results.append(tx)
            } catch {
                logWarning("Failed to convert transaction data: \(error)")
                continue
            }
        }
        return attachForeign(results)
    }
    
    /// Rewrites only what a transaction is CALLED and FILED UNDER — title, category, type — and
    /// nothing that decides where or when it lands (date, budget month, statement, amount).
    func updateTransactionDescriptors(transactionId: Int, title: String, category: String, type: String) {
        guard isInitialized else { return }
        let now = Int(Date().timeIntervalSince1970)
        executeSyncUpdate(
            "UPDATE Transactions SET title = ?, category = ?, type = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE id = ?;",
            textBindings: [title, category, type],
            intBindings: [now, now, transactionId]
        )
    }

    func updateTransactionDateAndBudgetMonth(transactionId: Int, newDateTimestamp: Int, newBudgetMonthDate: Int) {
        guard isInitialized else { return }
        let now = Int(Date().timeIntervalSince1970)
        executeSyncUpdate(
            "UPDATE Transactions SET date = ?, budget_month_date = ?, sync_status = 'pending', updated_at = ? WHERE id = ?;",
            intBindings: [newDateTimestamp, newBudgetMonthDate, now, transactionId]
        )
    }

    /// Moves a card transaction's ledger date onto its statement's due date, leaving
    /// `budget_month_date` untouched.
    ///
    /// The two columns answer different questions and used to be written together: `date` is WHEN THE
    /// MONEY LEAVES (the statement's due date, which is what the balance and the month list bucket
    /// by), while `budget_month_date` is WHEN IT WAS SPENT — the month whose category allocation the
    /// purchase consumes. Stamping the due month onto both pushed every installment, and every
    /// transaction the user moved between statements, one month forward in its category budget.
    func updateTransactionDate(transactionId: Int, newDateTimestamp: Int) {
        guard isInitialized else { return }
        let now = Int(Date().timeIntervalSince1970)
        executeSyncUpdate(
            "UPDATE Transactions SET date = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE id = ?;",
            intBindings: [newDateTimestamp, now, now, transactionId]
        )
    }

    func updateTransactionBudgetMonthDate(transactionId: Int, newBudgetMonthDate: Int) {
        guard isInitialized else { return }
        let now = Int(Date().timeIntervalSince1970)
        executeSyncUpdate(
            "UPDATE Transactions SET budget_month_date = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE id = ?;",
            intBindings: [newBudgetMonthDate, now, now, transactionId]
        )
    }

    /// Deletes a transaction by leaving a tombstone (`is_deleted = 1`), never by removing the row.
    ///
    /// Sync plan step 3b: a removed row can not carry its delete to other devices, nor an edit that
    /// arrives for it later, and the user could not bring it back. Every read hides tombstones.
    func deleteTransaction(id: Int) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping transaction delete")
            return
        }

        let deleteTransactionQuery = "UPDATE Transactions SET is_deleted = 1, updated_at = ?2 WHERE id = ?1;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, deleteTransactionQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }

        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int64(statement, 1, Int64(id))
        sqlite3_bind_int64(statement, 2, Int64(Date().timeIntervalSince1970))
        
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    func getRecurringTransactions() throws -> [Transaction] {
        let query = """
      SELECT
        id, title, category, type, amount, date, budget_month_date,
        is_recurring, has_installments, parent_transaction_id,
        installment_number, total_installments, original_amount
      FROM Transactions 
      WHERE is_recurring = 1 AND (has_installments IS NULL OR has_installments = 0);
      """
        
        return try executeTransactionQuery(query)
    }
    
    func getInstallmentTransactions(parentId: Int) throws -> [Transaction] {
        let query = """
      SELECT
        id, title, category, type, amount, date, budget_month_date,
        is_recurring, has_installments, parent_transaction_id,
        installment_number, total_installments, original_amount
      FROM Transactions 
      WHERE parent_transaction_id = ?
      ORDER BY installment_number ASC;
      """
        
        return try executeTransactionQuery(query, bindValues: [parentId])
    }
    
    func getInstallmentParentTransactions() throws -> [Transaction] {
        let query = """
      SELECT
        id, title, category, type, amount, date, budget_month_date,
        is_recurring, has_installments, parent_transaction_id,
        installment_number, total_installments, original_amount,
        credit_card_id, statement_id, is_credit_card_statement
      FROM Transactions
      WHERE has_installments = 1;
      """

        return try executeTransactionQuery(query)
    }
    
    private func executeTransactionQuery(_ query: String, bindValues: [Int] = []) throws
    -> [Transaction]
    {
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }

        defer { sqlite3_finalize(statement) }

        for (index, value) in bindValues.enumerated() {
            sqlite3_bind_int64(statement, Int32(index + 1), Int64(value))
        }

        let columnCount = sqlite3_column_count(statement)
        let columns = columnIndices(statement)
        var results: [Transaction] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let title = String(cString: sqlite3_column_text(statement, 1))
            let catKey = String(cString: sqlite3_column_text(statement, 2))
            let typeKey = String(cString: sqlite3_column_text(statement, 3))
            let amount = Int(sqlite3_column_int64(statement, 4))
            let ts = Int(sqlite3_column_int64(statement, 5))
            let monthAnchor = Int(sqlite3_column_int64(statement, 6))

            let businessDay = readBusinessDayColumns(
                statement, columns, dateTimestamp: ts, budgetMonthDate: monthAnchor)

            let isRecurring: Bool? =
            sqlite3_column_type(statement, 7) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 7) == 1)
            let hasInstallments: Bool? =
            sqlite3_column_type(statement, 8) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 8) == 1)
            let parentTransactionId: Int? =
            sqlite3_column_type(statement, 9) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 9))
            let installmentNumber: Int? =
            sqlite3_column_type(statement, 10) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 10))
            let totalInstallments: Int? =
            sqlite3_column_type(statement, 11) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 11))
            let originalAmount: Int? =
            sqlite3_column_type(statement, 12) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 12))
            let creditCardId: Int? =
            sqlite3_column_type(statement, 13) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 13))
            let statementId: Int? =
            sqlite3_column_type(statement, 14) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 14))
            let isCreditCardStatement: Bool? =
            sqlite3_column_type(statement, 15) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 15) == 1)

            let createdByUid: String? = columnCount > 16 && sqlite3_column_type(statement, 16) != SQLITE_NULL
            ? String(cString: sqlite3_column_text(statement, 16)) : nil

            // Optional column: `updated_at`. Only callers that need the real last-edit time select it
            // (notably fetchPendingSync, which feeds the CloudKit push); everything else leaves it nil.
            //
            // Looked up BY NAME. It used to be "whatever sits at index 17", which silently meant
            // something else the moment another optional column was appended to a query — a TEXT rule
            // read through `column_int64` would have produced a 1970 timestamp and pushed that to
            // CloudKit as the row's last-edit time.
            let updatedAt: Date? = {
                guard let index = columns["updated_at"],
                    sqlite3_column_type(statement, index) != SQLITE_NULL
                else { return nil }
                return Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, index)))
            }()

            let dbData = DBTransactionData(
                id: id, title: title, amount: amount, dateTimestamp: ts, budgetMonthDate: monthAnchor,
                isRecurring: isRecurring, hasInstallments: hasInstallments,
                parentTransactionId: parentTransactionId,
                installmentNumber: installmentNumber, totalInstallments: totalInstallments,
                originalAmount: originalAmount,
                creditCardId: creditCardId, statementId: statementId,
                isCreditCardStatement: isCreditCardStatement,
                updatedAt: updatedAt,
                createdByUid: createdByUid,
                businessDayRule: businessDay.rule,
                unadjustedDateTimestamp: businessDay.unadjusted,
                seriesPeriod: businessDay.seriesPeriod,
                category: catKey, type: typeKey
            )

            do {
                let uiData = try UITransactionData(from: dbData)
                results.append(Transaction(data: uiData))
            } catch {
                logWarning("Failed to convert transaction data: \(error)")
            }
        }

        return attachForeign(results)
    }
    
    func updateTransactionParentId(transactionId: Int, parentId: Int) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping transaction parent ID update")
            return
        }
        
        let updateQuery = "UPDATE Transactions SET parent_transaction_id = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE id = ?;"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, updateQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 1, Int64(parentId))
        sqlite3_bind_int64(statement, 2, now)
        sqlite3_bind_int64(statement, 3, now)
        sqlite3_bind_int64(statement, 4, Int64(transactionId))

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func getTransactionWithParent(id: Int) throws -> (transaction: Transaction?, parent: Transaction?)
    {
        let query = """
      SELECT
        t.id, t.title, t.category, t.type, t.amount, t.date, t.budget_month_date,
        t.is_recurring, t.has_installments, t.parent_transaction_id,
        t.installment_number, t.total_installments, t.original_amount,
        t.credit_card_id, t.statement_id, t.is_credit_card_statement,
        p.id as parent_id, p.title as parent_title, p.category as parent_category,
        p.type as parent_type, p.amount as parent_amount, p.date as parent_date,
        p.budget_month_date as parent_budget_month_date, p.is_recurring as parent_is_recurring,
        p.has_installments as parent_has_installments, p.parent_transaction_id as parent_parent_id,
        p.installment_number as parent_installment_number, p.total_installments as parent_total_installments,
        p.original_amount as parent_original_amount,
        p.credit_card_id as parent_credit_card_id, p.statement_id as parent_statement_id,
        p.is_credit_card_statement as parent_is_credit_card_statement
      FROM Transactions t
      LEFT JOIN Transactions p ON t.parent_transaction_id = p.id
      WHERE t.id = ?;
      """
        
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        sqlite3_bind_int64(statement, 1, Int64(id))
        
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return (nil, nil)
        }
        
        // Parse main transaction
        let transaction = try parseTransactionFromStatement(statement, startIndex: 0)

        // Parse parent transaction if exists (offset 16 because child has 16 columns: 13 base + 3 CC)
        var parent: Transaction?
        if sqlite3_column_type(statement, 16) != SQLITE_NULL {
            parent = try parseTransactionFromStatement(statement, startIndex: 16)
        }
        
        return (transaction, parent)
    }
    
    private func parseTransactionFromStatement(_ statement: OpaquePointer?, startIndex: Int32) throws
    -> Transaction
    {
        let id = Int(sqlite3_column_int64(statement, startIndex + 0))
        let title = String(cString: sqlite3_column_text(statement, startIndex + 1))
        let catKey = String(cString: sqlite3_column_text(statement, startIndex + 2))
        let typeKey = String(cString: sqlite3_column_text(statement, startIndex + 3))
        let amount = Int(sqlite3_column_int64(statement, startIndex + 4))
        let ts = Int(sqlite3_column_int64(statement, startIndex + 5))
        let monthAnchor = Int(sqlite3_column_int64(statement, startIndex + 6))
        
        let isRecurring: Bool? =
        sqlite3_column_type(statement, startIndex + 7) == SQLITE_NULL
        ? nil : (sqlite3_column_int(statement, startIndex + 7) == 1)
        let hasInstallments: Bool? =
        sqlite3_column_type(statement, startIndex + 8) == SQLITE_NULL
        ? nil : (sqlite3_column_int(statement, startIndex + 8) == 1)
        let parentTransactionId: Int? =
        sqlite3_column_type(statement, startIndex + 9) == SQLITE_NULL
        ? nil : Int(sqlite3_column_int64(statement, startIndex + 9))
        let installmentNumber: Int? =
        sqlite3_column_type(statement, startIndex + 10) == SQLITE_NULL
        ? nil : Int(sqlite3_column_int64(statement, startIndex + 10))
        let totalInstallments: Int? =
        sqlite3_column_type(statement, startIndex + 11) == SQLITE_NULL
        ? nil : Int(sqlite3_column_int64(statement, startIndex + 11))
        let originalAmount: Int? =
        sqlite3_column_type(statement, startIndex + 12) == SQLITE_NULL
        ? nil : Int(sqlite3_column_int64(statement, startIndex + 12))
        let creditCardId: Int? =
        sqlite3_column_type(statement, startIndex + 13) == SQLITE_NULL
        ? nil : Int(sqlite3_column_int64(statement, startIndex + 13))
        let statementId: Int? =
        sqlite3_column_type(statement, startIndex + 14) == SQLITE_NULL
        ? nil : Int(sqlite3_column_int64(statement, startIndex + 14))
        let isCreditCardStatement: Bool? =
        sqlite3_column_type(statement, startIndex + 15) == SQLITE_NULL
        ? nil : (sqlite3_column_int(statement, startIndex + 15) == 1)

        let dbData = DBTransactionData(
            id: id,
            title: title,
            amount: amount,
            dateTimestamp: ts,
            budgetMonthDate: monthAnchor,
            isRecurring: isRecurring,
            hasInstallments: hasInstallments,
            parentTransactionId: parentTransactionId,
            installmentNumber: installmentNumber,
            totalInstallments: totalInstallments,
            originalAmount: originalAmount,
            creditCardId: creditCardId,
            statementId: statementId,
            isCreditCardStatement: isCreditCardStatement,
            category: catKey,
            type: typeKey
        )
        
        let uiData = try UITransactionData(from: dbData)
        return Transaction(data: uiData)
    }
    
    func updateTransaction(_ transaction: TransactionModel) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping transaction update")
            return
        }
        
        // The business-day columns are written HERE, in the same statement as the rest of the row.
        //
        // They used to be applied by a second `setBusinessDayRule` call straight after this one, on
        // the theory that an inbound apply must not clobber them. That theory was wrong: inbound rows
        // go through `TransactionRepository.updateFromCloud`, never here — this is the local-edit path
        // only. The second write stamped a NEW `updated_at` immediately after this one, and
        // `markAsSynced` refuses to clear `pending` when the row's `updated_at` is newer than the
        // snapshot that was pushed. Editing a recurring series left every occurrence stuck pending and
        // being re-pushed forever.
        // The yes/no flags keep NULL when the form sends "no" (0) over NULL: the same meaning, and a
        // write would stamp a field clock, sync it, and show "changed the installments" to the group.
        let updateQuery = """
          UPDATE Transactions SET
            title = ?, category = ?, type = ?, amount = ?, date = ?,
            budget_month_date = ?,
            is_recurring = (SELECT CASE WHEN v = 0 AND Transactions.is_recurring IS NULL THEN NULL ELSE v END FROM (SELECT ? AS v)),
            has_installments = (SELECT CASE WHEN v = 0 AND Transactions.has_installments IS NULL THEN NULL ELSE v END FROM (SELECT ? AS v)),
            total_installments = ?, original_amount = ?,
            credit_card_id = ?, statement_id = ?, is_credit_card_statement = ?,
            business_day_rule = ?, unadjusted_date = ?, series_period = ?,
            sync_status = 'pending', ck_modified_at = ?, updated_at = ?
          WHERE id = ?;
      """

        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, updateQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }

        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, transaction.data.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, transaction.data.category, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, transaction.data.type, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 4, Int64(transaction.data.amount))
        sqlite3_bind_int64(statement, 5, Int64(transaction.data.dateTimestamp))
        sqlite3_bind_int64(statement, 6, Int64(transaction.data.budgetMonthDate))
        sqlite3_bind_int(statement, 7, transaction.data.isRecurring == true ? 1 : 0)
        sqlite3_bind_int(statement, 8, transaction.data.hasInstallments == true ? 1 : 0)

        if let totalInstallments = transaction.data.totalInstallments {
            sqlite3_bind_int64(statement, 9, Int64(totalInstallments))
        } else {
            sqlite3_bind_null(statement, 9)
        }

        if let originalAmount = transaction.data.originalAmount {
            sqlite3_bind_int64(statement, 10, Int64(originalAmount))
        } else {
            sqlite3_bind_null(statement, 10)
        }

        if let creditCardId = transaction.data.creditCardId {
            sqlite3_bind_int64(statement, 11, Int64(creditCardId))
        } else {
            sqlite3_bind_null(statement, 11)
        }

        if let statementId = transaction.data.statementId {
            sqlite3_bind_int64(statement, 12, Int64(statementId))
        } else {
            sqlite3_bind_null(statement, 12)
        }

        if let isCreditCardStatement = transaction.data.isCreditCardStatement {
            sqlite3_bind_int(statement, 13, isCreditCardStatement ? 1 : 0)
        } else {
            sqlite3_bind_null(statement, 13)
        }

        sqlite3_bind_text(
            statement, 14, transaction.data.businessDayRule.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(
            statement, 15,
            Int64(transaction.data.unadjustedDateTimestamp ?? transaction.data.dateTimestamp))

        sqlite3_bind_int64(
            statement, 16,
            Int64(transaction.data.seriesPeriod ?? transaction.data.budgetMonthDate))

        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 17, now)
        sqlite3_bind_int64(statement, 18, now)
        sqlite3_bind_int64(statement, 19, Int64(transaction.data.id!))

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func updateSingleTransaction(_ transaction: TransactionModel) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping single transaction update")
            return
        }
        
        // Only update the basic fields, preserving mode-related fields
        let updateQuery = """
          UPDATE Transactions SET 
            title = ?, category = ?, type = ?, amount = ?, date = ?, 
            budget_month_date = ?, original_amount = ?,
            sync_status = 'pending', ck_modified_at = ?, updated_at = ?
          WHERE id = ?;
      """
        
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, updateQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        sqlite3_bind_text(statement, 1, transaction.data.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, transaction.data.category, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, transaction.data.type, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 4, Int64(transaction.data.amount))
        sqlite3_bind_int64(statement, 5, Int64(transaction.data.dateTimestamp))
        sqlite3_bind_int64(statement, 6, Int64(transaction.data.budgetMonthDate))
        sqlite3_bind_int64(
            statement, 7, Int64(transaction.data.originalAmount ?? transaction.data.amount))
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 8, now)
        sqlite3_bind_int64(statement, 9, now)
        sqlite3_bind_int64(statement, 10, Int64(transaction.data.id!))

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    // MARK: - Recurring Transaction Updates
    
    /// Updates the is_recurring flag for a transaction
    func updateIsRecurring(transactionId: Int, isRecurring: Bool) throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping is_recurring update")
            return
        }
        
        let updateQuery = "UPDATE Transactions SET is_recurring = ?, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE id = ?;"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, updateQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int(statement, 1, isRecurring ? 1 : 0)
        sqlite3_bind_int64(statement, 2, now)
        sqlite3_bind_int64(statement, 3, now)
        sqlite3_bind_int64(statement, 4, Int64(transactionId))
        
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    // MARK: - Batch Operations for Performance
    
    /// Deletes all transactions from the database (for cleanup operations)
    func deleteAllTransactions() throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping batch transaction delete")
            return
        }
        
        let deleteQuery = "DELETE FROM Transactions;"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, deleteQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    /// Deletes all budgets from the database (for cleanup operations)
    func deleteAllBudgets() throws {
        guard isInitialized else {
            logWarning("Database not initialized, skipping batch budget delete")
            return
        }
        
        let deleteQuery = "DELETE FROM Budgets;"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, deleteQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    func fetchBudgetsForGroup(groupId: String) throws -> [BudgetModel] {
        guard isInitialized else { return [] }
        // `is_deleted` filter is required — every other budget read applies it. Without it a
        // soft-deleted group budget (is_deleted=1, awaiting its CloudKit delete) still renders as
        // the group's budget limit.
        let query = """
            SELECT month_date, amount FROM Budgets
             WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, (groupId as NSString).utf8String, -1, nil)
        var results: [BudgetModel] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let monthDate = Int(sqlite3_column_int64(statement, 0))
            let amount = Int(sqlite3_column_int64(statement, 1))
            results.append(BudgetModel(monthDate: monthDate, amount: amount))
        }
        return results
    }

    // MARK: - Credit Card Tables
    
    private func createCreditCardsTable() throws {
        let query = """
            CREATE TABLE IF NOT EXISTS CreditCards (
                id                  INTEGER PRIMARY KEY AUTOINCREMENT,
                name                TEXT NOT NULL,
                last_four_digits    TEXT NOT NULL,
                card_brand          TEXT NOT NULL,
                closing_day         INTEGER NOT NULL CHECK (closing_day BETWEEN 1 AND 28),
                due_day             INTEGER NOT NULL CHECK (due_day BETWEEN 1 AND 28),
                credit_limit        INTEGER,
                card_color          TEXT NOT NULL DEFAULT 'blue',
                user_id             TEXT NOT NULL,
                is_deleted          INTEGER NOT NULL DEFAULT 0,
                created_at          INTEGER NOT NULL,
                updated_at          INTEGER NOT NULL
            );
            """
        
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    private func createCreditCardStatementsTable() throws {
        let query = """
          CREATE TABLE IF NOT EXISTS CreditCardStatements (
              id              INTEGER PRIMARY KEY AUTOINCREMENT,
              credit_card_id  INTEGER NOT NULL,
              closing_date    INTEGER NOT NULL,
              due_date        INTEGER NOT NULL,
              total_amount    INTEGER NOT NULL DEFAULT 0,
              is_paid         INTEGER NOT NULL DEFAULT 0,
              paid_date       INTEGER,
              paid_amount     INTEGER,
              user_id         TEXT NOT NULL,
              created_at      INTEGER NOT NULL,
              updated_at      INTEGER NOT NULL,
              FOREIGN KEY (credit_card_id) REFERENCES CreditCards(id) ON DELETE CASCADE
          );
          
          CREATE INDEX IF NOT EXISTS idx_stmt_card_id ON CreditCardStatements(credit_card_id);
          CREATE INDEX IF NOT EXISTS idx_stmt_due_date ON CreditCardStatements(due_date);
          """
        
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db)!)
            throw DBError.prepareFailed(message: msg)
        }
        
        defer { sqlite3_finalize(statement) }
        
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    private func migrateCreditCardColumns() throws {
        let checkQuery = "PRAGMA table_info(Transactions);"
        var statement: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, checkQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        
        var existingColumns: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columnName = String(cString: sqlite3_column_text(statement, 1))
            existingColumns.insert(columnName)
        }
        
        let ccColumns: [String: String] = [
            "credit_card_id": "ALTER TABLE Transactions ADD COLUMN credit_card_id INTEGER;",
            "statement_id": "ALTER TABLE Transactions ADD COLUMN statement_id INTEGER;",
            "is_credit_card_statement": "ALTER TABLE Transactions ADD COLUMN is_credit_card_statement INTEGER DEFAULT 0;",
            "is_statement_overridden": "ALTER TABLE Transactions ADD COLUMN is_statement_overridden INTEGER DEFAULT 0;",
        ]
        
        for (column, alterQuery) in ccColumns {
            if !existingColumns.contains(column) {
                var alterStatement: OpaquePointer?
                guard sqlite3_prepare_v2(db, alterQuery, -1, &alterStatement, nil) == SQLITE_OK else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    throw DBError.prepareFailed(message: msg)
                }
                defer { sqlite3_finalize(alterStatement) }
                guard sqlite3_step(alterStatement) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    throw DBError.stepFailed(message: msg)
                }
            }
        }
    }
    
    private func migrateCreditCardsTable() throws {
        let checkQuery = "PRAGMA table_info(CreditCards);"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, checkQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }

        var existingColumns: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columnName = String(cString: sqlite3_column_text(statement, 1))
            existingColumns.insert(columnName)
        }

        if !existingColumns.contains("is_default") {
            let alterQuery = "ALTER TABLE CreditCards ADD COLUMN is_default INTEGER NOT NULL DEFAULT 0;"
            var alterStatement: OpaquePointer?
            guard sqlite3_prepare_v2(db, alterQuery, -1, &alterStatement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            defer { sqlite3_finalize(alterStatement) }
            guard sqlite3_step(alterStatement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        }
    }

    private func migrateCreditCardStatementsTable() throws {
        let checkQuery = "PRAGMA table_info(CreditCardStatements);"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, checkQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }

        var existingColumns: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columnName = String(cString: sqlite3_column_text(statement, 1))
            existingColumns.insert(columnName)
        }

        if !existingColumns.contains("is_dates_overridden") {
            let alterQuery = "ALTER TABLE CreditCardStatements ADD COLUMN is_dates_overridden INTEGER NOT NULL DEFAULT 0;"
            var alterStatement: OpaquePointer?
            guard sqlite3_prepare_v2(db, alterQuery, -1, &alterStatement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            defer { sqlite3_finalize(alterStatement) }
            guard sqlite3_step(alterStatement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        }
    }

    // MARK: - Credit Card CRUD
    
    func insertCreditCard(
        name: String, lastFourDigits: String, cardBrand: String,
        closingDay: Int, dueDay: Int, creditLimit: Int?,
        cardColor: String, userId: String, isDefault: Bool = false
    ) throws -> Int {
        guard isInitialized else { return 0 }

        let query = """
        INSERT INTO CreditCards (
          name, last_four_digits, card_brand, closing_day, due_day,
          credit_limit, card_color, user_id, is_deleted, is_default, created_at, updated_at, ck_modified_at, created_by_uid,
          shared_group_id
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?);
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }

        let now = Int64(Date().timeIntervalSince1970)

        sqlite3_bind_text(statement, 1, name, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, lastFourDigits, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, cardBrand, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 4, Int32(closingDay))
        sqlite3_bind_int(statement, 5, Int32(dueDay))
        if let limit = creditLimit {
            sqlite3_bind_int64(statement, 6, Int64(limit))
        } else {
            sqlite3_bind_null(statement, 6)
        }
        sqlite3_bind_text(statement, 7, cardColor, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 8, userId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 9, isDefault ? 1 : 0)
        sqlite3_bind_int64(statement, 10, now)
        sqlite3_bind_int64(statement, 11, now)
        sqlite3_bind_int64(statement, 12, now)
        sqlite3_bind_text(statement, 13, userId, -1, SQLITE_TRANSIENT)
        if let groupId = activeWriteGroupId {
            sqlite3_bind_text(statement, 14, groupId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 14)
        }

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }

        return Int(sqlite3_last_insert_rowid(db))
    }

    /// `created_by_uid` is selected because these rows feed the CloudKit push. Omitting it made the
    /// adapter write `createdByUid = nil` to CloudKit on every card push, and each inbound
    /// `updateFromCloud` then NULLed the column on every device — defeating
    /// `mayPushDeleteForGroupRecord` and letting any group member delete the owner's cards.
    func getCreditCards(userId: String) throws -> [(id: Int, name: String, lastFourDigits: String, cardBrand: String, closingDay: Int, dueDay: Int, creditLimit: Int?, cardColor: String, isDeleted: Bool, isDefault: Bool, createdAt: Int, updatedAt: Int, sharedGroupId: String?, createdByUid: String?)] {
        try getCreditCards(in: LedgerScope(groupId: nil, localUid: userId))
    }

    /// The live cards of one space (`LedgerScope.sqlFilter`). Personal no longer lists a card
    /// tagged to a group.
    func getCreditCards(in scope: LedgerScope) throws -> [(id: Int, name: String, lastFourDigits: String, cardBrand: String, closingDay: Int, dueDay: Int, creditLimit: Int?, cardColor: String, isDeleted: Bool, isDefault: Bool, createdAt: Int, updatedAt: Int, sharedGroupId: String?, createdByUid: String?)] {
        guard isInitialized else { return [] }
        let filter = scope.sqlFilter()

        let query = """
        SELECT id, name, last_four_digits, card_brand, closing_day, due_day,
               credit_limit, card_color, is_deleted, is_default, created_at, updated_at, shared_group_id,
               created_by_uid
        FROM CreditCards WHERE \(filter.sql) AND is_deleted = 0
        ORDER BY created_at DESC;
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        for (i, text) in filter.bindings.enumerated() {
            sqlite3_bind_text(statement, Int32(i + 1), text, -1, SQLITE_TRANSIENT)
        }

        var results: [(id: Int, name: String, lastFourDigits: String, cardBrand: String, closingDay: Int, dueDay: Int, creditLimit: Int?, cardColor: String, isDeleted: Bool, isDefault: Bool, createdAt: Int, updatedAt: Int, sharedGroupId: String?, createdByUid: String?)] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let name = String(cString: sqlite3_column_text(statement, 1))
            let lastFour = String(cString: sqlite3_column_text(statement, 2))
            let brand = String(cString: sqlite3_column_text(statement, 3))
            let closing = Int(sqlite3_column_int(statement, 4))
            let due = Int(sqlite3_column_int(statement, 5))
            let limit: Int? = sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 6))
            let color = String(cString: sqlite3_column_text(statement, 7))
            let deleted = sqlite3_column_int(statement, 8) == 1
            let isDefault = sqlite3_column_int(statement, 9) == 1
            let createdAt = Int(sqlite3_column_int64(statement, 10))
            let updatedAt = Int(sqlite3_column_int64(statement, 11))
            let sharedGroupId: String? = sqlite3_column_type(statement, 12) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(statement, 12))
            let createdByUid: String? = sqlite3_column_type(statement, 13) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(statement, 13))

            results.append((id, name, lastFour, brand, closing, due, limit, color, deleted, isDefault, createdAt, updatedAt, sharedGroupId, createdByUid))
        }

        return results
    }
    
    func getCreditCard(id: Int) throws -> (id: Int, name: String, lastFourDigits: String, cardBrand: String, closingDay: Int, dueDay: Int, creditLimit: Int?, cardColor: String, userId: String, isDeleted: Bool, isDefault: Bool, createdAt: Int, updatedAt: Int)? {
        guard isInitialized else { return nil }

        let query = "SELECT id, name, last_four_digits, card_brand, closing_day, due_day, credit_limit, card_color, user_id, is_deleted, is_default, created_at, updated_at FROM CreditCards WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(id))

        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }

        return (
            Int(sqlite3_column_int64(statement, 0)),
            String(cString: sqlite3_column_text(statement, 1)),
            String(cString: sqlite3_column_text(statement, 2)),
            String(cString: sqlite3_column_text(statement, 3)),
            Int(sqlite3_column_int(statement, 4)),
            Int(sqlite3_column_int(statement, 5)),
            sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 6)),
            String(cString: sqlite3_column_text(statement, 7)),
            String(cString: sqlite3_column_text(statement, 8)),
            sqlite3_column_int(statement, 9) == 1,
            sqlite3_column_int(statement, 10) == 1,
            Int(sqlite3_column_int64(statement, 11)),
            Int(sqlite3_column_int64(statement, 12))
        )
    }
    
    func updateCreditCard(id: Int, name: String, lastFourDigits: String, cardBrand: String, closingDay: Int, dueDay: Int, creditLimit: Int?, cardColor: String, isDefault: Bool = false) throws {
        guard isInitialized else { return }

        let query = """
        UPDATE CreditCards SET name = ?, last_four_digits = ?, card_brand = ?,
        closing_day = ?, due_day = ?, credit_limit = ?, card_color = ?, is_default = ?, updated_at = ?,
        sync_status = 'pending', ck_modified_at = ?
        WHERE id = ?;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, name, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, lastFourDigits, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, cardBrand, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 4, Int32(closingDay))
        sqlite3_bind_int(statement, 5, Int32(dueDay))
        if let limit = creditLimit { sqlite3_bind_int64(statement, 6, Int64(limit)) } else { sqlite3_bind_null(statement, 6) }
        sqlite3_bind_text(statement, 7, cardColor, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 8, isDefault ? 1 : 0)
        sqlite3_bind_int64(statement, 9, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 10, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 11, Int64(id))

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    func softDeleteCreditCard(id: Int) throws {
        guard isInitialized else { return }
        let query = "UPDATE CreditCards SET is_deleted = 1, updated_at = ?, sync_status = 'pendingDelete', ck_modified_at = ? WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 2, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 3, Int64(id))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    func clearDefaultCard(userId: String) throws {
        guard isInitialized else { return }
        let query = "UPDATE CreditCards SET is_default = 0, updated_at = ? WHERE user_id = ? AND is_default = 1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_text(statement, 2, userId, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func getCreditCardsForGroup(groupId: String) throws -> [(id: Int, name: String, lastFourDigits: String, cardBrand: String, closingDay: Int, dueDay: Int, creditLimit: Int?, cardColor: String, userId: String, isDeleted: Bool, isDefault: Bool, createdAt: Int, updatedAt: Int)] {
        guard isInitialized else { return [] }

        let query = """
        SELECT id, name, last_four_digits, card_brand, closing_day, due_day,
               credit_limit, card_color, user_id, is_deleted, is_default, created_at, updated_at
        FROM CreditCards WHERE shared_group_id = ? AND is_deleted = 0
        ORDER BY created_at DESC;
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, groupId, -1, SQLITE_TRANSIENT)

        var results: [(id: Int, name: String, lastFourDigits: String, cardBrand: String, closingDay: Int, dueDay: Int, creditLimit: Int?, cardColor: String, userId: String, isDeleted: Bool, isDefault: Bool, createdAt: Int, updatedAt: Int)] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let name = String(cString: sqlite3_column_text(statement, 1))
            let lastFour = String(cString: sqlite3_column_text(statement, 2))
            let brand = String(cString: sqlite3_column_text(statement, 3))
            let closing = Int(sqlite3_column_int(statement, 4))
            let due = Int(sqlite3_column_int(statement, 5))
            let limit: Int? = sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 6))
            let color = String(cString: sqlite3_column_text(statement, 7))
            let userId = String(cString: sqlite3_column_text(statement, 8))
            let deleted = sqlite3_column_int(statement, 9) == 1
            let isDefault = sqlite3_column_int(statement, 10) == 1
            let createdAt = Int(sqlite3_column_int64(statement, 11))
            let updatedAt = Int(sqlite3_column_int64(statement, 12))

            results.append((id: id, name: name, lastFourDigits: lastFour, cardBrand: brand, closingDay: closing, dueDay: due, creditLimit: limit, cardColor: color, userId: userId, isDeleted: deleted, isDefault: isDefault, createdAt: createdAt, updatedAt: updatedAt))
        }

        return results
    }

    // MARK: - Statement CRUD
    
    func insertStatement(creditCardId: Int, closingDate: Int, dueDate: Int, totalAmount: Int, userId: String) throws -> Int {
        guard isInitialized else { return 0 }
        let query = """
        INSERT INTO CreditCardStatements (
          credit_card_id, closing_date, due_date, total_amount, is_paid, user_id, created_at, updated_at, ck_modified_at, created_by_uid,
          shared_group_id
        ) VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?, ?,
                  (SELECT c.shared_group_id FROM CreditCards c WHERE c.id = ?1));
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }

        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 1, Int64(creditCardId))
        sqlite3_bind_int64(statement, 2, Int64(closingDate))
        sqlite3_bind_int64(statement, 3, Int64(dueDate))
        sqlite3_bind_int64(statement, 4, Int64(totalAmount))
        sqlite3_bind_text(statement, 5, userId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 6, now)
        sqlite3_bind_int64(statement, 7, now)
        sqlite3_bind_int64(statement, 8, now)
        sqlite3_bind_text(statement, 9, userId, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
        return Int(sqlite3_last_insert_rowid(db))
    }

    /// `created_by_uid` is selected because these rows feed the CloudKit push — see getCreditCards
    /// for why dropping it wiped record ownership across every device.
    func getStatements(creditCardId: Int) throws -> [(id: Int, creditCardId: Int, closingDate: Int, dueDate: Int, totalAmount: Int, isPaid: Bool, paidDate: Int?, paidAmount: Int?, userId: String, isDatesOverridden: Bool, createdAt: Int, updatedAt: Int, createdByUid: String?)] {
        guard isInitialized else { return [] }
        let query = "SELECT id, credit_card_id, closing_date, due_date, total_amount, is_paid, paid_date, paid_amount, user_id, is_dates_overridden, created_at, updated_at, created_by_uid FROM CreditCardStatements WHERE credit_card_id = ? AND (is_deleted IS NULL OR is_deleted = 0) ORDER BY due_date DESC;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(creditCardId))

        var results: [(id: Int, creditCardId: Int, closingDate: Int, dueDate: Int, totalAmount: Int, isPaid: Bool, paidDate: Int?, paidAmount: Int?, userId: String, isDatesOverridden: Bool, createdAt: Int, updatedAt: Int, createdByUid: String?)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            results.append((
                Int(sqlite3_column_int64(statement, 0)),
                Int(sqlite3_column_int64(statement, 1)),
                Int(sqlite3_column_int64(statement, 2)),
                Int(sqlite3_column_int64(statement, 3)),
                Int(sqlite3_column_int64(statement, 4)),
                sqlite3_column_int(statement, 5) == 1,
                sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 6)),
                sqlite3_column_type(statement, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 7)),
                String(cString: sqlite3_column_text(statement, 8)),
                sqlite3_column_int(statement, 9) == 1,
                Int(sqlite3_column_int64(statement, 10)),
                Int(sqlite3_column_int64(statement, 11)),
                sqlite3_column_type(statement, 12) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(statement, 12))
            ))
        }
        return results
    }
    
    func getStatement(byId id: Int) throws -> (id: Int, creditCardId: Int, closingDate: Int, dueDate: Int, totalAmount: Int, isPaid: Bool, paidDate: Int?, paidAmount: Int?, userId: String, isDatesOverridden: Bool, createdAt: Int, updatedAt: Int)? {
        guard isInitialized else { return nil }
        let query = "SELECT id, credit_card_id, closing_date, due_date, total_amount, is_paid, paid_date, paid_amount, user_id, is_dates_overridden, created_at, updated_at FROM CreditCardStatements WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(id))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return (
            Int(sqlite3_column_int64(statement, 0)),
            Int(sqlite3_column_int64(statement, 1)),
            Int(sqlite3_column_int64(statement, 2)),
            Int(sqlite3_column_int64(statement, 3)),
            Int(sqlite3_column_int64(statement, 4)),
            sqlite3_column_int(statement, 5) == 1,
            sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 6)),
            sqlite3_column_type(statement, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 7)),
            String(cString: sqlite3_column_text(statement, 8)),
            sqlite3_column_int(statement, 9) == 1,
            Int(sqlite3_column_int64(statement, 10)),
            Int(sqlite3_column_int64(statement, 11))
        )
    }

    func findStatement(creditCardId: Int, closingDate: Int) throws -> Int? {
        guard isInitialized else { return nil }
        let query = "SELECT id FROM CreditCardStatements WHERE credit_card_id = ? AND closing_date = ? AND (is_deleted IS NULL OR is_deleted = 0);"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(creditCardId))
        sqlite3_bind_int64(statement, 2, Int64(closingDate))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }
    
    func deleteStatement(statementId: Int) throws {
        guard isInitialized else { return }
        let query = "UPDATE CreditCardStatements SET is_deleted = 1, updated_at = CAST(strftime('%s', 'now') AS INTEGER) WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(statementId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func updateStatementTotal(statementId: Int, totalAmount: Int) throws {
        guard isInitialized else { return }
        let query = "UPDATE CreditCardStatements SET total_amount = ?, updated_at = ?, sync_status = 'pending', ck_modified_at = ? WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(totalAmount))
        sqlite3_bind_int64(statement, 2, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 3, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 4, Int64(statementId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    func markStatementAsPaid(statementId: Int, paidAmount: Int?, paidDate: Int) throws {
        guard isInitialized else { return }
        let query = "UPDATE CreditCardStatements SET is_paid = 1, paid_amount = ?, paid_date = ?, updated_at = ?, sync_status = 'pending', ck_modified_at = ? WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        if let amount = paidAmount { sqlite3_bind_int64(statement, 1, Int64(amount)) } else { sqlite3_bind_null(statement, 1) }
        sqlite3_bind_int64(statement, 2, Int64(paidDate))
        sqlite3_bind_int64(statement, 3, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 4, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 5, Int64(statementId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }
    
    /// Reopens a statement that was marked paid.
    ///
    /// Needed because a statement payment can be undone: deleting the debit puts the balance back, and
    /// an invoice that still reads "paid" while owing money is worse than one that never got the flag.
    /// Clears `paid_amount`/`paid_date` too — a stale amount from a payment that no longer exists is
    /// what `StatementDetailsView` would otherwise go on displaying.
    func markStatementAsUnpaid(statementId: Int) throws {
        guard isInitialized else { return }
        let query = """
            UPDATE CreditCardStatements
               SET is_paid = 0, paid_amount = NULL, paid_date = NULL, updated_at = ?,
                   sync_status = 'pending', ck_modified_at = ?
             WHERE id = ?;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 1, now)
        sqlite3_bind_int64(statement, 2, now)
        sqlite3_bind_int64(statement, 3, Int64(statementId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func updateStatementDates(statementId: Int, closingDate: Int, dueDate: Int, isDatesOverridden: Bool = false) throws {
        guard isInitialized else { return }
        let query = "UPDATE CreditCardStatements SET closing_date = ?, due_date = ?, is_dates_overridden = ?, updated_at = ?, sync_status = 'pending', ck_modified_at = ? WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(closingDate))
        sqlite3_bind_int64(statement, 2, Int64(dueDate))
        sqlite3_bind_int(statement, 3, isDatesOverridden ? 1 : 0)
        sqlite3_bind_int64(statement, 4, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 5, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 6, Int64(statementId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    /// Re-points a transaction at a card and statement.
    ///
    /// Updates the uuid pointers in the same statement as the integers, and that is not optional.
    /// `resolveUuidForeignKeys()` treats the uuid as authoritative and the integer as a derived cache,
    /// so writing only the integer meant the next sync recomputed `statement_id` from the STALE
    /// `statement_uuid` and silently put the transaction back where it was — a move that reverted the
    /// moment the user refreshed, and that never reached the other devices either, since the uuid they
    /// read never changed. The uuid columns are the thing that has to change for a move to survive;
    /// the integer alone is a local cache waiting to be overwritten.
    func updateTransactionCreditCardFields(transactionId: Int, creditCardId: Int, statementId: Int, isCreditCardStatement: Bool) throws {
        guard isInitialized else { return }
        let query = """
            UPDATE Transactions
               SET credit_card_id = ?1,
                   statement_id = ?2,
                   credit_card_uuid = (SELECT uuid FROM CreditCards WHERE id = ?1),
                   statement_uuid = (SELECT uuid FROM CreditCardStatements WHERE id = ?2),
                   is_credit_card_statement = ?3,
                   sync_status = 'pending', ck_modified_at = ?4, updated_at = ?5
             WHERE id = ?6;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 1, Int64(creditCardId))
        sqlite3_bind_int64(statement, 2, Int64(statementId))
        sqlite3_bind_int(statement, 3, isCreditCardStatement ? 1 : 0)
        sqlite3_bind_int64(statement, 4, now)
        sqlite3_bind_int64(statement, 5, now)
        sqlite3_bind_int64(statement, 6, Int64(transactionId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func setStatementOverridden(transactionId: Int, overridden: Bool) {
        guard isInitialized else { return }
        executeSyncUpdate(
            "UPDATE Transactions SET is_statement_overridden = ? WHERE id = ?;",
            intBindings: [overridden ? 1 : 0, transactionId]
        )
    }

    func isStatementOverridden(transactionId: Int) -> Bool {
        guard isInitialized else { return false }
        let val = fetchSingleInt(
            "SELECT is_statement_overridden FROM Transactions WHERE id = ?;",
            intBinding: transactionId
        )
        return val == 1
    }

    // MARK: - Transaction Supersession Pointers

    /// The ways one transaction can be superseded or offset by another, each a (integer, uuid) column
    /// pair pointing at the transaction responsible, plus a flag marking that other transaction.
    ///
    /// The mechanics are shared; what each case MEANS for totals is not, and the difference is the
    /// whole reason they are separate columns rather than one:
    ///
    /// - `settledEarly` — the installment stops counting toward totals; its money was charged early,
    ///   on the debit. `DBHelper.statementRowFilter` excludes these rows outright.
    /// - `cancelled` — the installment keeps counting: the card goes on charging it and a single
    ///   credit offsets the whole remainder.
    /// - `statementPayment` — the pointer sits on a CREDIT row inside a statement, aimed at the debit
    ///   that paid it. That credit **must keep counting**, because being counted as income is exactly
    ///   how it reduces the invoice (see `signedAmount`). Reusing `settledEarly` here would filter the
    ///   credit out and cancel the payment's effect entirely.
    enum InstallmentPointer {
        case settledEarly
        case cancelled
        case statementPayment

        var intColumn: String {
            switch self {
            case .settledEarly: return "settled_by_transaction_id"
            case .cancelled: return "cancelled_by_transaction_id"
            case .statementPayment: return "statement_payment_id"
            }
        }

        var uuidColumn: String {
            switch self {
            case .settledEarly: return "settled_by_transaction_uuid"
            case .cancelled: return "cancelled_by_transaction_uuid"
            case .statementPayment: return "statement_payment_uuid"
            }
        }

        /// Flag marking the transaction on the OTHER end of the pointer.
        var payerFlagColumn: String {
            switch self {
            case .settledEarly: return "is_early_payment"
            case .cancelled: return "is_cancellation_refund"
            case .statementPayment: return "is_statement_payment"
            }
        }
    }

    /// Points an installment at the transaction that superseded it, or clears it when `nil`.
    ///
    /// Writes the uuid alongside the integer so the relationship is complete the moment it is made:
    /// `deriveUuidForeignKeys` would fill it in eventually, but only on a push, and a push that
    /// happened first would carry a nil pointer that the receiving device could never resolve.
    /// - Returns: whether the pointer was actually written.
    ///
    /// The return value is load-bearing, not decoration. These columns are added by migration, and if
    /// that migration has not run — an older schema, a failed upgrade — `sqlite3_prepare_v2` fails and
    /// the write becomes a no-op. Silently. The caller would then create a debit for installments that
    /// never got marked as settled, so the card keeps charging them AND the debit is charged: the user
    /// is billed twice with nothing reporting an error. Callers must treat `false` as fatal for the
    /// whole operation.
    @discardableResult
    func setInstallmentPointer(
        _ pointer: InstallmentPointer, transactionId: Int, targetId: Int?
    ) -> Bool {
        guard isInitialized else { return false }
        let targetUuid = targetId.flatMap {
            fetchSingleString("SELECT uuid FROM Transactions WHERE id = ?;", intBinding: $0)
        }
        let sql = """
            UPDATE Transactions
               SET \(pointer.intColumn) = ?, \(pointer.uuidColumn) = ?,
                   sync_status = 'pending', ck_modified_at = ?, updated_at = ?
             WHERE id = ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            logError(
                "[Installments] Could not prepare \(pointer.intColumn) write — schema is missing a "
                    + "column: \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        defer { sqlite3_finalize(stmt) }
        if let targetId = targetId {
            sqlite3_bind_int64(stmt, 1, Int64(targetId))
        } else {
            sqlite3_bind_null(stmt, 1)
        }
        if let targetUuid = targetUuid {
            sqlite3_bind_text(stmt, 2, targetUuid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 3, now)
        sqlite3_bind_int64(stmt, 4, now)
        sqlite3_bind_int64(stmt, 5, Int64(transactionId))
        guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) > 0 else {
            logError(
                "[Installments] \(pointer.intColumn) write matched no row for transaction \(transactionId)")
            return false
        }
        TransactionRepository.invalidateCache()
        return true
    }

    func installmentPointerTarget(_ pointer: InstallmentPointer, transactionId: Int) -> Int? {
        guard isInitialized else { return nil }
        let val = fetchSingleInt(
            "SELECT \(pointer.intColumn) FROM Transactions WHERE id = ?;",
            intBinding: transactionId)
        return (val ?? 0) > 0 ? val : nil
    }

    /// The uuid pointer as stored, used when building a push record.
    func installmentPointerUuid(_ pointer: InstallmentPointer, transactionId: Int) -> String? {
        guard isInitialized else { return nil }
        return fetchSingleString(
            "SELECT \(pointer.uuidColumn) FROM Transactions WHERE id = ?;",
            intBinding: transactionId)
    }

    /// Ids of every installment pointing at `targetId`, in installment order.
    func installmentIds(_ pointer: InstallmentPointer, pointingAt targetId: Int) -> [Int] {
        guard isInitialized else { return [] }
        var stmt: OpaquePointer?
        let sql = """
            SELECT id FROM Transactions
             WHERE \(pointer.intColumn) = ?
               AND (is_deleted IS NULL OR is_deleted = 0)
             ORDER BY COALESCE(installment_number, 0) ASC, id ASC;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(targetId))
        var out: [Int] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(Int(sqlite3_column_int64(stmt, 0))) }
        return out
    }

    /// Every installment currently carrying `pointer`.
    ///
    /// Returned as a set rather than a field on `Transaction` deliberately: the aggregations that
    /// need it (month usage, allocation spend) work over whole arrays and only ever ask "is this one
    /// settled?", and one indexed query answers that for the entire ledger. Threading another column
    /// through the three positional row readers and every SELECT list would be a far larger change
    /// with a real chance of shifting an existing column index.
    func installmentIdsCarrying(_ pointer: InstallmentPointer) -> Set<Int> {
        guard isInitialized else { return [] }
        var stmt: OpaquePointer?
        let sql = """
            SELECT id FROM Transactions
             WHERE \(pointer.intColumn) IS NOT NULL
               AND (is_deleted IS NULL OR is_deleted = 0);
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: Set<Int> = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.insert(Int(sqlite3_column_int64(stmt, 0))) }
        return out
    }

    /// - Returns: whether the flag was actually written. Verified for the same reason as
    ///   `setInstallmentPointer`: without this flag the delete path cannot recognise the debit or
    ///   credit, so removing it would never release the installments it superseded.
    @discardableResult
    func setInstallmentPointerFlag(
        _ pointer: InstallmentPointer, transactionId: Int, isSet: Bool
    ) -> Bool {
        guard isInitialized else { return false }
        let changed = executeSyncUpdateCount(
            "UPDATE Transactions SET \(pointer.payerFlagColumn) = ? WHERE id = ?;",
            intBindings: [isSet ? 1 : 0, transactionId]
        )
        TransactionRepository.invalidateCache()
        if changed == 0 {
            logError(
                "[Installments] Could not set \(pointer.payerFlagColumn) on transaction \(transactionId)")
        }
        return changed > 0
    }

    func hasInstallmentPointerFlag(_ pointer: InstallmentPointer, transactionId: Int) -> Bool {
        guard isInitialized else { return false }
        return fetchSingleInt(
            "SELECT \(pointer.payerFlagColumn) FROM Transactions WHERE id = ?;",
            intBinding: transactionId) == 1
    }

    // MARK: Convenience wrappers

    @discardableResult
    func setSettledBy(transactionId: Int, settledByTransactionId: Int?) -> Bool {
        setInstallmentPointer(.settledEarly, transactionId: transactionId, targetId: settledByTransactionId)
    }

    /// The id of the debit that settled this installment early, if any.
    func settledByTransactionId(transactionId: Int) -> Int? {
        installmentPointerTarget(.settledEarly, transactionId: transactionId)
    }

    func settledByTransactionUuid(transactionId: Int) -> String? {
        installmentPointerUuid(.settledEarly, transactionId: transactionId)
    }

    func installmentIdsSettled(by paymentId: Int) -> [Int] {
        installmentIds(.settledEarly, pointingAt: paymentId)
    }

    /// Every installment currently settled by an early payment — the set the ledger excludes.
    func settledInstallmentIds() -> Set<Int> {
        installmentIdsCarrying(.settledEarly)
    }

    @discardableResult
    func setEarlyPayment(transactionId: Int, isEarlyPayment: Bool) -> Bool {
        setInstallmentPointerFlag(.settledEarly, transactionId: transactionId, isSet: isEarlyPayment)
    }

    func isEarlyPayment(transactionId: Int) -> Bool {
        hasInstallmentPointerFlag(.settledEarly, transactionId: transactionId)
    }

    @discardableResult
    func setCancelledBy(transactionId: Int, cancelledByTransactionId: Int?) -> Bool {
        setInstallmentPointer(.cancelled, transactionId: transactionId, targetId: cancelledByTransactionId)
    }

    /// The id of the credit that refunded this installment, if its purchase was cancelled.
    func cancelledByTransactionId(transactionId: Int) -> Int? {
        installmentPointerTarget(.cancelled, transactionId: transactionId)
    }

    func installmentIdsCancelled(by refundId: Int) -> [Int] {
        installmentIds(.cancelled, pointingAt: refundId)
    }

    @discardableResult
    func setCancellationRefund(transactionId: Int, isRefund: Bool) -> Bool {
        setInstallmentPointerFlag(.cancelled, transactionId: transactionId, isSet: isRefund)
    }

    func isCancellationRefund(transactionId: Int) -> Bool {
        hasInstallmentPointerFlag(.cancelled, transactionId: transactionId)
    }

    /// Points a statement credit at the debit that paid it, or clears it when `nil`.
    @discardableResult
    func setStatementPaymentLink(transactionId: Int, paymentId: Int?) -> Bool {
        setInstallmentPointer(.statementPayment, transactionId: transactionId, targetId: paymentId)
    }

    /// The id of the debit that produced this statement credit, if any.
    func statementPaymentId(transactionId: Int) -> Int? {
        installmentPointerTarget(.statementPayment, transactionId: transactionId)
    }

    func statementPaymentUuid(transactionId: Int) -> String? {
        installmentPointerUuid(.statementPayment, transactionId: transactionId)
    }

    /// Every "Payment received" row: the card-side credit of a statement payment. The month list
    /// hides them, since the payment debit already shows that money (`MonthList`).
    func statementPaymentCreditIds() -> Set<Int> {
        guard isInitialized else { return [] }
        var stmt: OpaquePointer?
        let sql = """
            SELECT id FROM Transactions
             WHERE \(InstallmentPointer.statementPayment.intColumn) IS NOT NULL
               AND (is_deleted IS NULL OR is_deleted = 0);
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: Set<Int> = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.insert(Int(sqlite3_column_int64(stmt, 0))) }
        return out
    }

    /// The statement credit rows a given payment debit produced. Normally exactly one.
    func creditIds(paidBy paymentId: Int) -> [Int] {
        installmentIds(.statementPayment, pointingAt: paymentId)
    }

    @discardableResult
    func setStatementPaymentFlag(transactionId: Int, isStatementPayment: Bool) -> Bool {
        setInstallmentPointerFlag(
            .statementPayment, transactionId: transactionId, isSet: isStatementPayment)
    }

    func isStatementPayment(transactionId: Int) -> Bool {
        hasInstallmentPointerFlag(.statementPayment, transactionId: transactionId)
    }

    /// Every debit that paid a statement. See `excludingStatementPayments`.
    func statementPaymentDebitIds() -> Set<Int> {
        guard isInitialized else { return [] }
        var stmt: OpaquePointer?
        let sql = """
            SELECT id FROM Transactions
             WHERE \(InstallmentPointer.statementPayment.payerFlagColumn) = 1
               AND (is_deleted IS NULL OR is_deleted = 0);
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: Set<Int> = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.insert(Int(sqlite3_column_int64(stmt, 0))) }
        return out
    }

    /// Applies the pointers carried by an inbound record.
    ///
    /// Only uuids are written — never an integer id from another device. `resolveUuidForeignKeys()`
    /// turns them into local ids on this or a later pass, so a debit or credit that arrives after the
    /// installments it supersedes still links up. An absent uuid clears the pointer, because
    /// "no longer settled" / "no longer cancelled" has to be able to travel too — which is why the
    /// caller must only pass a pointer the sender actually knows about (see `earlyPaymentSchema`).
    func applyInboundInstallmentPointers(
        ckRecordName: String,
        settled: (uuid: String?, isPayer: Bool)?,
        cancelled: (uuid: String?, isPayer: Bool)?,
        statementPayment: (uuid: String?, isPayer: Bool)? = nil
    ) {
        guard isInitialized else { return }
        if let settled = settled {
            applyInboundPointer(
                .settledEarly, ckRecordName: ckRecordName, uuid: settled.uuid,
                isPayer: settled.isPayer)
        }
        if let cancelled = cancelled {
            applyInboundPointer(
                .cancelled, ckRecordName: ckRecordName, uuid: cancelled.uuid,
                isPayer: cancelled.isPayer)
        }
        if let statementPayment = statementPayment {
            applyInboundPointer(
                .statementPayment, ckRecordName: ckRecordName, uuid: statementPayment.uuid,
                isPayer: statementPayment.isPayer)
        }
    }

    private func applyInboundPointer(
        _ pointer: InstallmentPointer, ckRecordName: String, uuid: String?, isPayer: Bool
    ) {
        let sql = """
            UPDATE Transactions
               SET \(pointer.uuidColumn) = ?1,
                   \(pointer.intColumn) = CASE WHEN ?1 IS NULL THEN NULL
                                               ELSE \(pointer.intColumn) END,
                   \(pointer.payerFlagColumn) = ?2
             WHERE ck_record_id = ?3;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        if let uuid = uuid {
            sqlite3_bind_text(stmt, 1, uuid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 1)
        }
        sqlite3_bind_int64(stmt, 2, isPayer ? 1 : 0)
        sqlite3_bind_text(stmt, 3, ckRecordName, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
        TransactionRepository.invalidateCache()
    }

    // MARK: - Business day

    /// Sets a row's business-day rule and the date the rule was applied to. A local edit, so it marks
    /// the row pending.
    func setBusinessDayRule(
        transactionId: Int, rule: BusinessDayRule, unadjustedDateTimestamp: Int
    ) {
        guard isInitialized else { return }
        let now = Int(Date().timeIntervalSince1970)
        executeSyncUpdate(
            """
            UPDATE Transactions
               SET business_day_rule = ?, unadjusted_date = ?, sync_status = 'pending',
                   ck_modified_at = ?, updated_at = ?
             WHERE id = ?;
            """,
            textBindings: [rule.rawValue],
            intBindings: [unadjustedDateTimestamp, now, now, transactionId]
        )
    }

    /// Applies a rule that arrived from a peer.
    ///
    /// Deliberately does NOT mark the row pending: it already matches the server, and flagging it
    /// would push our own copy straight back. Same reasoning as `applyInboundPointer`.
    ///
    /// The caller must only reach here when the sender actually knew about these fields - see
    /// `businessDaySchema` in `CKTransactionAdapter`. An older peer omits them because it has never
    /// heard of them, which is not the same as "this row is `.exact`".
    func applyInboundBusinessDayRule(
        ckRecordName: String, rule: BusinessDayRule, unadjustedDate: Date?, seriesPeriod: Int?
    ) {
        guard isInitialized else { return }
        let sql = """
            UPDATE Transactions
               SET business_day_rule = ?1,
                   unadjusted_date = COALESCE(?2, unadjusted_date),
                   series_period = COALESCE(?4, series_period)
             WHERE ck_record_id = ?3;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, rule.rawValue, -1, SQLITE_TRANSIENT)
        if let unadjustedDate {
            sqlite3_bind_int64(stmt, 2, Int64(unadjustedDate.timeIntervalSince1970))
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        sqlite3_bind_text(stmt, 3, ckRecordName, -1, SQLITE_TRANSIENT)
        if let seriesPeriod {
            sqlite3_bind_int64(stmt, 4, Int64(seriesPeriod))
        } else {
            sqlite3_bind_null(stmt, 4)
        }
        sqlite3_step(stmt)
        TransactionRepository.invalidateCache()
    }

    func clearTransactionCreditCardFields(transactionId: Int) throws {
        guard isInitialized else { return }
        let query = "UPDATE Transactions SET credit_card_id = NULL, statement_id = NULL, is_credit_card_statement = 0, sync_status = 'pending', ck_modified_at = ?, updated_at = ? WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 1, now)
        sqlite3_bind_int64(statement, 2, now)
        sqlite3_bind_int64(statement, 3, Int64(transactionId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func getSharedGroupId(transactionId: Int) -> String? {
        guard isInitialized else { return nil }
        let query = "SELECT shared_group_id FROM Transactions WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(transactionId))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return String(cString: sqlite3_column_text(statement, 0))
    }

    /// A statement's transaction count and total, restricted to ONE ledger.
    ///
    /// The unscoped versions below count every transaction pointing at the statement, whatever
    /// ledger it belongs to. In group context that made a statement report a count and total drawn
    /// from the personal ledger while the transaction list beside it — which IS scoped — showed
    /// nothing. Count, total and list have to read the same ledger or the screen contradicts itself.

    /// A statement row's contribution to the invoice total, signed by its type.
    ///
    /// A credit on a card — a refund, a chargeback, the estorno from a cancelled installment
    /// purchase — reduces what is owed. Summing `amount` alone made an income row INCREASE the
    /// invoice, which is backwards: a R$ 300 refund made the statement read R$ 300 higher.
    ///
    /// `type` is stored as `TransactionType.key` — "income" / "expense".
    private static let signedAmount = "CASE WHEN type = 'income' THEN -amount ELSE amount END"

    private static let statementRowFilter = """
        AND COALESCE(is_credit_card_statement, 0) = 0
        AND (is_deleted IS NULL OR is_deleted = 0)
        AND NOT (COALESCE(has_installments, 0) = 1 AND parent_transaction_id IS NULL)
        AND NOT (COALESCE(is_recurring, 0) = 1 AND parent_transaction_id IS NULL)
        AND settled_by_transaction_id IS NULL
        """

    func statementTotals(statementId: Int, scope: LedgerScope) -> (count: Int, total: Int) {
        guard isInitialized else { return (0, 0) }
        let scopePredicate: String
        let scopeBinding: Any?
        if let groupId = scope.groupId {
            scopePredicate = "AND shared_group_id = ?"
            scopeBinding = groupId
        } else {
            // Personal means untagged AND this user's — same definition the personal reads use.
            scopePredicate = "AND shared_group_id IS NULL AND user_id = ?"
            scopeBinding = scope.localUid
        }
        let sql = """
            SELECT COUNT(*), COALESCE(SUM(\(Self.signedAmount)), 0) FROM Transactions
             WHERE statement_id = ? \(Self.statementRowFilter) \(scopePredicate);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return (0, 0) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(statementId))
        if let text = scopeBinding as? String {
            sqlite3_bind_text(stmt, 2, text, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (0, 0) }
        return (Int(sqlite3_column_int64(stmt, 0)), Int(sqlite3_column_int64(stmt, 1)))
    }

    /// How many rows still POINT AT this statement — deliberately including installments paid early.
    ///
    /// This is the count `recalculateStatementTotal` uses to decide a statement is empty and can be
    /// deleted. Excluding early-paid installments here would delete the statement out from under
    /// rows that still reference it: reversing the early payment would then have nowhere to put them.
    /// Use `statementTotals` for anything the user sees — that one excludes them, as the money has
    /// already been charged elsewhere.
    func getTransactionCountForStatement(statementId: Int) throws -> Int {
        guard isInitialized else { return 0 }
        let query = """
            SELECT COUNT(*) FROM Transactions
            WHERE statement_id = ? AND is_credit_card_statement = 0
            AND (is_deleted IS NULL OR is_deleted = 0)
            AND NOT (COALESCE(has_installments, 0) = 1 AND parent_transaction_id IS NULL)
            AND NOT (COALESCE(is_recurring, 0) = 1 AND parent_transaction_id IS NULL);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(statementId))
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func getTransactionSumForStatement(statementId: Int) throws -> Int {
        guard isInitialized else { return 0 }
        let query = """
            SELECT COALESCE(SUM(\(Self.signedAmount)), 0) FROM Transactions
            WHERE statement_id = ? AND is_credit_card_statement = 0
            AND (is_deleted IS NULL OR is_deleted = 0)
            AND NOT (COALESCE(has_installments, 0) = 1 AND parent_transaction_id IS NULL)
            AND NOT (COALESCE(is_recurring, 0) = 1 AND parent_transaction_id IS NULL)
            AND settled_by_transaction_id IS NULL;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(statementId))
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: - Budget Groups Tables

    private func createBudgetGroupsTable() throws {
        let query = """
            CREATE TABLE IF NOT EXISTS BudgetGroups (
                id                TEXT PRIMARY KEY,
                name              TEXT NOT NULL,
                owner_id          TEXT NOT NULL,
                owner_name        TEXT NOT NULL,
                owner_email       TEXT NOT NULL,
                currency          TEXT NOT NULL DEFAULT 'BRL',
                ck_record_id      TEXT,
                ck_share_url      TEXT,
                created_at        INTEGER NOT NULL,
                updated_at        INTEGER NOT NULL,
                is_deleted        INTEGER NOT NULL DEFAULT 0
            );
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    private func createGroupMembersTable() throws {
        let query = """
            CREATE TABLE IF NOT EXISTS GroupMembers (
                id                TEXT PRIMARY KEY,
                group_id          TEXT NOT NULL,
                user_id           TEXT NOT NULL,
                name              TEXT NOT NULL,
                email             TEXT NOT NULL,
                role              TEXT NOT NULL DEFAULT 'member',
                permissions       TEXT NOT NULL DEFAULT '{}',
                last_active       INTEGER,
                joined_at         INTEGER NOT NULL,
                is_removed        INTEGER NOT NULL DEFAULT 0,
                FOREIGN KEY (group_id) REFERENCES BudgetGroups(id)
            );
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    private func createGroupInvitationsTable() throws {
        let query = """
            CREATE TABLE IF NOT EXISTS GroupInvitations (
                id                TEXT PRIMARY KEY,
                group_id          TEXT NOT NULL,
                group_name        TEXT NOT NULL,
                inviter_name      TEXT NOT NULL,
                inviter_email     TEXT NOT NULL,
                invitee_email     TEXT NOT NULL,
                status            TEXT NOT NULL DEFAULT 'pending',
                ck_share_url      TEXT,
                created_at        INTEGER NOT NULL,
                responded_at      INTEGER,
                FOREIGN KEY (group_id) REFERENCES BudgetGroups(id)
            );
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    private func createSyncMetadataTable() throws {
        let query = """
            CREATE TABLE IF NOT EXISTS SyncMetadata (
                record_type       TEXT PRIMARY KEY,
                change_token      BLOB,
                last_sync_date    INTEGER NOT NULL,
                sync_status       TEXT NOT NULL DEFAULT 'idle'
            );
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    // MARK: - Sync Column Migrations

    private func migrateExistingTablesForSync() throws {
        // Add sync + sharing columns to Transactions
        try addColumnIfNotExists(table: "Transactions", column: "ck_record_id", definition: "TEXT")
        try addColumnIfNotExists(table: "Transactions", column: "ck_modified_at", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "sync_status", definition: "TEXT DEFAULT 'pending'")
        try addColumnIfNotExists(table: "Transactions", column: "shared_group_id", definition: "TEXT")

        // Add sync + sharing columns to Budgets
        try addColumnIfNotExists(table: "Budgets", column: "ck_record_id", definition: "TEXT")
        try addColumnIfNotExists(table: "Budgets", column: "sync_status", definition: "TEXT DEFAULT 'pending'")
        try addColumnIfNotExists(table: "Budgets", column: "shared_group_id", definition: "TEXT")

        // Add sync + sharing columns to CreditCards
        try addColumnIfNotExists(table: "CreditCards", column: "ck_record_id", definition: "TEXT")
        try addColumnIfNotExists(table: "CreditCards", column: "sync_status", definition: "TEXT DEFAULT 'pending'")
        try addColumnIfNotExists(table: "CreditCards", column: "shared_group_id", definition: "TEXT")
        // Which account the card belongs to, by statement (`CardAccountHistory`).
        try addColumnIfNotExists(table: "CreditCards", column: "accounts", definition: "TEXT")

        // Add sync columns to CreditCardStatements
        try addColumnIfNotExists(table: "CreditCardStatements", column: "ck_record_id", definition: "TEXT")
        try addColumnIfNotExists(table: "CreditCardStatements", column: "sync_status", definition: "TEXT DEFAULT 'pending'")
        // Family groups (2.0): a statement of a group card lives in the group space.
        try addColumnIfNotExists(table: "CreditCardStatements", column: "shared_group_id", definition: "TEXT")
    }

    // MARK: - User ID Migration

    private func migrateUserIdColumns() throws {
        try addColumnIfNotExists(table: "Transactions", column: "user_id", definition: "TEXT")
        try addColumnIfNotExists(table: "Budgets", column: "user_id", definition: "TEXT")
    }

    private func migrateSyncColumnsV2() throws {
        try addColumnIfNotExists(table: "Budgets", column: "ck_modified_at", definition: "INTEGER")
        try addColumnIfNotExists(table: "CreditCards", column: "ck_modified_at", definition: "INTEGER")
        try addColumnIfNotExists(table: "CreditCardStatements", column: "ck_modified_at", definition: "INTEGER")
    }

    private func migrateSyncColumnsV4() throws {
        let tables = ["Transactions", "Budgets", "CreditCards", "CreditCardStatements", "BudgetAllocations"]
        for table in tables {
            try addColumnIfNotExists(table: table, column: "ck_system_fields", definition: "BLOB")
        }
    }

    private func migrateSyncColumnsV5() throws {
        // Add updated_at to tables that don't have it yet (CreditCards and CreditCardStatements already have it)
        try addColumnIfNotExists(table: "Transactions", column: "updated_at", definition: "INTEGER")
        try addColumnIfNotExists(table: "Budgets", column: "updated_at", definition: "INTEGER")
        try addColumnIfNotExists(table: "BudgetAllocations", column: "updated_at", definition: "INTEGER")
    }

    private func migrateBudgetGroupsAddZoneOwner() throws {
        try addColumnIfNotExists(table: "BudgetGroups", column: "ck_zone_owner", definition: "TEXT")
    }

    /// Columns backing early installment payment ("antecipação").
    ///
    /// `settled_by_transaction_id` points a future installment at the single debit that paid it
    /// ahead of schedule. The installment row is deliberately KEPT — deleting it would lose the
    /// series' shape, and `updateAllInstallmentTransactions` would resurrect it on the next edit
    /// anyway — so instead it stops counting toward statement totals and month usage while staying
    /// visible and reversible.
    ///
    /// `settled_by_transaction_uuid` is the pointer that actually crosses the wire; the integer is
    /// a local cache rebuilt from it by `resolveUuidForeignKeys()`. A foreign device's autoincrement
    /// id means nothing here, exactly as with `parent_transaction_id`.
    ///
    /// Runs after `migrateUuidColumnsV1` so `uuidFKRules` can reference both columns.
    private func migrateEarlyPaymentColumns() throws {
        try addColumnIfNotExists(
            table: "Transactions", column: "settled_by_transaction_id", definition: "INTEGER")
        try addColumnIfNotExists(
            table: "Transactions", column: "settled_by_transaction_uuid", definition: "TEXT")
        // Marks the debit itself, so its details screen can find the installments it covers and the
        // delete path knows to un-settle them. A separate flag rather than inferring from "some row
        // points at me": the debit must still be recognisable after the last pointer is cleared.
        try addColumnIfNotExists(
            table: "Transactions", column: "is_early_payment", definition: "INTEGER DEFAULT 0")
        sqlite3_exec(
            db,
            "CREATE INDEX IF NOT EXISTS idx_tx_settled_by ON Transactions(settled_by_transaction_id);",
            nil, nil, nil)

        // Cancelling an installment purchase. `cancelled_by_transaction_id` points a remaining
        // installment at the credit that refunded it.
        //
        // Unlike `settled_by_transaction_id`, a cancelled installment KEEPS COUNTING: the card goes
        // on charging it and the refund arrives up front as one credit, so the two cancel out over
        // the life of the series. The pointer exists to show what a refund covers and — the part that
        // matters financially — to stop the same series being cancelled twice, which would credit the
        // user the remaining balance a second time.
        try addColumnIfNotExists(
            table: "Transactions", column: "cancelled_by_transaction_id", definition: "INTEGER")
        try addColumnIfNotExists(
            table: "Transactions", column: "cancelled_by_transaction_uuid", definition: "TEXT")
        try addColumnIfNotExists(
            table: "Transactions", column: "is_cancellation_refund", definition: "INTEGER DEFAULT 0")
        sqlite3_exec(
            db,
            "CREATE INDEX IF NOT EXISTS idx_tx_cancelled_by ON Transactions(cancelled_by_transaction_id);",
            nil, nil, nil)
    }

    /// Paying a credit-card statement, in part or in full.
    ///
    /// A payment is a PAIR of rows: a debit on the chosen date with no card link (the money actually
    /// leaving the account, which is why it counts in the ledger), and a credit inside the statement
    /// for the same amount (which is what makes the invoice total drop). `statement_payment_id` sits
    /// on the credit and points at the debit, so either row can find the other and deleting one can
    /// take the other with it.
    ///
    /// The credit deliberately does NOT use `settled_by_transaction_id`. That column removes a row
    /// from `statementRowFilter` and `getTransactionSumForStatement`; this credit has to stay counted,
    /// because being summed as income (see `signedAmount`) is precisely how it reduces the invoice.
    ///
    /// `statement_payment_uuid` is the pointer that crosses the wire; the integer is a local cache
    /// rebuilt by `resolveUuidForeignKeys()`, exactly as with `settled_by_transaction_id`.
    ///
    /// Runs after `migrateEarlyPaymentColumns` for the same reason it does — `uuidFKRules` references
    /// both columns.
    private func migrateStatementPaymentColumns() throws {
        try addColumnIfNotExists(
            table: "Transactions", column: "statement_payment_id", definition: "INTEGER")
        try addColumnIfNotExists(
            table: "Transactions", column: "statement_payment_uuid", definition: "TEXT")
        // Marks the debit, so the delete path can recognise it after its credit is gone and the
        // details screen can name what it paid. A separate flag rather than inferring from "some row
        // points at me", matching `is_early_payment`.
        try addColumnIfNotExists(
            table: "Transactions", column: "is_statement_payment", definition: "INTEGER DEFAULT 0")
        sqlite3_exec(
            db,
            "CREATE INDEX IF NOT EXISTS idx_tx_statement_payment ON Transactions(statement_payment_id);",
            nil, nil, nil)
    }

    /// Business-day adjustment: which rule this row was created with, and the date before the rule
    /// moved it.
    ///
    /// Both nullable with no default and **no backfill**. A mass `UPDATE` would mark every existing
    /// row `pending` and trigger a full CloudKit re-push for a feature that, until the user opts in,
    /// changes nothing: a `NULL` rule reads as `.exact` through `BusinessDayRule.fromStored`, and a
    /// `NULL unadjusted_date` reads as the row's own `date`. No existing date is ever rewritten.
    ///
    /// No index either - neither column is ever a query predicate.
    private func migrateBusinessDayColumns() throws {
        try addColumnIfNotExists(
            table: "Transactions", column: "business_day_rule", definition: "TEXT")
        try addColumnIfNotExists(
            table: "Transactions", column: "unadjusted_date", definition: "INTEGER")

        // Which occurrence of its series a row IS - the month anchor it was scheduled for.
        //
        // This exists because `budget_month_date` was doing two incompatible jobs: identifying the
        // occurrence, and deciding which budget it counts against. Those are the same value only
        // while nothing moves a date across a month boundary. A business-day rule does exactly that,
        // and then:
        //   - anchoring identity to the scheduled month makes the row count in the wrong budget;
        //   - anchoring it to the landing month empties the scheduled month's slot, so the generator
        //     sees a missing occurrence and creates a duplicate.
        // Splitting them lets `budget_month_date` follow the date the money actually moves while
        // identity stays put. Two rows sharing a `budget_month_date` is now legal.
        //
        // Nullable with no backfill: every reader takes `COALESCE(series_period, budget_month_date)`,
        // which is exactly right for existing rows because nothing has ever shifted them.
        try addColumnIfNotExists(
            table: "Transactions", column: "series_period", definition: "INTEGER")
        // How the row's series repeats (`RepeatRule`). NULL: a plain monthly series, or no series.
        try addColumnIfNotExists(
            table: "Transactions", column: "repeat_rule", definition: "TEXT")
    }

    /// Deterministic per-record version for conflict resolution. `rev` is a logical clock
    /// (bumped as max(local, last-seen-server) + 1 on every local mutation — NOT wall time),
    /// with `rev_device` as a stable tiebreaker. Arbitration compares (rev, rev_device); this is
    /// clock-independent and covers updates AND deletes. Additive + backward-compatible: legacy
    /// rows default rev=0 and fall back to timestamp LWW until both sides carry a real rev>0.
    private func migrateRevColumns() throws {
        let tables = ["Transactions", "Budgets", "CreditCards", "CreditCardStatements", "BudgetAllocations"]
        for table in tables {
            try addColumnIfNotExists(table: table, column: "rev", definition: "INTEGER NOT NULL DEFAULT 0")
            try addColumnIfNotExists(table: table, column: "rev_device", definition: "TEXT")
        }
        // One-time backfill: give every already-synced row a defined starting version (rev=1) so
        // it beats legacy/unsynced rows (rev=0). rev then propagates to CloudKit lazily as rows
        // are edited. Gated so it never re-runs and clobbers a bumped rev. Does NOT mark rows
        // pending (no mass re-push) — sync_status is untouched, so this is invisible to the user.
        let backfillKey = "hasBackfilledRevV1"
        if !UserDefaults.standard.bool(forKey: backfillKey) {
            for table in tables {
                executeSyncUpdate("UPDATE \(table) SET rev = 1 WHERE ck_record_id IS NOT NULL AND rev = 0;")
            }
            UserDefaults.standard.set(true, forKey: backfillKey)
        }
    }

    // MARK: - Stage 1: device-independent record identity

    /// Tables that participate in CloudKit sync and therefore need a stable identity.
    static let syncableTablesV1 = [
        "Transactions", "Budgets", "CreditCards", "CreditCardStatements", "BudgetAllocations",
    ]

    /// Adds a client-generated `uuid` to every synced table, plus uuid-valued parallel foreign keys.
    ///
    /// Why this exists: rows are identified locally by SQLite AUTOINCREMENT integers, and every
    /// foreign key is one of those integers — a value that is meaningless on any other device. The
    /// receiving device currently has to reconstruct each relationship from `*CKRecordName` side
    /// channels that are nil until the referent has been pushed, and when that fails it writes the
    /// SENDER's integer into its own database, producing a dangling or silently mis-linked row.
    ///
    /// Purely additive — no existing column is touched, so this is safe against live data and a
    /// downgrade simply ignores the new columns.
    private func migrateUuidColumnsV1() throws {
        for table in Self.syncableTablesV1 {
            try addColumnIfNotExists(table: table, column: "uuid", definition: "TEXT")
        }

        // Parallel uuid foreign keys. The integer FKs remain as the local join path (every existing
        // query uses them); these are the durable, device-independent pointers that cross the wire.
        try addColumnIfNotExists(table: "Transactions", column: "credit_card_uuid", definition: "TEXT")
        try addColumnIfNotExists(table: "Transactions", column: "statement_uuid", definition: "TEXT")
        try addColumnIfNotExists(table: "Transactions", column: "parent_transaction_uuid", definition: "TEXT")
        try addColumnIfNotExists(table: "CreditCardStatements", column: "credit_card_uuid", definition: "TEXT")
        // BudgetAllocations.parent_allocation_id has NEVER had any remapping mechanism at all —
        // a recurring allocation's parent pointer is a foreign device's autoincrement id written
        // verbatim. This column is what finally gives it one.
        try addColumnIfNotExists(table: "BudgetAllocations", column: "parent_allocation_uuid", definition: "TEXT")

        // Deliberately NOT added: Transactions.budget_uuid. `budget_month_date` is a month bucket,
        // not a pointer to a row identity — it is already identical on every device.

        try createUuidBackstopTriggers()
    }

    /// Database-level guarantee that every row gets an identity at INSERT.
    ///
    /// A trigger rather than edits to the ~10 insert call sites: rows are created from repositories,
    /// lazy recurring/installment generation, credit-card statement creation, imports and the demo
    /// seed, and a single missed path would silently reintroduce identity-less rows. The trigger
    /// cannot be bypassed.
    ///
    /// Emits a canonical uppercase RFC-4122 v4 string, matching Swift's `UUID().uuidString` exactly
    /// so the two sources are indistinguishable.
    private func createUuidBackstopTriggers() throws {
        let uuidExpr = """
            upper(
              hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' ||
              substr(hex(randomblob(2)), 2) || '-' ||
              substr('89AB', abs(random()) % 4 + 1, 1) ||
              substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6))
            )
            """
        for table in Self.syncableTablesV1 {
            let sql = """
                CREATE TRIGGER IF NOT EXISTS trg_\(table.lowercased())_uuid
                AFTER INSERT ON \(table) WHEN NEW.uuid IS NULL
                BEGIN
                  UPDATE \(table) SET uuid = \(uuidExpr) WHERE rowid = NEW.rowid;
                END;
                """
            sqlite3_exec(db, sql, nil, nil, nil)
        }
    }

    /// Schema version stored in the database file itself (not UserDefaults): migration state must
    /// travel with the data, or a restored/copied database desynchronises from the app container.
    private func schemaUserVersion() -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    private func setSchemaUserVersion(_ version: Int) {
        sqlite3_exec(db, "PRAGMA user_version = \(version);", nil, nil, nil)
    }

    /// Populates `uuid` and the uuid foreign keys for rows that predate them.
    ///
    /// **Derives, rather than mints, wherever possible.** Existing CloudKit record names already
    /// have the shape `<type>-<UUID>`, so stripping the prefix yields an identity that BOTH devices
    /// compute identically from data they already hold — no coordination, no network, and the
    /// record's existing CloudKit name is already `"<type>-\(uuid)"` under the new scheme. That is
    /// what makes this migration require no cloud re-keying at all.
    ///
    /// Minting fresh UUIDs instead would have each device independently assign a *different*
    /// identity to the same logical row — reintroducing the very defect being fixed.
    private func performUuidBackfillV1() {
        guard isInitialized else { return }
        guard schemaUserVersion() < 1 else { return }

        // 1. Derive from the UUID already embedded in ck_record_id.
        //    Guarded on length and dash positions so a malformed or legacy `<type>-<int>` name falls
        //    through to step 2 rather than producing a truncated identity.
        let derivations: [(table: String, prefix: String)] = [
            ("Transactions", "transaction-"),
            ("CreditCards", "creditCard-"),
            ("CreditCardStatements", "statement-"),
            ("BudgetAllocations", "allocation-"),
        ]
        for d in derivations {
            let n = d.prefix.count
            executeSyncUpdate("""
                UPDATE \(d.table)
                   SET uuid = upper(substr(ck_record_id, \(n + 1)))
                 WHERE uuid IS NULL
                   AND ck_record_id IS NOT NULL
                   AND substr(ck_record_id, 1, \(n)) = '\(d.prefix)'
                   AND length(ck_record_id) = \(n + 36)
                   AND substr(ck_record_id, \(n + 9),  1) = '-'
                   AND substr(ck_record_id, \(n + 14), 1) = '-'
                   AND substr(ck_record_id, \(n + 19), 1) = '-'
                   AND substr(ck_record_id, \(n + 24), 1) = '-';
                """)
        }

        // 2. Everything still NULL was never pushed (or has a legacy name) — mint a fresh UUID.
        //    Done per row in Swift so the values match `UUID().uuidString` exactly in form.
        for table in Self.syncableTablesV1 {
            let key = table == "Budgets" ? "month_date" : "id"
            let ids = fetchIntList("SELECT \(key) FROM \(table) WHERE uuid IS NULL;")
            for rowKey in ids {
                executeSyncUpdate(
                    "UPDATE \(table) SET uuid = ? WHERE \(key) = ? AND uuid IS NULL;",
                    textBindings: [UUID().uuidString],
                    intBindings: [rowKey]
                )
            }
            if !ids.isEmpty {
                logInfo("[UUID] Minted \(ids.count) uuid(s) for \(table) (rows never pushed to CloudKit)")
            }
        }

        // 3. Backfill the uuid foreign keys by joining on the existing integer FKs. Runs only after
        //    every table has a uuid, or the joins would resolve to NULL.
        let fkRules: [(table: String, intCol: String, uuidCol: String, refTable: String)] = [
            ("Transactions", "credit_card_id", "credit_card_uuid", "CreditCards"),
            ("Transactions", "statement_id", "statement_uuid", "CreditCardStatements"),
            ("Transactions", "parent_transaction_id", "parent_transaction_uuid", "Transactions"),
            ("CreditCardStatements", "credit_card_id", "credit_card_uuid", "CreditCards"),
            ("BudgetAllocations", "parent_allocation_id", "parent_allocation_uuid", "BudgetAllocations"),
        ]
        for r in fkRules {
            executeSyncUpdate("""
                UPDATE \(r.table)
                   SET \(r.uuidCol) = (SELECT t.uuid FROM \(r.refTable) t WHERE t.id = \(r.table).\(r.intCol))
                 WHERE \(r.uuidCol) IS NULL AND \(r.intCol) IS NOT NULL;
                """)
            // Rows whose integer FK already pointed at nothing. Not cleared — the integer is the
            // only remaining evidence of intent, and the existing CC repairs still read it.
            let orphans = fetchSingleInt("""
                SELECT COUNT(*) FROM \(r.table)
                 WHERE \(r.intCol) IS NOT NULL AND \(r.uuidCol) IS NULL;
                """) ?? 0
            if orphans > 0 {
                logWarning("[UUID] \(r.table).\(r.intCol): \(orphans) row(s) reference a missing \(r.refTable) — pre-existing orphans, left as-is")
            }
        }

        // 4. Verify before committing to the new schema version.
        for table in Self.syncableTablesV1 {
            let nulls = fetchSingleInt("SELECT COUNT(*) FROM \(table) WHERE uuid IS NULL;") ?? -1
            let dupes = fetchSingleInt("""
                SELECT COUNT(*) FROM (SELECT uuid FROM \(table) GROUP BY uuid HAVING COUNT(*) > 1);
                """) ?? -1
            guard nulls == 0, dupes == 0 else {
                logError("[UUID] Backfill verification FAILED for \(table): \(nulls) null uuid(s), \(dupes) duplicate(s). Not advancing schema version; will retry next launch.")
                return
            }
        }

        // 5. Uniqueness, created only once the data is known to satisfy it. Partial index matching
        //    the existing ck_record_id idiom.
        for table in Self.syncableTablesV1 {
            sqlite3_exec(
                db,
                "CREATE UNIQUE INDEX IF NOT EXISTS idx_\(table.lowercased())_uuid ON \(table)(uuid) WHERE uuid IS NOT NULL;",
                nil, nil, nil
            )
        }
        for r in fkRules {
            sqlite3_exec(
                db,
                "CREATE INDEX IF NOT EXISTS idx_\(r.table.lowercased())_\(r.uuidCol) ON \(r.table)(\(r.uuidCol));",
                nil, nil, nil
            )
        }

        setSchemaUserVersion(1)
        logWarning("[UUID] Identity backfill complete — schema version 1")
    }

    /// Fills in uuid foreign keys that are still NULL, from the local integer FK.
    ///
    /// The counterpart to `resolveUuidForeignKeys`, and the ONLY direction in which an integer is
    /// allowed to inform a uuid. Needed because a row created locally after the one-time backfill
    /// gets its `uuid` from the insert trigger but has no uuid FK — so it would be pushed with a
    /// nil reference and the receiving device would have nothing to resolve.
    ///
    /// Deliberately only fills NULLs. It must never overwrite an existing uuid pointer: the local
    /// integer is routinely rewritten by repair passes, and letting a scrambled integer clobber a
    /// good uuid would destroy the very identity this design depends on. Call on the PUSH path only.
    /// Repeat rows whose parent pointer names a row that does not exist here (a series whose first
    /// row an old build deleted or re-created). Only the local integer says they belong to a series,
    /// and it means nothing on another device: there the row arrives with no parent, looks like the
    /// start of a series, and that device makes every month again (real-device run 5, 2026-12-10:
    /// a Mac made ~1,100 copies of the phone's months). Run before sending, so every device reads
    /// the same thing:
    ///
    /// The rule: nothing this device shows or makes may change. Each step keeps what the generator
    /// here already does (`materializeMissingOccurrences`) and writes it in a form that travels.
    ///
    /// 1. A row other rows still point to (a series head whose own pointer is dead): the generator
    ///    here does not take it for a series, so it makes no months. It loses the dead pointer and
    ///    stops being recurring; its months keep pointing to it. Without this the other device
    ///    took it for a live series and filled every month again.
    /// 2. A row that matches a live series (same account, ledger, title, category, type and day,
    ///    started on or before it) joins that series. Here it already blocked that month for the
    ///    series (same fingerprint), so the series makes the same months as before.
    /// 3. Any other rows with the same title, category, type, card and day become one stopped series:
    ///    the first is the head and does not repeat, so no device makes months from it. An edit or
    ///    delete of "this and future" still reaches them all. Until 2026-12-30 each became a one-off
    ///    row, and the user had to change every month by hand (503 rows on a real phone).
    /// 4. A row with no such partner becomes a one-off row.
    ///
    /// Installments whose parent id points at a row this device does not hold, with no parent uuid.
    ///
    /// Here such a row still has a parent id, so it counts as an installment on its statement. The
    /// link can not travel (no uuid), so on another device it arrives with no parent, looks like a
    /// series header, and is left out of the statements and the balance (real two-device run,
    /// 2026-12-11: R$ 1,409.71 apart, from 23 such rows on 3 purchases).
    ///
    /// Each purchase (same dead id) joins its header again: a live header with the same title (plain
    /// or with " - Installment Parent"), installment count and type, holding none of these numbers.
    /// Only when exactly one qualifies. With none, a header is made as the add screen makes it: zero
    /// amount, so totals do not move. Its uuid comes from the purchase's first installment, so two
    /// devices repairing the same purchase make the same header. Personal rows only.
    ///
    /// 2026-12-12 (the iPad listed 3 card purchases month by month): old rows had has_installments = 0,
    /// and some pointed at a parent uuid no row has. Both kept 42 rows out of this repair, so the other
    /// device got them with no parent at all. An installment number and total are enough.
    @discardableResult
    func relinkOrphanInstallments(userId: String) -> (linked: Int, headersMade: Int) {
        guard isInitialized else { return (0, 0) }
        let groups = queryRows("""
            SELECT c.parent_transaction_id AS dead, c.title AS title, c.total_installments AS m,
                   c.type AS type, c.category AS category, MAX(c.amount) AS amount,
                   group_concat(c.installment_number) AS numbers,
                   (SELECT f.uuid FROM Transactions f WHERE f.parent_transaction_id = c.parent_transaction_id
                      AND (f.is_deleted IS NULL OR f.is_deleted = 0) AND f.user_id IS c.user_id
                    ORDER BY f.installment_number, f.uuid LIMIT 1) AS first_uuid,
                   (SELECT f.date FROM Transactions f WHERE f.parent_transaction_id = c.parent_transaction_id
                      AND (f.is_deleted IS NULL OR f.is_deleted = 0) AND f.user_id IS c.user_id
                    ORDER BY f.installment_number, f.uuid LIMIT 1) AS first_date,
                   MIN(c.installment_number) AS first_number
              FROM Transactions c
             WHERE (c.is_deleted IS NULL OR c.is_deleted = 0) AND c.user_id IS ? AND c.shared_group_id IS NULL
               AND c.installment_number IS NOT NULL AND c.total_installments IS NOT NULL
               AND c.parent_transaction_id IS NOT NULL AND c.parent_transaction_id <> c.id
               AND (c.parent_transaction_uuid IS NULL
                    OR NOT EXISTS (SELECT 1 FROM Transactions y WHERE y.uuid = c.parent_transaction_uuid))
               AND NOT EXISTS (SELECT 1 FROM Transactions x WHERE x.id = c.parent_transaction_id)
             GROUP BY c.parent_transaction_id, c.title, c.total_installments, c.type;
            """, [userId])
        var linked = 0
        var made = 0
        for g in groups {
            guard let dead = g["dead"] as? Int, let title = g["title"] as? String, let m = g["m"] as? Int,
                  let type = g["type"] as? String, let firstUuid = g["first_uuid"] as? String else { continue }
            let numbers = ((g["numbers"] as? String) ?? "").split(separator: ",").compactMap { Int($0) }
            guard !numbers.isEmpty, Set(numbers).count == numbers.count else {
                logWarning("[Series] Installments '\(title)': a number appears twice, left alone")
                continue
            }
            let inList = numbers.map(String.init).joined(separator: ",")
            let heads = queryRows("""
                SELECT h.id AS id FROM Transactions h
                 WHERE (h.is_deleted IS NULL OR h.is_deleted = 0) AND h.user_id IS ? AND h.shared_group_id IS NULL
                   AND h.has_installments = 1 AND h.installment_number IS NULL
                   AND (h.parent_transaction_id IS NULL OR h.parent_transaction_id = h.id)
                   AND (h.title = ? OR h.title = ?) AND h.total_installments = ? AND h.type = ?
                   AND NOT EXISTS (SELECT 1 FROM Transactions k WHERE k.parent_transaction_id = h.id AND k.id <> h.id
                                     AND (k.is_deleted IS NULL OR k.is_deleted = 0)
                                     AND k.installment_number IN (\(inList)));
                """, [userId, title, "\(title) - Installment Parent", m, type]).compactMap { $0["id"] as? Int }
            var headId: Int?
            if heads.count == 1 {
                headId = heads[0]
            } else if heads.isEmpty {
                let uuid = Self.derivedUuid(from: firstUuid, salt: "installment-header")
                if let existing = queryRows("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]).first?["id"] as? Int {
                    headId = existing
                } else {
                    let firstDate = Date(timeIntervalSince1970: TimeInterval(g["first_date"] as? Int ?? 0))
                    let back = -((g["first_number"] as? Int ?? 1) - 1)
                    let start = Calendar.current.date(byAdding: .month, value: back, to: firstDate) ?? firstDate
                    let now = Int(Date().timeIntervalSince1970)
                    runStatement("""
                        INSERT INTO Transactions (title, category, type, amount, date, budget_month_date,
                            is_recurring, has_installments, total_installments, original_amount,
                            is_credit_card_statement, user_id, is_deleted, uuid, ck_record_id,
                            sync_status, updated_at, ck_modified_at)
                        VALUES (?, ?, ?, 0, ?, ?, 0, 1, ?, ?, 0, ?, 0, ?, ?, 'pending', ?, ?);
                        """, ["\(title) - Installment Parent", g["category"] as? String ?? "", type,
                              Int(start.timeIntervalSince1970), start.monthAnchor, m,
                              (g["amount"] as? Int ?? 0) * m, userId, uuid, "transaction-\(uuid)", now, now])
                    headId = queryRows("SELECT id FROM Transactions WHERE uuid = ?;", [uuid]).first?["id"] as? Int
                    if headId != nil { made += 1 }
                }
            } else {
                logWarning("[Series] Installments '\(title)': \(heads.count) headers fit, left alone")
            }
            guard let head = headId else { continue }
            linked += executeSyncUpdateCount("""
                UPDATE Transactions SET parent_transaction_id = \(head),
                       parent_transaction_uuid = (SELECT x.uuid FROM Transactions x WHERE x.id = \(head))
                 WHERE parent_transaction_id = \(dead)
                   AND (parent_transaction_uuid IS NULL
                        OR NOT EXISTS (SELECT 1 FROM Transactions y WHERE y.uuid = Transactions.parent_transaction_uuid))
                   AND user_id IS ? AND shared_group_id IS NULL
                   AND installment_number IS NOT NULL AND title = ?
                   AND total_installments = \(m) AND (is_deleted IS NULL OR is_deleted = 0);
                """, textBindings: [userId, title])
        }
        if linked > 0 {
            logWarning("[Series] Installments with a dead parent: \(linked) row(s) joined a header, \(made) header(s) made")
            TransactionRepository.invalidateCache()
        }
        return (linked, made)
    }

    /// A uuid that every device computes the same from `source` (FNV-1a over source + salt).
    static func derivedUuid(from source: String, salt: String) -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for half in 0..<2 {
            var hash: UInt64 = 0xcbf29ce484222325
            for byte in Array("\(half)|\(salt)|\(source)".utf8) {
                hash ^= UInt64(byte)
                hash = hash &* 0x100000001b3
            }
            for i in 0..<8 { bytes[half * 8 + i] = UInt8((hash >> (UInt64(i) * 8)) & 0xff) }
        }
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let u = bytes
        return UUID(uuid: (u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7],
                           u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15])).uuidString
    }

    /// Installment rows are left alone here: `relinkOrphanInstallments` handles them.
    @discardableResult
    func repairDanglingSeriesLinks(userId: String) -> (heads: Int, adopted: Int, detached: Int) {
        guard isInitialized else { return (0, 0, 0) }
        let live = "(c.is_deleted IS NULL OR c.is_deleted = 0)"
        let dangling = """
            c.parent_transaction_id IS NOT NULL AND c.parent_transaction_id <> c.id
            AND c.parent_transaction_uuid IS NULL
            AND NOT EXISTS (SELECT 1 FROM Transactions x WHERE x.id = c.parent_transaction_id)
            """
        let day = { (t: String) in "strftime('%d', COALESCE(\(t).unadjusted_date, \(t).date), 'unixepoch', 'localtime')" }
        let start = { (t: String) in "COALESCE(\(t).series_period, \(t).budget_month_date)" }

        // 1. Series heads with a dead pointer of their own.
        let heads = queryRows("""
            SELECT c.id AS id FROM Transactions c
             WHERE \(live) AND c.user_id IS ? AND c.shared_group_id IS NULL AND \(dangling)
               AND EXISTS (SELECT 1 FROM Transactions k WHERE k.parent_transaction_id = c.id AND k.id <> c.id
                             AND (k.is_deleted IS NULL OR k.is_deleted = 0));
            """, [userId]).compactMap { $0["id"] as? Int }
        for id in heads {
            runStatement("UPDATE Transactions SET parent_transaction_id = NULL, is_recurring = 0 WHERE id = ?;", [id])
        }

        // 2. Rows that match a live series join it (the latest series that started by then).
        let pairs = queryRows("""
            SELECT c.id AS cid, (
                SELECT p.id FROM Transactions p
                 WHERE (p.is_deleted IS NULL OR p.is_deleted = 0) AND p.id <> c.id AND p.is_recurring = 1
                   AND (p.parent_transaction_id IS NULL OR p.parent_transaction_id = p.id)
                   AND p.user_id IS c.user_id AND IFNULL(p.shared_group_id, '') = IFNULL(c.shared_group_id, '')
                   AND p.title = c.title AND p.category = c.category AND p.type = c.type
                   AND \(day("p")) = \(day("c")) AND \(start("p")) <= \(start("c"))
                 ORDER BY \(start("p")) DESC LIMIT 1) AS pid
              FROM Transactions c
             WHERE \(live) AND c.user_id IS ? AND c.shared_group_id IS NULL AND \(dangling) AND c.installment_number IS NULL;
            """, [userId])
        // Only into a month the series does not fill yet. RecurringDuplicateCleanup keeps ONE live row
        // per (series, month) and removes the others, so adopting into a filled month deletes a real
        // row (seen on a real copy: an old R$13,000 orphan took March 2028 and the real R$20,000 row
        // was removed). A row without a month is never adopted: the cleanup reads a missing month as 0,
        // so two of them would collide too. Checked per row, so two orphans cannot take the same month.
        var adopted = 0
        for pair in pairs {
            guard let cid = pair["cid"] as? Int, let pid = pair["pid"] as? Int else { continue }
            let changed = executeSyncUpdateCount("""
                UPDATE Transactions SET parent_transaction_id = \(pid)
                 WHERE id = \(cid)
                   AND COALESCE(series_period, budget_month_date) IS NOT NULL
                   AND NOT EXISTS (
                       -- The head's own month: TransactionLedgerService.handleRecurringTransactionDuplicates
                       -- deletes any child dated in the same calendar month as its head.
                       SELECT 1 FROM Transactions h
                        WHERE h.id = \(pid)
                          AND (strftime('%Y-%m', h.date, 'unixepoch', 'localtime')
                                 = strftime('%Y-%m', Transactions.date, 'unixepoch', 'localtime')
                               OR COALESCE(h.series_period, h.budget_month_date)
                                 = COALESCE(Transactions.series_period, Transactions.budget_month_date)))
                   AND NOT EXISTS (
                       SELECT 1 FROM Transactions s
                        WHERE s.parent_transaction_id = \(pid) AND s.id <> \(cid)
                          AND (s.is_deleted IS NULL OR s.is_deleted = 0)
                          AND COALESCE(s.series_period, s.budget_month_date)
                              = COALESCE(Transactions.series_period, Transactions.budget_month_date));
                """)
            adopted += changed
        }

        // 3. The rest keep together as stopped series. One row per month, by slot and by date: the
        //    clean-ups delete a second row of a series in the same month.
        let left = queryRows("""
            SELECT c.id AS id, c.title AS title, c.category AS category, c.type AS type,
                   IFNULL(c.credit_card_id, 0) AS card, \(day("c")) AS day, \(start("c")) AS slot,
                   strftime('%Y-%m', c.date, 'unixepoch', 'localtime') AS month
              FROM Transactions c
             WHERE \(live) AND c.user_id IS ? AND c.shared_group_id IS NULL AND \(dangling) AND c.installment_number IS NULL
             ORDER BY slot, c.id;
            """, [userId])
        var stoppedSeries: [[String]: [(id: Int, slot: Int, month: String)]] = [:]
        for row in left {
            guard let id = row["id"] as? Int, let slot = row["slot"] as? Int, let month = row["month"] as? String,
                  let title = row["title"] as? String, let category = row["category"] as? String,
                  let type = row["type"] as? String, let day = row["day"] as? String else { continue }
            let key = [title, category, type, "\(row["card"] as? Int ?? 0)", day]
            guard !(stoppedSeries[key] ?? []).contains(where: { $0.slot == slot || $0.month == month }) else { continue }
            stoppedSeries[key, default: []].append((id, slot, month))
        }
        var kept = 0
        for rows in stoppedSeries.values where rows.count > 1 {
            let head = rows[0].id
            runStatement("UPDATE Transactions SET parent_transaction_id = ?, is_recurring = 0 WHERE id = ?;", [head, head])
            for row in rows.dropFirst() {
                runStatement("UPDATE Transactions SET parent_transaction_id = ? WHERE id = ?;", [head, row.id])
            }
            kept += rows.count
        }

        // 4. A row with no partner becomes a one-off row.
        let rest = queryRows("""
            SELECT c.id AS id FROM Transactions c
             WHERE \(live) AND c.user_id IS ? AND c.shared_group_id IS NULL AND \(dangling) AND c.installment_number IS NULL;
            """, [userId]).compactMap { $0["id"] as? Int }
        for id in rest {
            runStatement("UPDATE Transactions SET parent_transaction_id = NULL, is_recurring = 0 WHERE id = ?;", [id])
        }

        if !heads.isEmpty || adopted > 0 || kept > 0 || !rest.isEmpty {
            logWarning("[Series] Dead parent pointers: \(heads.count) series head(s) fixed, \(adopted) row(s) rejoined their series, \(kept) kept as stopped series, \(rest.count) made one-off")
            TransactionRepository.invalidateCache()
        }

        // 5. Budget allocations, same rule. The top-up here only extends a row with no parent, so a
        //    row whose parent is gone makes no months here. It arrived elsewhere with no parent and
        //    still recurring, and that device extended it for years (real two-device run,
        //    2026-12-11: 141 allocations, R$ 83,030 of budget that no device had). It loses the dead
        //    pointer and stops recurring; a row that others point to stays their bounded head.
        let allocations = executeSyncUpdateCount("""
            UPDATE BudgetAllocations SET parent_allocation_id = NULL, is_recurring = 0
             WHERE (is_deleted IS NULL OR is_deleted = 0) AND user_id IS '\(userId.replacingOccurrences(of: "'", with: "''"))'
               AND parent_allocation_id IS NOT NULL AND parent_allocation_id <> id
               AND parent_allocation_uuid IS NULL
               AND NOT EXISTS (SELECT 1 FROM BudgetAllocations x WHERE x.id = BudgetAllocations.parent_allocation_id);
            """)
        if allocations > 0 {
            logWarning("[Series] Dead parent pointers: \(allocations) budget allocation(s) made one-off")
        }
        return (heads.count, adopted, rest.count)
    }

    /// Puts months of a repeating group allocation that have no link back in their series.
    ///
    /// Until 2027-01-01 a group's generated months were sent with no `parent_allocation_uuid` (only the
    /// personal space filled it). On the other phones each of them was the first month of a series of its
    /// own: it was told as "added" by the person whose phone made it, and it grew 36 more months.
    ///
    /// A generated month's uuid is made from its series and month (`allocationInstance`), so the series is
    /// found again with no guess. Every phone finds the same link, so nothing is sent (`applying`).
    @discardableResult
    func relinkAllocationMonths(groupId: String) -> Int {
        // The phone that made the month knows its series already.
        var links = queryRows("""
            SELECT c.id AS id, p.id AS parent, p.uuid AS parent_uuid
              FROM BudgetAllocations c JOIN BudgetAllocations p ON p.id = c.parent_allocation_id
             WHERE c.shared_group_id = ? AND p.shared_group_id = c.shared_group_id AND p.category_key = c.category_key
               AND c.parent_allocation_uuid IS NULL AND p.uuid IS NOT NULL AND p.id <> c.id;
            """, [groupId]).compactMap { row -> (id: Int, parent: Int, uuid: String)? in
            guard let id = row["id"] as? Int, let parent = row["parent"] as? Int,
                  let uuid = row["parent_uuid"] as? String else { return nil }
            return (id, parent, uuid)
        }
        let loose = queryRows("""
            SELECT id, uuid, category_key, month_date, is_recurring FROM BudgetAllocations
             WHERE shared_group_id = ? AND parent_allocation_uuid IS NULL AND parent_allocation_id IS NULL
               AND uuid IS NOT NULL AND COALESCE(is_deleted, 0) = 0 ORDER BY month_date;
            """, [groupId])
        for rows in Dictionary(grouping: loose, by: { $0["category_key"] as? String ?? "" }).values where rows.count > 1 {
            // Earliest month first, so a month made from a wrongly started series goes to the first one.
            var root: [String: (id: Int, uuid: String)] = [:]
            var heads: [String] = []
            for row in rows {
                guard let id = row["id"] as? Int, let uuid = row["uuid"] as? String,
                      let month = row["month_date"] as? Int else { continue }
                let made = (row["is_recurring"] as? Int ?? 0) == 1
                    ? heads.first { DeterministicIdentity.allocationInstance(parentUuid: $0, monthDate: month) == uuid } : nil
                if let made, let first = root[made] {
                    links.append((id, first.id, first.uuid))
                    root[uuid] = first
                } else {
                    root[uuid] = (id, uuid)
                }
                heads.append(uuid)
            }
        }
        guard !links.isEmpty else { return 0 }
        do {
            try inTransaction {
                runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", [])
                defer { runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
                for link in links {
                    runStatement("UPDATE BudgetAllocations SET parent_allocation_id = ?, parent_allocation_uuid = ? WHERE id = ?;",
                                 [link.parent, link.uuid, link.id])
                }
            }
        } catch {
            logError("[Series] Group allocation months not linked: \(error)")
            return 0
        }
        logWarning("[Series] Linked \(links.count) group allocation month(s) back to their series")
        return links.count
    }

    @discardableResult
    func deriveUuidForeignKeys() -> Int {
        guard isInitialized else { return 0 }
        var changed = 0
        for r in Self.uuidFKRules {
            changed += executeSyncUpdateCount("""
                UPDATE \(r.table)
                   SET \(r.uuidCol) = (SELECT t.uuid FROM \(r.refTable) t WHERE t.id = \(r.table).\(r.intCol))
                 WHERE \(r.uuidCol) IS NULL
                   AND \(r.intCol) IS NOT NULL
                   AND EXISTS (SELECT 1 FROM \(r.refTable) t WHERE t.id = \(r.table).\(r.intCol));
                """)
        }
        if changed > 0 { logInfo("[UUID] Derived \(changed) uuid foreign key(s) from local ids") }
        return changed
    }

    /// The uuid ↔ integer foreign key mapping, shared by derive and resolve so they cannot drift.
    static let uuidFKRules: [(table: String, intCol: String, uuidCol: String, refTable: String)] = [
        ("Transactions", "credit_card_id", "credit_card_uuid", "CreditCards"),
        ("Transactions", "statement_id", "statement_uuid", "CreditCardStatements"),
        ("Transactions", "parent_transaction_id", "parent_transaction_uuid", "Transactions"),
        ("Transactions", "settled_by_transaction_id", "settled_by_transaction_uuid", "Transactions"),
        ("Transactions", "cancelled_by_transaction_id", "cancelled_by_transaction_uuid", "Transactions"),
        ("Transactions", "statement_payment_id", "statement_payment_uuid", "Transactions"),
        ("CreditCardStatements", "credit_card_id", "credit_card_uuid", "CreditCards"),
        ("BudgetAllocations", "parent_allocation_id", "parent_allocation_uuid", "BudgetAllocations"),
    ]

    /// Rebuilds local integer foreign keys from the authoritative uuid pointers.
    ///
    /// > **uuid is authoritative. The integer FK is a derived cache. Never the reverse on inbound sync.**
    ///
    /// Idempotent and order-independent: a pointer whose referent hasn't arrived yet is simply left
    /// for a later pass, so a child arriving before its parent resolves on the next call instead of
    /// being silently mis-linked. The `EXISTS` guard is load-bearing — without it a not-yet-arrived
    /// referent would overwrite a currently-correct integer with NULL.
    @discardableResult
    func resolveUuidForeignKeys() -> Int {
        guard isInitialized else { return 0 }
        var changed = 0
        for r in Self.uuidFKRules {
            changed += executeSyncUpdateCount("""
                UPDATE \(r.table)
                   SET \(r.intCol) = (SELECT t.id FROM \(r.refTable) t WHERE t.uuid = \(r.table).\(r.uuidCol))
                 WHERE \(r.uuidCol) IS NOT NULL
                   AND EXISTS (SELECT 1 FROM \(r.refTable) t WHERE t.uuid = \(r.table).\(r.uuidCol))
                   AND \(r.intCol) IS NOT (SELECT t.id FROM \(r.refTable) t WHERE t.uuid = \(r.table).\(r.uuidCol));
                """)
        }
        if changed > 0 {
            logInfo("[UUID] Resolved \(changed) foreign key(s) from uuid pointers")
            TransactionRepository.invalidateCache()
        }
        return changed
    }

    // MARK: - Stage 2: give budgets a scoped key

    /// Atomic pre-migration snapshot.
    ///
    /// `VACUUM INTO` writes a single consistent file with the WAL already checkpointed in. A plain
    /// file copy can capture the `.sqlite` without its `-wal` and silently lose the most recent
    /// commits — not acceptable before a destructive table rebuild on real financial data.
    /// How many snapshots to keep PER TAG. Each is a full copy of the database — roughly 6.5 MB
    /// against an 11 MB database on a real ledger — so an unbounded directory quietly consumes the
    /// device. Five is enough to step back through a testing session with one operation.
    ///
    /// Per tag, not overall. Keeping the newest five files regardless of tag meant a caller that
    /// snapshots often — a bulk import can run several times in one sitting — silently evicted
    /// `pre-budgets-v2` and `pre-manual-repair`, which are the break-glass nets for the genuinely
    /// destructive operations and are written exactly once each. A frequent, reversible operation
    /// must not be able to delete the safety net of a rare, irreversible one.
    private static let snapshotsToKeepPerTag = 5

    /// The tag a snapshot filename was written with, or nil if it doesn't parse.
    ///
    /// Filenames are `AppFinance-<tag>-<unixTimestamp>.sqlite` and **the tag itself contains
    /// hyphens** (`pre-budgets-v2`, `pre-ckrecordid-dedupe-v4`), so the tag is everything between
    /// the fixed prefix and the final component — not `split(separator: "-")[1]`.
    private static func snapshotTag(_ url: URL) -> String? {
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.hasPrefix("AppFinance-") else { return nil }
        var parts = stem.dropFirst("AppFinance-".count).split(separator: "-")
        guard parts.count >= 2 else { return nil }
        parts.removeLast()  // the timestamp
        return parts.joined(separator: "-")
    }

    /// The unix timestamp in a snapshot filename, or 0 if it doesn't parse.
    ///
    /// Ordered by the timestamp in the FILENAME, not by modification date: `VACUUM INTO` writes and
    /// the filesystem may report mtimes out of order for files created in the same second, and the
    /// filename is the value the app itself chose.
    private static func snapshotTimestamp(_ url: URL) -> Int {
        Int(url.deletingPathExtension().lastPathComponent.split(separator: "-").last ?? "") ?? 0
    }

    /// Deletes all but the newest `snapshotsToKeepPerTag` snapshots **of each tag**.
    ///
    /// A file whose name doesn't parse into a tag is left alone rather than deleted: this directory
    /// is the last line of defence before a destructive migration, and an unrecognised file there is
    /// far more likely to be something a human put there deliberately than something to reclaim.
    private func pruneSnapshots(in dir: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix("AppFinance-") && $0.pathExtension == "sqlite" } ?? []

        let byTag = Dictionary(grouping: files.compactMap { url -> (String, URL)? in
            Self.snapshotTag(url).map { ($0, url) }
        }, by: { $0.0 }).mapValues { $0.map(\.1) }

        for (tag, tagged) in byTag where tagged.count > Self.snapshotsToKeepPerTag {
            let doomed = tagged
                .sorted { Self.snapshotTimestamp($0) > Self.snapshotTimestamp($1) }
                .dropFirst(Self.snapshotsToKeepPerTag)
            for url in doomed {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: BackupService.sidecarURL(for: url))
                logWarning("[Migration] Pruned old '\(tag)' snapshot: \(url.lastPathComponent)")
            }
        }
    }

    @discardableResult
    func snapshotDatabase(tag: String) -> URL? {
        guard isInitialized else { return nil }
        do {
            let dir = try FileManager.default
                .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                .appendingPathComponent("Backups", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Two snapshots with one tag in the same second would share a name, and VACUUM INTO refuses
            // an existing file: the second caller got nil and skipped its work. Take the next free
            // second instead; the name keeps its `<tag>-<timestamp>` shape for pruning.
            var stamp = Int(Date().timeIntervalSince1970)
            var url = dir.appendingPathComponent("AppFinance-\(tag)-\(stamp).sqlite")
            while FileManager.default.fileExists(atPath: url.path) {
                stamp += 1
                url = dir.appendingPathComponent("AppFinance-\(tag)-\(stamp).sqlite")
            }

            var err: UnsafeMutablePointer<Int8>?
            let escaped = url.path.replacingOccurrences(of: "'", with: "''")
            guard sqlite3_exec(db, "VACUUM INTO '\(escaped)';", nil, nil, &err) == SQLITE_OK else {
                let msg = err.map { String(cString: $0) } ?? "unknown"
                sqlite3_free(err)
                logError("[Migration] Snapshot failed: \(msg)")
                return nil
            }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true   // disposable local recovery state
            var mutable = url
            try? mutable.setResourceValues(values)
            logWarning("[Migration] Snapshot written: \(url.lastPathComponent)")
            pruneSnapshots(in: dir)
            return url
        } catch {
            logError("[Migration] Snapshot failed: \(error)")
            return nil
        }
    }

    /// Replaces `Budgets`' global `month_date` primary key with a stable uuid, and scopes the
    /// natural key by owner + group.
    ///
    /// `month_date INTEGER PRIMARY KEY` means a month can hold exactly ONE budget row, so a personal
    /// budget and a group budget for the same month are physically the same record: the second
    /// insert is rejected, and an inbound group budget can hijack the user's personal figure. In
    /// CloudKit the name is `budget-<monthDate>`, identical across zones, while `ck_record_id` stores
    /// no zone — so two distinct cloud records also collapse onto one local row.
    ///
    /// SQLite cannot alter a primary key, so this is a table rebuild. It is safe here because
    /// `PRAGMA foreign_keys` is never enabled (see `openDatabase`), so the `REFERENCES Budgets(...)`
    /// clause on Transactions is inert and nothing cascades. Row counts are asserted before the old
    /// table is dropped, and a snapshot is taken first.
    private func rebuildBudgetsTableV2() {
        guard isInitialized, schemaUserVersion() < 2 else { return }

        let before = fetchSingleInt("SELECT COUNT(*) FROM Budgets;") ?? -1
        guard before >= 0 else {
            logError("[Migration] Cannot count Budgets — aborting rebuild")
            return
        }
        snapshotDatabase(tag: "pre-budgets-v2")

        // A non-constant DEFAULT is legal in CREATE TABLE (unlike ADD COLUMN), which is what lets
        // `uuid` be NOT NULL: the AFTER INSERT backstop trigger fires too late to satisfy a NOT NULL
        // constraint, so the value has to exist at insert time.
        let uuidDefault = """
            upper(
              hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' ||
              substr(hex(randomblob(2)), 2) || '-' ||
              substr('89AB', abs(random()) % 4 + 1, 1) ||
              substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6))
            )
            """

        let steps = [
            """
            CREATE TABLE IF NOT EXISTS Budgets_new (
                uuid             TEXT    PRIMARY KEY NOT NULL DEFAULT (\(uuidDefault)),
                month_date       INTEGER NOT NULL,
                amount           INTEGER NOT NULL,
                user_id          TEXT,
                shared_group_id  TEXT,
                ck_record_id     TEXT,
                ck_modified_at   INTEGER,
                ck_system_fields BLOB,
                sync_status      TEXT    DEFAULT 'pending',
                is_deleted       INTEGER NOT NULL DEFAULT 0,
                updated_at       INTEGER,
                created_by_uid   TEXT,
                rev              INTEGER NOT NULL DEFAULT 0,
                rev_device       TEXT
            );
            """,
            """
            INSERT INTO Budgets_new
              (uuid, month_date, amount, user_id, shared_group_id, ck_record_id, ck_modified_at,
               ck_system_fields, sync_status, is_deleted, updated_at, created_by_uid, rev, rev_device)
            SELECT uuid, month_date, amount, user_id, shared_group_id, ck_record_id, ck_modified_at,
                   ck_system_fields, sync_status, COALESCE(is_deleted, 0), updated_at,
                   created_by_uid, COALESCE(rev, 0), rev_device
              FROM Budgets;
            """,
        ]
        for sql in steps {
            var err: UnsafeMutablePointer<Int8>?
            guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
                let msg = err.map { String(cString: $0) } ?? "unknown"
                sqlite3_free(err)
                logError("[Migration] Budgets rebuild failed: \(msg) — old table left intact")
                sqlite3_exec(db, "DROP TABLE IF EXISTS Budgets_new;", nil, nil, nil)
                return
            }
        }

        let copied = fetchSingleInt("SELECT COUNT(*) FROM Budgets_new;") ?? -1
        guard copied == before else {
            logError("[Migration] Budgets rebuild lost rows (\(before) → \(copied)) — aborting, old table left intact")
            sqlite3_exec(db, "DROP TABLE IF EXISTS Budgets_new;", nil, nil, nil)
            return
        }

        sqlite3_exec(db, "DROP TABLE Budgets;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE Budgets_new RENAME TO Budgets;", nil, nil, nil)

        // The scoped natural key. COALESCE is required: SQLite treats NULLs as DISTINCT in a UNIQUE
        // index, so a plain UNIQUE(user_id, shared_group_id, month_date) would permit unlimited
        // duplicate personal budgets for the same month.
        sqlite3_exec(db, """
            CREATE UNIQUE INDEX IF NOT EXISTS idx_budgets_scope_month
                ON Budgets(COALESCE(user_id, ''), COALESCE(shared_group_id, ''), month_date);
            """, nil, nil, nil)
        sqlite3_exec(db, """
            CREATE UNIQUE INDEX IF NOT EXISTS idx_budgets_ck_record_id
                ON Budgets(ck_record_id) WHERE ck_record_id IS NOT NULL;
            """, nil, nil, nil)
        sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_budgets_month ON Budgets(month_date);", nil, nil, nil)

        setSchemaUserVersion(2)
        logWarning("[Migration] Budgets rebuilt with uuid primary key and scoped natural key — \(copied) row(s) preserved")
    }

    // MARK: - Projection sync state (schema v3)

    /// Transparent Mode publishes a personal row by writing a COPY of it into each group zone the
    /// author publishes into. Because CloudKit record names are unique per *zone*, the projection
    /// reuses the personal record's name and needs no separate identity.
    ///
    /// It does, however, need its own CloudKit sync state. `ck_system_fields` is a COLUMN on the
    /// record's own row, keyed by `ck_record_id` with no zone — so a projection saving its system
    /// fields there would overwrite the personal record's, and `lastSyncedZone` would then report
    /// the group zone. `staleZoneCopy` would conclude the record had moved and delete the personal
    /// copy: precisely the corruption Transparent Mode exists to remove.
    ///
    /// Hence a separate, zone-keyed store. It also records which zones a record is currently
    /// projected into, which is what makes revocation possible — on each push the engine deletes
    /// the projections whose zone is no longer published.
    private func createProjectionSyncStateV3() {
        guard isInitialized, schemaUserVersion() < 3 else { return }
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS ProjectionSyncState (
                record_name   TEXT NOT NULL,
                zone_name     TEXT NOT NULL,
                zone_owner    TEXT NOT NULL,
                system_fields BLOB,
                PRIMARY KEY (record_name, zone_name)
            );
            """, nil, nil, nil)
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_projection_zone ON ProjectionSyncState(zone_name);
            """, nil, nil, nil)
        setSchemaUserVersion(3)
        logWarning("[Migration] ProjectionSyncState created (schema v3)")
    }

    func fetchProjectionSystemFields(recordName: String, zoneName: String) -> Data? {
        guard isInitialized else { return nil }
        let query = "SELECT system_fields FROM ProjectionSyncState WHERE record_name = ? AND zone_name = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, recordName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, zoneName, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        let length = Int(sqlite3_column_bytes(statement, 0))
        guard let bytes = sqlite3_column_blob(statement, 0), length > 0 else { return nil }
        return Data(bytes: bytes, count: length)
    }

    func saveProjectionSystemFields(
        _ data: Data, recordName: String, zoneName: String, zoneOwner: String
    ) {
        guard isInitialized else { return }
        let query = """
            INSERT INTO ProjectionSyncState (record_name, zone_name, zone_owner, system_fields)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(record_name, zone_name)
            DO UPDATE SET system_fields = excluded.system_fields, zone_owner = excluded.zone_owner;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, recordName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, zoneName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, zoneOwner, -1, SQLITE_TRANSIENT)
        data.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(statement, 4, raw.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
        }
        sqlite3_step(statement)
    }

    /// Every zone a record is currently projected into, as (zoneName, zoneOwner).
    func projectionZones(recordName: String) -> [(zoneName: String, zoneOwner: String)] {
        guard isInitialized else { return [] }
        let query = "SELECT zone_name, zone_owner FROM ProjectionSyncState WHERE record_name = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, recordName, -1, SQLITE_TRANSIENT)
        var result: [(zoneName: String, zoneOwner: String)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let zone = sqlite3_column_text(statement, 0),
                  let owner = sqlite3_column_text(statement, 1) else { continue }
            result.append((String(cString: zone), String(cString: owner)))
        }
        return result
    }

    func deleteProjectionState(recordName: String, zoneName: String) {
        guard isInitialized else { return }
        try? executeGroupWriteChecked(
            "DELETE FROM ProjectionSyncState WHERE record_name = ? AND zone_name = ?;",
            orderedBindings: [recordName, zoneName]
        )
    }

    /// Forgets every projection into `zoneName` — used when a group is deleted or left, so the
    /// engine stops trying to revoke projections from a zone it can no longer reach.
    func deleteProjectionState(zoneName: String) {
        guard isInitialized else { return }
        try? executeGroupWriteChecked(
            "DELETE FROM ProjectionSyncState WHERE zone_name = ?;",
            orderedBindings: [zoneName]
        )
    }

    // MARK: - Legacy ck_record_id deduplication (schema v4)

    /// Removes rows that share a `ck_record_id`, then creates the UNIQUE indexes that prevent it
    /// recurring. Runs ONCE, gated on `PRAGMA user_version`.
    ///
    /// Two things were wrong with the version of this that lived in `migrateSyncColumnsV3`:
    ///
    /// 1. **It ran on every database open**, issuing a hard DELETE against financial tables at each
    ///    cold start — for a condition its own UNIQUE index already makes impossible.
    /// 2. **It kept the LOWEST local row id.** Local ids are assigned per device, so "lowest id" is a
    ///    different row on each device. Two devices deduplicating the same pair of records therefore
    ///    kept DIFFERENT survivors and pushed them over each other. The tie-break must be a value
    ///    both devices can compute identically, which is what `(rev, rev_device)` is for: rev is a
    ///    logical clock, and rev_device breaks exact ties the same way everywhere.
    ///
    /// Why it cannot simply be gated where it was: `migrateSyncColumnsV3` runs BEFORE
    /// `rebuildBudgetsTableV2` (gated on `< 2`) and `createProjectionSyncStateV3` (gated on `< 3`),
    /// so bumping `user_version` there would skip both on every existing install. Running here also
    /// means `rev`/`rev_device` exist — `migrateRevColumns` adds them after V3.
    private func dedupeLegacyCKRecordIdsV4() {
        guard isInitialized, schemaUserVersion() < 4 else { return }

        let tables = ["Transactions", "Budgets", "CreditCards", "CreditCardStatements", "BudgetAllocations"]
        // Budgets is keyed by uuid since v2 and has no `id` column; rowid still works for ordering.
        let idColumn = ["Budgets": "rowid"]

        // Count first: on any database whose indexes already exist this is zero, and a no-op
        // migration must not take a snapshot or open a write transaction.
        var duplicateTotal = 0
        for table in tables {
            duplicateTotal += fetchSingleInt(
                """
                SELECT COALESCE(SUM(n - 1), 0) FROM (
                    SELECT COUNT(*) AS n FROM \(table)
                     WHERE ck_record_id IS NOT NULL
                     GROUP BY ck_record_id HAVING COUNT(*) > 1
                );
                """
            ) ?? 0
        }

        if duplicateTotal > 0 {
            logWarning("[MigrateV4] \(duplicateTotal) duplicate ck_record_id row(s) to consolidate")
            snapshotDatabase(tag: "pre-ckrecordid-dedupe-v4")

            for table in tables {
                let col = idColumn[table] ?? "id"
                // Keep the highest (rev, rev_device) per ck_record_id; the id only breaks a total tie,
                // and by then the rows are indistinguishable by any synced value.
                let dedupe = """
                    DELETE FROM \(table)
                     WHERE ck_record_id IS NOT NULL
                       AND \(col) NOT IN (
                         SELECT keep FROM (
                           SELECT \(col) AS keep, ROW_NUMBER() OVER (
                                    PARTITION BY ck_record_id
                                    ORDER BY COALESCE(rev, 0) DESC,
                                             COALESCE(rev_device, '') DESC,
                                             \(col) ASC
                                  ) AS rn
                             FROM \(table) WHERE ck_record_id IS NOT NULL
                         ) WHERE rn = 1
                       );
                    """
                if sqlite3_exec(db, dedupe, nil, nil, nil) == SQLITE_OK {
                    let removed = sqlite3_changes(db)
                    if removed > 0 {
                        logWarning("[MigrateV4] \(table): removed \(removed) duplicate row(s)")
                    }
                } else {
                    logError("[MigrateV4] \(table) dedupe failed: \(String(cString: sqlite3_errmsg(db)))")
                }
            }
        }

        // Created here rather than in V3 so they can never be attempted before the duplicates that
        // would reject them have been removed.
        for table in tables {
            sqlite3_exec(db, """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_\(table.lowercased())_ck_record_id
                    ON \(table)(ck_record_id) WHERE ck_record_id IS NOT NULL;
                """, nil, nil, nil)
        }

        setSchemaUserVersion(4)
        logWarning("[MigrateV4] ck_record_id dedupe complete (schema v4)")
    }

    /// Replaces a generated row's random insert-trigger uuid with a derived one, so every device
    /// computes the same identity for the same logical row.
    ///
    /// **Refuses any row that already has a `ck_record_id`.** That row has been pushed, its CloudKit
    /// name is `<type>-<uuid>`, and CKRecord names are immutable — changing the uuid would mean
    /// delete plus create, which a device on an older build receives as a deletion and applies. The
    /// guard is the whole safety story here, so it lives in the database layer where no call site can
    /// forget it.
    ///
    /// Returns true when the identity was assigned.
    @discardableResult
    func assignDeterministicUuid(table: String, localId: Int, uuid: String) -> Bool {
        guard isInitialized, Self.syncableTablesV1.contains(table) else { return false }
        let idColumn = table == "Budgets" ? "rowid" : "id"
        let sql = "UPDATE " + table + " SET uuid = ? WHERE " + idColumn
            + " = ? AND ck_record_id IS NULL;"
        do {
            // Sync plan step 3b: deletes leave tombstones, so a deleted (parent, slot) still holds its
            // derived uuid. When the app makes that same row again (an empty statement made again,
            // installments rebuilt by an edit), the new row takes the identity over: a local-only
            // tombstone is removed first. The new row's clocks are newer, so on every device the
            // same uuid comes back to life. `applying = 1`: removing it is not a user delete.
            //
            // Only a tombstone of the SAME slot is taken over. A uuid derived before the month key was
            // zone-stable can sit on another month's tombstone; removing it would bring a deleted
            // month back, so the new row keeps its random uuid instead (review of step 3b).
            let holders = queryRows(
                "SELECT " + idColumn + " AS hid FROM " + table + " WHERE uuid = ? AND is_deleted = 1 AND ck_record_id IS NULL AND "
                    + idColumn + " <> ?;", [uuid, localId]).compactMap { $0["hid"] as? Int }
            if !holders.isEmpty {
                let slot = derivedSlot(table: table, localId: localId)
                guard slot != nil, holders.allSatisfy({ derivedSlot(table: table, localId: $0) == slot }) else {
                    logWarning("[Identity] Derived uuid held by another slot's tombstone in " + table + "; keeping the random uuid")
                    return false
                }
                try inTransaction {
                    runStatement("UPDATE SyncClock SET applying = 1 WHERE id = 1;", [])
                    defer { runStatement("UPDATE SyncClock SET applying = 0 WHERE id = 1;", []) }
                    runStatement(
                        "DELETE FROM " + table + " WHERE uuid = ? AND is_deleted = 1 AND ck_record_id IS NULL AND "
                            + idColumn + " <> ?;", [uuid, localId])
                }
            }
            try executeGroupWriteChecked(sql, orderedBindings: [uuid, localId])
        } catch {
            logError("[Identity] Could not assign derived uuid to " + table + ": \(error)")
            return false
        }
        return sqlite3_changes(db) > 0
    }

    /// The slot a generated row fills: (parent, installment number or month) for transactions and
    /// allocations, (card, closing month) for statements. Months read with the zone-stable key.
    /// Nil for a table without generated rows, or a row that is gone.
    func derivedSlot(table: String, localId: Int) -> String? {
        let sql: String
        switch table {
        case "Transactions":
            sql = "SELECT parent_transaction_id AS p, installment_number AS n, COALESCE(series_period, budget_month_date) AS m FROM Transactions WHERE id = ?;"
        case "BudgetAllocations":
            sql = "SELECT parent_allocation_id AS p, NULL AS n, month_date AS m FROM BudgetAllocations WHERE id = ?;"
        case "CreditCardStatements":
            sql = "SELECT credit_card_id AS p, NULL AS n, closing_date AS m FROM CreditCardStatements WHERE id = ?;"
        default:
            return nil
        }
        guard let row = queryRows(sql, [localId]).first else { return nil }
        let parent = row["p"] as? Int ?? -1
        if let number = row["n"] as? Int { return "\(parent)|n\(number)" }
        guard let month = row["m"] as? Int else { return "\(parent)|-" }
        // A statement stores its closing DATE; its derived name uses that date's month anchor.
        let anchor = table == "CreditCardStatements" ? Date(timeIntervalSince1970: TimeInterval(month)).monthAnchor : month
        return "\(parent)|m\(DeterministicIdentity.monthKey(anchor))"
    }

    /// Links a local row to the inbound CloudKit record that represents the SAME logical row,
    /// recognised by their shared uuid.
    ///
    /// This is what makes derived identity work at runtime. Two devices that materialise the same
    /// month compute the same uuid, but a locally generated row has no `ck_record_id` until it is
    /// pushed — so matching on record name alone cannot connect them, and the receiver inserts a
    /// duplicate. Matching on uuid connects them; adopting the name means the local row becomes the
    /// SAME CloudKit record rather than a second one.
    ///
    /// Two guards, both load-bearing:
    ///   - only a row with NO record name is adopted; one that already has a different name is a
    ///     different record and re-pointing it would strand its cloud copy;
    ///   - only when no other row already holds that name, or the write violates the unique index.
    ///
    /// Returns true when the local row adopted the name.
    @discardableResult
    func adoptCKRecordName(table: String, uuid: String, ckRecordName: String) -> Bool {
        guard isInitialized, Self.syncableTablesV1.contains(table), !uuid.isEmpty else { return false }
        // `is_deleted` is the third guard, and the one whose absence resurrected deleted rows.
        //
        // `SyncEngine.hardDeleteLocal` deliberately leaves a recurring/installment instance as a
        // TOMBSTONE — `is_deleted = 1, ck_record_id = NULL` — whose entire job is to say "the user
        // deleted this occurrence; do not recreate it". `ck_record_id IS NULL` is exactly the shape
        // this adoption looks for, so without this clause a tombstone claimed the inbound record's
        // name and the deleted occurrence came back as a ghost.
        let sql = "UPDATE " + table + " SET ck_record_id = ? WHERE uuid = ? AND ck_record_id IS NULL"
            + " AND (is_deleted IS NULL OR is_deleted = 0)"
            + " AND NOT EXISTS (SELECT 1 FROM " + table + " WHERE ck_record_id = ?);"
        do {
            try executeGroupWriteChecked(sql, orderedBindings: [ckRecordName, uuid, ckRecordName])
        } catch {
            logError("[Identity] Could not adopt " + ckRecordName + " in " + table + ": \(error)")
            return false
        }
        let adopted = sqlite3_changes(db) > 0
        if adopted {
            logWarning("[Identity] " + table + " row with uuid " + uuid + " adopted " + ckRecordName)
        }
        return adopted
    }

    /// The ledger scope of the local row carrying this CloudKit record name.
    ///
    /// `exists` distinguishes "no such row" from "a row whose scope is NULL" — the two need opposite
    /// handling when deciding whether an inbound deletion applies, and a plain `String?` cannot say
    /// which one it is.
    func rowScope(table: String, ckRecordName: String) -> (exists: Bool, sharedGroupId: String?) {
        guard isInitialized, Self.syncableTablesV1.contains(table) else { return (false, nil) }
        let present = fetchSingleInt(
            "SELECT COUNT(*) FROM " + table + " WHERE ck_record_id = ?;",
            textBinding: ckRecordName) ?? 0
        guard present > 0 else { return (false, nil) }
        let scope = fetchSingleString(
            "SELECT shared_group_id FROM " + table + " WHERE ck_record_id = ?;",
            textBinding: ckRecordName)
        return (true, (scope?.isEmpty ?? true) ? nil : scope)
    }

    /// A row's stable identity and its uuid-valued foreign keys, for building a push record.
    func uuidIdentity(table: String, localId: Int)
        -> (uuid: String, creditCardUuid: String?, statementUuid: String?, parentUuid: String?)?
    {
        guard isInitialized else { return nil }
        let (fkA, fkB): (String, String) = {
            switch table {
            case "Transactions": return ("credit_card_uuid", "statement_uuid")
            case "CreditCardStatements": return ("credit_card_uuid", "NULL")
            default: return ("NULL", "NULL")
            }
        }()
        let parentCol: String = {
            switch table {
            case "Transactions": return "parent_transaction_uuid"
            case "BudgetAllocations": return "parent_allocation_uuid"
            default: return "NULL"
            }
        }()
        let key = table == "Budgets" ? "month_date" : "id"
        var stmt: OpaquePointer?
        let sql = "SELECT uuid, \(fkA), \(fkB), \(parentCol) FROM \(table) WHERE \(key) = ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(localId))
        guard sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) != SQLITE_NULL
        else { return nil }
        func text(_ i: Int32) -> String? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(stmt, i))
        }
        return (String(cString: sqlite3_column_text(stmt, 0)), text(1), text(2), text(3))
    }

    /// Persists the identity and uuid foreign keys carried by an inbound record.
    ///
    /// Written unconditionally, even when the referent has not arrived yet — that is the whole
    /// point. `resolveUuidForeignKeys()` turns them into local integers later, so an out-of-order
    /// arrival is a deferral rather than a permanently lost relationship.
    func applyInboundUuids(
        table: String,
        ckRecordName: String,
        uuid: String?,
        creditCardUuid: String? = nil,
        statementUuid: String? = nil,
        parentUuid: String? = nil
    ) {
        guard isInitialized, let uuid = uuid else { return }
        // The inbound uuid is ASSIGNED, not coalesced: it is the record's authoritative identity,
        // and `insertFromCloud` will already have had a local one generated by the backstop trigger
        // a moment earlier. Coalescing would keep that throwaway local value and the two devices
        // would disagree about what the row is.
        //
        // The uuid FKs below ARE coalesced — an older client omits them, and a missing field must
        // never null a pointer we already resolved.
        var sets = ["uuid = ?"]
        var binds: [String?] = [uuid]
        if table == "Transactions" || table == "CreditCardStatements" {
            sets.append("credit_card_uuid = COALESCE(?, credit_card_uuid)")
            binds.append(creditCardUuid)
        }
        if table == "Transactions" {
            sets.append("statement_uuid = COALESCE(?, statement_uuid)")
            binds.append(statementUuid)
            sets.append("parent_transaction_uuid = COALESCE(?, parent_transaction_uuid)")
            binds.append(parentUuid)
        }
        if table == "BudgetAllocations" {
            sets.append("parent_allocation_uuid = COALESCE(?, parent_allocation_uuid)")
            binds.append(parentUuid)
        }
        var stmt: OpaquePointer?
        let sql = "UPDATE \(table) SET \(sets.joined(separator: ", ")) WHERE ck_record_id = ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        var i: Int32 = 1
        for b in binds {
            if let b = b { sqlite3_bind_text(stmt, i, b, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, i) }
            i += 1
        }
        sqlite3_bind_text(stmt, i, ckRecordName, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    /// Small helper: reads a single integer column into an array.
    private func fetchIntList(_ query: String) -> [Int] {
        guard isInitialized else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [Int] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(Int(sqlite3_column_int64(stmt, 0))) }
        return out
    }

    private func migrateCreatedByUidColumns() throws {
        let tables = ["Transactions", "Budgets", "BudgetAllocations", "CreditCards", "CreditCardStatements"]
        for table in tables {
            try addColumnIfNotExists(table: table, column: "created_by_uid", definition: "TEXT")
        }
        // One-time backfill attributing pre-existing rows to the current user.
        //
        // GATED, and it must stay gated. This runs inside `initializeDatabase()`, i.e. on every
        // process start. Ungated, it re-stamped `created_by_uid = <this device's user>` on every
        // row where the column was NULL — including group records pulled from OTHER members whose
        // sender didn't populate the field. That silently rewrote authorship on every launch, which
        // defeats `mayPushDeleteForGroupRecord` (a member's device would believe it authored, and
        // may therefore delete, the owner's records) and would corrupt any repair keyed on
        // authorship.
        //
        // Only rows that predate the column should be attributed this way, and only once.
        let backfillKey = "hasBackfilledCreatedByUid_v1"
        guard !UserDefaults.standard.bool(forKey: backfillKey) else { return }
        guard let uid = UIDUserDefaultsManager.shared.currentUserUID else {
            // No user yet (this runs before auth restores on a cold start). Leave the flag unset so
            // the backfill is retried on a later launch rather than silently consumed.
            return
        }
        for table in tables {
            executeSyncUpdate(
                "UPDATE \(table) SET created_by_uid = ? WHERE created_by_uid IS NULL;",
                textBindings: [uid]
            )
        }
        UserDefaults.standard.set(true, forKey: backfillKey)
    }

    private func migrateSyncColumnsV3() throws {
        // Phase 0A: Add is_deleted column to tables that don't have it yet
        try addColumnIfNotExists(table: "Transactions", column: "is_deleted", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfNotExists(table: "Budgets", column: "is_deleted", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfNotExists(table: "BudgetAllocations", column: "is_deleted", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfNotExists(table: "CreditCardStatements", column: "is_deleted", definition: "INTEGER NOT NULL DEFAULT 0")

        // Phase 4B: Add ck_parent_record_name for cross-device parent ID resolution
        try addColumnIfNotExists(table: "Transactions", column: "ck_parent_record_name", definition: "TEXT")

        // The ck_record_id deduplication and its UNIQUE indexes used to live here, running a hard
        // DELETE on EVERY database open. They moved to `dedupeLegacyCKRecordIdsV4()`, which runs once
        // and picks a survivor both devices agree on. See that method for why it cannot be gated from
        // inside this one.
    }

    private func createBudgetAllocationsTable() throws {
        let query = """
            CREATE TABLE IF NOT EXISTS BudgetAllocations (
                id                    INTEGER PRIMARY KEY AUTOINCREMENT,
                month_date            INTEGER NOT NULL,
                category_key          TEXT NOT NULL,
                allocated_amount      INTEGER NOT NULL,
                is_recurring          INTEGER NOT NULL DEFAULT 0,
                parent_allocation_id  INTEGER,
                user_id               TEXT,
                shared_group_id       TEXT,
                ck_record_id          TEXT,
                ck_modified_at        INTEGER,
                sync_status           TEXT DEFAULT 'pending'
            );
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.stepFailed(message: msg)
        }
    }

    func backfillUserIds(uid: String) {
        guard isInitialized else {
            logWarning("[Backfill] DBHelper not initialized, skipping backfill")
            return
        }
        // Count rows that need backfill before updating
        var txCount: Int = 0
        var budgetCount: Int = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM Transactions WHERE user_id IS NULL;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW { txCount = Int(sqlite3_column_int64(stmt, 0)) }
            sqlite3_finalize(stmt)
        }
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM Budgets WHERE user_id IS NULL;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW { budgetCount = Int(sqlite3_column_int64(stmt, 0)) }
            sqlite3_finalize(stmt)
        }
        if txCount > 0 || budgetCount > 0 {
            logInfo("[Backfill] Setting user_id=\(uid) for \(txCount) transactions and \(budgetCount) budgets")
        }
        executeSyncUpdate("UPDATE Transactions SET user_id = ? WHERE user_id IS NULL;", textBindings: [uid])
        executeSyncUpdate("UPDATE Budgets SET user_id = ? WHERE user_id IS NULL;", textBindings: [uid])

        // REMOVED: a hard `DELETE FROM Transactions WHERE id NOT IN (SELECT MIN(id) ... GROUP BY
        // ck_record_id)`.
        //
        // It ran on every launch, every login and every dashboard load, with no gate and no user
        // scoping, and hard-deleted synced rows with no CloudKit tombstone — so the rows came back
        // on the next pull and were deleted again, forever. "Keep the lowest rowid" is also the
        // wrong survivor: local rowids are device-specific, so two devices keep opposite copies.
        //
        // Deduplication belongs in one place, keyed on a stable identity and keeping the newest
        // version rather than the lowest rowid. Until that exists, doing nothing is strictly safer
        // than deleting the user's financial records on every app launch.
    }

    // MARK: - User-Filtered Queries

    func getTransactions(forUser uid: String) throws -> [Transaction] {
        try getTransactions(in: LedgerScope(groupId: nil, localUid: uid))
    }

    /// The live transactions of one space (`LedgerScope.sqlFilter`): personal = this login's
    /// untagged rows; group = the group's rows, every member's.
    func getTransactions(in scope: LedgerScope) throws -> [Transaction] {
        guard isInitialized else { return [] }
        let filter = scope.sqlFilter()

        // Personal scope means shared_group_id IS NULL. Filtering on `user_id` alone returned rows
        // tagged to a group as well, so the personal view showed group records — and, symmetrically,
        // a group's spending was double-counted against personal allocations. Restoring the rows
        // Mirror Mode tagged (MirrorTagRestore) is what makes tightening this safe: without it, a
        // mirrored user's personal view would go empty.

        let query = """
          SELECT id, title, category, type, amount, date, budget_month_date,
                 is_recurring, has_installments, parent_transaction_id,
                 installment_number, total_installments, original_amount,
                 credit_card_id, statement_id, is_credit_card_statement, created_by_uid,
                 business_day_rule, unadjusted_date, series_period
          FROM Transactions
          WHERE \(filter.sql)
            AND (is_deleted IS NULL OR is_deleted = 0);
          """

        return try executeTransactionQueryPublicText(query, textBindings: filter.bindings)
    }

    func getBudgets(forUser uid: String) throws -> [BudgetModel] {
        try getBudgets(in: LedgerScope(groupId: nil, localUid: uid))
    }

    /// The live main-currency budgets of one space. In a group every member's rows count: the
    /// group has one budget per month (`DeterministicIdentity.budget` with no user in a group).
    func getBudgets(in scope: LedgerScope) throws -> [BudgetModel] {
        guard isInitialized else { return [] }
        let filter = scope.sqlFilter()

        let query = """
            SELECT month_date, amount, shared_group_id FROM Budgets
            WHERE \(filter.sql)
              AND (is_deleted IS NULL OR is_deleted = 0)
            ORDER BY month_date, updated_at DESC;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }
        for (i, text) in filter.bindings.enumerated() {
            sqlite3_bind_text(statement, Int32(i + 1), text, -1, SQLITE_TRANSIENT)
        }

        var results: [BudgetModel] = []
        var seen = Set<Int>()
        while sqlite3_step(statement) == SQLITE_ROW {
            let monthDate = Int(sqlite3_column_int64(statement, 0))
            let amount = Int(sqlite3_column_int64(statement, 1))
            // A group month set by two members before they synced: the newest one shows.
            guard seen.insert(monthDate).inserted else { continue }
            results.append(BudgetModel(monthDate: monthDate, amount: amount, sharedGroupId: scope.groupId))
        }
        return results
    }

    func deleteAllTransactions(forUser uid: String) {
        guard isInitialized else { return }
        executeSyncUpdate("DELETE FROM Transactions WHERE user_id = ?;", textBindings: [uid])
    }

    func deleteAllBudgets(forUser uid: String) {
        guard isInitialized else { return }
        executeSyncUpdate("DELETE FROM Budgets WHERE user_id = ?;", textBindings: [uid])
    }

    // MARK: - CloudKit Sync Helpers

    func executeTransactionQueryPublic(_ query: String, bindValues: [Int] = []) throws -> [Transaction] {
        return try executeTransactionQuery(query, bindValues: bindValues)
    }

    func executeTransactionQueryPublicText(_ query: String, textBindings: [String] = []) throws -> [Transaction] {
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }

        defer { sqlite3_finalize(statement) }

        for (index, value) in textBindings.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), value, -1, SQLITE_TRANSIENT)
        }

        let columnCount = sqlite3_column_count(statement)
        let columns = columnIndices(statement)
        var results: [Transaction] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let title = String(cString: sqlite3_column_text(statement, 1))
            let catKey = String(cString: sqlite3_column_text(statement, 2))
            let typeKey = String(cString: sqlite3_column_text(statement, 3))
            let amount = Int(sqlite3_column_int64(statement, 4))
            let ts = Int(sqlite3_column_int64(statement, 5))
            let monthAnchor = Int(sqlite3_column_int64(statement, 6))

            let businessDay = readBusinessDayColumns(
                statement, columns, dateTimestamp: ts, budgetMonthDate: monthAnchor)

            let isRecurring: Bool? =
            sqlite3_column_type(statement, 7) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 7) == 1)
            let hasInstallments: Bool? =
            sqlite3_column_type(statement, 8) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 8) == 1)
            let parentTransactionId: Int? =
            sqlite3_column_type(statement, 9) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 9))
            let installmentNumber: Int? =
            sqlite3_column_type(statement, 10) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 10))
            let totalInstallments: Int? =
            sqlite3_column_type(statement, 11) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 11))
            let originalAmount: Int? =
            sqlite3_column_type(statement, 12) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 12))
            let creditCardId: Int? =
            sqlite3_column_type(statement, 13) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 13))
            let statementId: Int? =
            sqlite3_column_type(statement, 14) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 14))
            let isCreditCardStatement: Bool? =
            sqlite3_column_type(statement, 15) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 15) == 1)

            let createdByUid: String? = columnCount > 16 && sqlite3_column_type(statement, 16) != SQLITE_NULL
            ? String(cString: sqlite3_column_text(statement, 16)) : nil

            // Optional column: `updated_at`. Only callers that need the real last-edit time select it
            // (notably fetchPendingSync, which feeds the CloudKit push); everything else leaves it nil.
            //
            // Looked up BY NAME. It used to be "whatever sits at index 17", which silently meant
            // something else the moment another optional column was appended to a query — a TEXT rule
            // read through `column_int64` would have produced a 1970 timestamp and pushed that to
            // CloudKit as the row's last-edit time.
            let updatedAt: Date? = {
                guard let index = columns["updated_at"],
                    sqlite3_column_type(statement, index) != SQLITE_NULL
                else { return nil }
                return Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, index)))
            }()

            let dbData = DBTransactionData(
                id: id, title: title, amount: amount, dateTimestamp: ts, budgetMonthDate: monthAnchor,
                isRecurring: isRecurring, hasInstallments: hasInstallments,
                parentTransactionId: parentTransactionId,
                installmentNumber: installmentNumber, totalInstallments: totalInstallments,
                originalAmount: originalAmount,
                creditCardId: creditCardId, statementId: statementId,
                isCreditCardStatement: isCreditCardStatement,
                updatedAt: updatedAt,
                createdByUid: createdByUid,
                businessDayRule: businessDay.rule,
                unadjustedDateTimestamp: businessDay.unadjusted,
                seriesPeriod: businessDay.seriesPeriod,
                category: catKey, type: typeKey
            )

            do {
                let uiData = try UITransactionData(from: dbData)
                results.append(Transaction(data: uiData))
            } catch {
                logWarning("Failed to convert transaction data: \(error)")
            }
        }

        return attachForeign(results)
    }

    func executeTransactionQueryMixed(
        _ query: String,
        textBindings: [String] = [],
        intBindings: [Int] = []
    ) throws -> [Transaction] {
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }

        defer { sqlite3_finalize(statement) }

        var bindIndex: Int32 = 1
        for value in textBindings {
            sqlite3_bind_text(statement, bindIndex, value, -1, SQLITE_TRANSIENT)
            bindIndex += 1
        }
        for value in intBindings {
            sqlite3_bind_int64(statement, bindIndex, Int64(value))
            bindIndex += 1
        }

        let columnCount = sqlite3_column_count(statement)
        let columns = columnIndices(statement)
        var results: [Transaction] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let title = String(cString: sqlite3_column_text(statement, 1))
            let catKey = String(cString: sqlite3_column_text(statement, 2))
            let typeKey = String(cString: sqlite3_column_text(statement, 3))
            let amount = Int(sqlite3_column_int64(statement, 4))
            let ts = Int(sqlite3_column_int64(statement, 5))
            let monthAnchor = Int(sqlite3_column_int64(statement, 6))

            let businessDay = readBusinessDayColumns(
                statement, columns, dateTimestamp: ts, budgetMonthDate: monthAnchor)

            let isRecurring: Bool? =
            sqlite3_column_type(statement, 7) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 7) == 1)
            let hasInstallments: Bool? =
            sqlite3_column_type(statement, 8) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 8) == 1)
            let parentTransactionId: Int? =
            sqlite3_column_type(statement, 9) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 9))
            let installmentNumber: Int? =
            sqlite3_column_type(statement, 10) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 10))
            let totalInstallments: Int? =
            sqlite3_column_type(statement, 11) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 11))
            let originalAmount: Int? =
            sqlite3_column_type(statement, 12) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 12))
            let creditCardId: Int? =
            sqlite3_column_type(statement, 13) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 13))
            let statementId: Int? =
            sqlite3_column_type(statement, 14) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 14))
            let isCreditCardStatement: Bool? =
            sqlite3_column_type(statement, 15) == SQLITE_NULL
            ? nil : (sqlite3_column_int(statement, 15) == 1)

            let createdByUid: String? = columnCount > 16 && sqlite3_column_type(statement, 16) != SQLITE_NULL
            ? String(cString: sqlite3_column_text(statement, 16)) : nil

            // Optional column: `updated_at`. Only callers that need the real last-edit time select it
            // (notably fetchPendingSync, which feeds the CloudKit push); everything else leaves it nil.
            //
            // Looked up BY NAME. It used to be "whatever sits at index 17", which silently meant
            // something else the moment another optional column was appended to a query — a TEXT rule
            // read through `column_int64` would have produced a 1970 timestamp and pushed that to
            // CloudKit as the row's last-edit time.
            let updatedAt: Date? = {
                guard let index = columns["updated_at"],
                    sqlite3_column_type(statement, index) != SQLITE_NULL
                else { return nil }
                return Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, index)))
            }()

            let dbData = DBTransactionData(
                id: id, title: title, amount: amount, dateTimestamp: ts, budgetMonthDate: monthAnchor,
                isRecurring: isRecurring, hasInstallments: hasInstallments,
                parentTransactionId: parentTransactionId,
                installmentNumber: installmentNumber, totalInstallments: totalInstallments,
                originalAmount: originalAmount,
                creditCardId: creditCardId, statementId: statementId,
                isCreditCardStatement: isCreditCardStatement,
                updatedAt: updatedAt,
                createdByUid: createdByUid,
                businessDayRule: businessDay.rule,
                unadjustedDateTimestamp: businessDay.unadjusted,
                seriesPeriod: businessDay.seriesPeriod,
                category: catKey, type: typeKey
            )

            do {
                let uiData = try UITransactionData(from: dbData)
                results.append(Transaction(data: uiData))
            } catch {
                logWarning("Failed to convert transaction data: \(error)")
            }
        }

        return attachForeign(results)
    }

    func executeSyncUpdate(_ query: String, textBindings: [String] = [], intBindings: [Int] = []) {
        guard isInitialized else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }

        var bindIndex: Int32 = 1
        for value in textBindings {
            sqlite3_bind_text(statement, bindIndex, value, -1, SQLITE_TRANSIENT)
            bindIndex += 1
        }
        for value in intBindings {
            sqlite3_bind_int64(statement, bindIndex, Int64(value))
            bindIndex += 1
        }

        sqlite3_step(statement)
    }

    /// Same as `executeSyncUpdate` but returns the number of rows affected.
    @discardableResult
    func executeSyncUpdateCount(_ query: String, textBindings: [String] = [], intBindings: [Int] = []) -> Int {
        guard isInitialized else { return 0 }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }

        var bindIndex: Int32 = 1
        for value in textBindings {
            sqlite3_bind_text(statement, bindIndex, value, -1, SQLITE_TRANSIENT)
            bindIndex += 1
        }
        for value in intBindings {
            sqlite3_bind_int64(statement, bindIndex, Int64(value))
            bindIndex += 1
        }

        sqlite3_step(statement)
        let changes = Int(sqlite3_changes(db))
        return changes
    }

    func executeCloudInsert(
        _ query: String,
        transaction: Transaction,
        category: String,
        type: String,
        ckRecordName: String,
        parentCKRecordName: String? = nil,
        sharedGroupId: String? = nil,
        updatedAt: Date? = nil,
        createdByUid: String? = nil
    ) {
        guard isInitialized else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, transaction.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, category, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, type, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 4, Int64(transaction.amount))
        sqlite3_bind_int64(statement, 5, Int64(transaction.dateTimestamp))
        sqlite3_bind_int64(statement, 6, Int64(transaction.budgetMonthDate))

        if let v = transaction.isRecurring { sqlite3_bind_int(statement, 7, v ? 1 : 0) }
        else { sqlite3_bind_null(statement, 7) }
        if let v = transaction.hasInstallments { sqlite3_bind_int(statement, 8, v ? 1 : 0) }
        else { sqlite3_bind_null(statement, 8) }
        if let v = transaction.parentTransactionId { sqlite3_bind_int64(statement, 9, Int64(v)) }
        else { sqlite3_bind_null(statement, 9) }
        if let v = transaction.installmentNumber { sqlite3_bind_int64(statement, 10, Int64(v)) }
        else { sqlite3_bind_null(statement, 10) }
        if let v = transaction.totalInstallments { sqlite3_bind_int64(statement, 11, Int64(v)) }
        else { sqlite3_bind_null(statement, 11) }
        if let v = transaction.originalAmount { sqlite3_bind_int64(statement, 12, Int64(v)) }
        else { sqlite3_bind_null(statement, 12) }
        if let v = transaction.creditCardId { sqlite3_bind_int64(statement, 13, Int64(v)) }
        else { sqlite3_bind_null(statement, 13) }
        if let v = transaction.statementId { sqlite3_bind_int64(statement, 14, Int64(v)) }
        else { sqlite3_bind_null(statement, 14) }
        if let v = transaction.isCreditCardStatement { sqlite3_bind_int(statement, 15, v ? 1 : 0) }
        else { sqlite3_bind_null(statement, 15) }

        sqlite3_bind_text(statement, 16, ckRecordName, -1, SQLITE_TRANSIENT)

        // Bind user_id
        if let uid = UIDUserDefaultsManager.shared.currentUserUID {
            sqlite3_bind_text(statement, 17, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 17)
        }

        // Bind ck_modified_at
        sqlite3_bind_int64(statement, 18, Int64(Date().timeIntervalSince1970))

        // Bind ck_parent_record_name
        if let parentName = parentCKRecordName {
            sqlite3_bind_text(statement, 19, parentName, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 19)
        }

        // Bind shared_group_id
        if let groupId = sharedGroupId {
            sqlite3_bind_text(statement, 20, groupId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 20)
        }

        // Bind updated_at
        sqlite3_bind_int64(statement, 21, Int64((updatedAt ?? Date()).timeIntervalSince1970))

        // Bind created_by_uid
        if let uid = createdByUid {
            sqlite3_bind_text(statement, 22, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 22)
        }

        sqlite3_step(statement)
    }

    func executeCloudUpdate(
        _ query: String,
        transaction: Transaction,
        category: String,
        type: String,
        ckRecordName: String,
        sharedGroupId: String? = nil,
        updatedAt: Date? = nil,
        createdByUid: String? = nil
    ) {
        guard isInitialized else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, transaction.title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, category, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, type, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 4, Int64(transaction.amount))
        sqlite3_bind_int64(statement, 5, Int64(transaction.dateTimestamp))
        sqlite3_bind_int64(statement, 6, Int64(transaction.budgetMonthDate))

        if let v = transaction.isRecurring { sqlite3_bind_int(statement, 7, v ? 1 : 0) }
        else { sqlite3_bind_null(statement, 7) }
        if let v = transaction.hasInstallments { sqlite3_bind_int(statement, 8, v ? 1 : 0) }
        else { sqlite3_bind_null(statement, 8) }
        if let v = transaction.parentTransactionId { sqlite3_bind_int64(statement, 9, Int64(v)) }
        else { sqlite3_bind_null(statement, 9) }
        if let v = transaction.installmentNumber { sqlite3_bind_int64(statement, 10, Int64(v)) }
        else { sqlite3_bind_null(statement, 10) }
        if let v = transaction.totalInstallments { sqlite3_bind_int64(statement, 11, Int64(v)) }
        else { sqlite3_bind_null(statement, 11) }
        if let v = transaction.originalAmount { sqlite3_bind_int64(statement, 12, Int64(v)) }
        else { sqlite3_bind_null(statement, 12) }
        if let v = transaction.creditCardId { sqlite3_bind_int64(statement, 13, Int64(v)) }
        else { sqlite3_bind_null(statement, 13) }
        if let v = transaction.statementId { sqlite3_bind_int64(statement, 14, Int64(v)) }
        else { sqlite3_bind_null(statement, 14) }
        if let v = transaction.isCreditCardStatement { sqlite3_bind_int(statement, 15, v ? 1 : 0) }
        else { sqlite3_bind_null(statement, 15) }

        // ck_modified_at (position 16 in the UPDATE query)
        sqlite3_bind_int64(statement, 16, Int64(Date().timeIntervalSince1970))
        // shared_group_id (position 17)
        if let groupId = sharedGroupId {
            sqlite3_bind_text(statement, 17, groupId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 17)
        }
        // updated_at (position 18)
        sqlite3_bind_int64(statement, 18, Int64((updatedAt ?? Date()).timeIntervalSince1970))
        // created_by_uid (position 19)
        if let uid = createdByUid {
            sqlite3_bind_text(statement, 19, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 19)
        }
        // ck_record_id (position 20 in the WHERE clause)
        sqlite3_bind_text(statement, 20, ckRecordName, -1, SQLITE_TRANSIENT)

        sqlite3_step(statement)
    }

    func fetchSingleInt(_ query: String, intBindings: [Int]) -> Int? {
        guard isInitialized else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        for (i, value) in intBindings.enumerated() {
            sqlite3_bind_int64(statement, Int32(i + 1), Int64(value))
        }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func fetchSingleInt(_ query: String, textBinding: String? = nil, intBinding: Int? = nil) -> Int? {
        guard isInitialized else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        if let text = textBinding {
            sqlite3_bind_text(statement, 1, text, -1, SQLITE_TRANSIENT)
        } else if let intVal = intBinding {
            sqlite3_bind_int64(statement, 1, Int64(intVal))
        }

        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        if sqlite3_column_type(statement, 0) == SQLITE_NULL { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Ordered bindings, for a query whose placeholders interleave text and integers — the
    /// `textBinding:`/`intBinding:` pair above cannot express that.
    func fetchSingleString(_ query: String, orderedBindings: [Any?]) -> String? {
        guard isInitialized else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        for (index, binding) in orderedBindings.enumerated() {
            let col = Int32(index + 1)
            switch binding {
            case let text as String:
                sqlite3_bind_text(statement, col, text, -1, SQLITE_TRANSIENT)
            case let intVal as Int:
                sqlite3_bind_int64(statement, col, Int64(intVal))
            default:
                sqlite3_bind_null(statement, col)
            }
        }

        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) != SQLITE_NULL,
              let cString = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: cString)
    }

    func fetchSingleInt(_ query: String, orderedBindings: [Any?]) -> Int? {
        guard isInitialized else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        for (index, binding) in orderedBindings.enumerated() {
            let col = Int32(index + 1)
            switch binding {
            case let text as String:
                sqlite3_bind_text(statement, col, text, -1, SQLITE_TRANSIENT)
            case let intVal as Int:
                sqlite3_bind_int64(statement, col, Int64(intVal))
            case nil:
                sqlite3_bind_null(statement, col)
            default:
                sqlite3_bind_null(statement, col)
            }
        }

        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        if sqlite3_column_type(statement, 0) == SQLITE_NULL { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func fetchIdAndCKRecordName(_ query: String) -> [(ckRecordName: String, localId: Int)]? {
        guard isInitialized else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        var results: [(ckRecordName: String, localId: Int)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let localId = Int(sqlite3_column_int64(statement, 0))
            guard let cString = sqlite3_column_text(statement, 1) else { continue }
            let ckName = String(cString: cString)
            results.append((ckRecordName: ckName, localId: localId))
        }
        return results
    }

    func fetchCKRecordNames(_ query: String, textBinding: String? = nil) -> [(ckRecordName: String, localId: Int)] {
        guard isInitialized else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        if let text = textBinding {
            sqlite3_bind_text(statement, 1, text, -1, SQLITE_TRANSIENT)
        }

        var results: [(ckRecordName: String, localId: Int)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let localId = Int(sqlite3_column_int64(statement, 0))
            guard let cString = sqlite3_column_text(statement, 1) else { continue }
            let ckName = String(cString: cString)
            results.append((ckRecordName: ckName, localId: localId))
        }
        return results
    }

    /// Returns rows as (Int, Int) pairs from a query that selects two integer columns.
    /// Used by lazy generation to collect (parentId, budgetMonthDate) for soft-deleted instances.
    /// Read-only dump of every live recurring occurrence, for diagnosing why a repair matched nothing.
    ///
    /// Prints the four columns that decide an occurrence's fate - the date it shows, the month it
    /// counts in, the slot it occupies, and whether a rule is attached - because a mismatch between
    /// any of them is invisible from the UI.
    func logRecurringOccurrenceDiagnostics(limit: Int = 60) {
        guard isInitialized else { return }
        let query = """
            SELECT id, parent_transaction_id, title, date, budget_month_date, series_period,
                   business_day_rule, unadjusted_date,
                   CASE WHEN ck_record_id IS NULL THEN 0 ELSE 1 END
              FROM Transactions
             WHERE parent_transaction_id IS NOT NULL
               AND (is_deleted IS NULL OR is_deleted = 0)
             ORDER BY parent_transaction_id, budget_month_date, id
             LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = TimeZone.current
        func day(_ ts: Int) -> String {
            fmt.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
        }

        var rows = 0
        logWarning("[SeriesDiag] id | parent | date | budgetMonth | seriesPeriod | rule | unadjusted | synced")
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows += 1
            let id = Int(sqlite3_column_int64(stmt, 0))
            let parent = Int(sqlite3_column_int64(stmt, 1))
            let title = String(cString: sqlite3_column_text(stmt, 2))
            let date = Int(sqlite3_column_int64(stmt, 3))
            let budgetMonth = Int(sqlite3_column_int64(stmt, 4))
            let slot: String = sqlite3_column_type(stmt, 5) == SQLITE_NULL
                ? "NULL" : day(Int(sqlite3_column_int64(stmt, 5)))
            let rule: String = sqlite3_column_type(stmt, 6) == SQLITE_NULL
                ? "NULL" : String(cString: sqlite3_column_text(stmt, 6))
            let unadjusted: String = sqlite3_column_type(stmt, 7) == SQLITE_NULL
                ? "NULL" : day(Int(sqlite3_column_int64(stmt, 7)))
            let synced = sqlite3_column_int(stmt, 8) == 1
            logWarning(
                "[SeriesDiag] \(id) | \(parent) | \(day(date)) | \(day(budgetMonth)) | \(slot) "
                    + "| \(rule) | \(unadjusted) | \(synced) | \(title)")
        }
        logWarning("[SeriesDiag] \(rows) recurring occurrence(s) listed")
    }

    /// Puts series occurrences back in the month they are scheduled for.
    ///
    /// A build in between counted them where the adjusted date landed, which made a month whose 1st
    /// fell on a weekend show two occurrences and the next show none. `series_period` already records
    /// the month each one is for, so the repair is just to copy it across.
    ///
    /// - Returns: how many rows moved.
    @discardableResult
    /// How many live occurrences sit in a month other than the one they are scheduled for.
    ///
    /// Read-only twin of `repairSeriesAccountingMonths`, so the standing invariant check can decide
    /// whether there is anything to repair WITHOUT writing. Repairing unconditionally marks rows
    /// `pending` on every pass, which is how two devices end up pushing repair results over each
    /// other's.
    func countSeriesAccountingMonthDrift() -> Int {
        guard isInitialized else { return 0 }
        return fetchSingleInt(
            """
            SELECT COUNT(*) FROM Transactions
             WHERE parent_transaction_id IS NOT NULL
               AND installment_number IS NULL
               AND series_period IS NOT NULL
               AND budget_month_date != series_period
               AND (is_deleted IS NULL OR is_deleted = 0);
            """) ?? 0
    }

    func repairSeriesAccountingMonths() -> Int {
        guard isInitialized else { return 0 }
        let now = Int(Date().timeIntervalSince1970)
        // Marks the rows pending on purpose: this changes which budget they feed, so peers need it.
        // One statement, so `updated_at` is stamped once and `markAsSynced` can settle them.
        //
        // `installment_number IS NULL` is load-bearing now that this runs as a standing invariant
        // check rather than once per install: an installment child is DELIBERATELY re-dated to its
        // statement's due date, so its accounting month legitimately differs from its slot. Without
        // the exclusion this would drag every installment back on every dashboard load, undoing the
        // statement assignment and marking the rows pending each time.
        //
        // The series parent is included (no `id != parent_transaction_id`): it is occurrence #1 and
        // the same invariant applies. Parents created before the anchor was fixed were written from
        // the ADJUSTED date, so a rule that shifted the first occurrence across a month boundary put
        // the parent in the wrong month permanently.
        return executeSyncUpdateCount(
            """
            UPDATE Transactions
               SET budget_month_date = series_period,
                   sync_status = 'pending', ck_modified_at = ?, updated_at = ?
             WHERE parent_transaction_id IS NOT NULL
               AND installment_number IS NULL
               AND series_period IS NOT NULL
               AND budget_month_date != series_period
               AND (is_deleted IS NULL OR is_deleted = 0);
            """,
            intBindings: [now, now])
    }

    /// Every live recurring occurrence, as (parent, slot, id, whether CloudKit knows it).
    ///
    /// Excludes the series parent itself (`id = parent_transaction_id`) and installment children,
    /// which are keyed by `installment_number` rather than by month.
    func fetchRecurringOccurrenceSlots() -> [(parentId: Int, slot: Int, id: Int, isSynced: Bool)] {
        guard isInitialized else { return [] }
        let query = """
            SELECT parent_transaction_id,
                   COALESCE(series_period, budget_month_date),
                   id,
                   CASE WHEN ck_record_id IS NULL THEN 0 ELSE 1 END
              FROM Transactions
             WHERE parent_transaction_id IS NOT NULL
               AND id != parent_transaction_id
               AND installment_number IS NULL
               AND (is_deleted IS NULL OR is_deleted = 0)
             ORDER BY parent_transaction_id, 2, id;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        var rows: [(parentId: Int, slot: Int, id: Int, isSynced: Bool)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((
                parentId: Int(sqlite3_column_int64(statement, 0)),
                slot: Int(sqlite3_column_int64(statement, 1)),
                id: Int(sqlite3_column_int64(statement, 2)),
                isSynced: sqlite3_column_int(statement, 3) == 1
            ))
        }
        return rows
    }

    func fetchIntIntPairs(_ query: String) -> [(Int, Int)] {
        guard isInitialized else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var results: [(Int, Int)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let a = Int(sqlite3_column_int64(statement, 0))
            let b = Int(sqlite3_column_int64(statement, 1))
            results.append((a, b))
        }
        return results
    }

    /// Every non-null `shared_group_id` in Transactions, as `id -> groupId`. Rows absent from the
    /// result are personal.
    ///
    /// Series identity includes ledger scope, so materialization and relinking need scope for every
    /// row they consider. One query instead of one per row.
    func fetchSharedGroupIdsForTransactions() -> [Int: String] {
        guard isInitialized else { return [:] }
        let query = "SELECT id, shared_group_id FROM Transactions WHERE shared_group_id IS NOT NULL;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }

        var results: [Int: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            guard let raw = sqlite3_column_text(statement, 1) else { continue }
            results[id] = String(cString: raw)
        }
        return results
    }

    /// Every non-null `shared_group_id` in BudgetAllocations, as `id -> groupId`.
    func fetchSharedGroupIdsForAllocations() -> [Int: String] {
        guard isInitialized else { return [:] }
        let query = "SELECT id, shared_group_id FROM BudgetAllocations WHERE shared_group_id IS NOT NULL;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }

        var results: [Int: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            guard let raw = sqlite3_column_text(statement, 1) else { continue }
            results[id] = String(cString: raw)
        }
        return results
    }

    func fetchSingleString(_ query: String, textBinding: String? = nil, intBinding: Int? = nil) -> String? {
        guard isInitialized else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        if let text = textBinding {
            sqlite3_bind_text(statement, 1, text, -1, SQLITE_TRANSIENT)
        } else if let intVal = intBinding {
            sqlite3_bind_int64(statement, 1, Int64(intVal))
        }

        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        if sqlite3_column_type(statement, 0) == SQLITE_NULL { return nil }
        guard let cString = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: cString)
    }

    // MARK: - BudgetAllocation CRUD Helpers

    func insertBudgetAllocation(_ model: BudgetAllocationModel) -> Int {
        guard isInitialized else { return 0 }
        let query = """
            INSERT INTO BudgetAllocations
                (month_date, category_key, allocated_amount, is_recurring, parent_allocation_id, user_id, shared_group_id, sync_status, ck_modified_at, updated_at, created_by_uid)
            VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int64(statement, 1, Int64(model.monthDate))
        sqlite3_bind_text(statement, 2, model.categoryKey, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 3, Int64(model.allocatedAmount))
        sqlite3_bind_int(statement, 4, model.isRecurring ? 1 : 0)
        if let parentId = model.parentAllocationId {
            sqlite3_bind_int64(statement, 5, Int64(parentId))
        } else {
            sqlite3_bind_null(statement, 5)
        }
        if let uid = UIDUserDefaultsManager.shared.currentUserUID {
            sqlite3_bind_text(statement, 6, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 6)
        }
        if let groupId = model.sharedGroupId ?? activeWriteGroupId {
            sqlite3_bind_text(statement, 7, groupId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 7)
        }
        let now = Int64(Date().timeIntervalSince1970)
        sqlite3_bind_int64(statement, 8, now)
        sqlite3_bind_int64(statement, 9, now)
        if let uid = UIDUserDefaultsManager.shared.currentUserUID {
            sqlite3_bind_text(statement, 10, uid, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 10)
        }

        guard sqlite3_step(statement) == SQLITE_DONE else { return 0 }
        return Int(sqlite3_last_insert_rowid(db))
    }

    func fetchAllBudgetAllocations(userId: String?) -> [BudgetAllocationModel] {
        guard let userId else { return fetchAllBudgetAllocations(scopeFilter: nil) }
        return fetchAllBudgetAllocations(in: LedgerScope(groupId: nil, localUid: userId))
    }

    /// The live allocations of one space (`LedgerScope.sqlFilter`).
    func fetchAllBudgetAllocations(in scope: LedgerScope) -> [BudgetAllocationModel] {
        fetchAllBudgetAllocations(scopeFilter: scope.sqlFilter())
    }

    private func fetchAllBudgetAllocations(scopeFilter filter: (sql: String, bindings: [String])?) -> [BudgetAllocationModel] {
        guard isInitialized else { return [] }
        let query = """
            SELECT id, month_date, category_key, allocated_amount, is_recurring,
                   parent_allocation_id, shared_group_id, repeat_rule
            FROM BudgetAllocations
            WHERE \(filter.map { $0.sql + " AND" } ?? "") (is_deleted IS NULL OR is_deleted = 0);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        for (i, text) in (filter?.bindings ?? []).enumerated() {
            sqlite3_bind_text(statement, Int32(i + 1), text, -1, SQLITE_TRANSIENT)
        }

        var results: [BudgetAllocationModel] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let monthDate = Int(sqlite3_column_int64(statement, 1))
            let categoryKey = String(cString: sqlite3_column_text(statement, 2))
            let allocatedAmount = Int(sqlite3_column_int64(statement, 3))
            let isRecurring = sqlite3_column_int(statement, 4) == 1
            let parentAllocationId: Int? = sqlite3_column_type(statement, 5) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 5))
            let sharedGroupId: String? = sqlite3_column_type(statement, 6) == SQLITE_NULL
                ? nil : String(cString: sqlite3_column_text(statement, 6))

            results.append(BudgetAllocationModel(
                id: id,
                monthDate: monthDate,
                categoryKey: categoryKey,
                allocatedAmount: allocatedAmount,
                isRecurring: isRecurring,
                parentAllocationId: parentAllocationId,
                sharedGroupId: sharedGroupId,
                repeatRule: sqlite3_column_text(statement, 7).map { String(cString: $0) }
            ))
        }
        return results
    }

    /// Tombstoned allocation months, grouped by the SERIES they belonged to
    /// (`parent_allocation_id ?? id`), mirroring `TransactionRepository.fetchDeletedChildAnchors`.
    ///
    /// Series-scoped on purpose. The category-wide form below keys on `"<month>|<category>"` with no
    /// series component, so a month deleted once was suppressed for that category FOREVER — every
    /// later series for the same category was born with a permanent hole exactly there, and no
    /// amount of re-materializing could fill it. That is how a freshly created series ended up
    /// missing two months in the middle while every other month generated fine.
    ///
    /// A brand-new series has a parent id nothing is tombstoned against, so it materializes in full;
    /// re-materializing an EXISTING series still honours its own deletions, which is the invariant
    /// that actually matters (never resurrect what the user removed).
    func fetchDeletedAllocationMonthsBySeries(userId: String?) -> [Int: Set<Int>] {
        fetchDeletedAllocationMonthsBySeries(
            filter: userId.map { ("user_id = ?", [$0]) })
    }

    /// Tombstoned allocation months of one space, by series.
    func fetchDeletedAllocationMonthsBySeries(in scope: LedgerScope) -> [Int: Set<Int>] {
        fetchDeletedAllocationMonthsBySeries(filter: scope.sqlFilter())
    }

    private func fetchDeletedAllocationMonthsBySeries(filter: (sql: String, bindings: [String])?) -> [Int: Set<Int>] {
        guard isInitialized else { return [:] }
        let query = "SELECT COALESCE(parent_allocation_id, id), month_date FROM BudgetAllocations WHERE \(filter.map { $0.sql + " AND" } ?? "") is_deleted = 1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        for (i, text) in (filter?.bindings ?? []).enumerated() {
            sqlite3_bind_text(statement, Int32(i + 1), text, -1, SQLITE_TRANSIENT)
        }
        var result: [Int: Set<Int>] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let seriesId = Int(sqlite3_column_int64(statement, 0))
            let monthDate = Int(sqlite3_column_int64(statement, 1))
            result[seriesId, default: []].insert(monthDate)
        }
        return result
    }

    // The category-wide tombstone lookup that used to live here ("<month>|<category>") is gone
    // deliberately. Without a series component it suppressed a month for that category forever, so
    // every later series was born with a permanent hole wherever an older one had been deleted.
    // Use `fetchDeletedAllocationMonthsBySeries` — do not reintroduce a category-keyed variant.

    /// Fix 5a: Fetches allocations filtered by shared_group_id.
    func fetchBudgetAllocationsForGroup(groupId: String) -> [BudgetAllocationModel] {
        guard isInitialized else { return [] }
        let query = """
            SELECT id, month_date, category_key, allocated_amount, is_recurring,
                   parent_allocation_id, shared_group_id, repeat_rule
            FROM BudgetAllocations
            WHERE shared_group_id = ? AND (is_deleted IS NULL OR is_deleted = 0);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, groupId, -1, SQLITE_TRANSIENT)

        var results: [BudgetAllocationModel] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let monthDate = Int(sqlite3_column_int64(statement, 1))
            let categoryKey = String(cString: sqlite3_column_text(statement, 2))
            let allocatedAmount = Int(sqlite3_column_int64(statement, 3))
            let isRecurring = sqlite3_column_int(statement, 4) == 1
            let parentAllocationId: Int? = sqlite3_column_type(statement, 5) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 5))
            let sharedGroupId: String? = sqlite3_column_type(statement, 6) == SQLITE_NULL
                ? nil : String(cString: sqlite3_column_text(statement, 6))

            results.append(BudgetAllocationModel(
                id: id,
                monthDate: monthDate,
                categoryKey: categoryKey,
                allocatedAmount: allocatedAmount,
                isRecurring: isRecurring,
                parentAllocationId: parentAllocationId,
                sharedGroupId: sharedGroupId,
                repeatRule: sqlite3_column_text(statement, 7).map { String(cString: $0) }
            ))
        }
        return results
    }

    func fetchBudgetAllocation(byId id: Int) -> BudgetAllocationModel? {
        guard isInitialized else { return nil }
        let query = """
            SELECT id, month_date, category_key, allocated_amount, is_recurring,
                   parent_allocation_id, shared_group_id, repeat_rule
            FROM BudgetAllocations WHERE id = ?;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(id))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }

        let monthDate = Int(sqlite3_column_int64(statement, 1))
        let categoryKey = String(cString: sqlite3_column_text(statement, 2))
        let allocatedAmount = Int(sqlite3_column_int64(statement, 3))
        let isRecurring = sqlite3_column_int(statement, 4) == 1
        let parentAllocationId: Int? = sqlite3_column_type(statement, 5) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 5))
        let sharedGroupId: String? = sqlite3_column_type(statement, 6) == SQLITE_NULL
            ? nil : String(cString: sqlite3_column_text(statement, 6))

        return BudgetAllocationModel(
            id: id,
            monthDate: monthDate,
            categoryKey: categoryKey,
            allocatedAmount: allocatedAmount,
            isRecurring: isRecurring,
            parentAllocationId: parentAllocationId,
            sharedGroupId: sharedGroupId,
            repeatRule: sqlite3_column_text(statement, 7).map { String(cString: $0) }
        )
    }

    /// Budgets awaiting a CloudKit push.
    ///
    /// `updated_at` and `created_by_uid` MUST be selected. Omitting them meant every pushed budget
    /// carried `updatedAt = Date()` (push time, which reverts the other device's newer edit under
    /// last-writer-wins) and `createdByUid = nil`, which wiped the ownership field in CloudKit on
    /// every push — defeating `mayPushDeleteForGroupRecord` and letting any group member delete the
    /// owner's budgets for everyone.
    func fetchPendingSyncBudgets(userId: String?) -> [BudgetModel] {
        guard isInitialized else { return [] }
        let columns = "month_date, amount, shared_group_id, updated_at, created_by_uid"
        let query: String
        if userId != nil {
            query = "SELECT \(columns) FROM Budgets WHERE sync_status = 'pending' AND user_id = ? AND (is_deleted IS NULL OR is_deleted = 0);"
        } else {
            query = "SELECT \(columns) FROM Budgets WHERE sync_status = 'pending' AND (is_deleted IS NULL OR is_deleted = 0);"
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        if let uid = userId {
            sqlite3_bind_text(statement, 1, uid, -1, SQLITE_TRANSIENT)
        }
        var results: [BudgetModel] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let monthDate = Int(sqlite3_column_int64(statement, 0))
            let amount = Int(sqlite3_column_int64(statement, 1))
            let sharedGroupId: String? = {
                if sqlite3_column_type(statement, 2) == SQLITE_NULL { return nil }
                guard let ptr = sqlite3_column_text(statement, 2) else { return nil }
                return String(cString: ptr)
            }()
            let updatedAt: Date? = sqlite3_column_type(statement, 3) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 3)))
            let createdByUid: String? = {
                if sqlite3_column_type(statement, 4) == SQLITE_NULL { return nil }
                guard let ptr = sqlite3_column_text(statement, 4) else { return nil }
                return String(cString: ptr)
            }()
            results.append(BudgetModel(
                monthDate: monthDate,
                amount: amount,
                sharedGroupId: sharedGroupId,
                updatedAt: updatedAt,
                createdByUid: createdByUid
            ))
        }
        return results
    }

    /// Allocations awaiting a CloudKit push.
    ///
    /// `updated_at` and `created_by_uid` MUST be selected — see `fetchPendingSyncBudgets` for why
    /// omitting them silently reverted the other device's edits and wiped record ownership.
    func fetchPendingSyncAllocations(userId: String?) -> [BudgetAllocationModel] {
        guard isInitialized else { return [] }
        let columns = """
            id, month_date, category_key, allocated_amount, is_recurring,
            parent_allocation_id, shared_group_id, updated_at, created_by_uid
            """
        let query: String
        if userId != nil {
            query = "SELECT \(columns) FROM BudgetAllocations WHERE sync_status = 'pending' AND user_id = ? AND (is_deleted IS NULL OR is_deleted = 0);"
        } else {
            query = "SELECT \(columns) FROM BudgetAllocations WHERE sync_status = 'pending' AND (is_deleted IS NULL OR is_deleted = 0);"
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        if let uid = userId {
            sqlite3_bind_text(statement, 1, uid, -1, SQLITE_TRANSIENT)
        }

        var results: [BudgetAllocationModel] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Int(sqlite3_column_int64(statement, 0))
            let monthDate = Int(sqlite3_column_int64(statement, 1))
            let categoryKey = String(cString: sqlite3_column_text(statement, 2))
            let allocatedAmount = Int(sqlite3_column_int64(statement, 3))
            let isRecurring = sqlite3_column_int(statement, 4) == 1
            let parentAllocationId: Int? = sqlite3_column_type(statement, 5) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int64(statement, 5))
            let sharedGroupId: String? = sqlite3_column_type(statement, 6) == SQLITE_NULL
                ? nil : String(cString: sqlite3_column_text(statement, 6))
            let updatedAt: Date? = sqlite3_column_type(statement, 7) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 7)))
            let createdByUid: String? = sqlite3_column_type(statement, 8) == SQLITE_NULL
                ? nil : String(cString: sqlite3_column_text(statement, 8))

            results.append(BudgetAllocationModel(
                id: id,
                monthDate: monthDate,
                categoryKey: categoryKey,
                allocatedAmount: allocatedAmount,
                isRecurring: isRecurring,
                parentAllocationId: parentAllocationId,
                sharedGroupId: sharedGroupId,
                updatedAt: updatedAt,
                createdByUid: createdByUid
            ))
        }
        return results
    }

    // MARK: - Bound Write Helpers

    /// Fire-and-forget variant, kept for call sites that genuinely cannot fail.
    /// Prefer `executeGroupWriteChecked` for anything that writes a record — see its docs.
    func executeGroupWrite(_ query: String, orderedBindings: [Any?]) {
        do {
            try executeGroupWriteChecked(query, orderedBindings: orderedBindings)
        } catch {
            logError("[DB] executeGroupWrite failed: \(error) — query: \(Self.sqlSummary(query))")
        }
    }

    /// Executes a bound write and THROWS on failure.
    ///
    /// The fire-and-forget version discarded `sqlite3_step`'s result entirely, which makes a
    /// constraint violation indistinguishable from success. That is not a theoretical concern:
    /// this function backs all five `insertFromCloud` paths, so `BudgetRepository.insertFromCloud`'s
    /// plain `INSERT` has been silently dropping any inbound budget whose `month_date` already
    /// exists locally — a lost record with no log line. Any future UNIQUE constraint (notably the
    /// forthcoming `uuid` index) would turn every collision into the same silent loss.
    ///
    /// Every write that can violate a constraint must use this and handle the error.
    func executeGroupWriteChecked(_ query: String, orderedBindings: [Any?]) throws {
        guard isInitialized else { throw DBError.openDatabaseFailed }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        for (index, binding) in orderedBindings.enumerated() {
            let col = Int32(index + 1)
            switch binding {
            case let text as String:
                sqlite3_bind_text(statement, col, text, -1, SQLITE_TRANSIENT)
            case let intVal as Int:
                sqlite3_bind_int64(statement, col, Int64(intVal))
            case nil:
                sqlite3_bind_null(statement, col)
            default:
                sqlite3_bind_null(statement, col)
            }
        }

        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw DBError.stepFailed(message: "rc=\(rc): \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    /// First line of a query, for log messages — full SQL is too noisy and may embed values.
    private static func sqlSummary(_ query: String) -> String {
        query.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "?"
    }

    // MARK: - Phase 6: One-time sync fix migration

    private func performSyncFixMigration() {
        let key = "syncFix_v3_done"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard isInitialized else { return }

        // 1. Deduplicate all tables by ck_record_id (already done in migrateSyncColumnsV3 for fresh installs,
        //    but needed here for existing installs that already ran v3 without dedup)
        let tables = ["Transactions", "Budgets", "CreditCards", "CreditCardStatements", "BudgetAllocations"]
        let idColumn: [String: String] = [
            "Transactions": "id", "Budgets": "rowid", "CreditCards": "id",
            "CreditCardStatements": "id", "BudgetAllocations": "id"
        ]
        for table in tables {
            let col = idColumn[table] ?? "rowid"
            let dedup = """
                DELETE FROM \(table) WHERE \(col) NOT IN (
                    SELECT MIN(\(col)) FROM \(table) GROUP BY ck_record_id
                ) AND ck_record_id IS NOT NULL;
                """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, dedup, -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_DONE {
                    let removed = sqlite3_changes(db)
                    if removed > 0 {
                        logWarning("[SyncFix] Removed \(removed) duplicate rows from \(table)")
                    }
                }
                sqlite3_finalize(stmt)
            }
        }

        // 2. Backfill ck_modified_at on existing rows that have a ck_record_id but no timestamp
        let now = Int(Date().timeIntervalSince1970)
        for table in tables {
            executeSyncUpdate(
                "UPDATE \(table) SET ck_modified_at = ? WHERE ck_modified_at IS NULL AND ck_record_id IS NOT NULL;",
                intBindings: [now]
            )
        }

        // 3. Reset sync tokens to force full re-fetch
        Self.resetCloudChangeTokens()

        UserDefaults.standard.set(true, forKey: key)
        logInfo("[SyncFix] One-time sync fix migration completed")
    }

    /// Forgets the stored CloudKit change tokens (UserDefaults only; nothing is sent anywhere).
    /// This build does not sync, but the two migrations above reset them before marking themselves
    /// done. Doing the same here keeps that promise for a later build that syncs again: it starts
    /// with a full fetch rather than an incremental one from a stale token.
    private static func resetCloudChangeTokens() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("ck_changeToken_") || key.hasPrefix("ck_lastSync_") {
            defaults.removeObject(forKey: key)
        }
    }

    /// One-time migration to fix orphaned parent IDs and deduplicate recurring instances.
    /// This handles data that was synced before the parent ID fixup was in place.
    private func performParentIdFixMigration() {
        let key = "syncFix_parentId_v3_done"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard isInitialized else { return }

        fixOrphanedParentTransactionIds()
        // `deduplicateRecurringTransactions()` used to run here. It is the same class of defect as
        // the content matcher removed from ConflictResolver in 1303467, and for the same reason: it
        // groups by (user_id, title, budget_month_date) and keeps MIN(id), so two GENUINELY DISTINCT
        // transactions sharing a title in a month are merged, and the survivor is chosen by a local
        // row id that names a different row on every device.
        //
        // Measured on the reporter's database: 49 tombstoned rows had a live twin with a DIFFERENT
        // AMOUNT — real, separate purchases deleted — and 56 of the tombstones were income, which is
        // how it was noticed. It also marks losers `pendingDelete`, so it pushes those deletions to
        // CloudKit and they are gone for every device.
        //
        // Duplicate instances are now prevented at the source rather than repaired after the fact:
        // generated occurrences derive a UUIDv5 from (parent, month) and `idx_transactions_uuid` is
        // UNIQUE, so a second generation of the same occurrence is rejected on insert. Nothing needs
        // to guess from content afterwards, and nothing should.

        // Reset sync tokens so the next sync pushes the corrected data
        Self.resetCloudChangeTokens()

        UserDefaults.standard.set(true, forKey: key)
        logInfo("[SyncFix] Parent ID fix migration v3 completed")
    }

    /// One-time migration: backfill ck_modified_at for pending records that were created
    /// before Fix 1 (ck_modified_at at INSERT time). Without this, ConflictResolver would
    /// see localModDate = distantPast and always let the remote win, destroying local data.
    private func performPendingModifiedAtMigration() {
        let key = "syncFix_pendingModifiedAt_v1_done"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard isInitialized else { return }

        let now = Int(Date().timeIntervalSince1970)
        let tables = ["Transactions", "Budgets", "CreditCards", "CreditCardStatements", "BudgetAllocations"]
        for table in tables {
            executeSyncUpdate(
                "UPDATE \(table) SET ck_modified_at = ? WHERE ck_modified_at IS NULL AND ck_record_id IS NULL AND sync_status = 'pending';",
                intBindings: [now]
            )
        }

        UserDefaults.standard.set(true, forKey: key)
        logInfo("[SyncFix] Backfilled ck_modified_at for pending records without CK record ID")
    }

    /// One-time migration: backfill updated_at for existing records that predate the
    /// updated_at column. Copies from ck_modified_at where available, otherwise uses current time.
    private func performUpdatedAtBackfill() {
        let key = "syncFix_updatedAt_backfill_v1_done"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard isInitialized else { return }

        let tables = ["Transactions", "Budgets", "BudgetAllocations"]
        for table in tables {
            // Copy ck_modified_at into updated_at for rows that have it
            executeSyncUpdate(
                "UPDATE \(table) SET updated_at = ck_modified_at WHERE updated_at IS NULL AND ck_modified_at IS NOT NULL;",
                textBindings: []
            )
            // Set current time for any remaining NULL rows
            let now = Int(Date().timeIntervalSince1970)
            executeSyncUpdate(
                "UPDATE \(table) SET updated_at = \(now) WHERE updated_at IS NULL;",
                textBindings: []
            )
        }

        UserDefaults.standard.set(true, forKey: key)
        logInfo("[SyncFix] Backfilled updated_at for existing records")
    }

    /// Fixes orphaned parent_transaction_id references after sync.
    /// When records come from CloudKit, parent_transaction_id uses the source device's local ID.
    /// This method finds instances where parent_transaction_id doesn't point to a valid local record
    /// and remaps them to the correct local parent (matched by title + is_recurring).
    func fixOrphanedParentTransactionIds() {
        guard isInitialized else { return }
        guard let uid = UIDUserDefaultsManager.shared.currentUserUID else { return }

        // Case 1: parent_transaction_id points to a non-existent row (scoped to current user)
        let findOrphansQuery = """
            SELECT DISTINCT t.parent_transaction_id, t.title
            FROM Transactions t
            WHERE t.parent_transaction_id IS NOT NULL
              AND t.user_id = ? AND t.shared_group_id IS NULL
              AND (t.is_deleted IS NULL OR t.is_deleted = 0)
              AND t.parent_transaction_id NOT IN (
                SELECT id FROM Transactions WHERE (is_deleted IS NULL OR is_deleted = 0) AND user_id = ? AND shared_group_id IS NULL
              );
            """

        // Case 2: parent_transaction_id points to an existing row but with a different title
        // (cross-device ID collision: same auto-increment ID, different transaction)
        let findMismatchQuery = """
            SELECT DISTINCT t.parent_transaction_id, t.title
            FROM Transactions t
            JOIN Transactions p ON p.id = t.parent_transaction_id
            WHERE t.parent_transaction_id IS NOT NULL
              AND t.user_id = ? AND t.shared_group_id IS NULL
              AND (t.is_deleted IS NULL OR t.is_deleted = 0)
              AND (p.is_deleted IS NULL OR p.is_deleted = 0)
              AND p.title != t.title;
            """

        var orphanGroups: [(oldParentId: Int, title: String)] = []
        var stmt: OpaquePointer?

        if sqlite3_prepare_v2(db, findOrphansQuery, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (uid as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (uid as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let oldParentId = Int(sqlite3_column_int64(stmt, 0))
                let title = String(cString: sqlite3_column_text(stmt, 1))
                orphanGroups.append((oldParentId, title))
            }
        }
        sqlite3_finalize(stmt)

        if sqlite3_prepare_v2(db, findMismatchQuery, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (uid as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let oldParentId = Int(sqlite3_column_int64(stmt, 0))
                let title = String(cString: sqlite3_column_text(stmt, 1))
                // Avoid duplicate entries
                if !orphanGroups.contains(where: { $0.oldParentId == oldParentId && $0.title == title }) {
                    orphanGroups.append((oldParentId, title))
                }
            }
        }
        sqlite3_finalize(stmt)

        guard !orphanGroups.isEmpty else { return }

        for group in orphanGroups {
            // Find the correct local parent by title + is_recurring (scoped to current user)
            let findParentQuery = """
                SELECT id FROM Transactions
                WHERE title = ? AND is_recurring = 1
                  AND user_id = ? AND shared_group_id IS NULL
                  AND (is_deleted IS NULL OR is_deleted = 0)
                  AND (parent_transaction_id IS NULL OR parent_transaction_id = id)
                LIMIT 1;
                """
            var findStmt: OpaquePointer?
            var newParentId: Int?
            if sqlite3_prepare_v2(db, findParentQuery, -1, &findStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(findStmt, 1, (group.title as NSString).utf8String, -1, nil)
                sqlite3_bind_text(findStmt, 2, (uid as NSString).utf8String, -1, nil)
                if sqlite3_step(findStmt) == SQLITE_ROW {
                    newParentId = Int(sqlite3_column_int64(findStmt, 0))
                }
            }
            sqlite3_finalize(findStmt)

            guard let correctParentId = newParentId else { continue }
            // Don't remap if it's already pointing to the correct parent
            guard correctParentId != group.oldParentId else { continue }

            // Remap orphaned instances to the correct parent (mixed int+text bindings, scoped to user)
            let updateQuery = "UPDATE Transactions SET parent_transaction_id = ? WHERE parent_transaction_id = ? AND title = ? AND user_id = ? AND shared_group_id IS NULL AND (is_deleted IS NULL OR is_deleted = 0);"
            var updateStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, updateQuery, -1, &updateStmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(updateStmt, 1, Int64(correctParentId))
                sqlite3_bind_int64(updateStmt, 2, Int64(group.oldParentId))
                sqlite3_bind_text(updateStmt, 3, (group.title as NSString).utf8String, -1, nil)
                sqlite3_bind_text(updateStmt, 4, (uid as NSString).utf8String, -1, nil)
                sqlite3_step(updateStmt)
            }
            sqlite3_finalize(updateStmt)
            logInfo("[ParentFix] Remapped parent \(group.oldParentId) → \(correctParentId) for recurring instances of '\(group.title)'")
        }
    }

    /// Deduplicates ALL transactions: keeps the row with the lowest id
    /// per (title, amount, budget_month_date), soft-deletes the rest as pendingDelete.
    /// This handles duplicate recurring parents, instances, and normal transactions.
    /// DEPRECATED and no longer called from any production path.
    ///
    /// Retained only because `TransactionRepository.fixAndDeduplicateAfterSync` still exposes it and
    /// the two-device test harness drives that. Do NOT call it: it groups by
    /// (user_id, title, budget_month_date) and keeps MIN(id), which merges genuinely distinct
    /// transactions that happen to share a title in a month and picks the survivor by a local row id
    /// that names a different row on every device. It deleted 49 real transactions from a live ledger.
    ///
    /// If duplicates need clearing, key on IDENTITY: `dedupeLegacyCKRecordIdsV4` for records sharing a
    /// `ck_record_id`, or `DataRepairService.deduplicateAllocations` for the allocation invariant.
    /// Never on content.
    func deduplicateRecurringTransactions() {
        guard isInitialized else { return }
        guard let uid = UIDUserDefaultsManager.shared.currentUserUID else { return }

        // Log what will be deduplicated for debugging
        logDuplicatesBeforeDedup(uid: uid)

        // Dedup recurring/installment instances by (user_id, title, budget_month_date).
        // Scoped to current user to prevent cross-user deletion in group context.
        // Only targets SYNCED transactions (ck_record_id IS NOT NULL) to preserve
        // newly created local transactions that haven't been pushed yet.
        let instanceQuery = """
            UPDATE Transactions SET is_deleted = 1, sync_status = 'pendingDelete'
            WHERE (is_deleted IS NULL OR is_deleted = 0)
              AND parent_transaction_id IS NOT NULL
              AND user_id = ? AND shared_group_id IS NULL
              AND ck_record_id IS NOT NULL
              AND id NOT IN (
                SELECT MIN(id) FROM Transactions
                WHERE (is_deleted IS NULL OR is_deleted = 0)
                  AND parent_transaction_id IS NOT NULL
                  AND user_id = ? AND shared_group_id IS NULL
                GROUP BY user_id, title, budget_month_date
              );
            """

        // Dedup recurring parents by (user_id, title, budget_month_date) — prevents duplicate parents.
        // Only targets SYNCED parents to preserve newly created local ones.
        let parentQuery = """
            UPDATE Transactions SET is_deleted = 1, sync_status = 'pendingDelete'
            WHERE (is_deleted IS NULL OR is_deleted = 0)
              AND is_recurring = 1
              AND user_id = ? AND shared_group_id IS NULL
              AND ck_record_id IS NOT NULL
              AND (parent_transaction_id IS NULL OR parent_transaction_id = id)
              AND id NOT IN (
                SELECT MIN(id) FROM Transactions
                WHERE (is_deleted IS NULL OR is_deleted = 0)
                  AND is_recurring = 1
                  AND user_id = ? AND shared_group_id IS NULL
                  AND (parent_transaction_id IS NULL OR parent_transaction_id = id)
                GROUP BY user_id, title, budget_month_date
              );
            """

        for (label, query) in [("instances", instanceQuery), ("parents", parentQuery)] {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (uid as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (uid as NSString).utf8String, -1, nil)
                if sqlite3_step(stmt) == SQLITE_DONE {
                    let removed = sqlite3_changes(db)
                    if removed > 0 {
                        logWarning("[Dedup] Soft-deleted \(removed) duplicate \(label) for user \(uid)")
                    }
                }
            }
            sqlite3_finalize(stmt)
        }
    }

    private func logDuplicatesBeforeDedup(uid: String) {
        let query = """
            SELECT title, budget_month_date, COUNT(*) as cnt
            FROM Transactions
            WHERE (is_deleted IS NULL OR is_deleted = 0)
              AND parent_transaction_id IS NOT NULL
              AND user_id = ? AND shared_group_id IS NULL
            GROUP BY title, budget_month_date
            HAVING cnt > 1;
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (uid as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let title = String(cString: sqlite3_column_text(stmt, 0))
                let monthDate = sqlite3_column_int64(stmt, 1)
                let count = sqlite3_column_int(stmt, 2)
                logWarning("[Dedup] Found \(count) instances of '\(title)' for month \(monthDate) — will keep 1, delete \(count - 1)")
            }
        }
        sqlite3_finalize(stmt)
    }

    // MARK: - CloudKit System Fields (recordChangeTag for ifServerRecordUnchanged)

    private let syncableTables: Set<String> = [
        "Transactions", "Budgets", "CreditCards", "CreditCardStatements", "BudgetAllocations"
    ]

    /// Returns the encoded system-fields blob for the record identified by its CK record name.
    /// Returns nil if no blob has been stored yet (new record) or if the table is unknown.
    func fetchSystemFields(ckRecordName: String, table: String) -> Data? {
        guard isInitialized, syncableTables.contains(table) else { return nil }
        let query = "SELECT ck_system_fields FROM \(table) WHERE ck_record_id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, ckRecordName, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        let length = Int(sqlite3_column_bytes(statement, 0))
        guard let bytes = sqlite3_column_blob(statement, 0), length > 0 else { return nil }
        return Data(bytes: bytes, count: length)
    }

    /// Persists the encoded system-fields blob for the record identified by its CK record name.
    /// Returns all non-null ck_record_id values for the given table.
    func fetchAllCKRecordNames(table: String) -> [String] {
        guard isInitialized, syncableTables.contains(table) else { return [] }
        let query = "SELECT ck_record_id FROM \(table) WHERE ck_record_id IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = String(cString: sqlite3_column_text(statement, 0))
            names.append(name)
        }
        return names
    }

    /// Returns ALL non-null ck_record_id values for the given table, including soft-deleted rows.
    /// Used by cloud cleanup to avoid flagging soft-deleted records as orphans.
    func fetchAllCKRecordNamesIncludingDeleted(table: String) -> [String] {
        guard isInitialized, syncableTables.contains(table) else { return [] }
        let query = "SELECT ck_record_id FROM \(table) WHERE ck_record_id IS NOT NULL;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = String(cString: sqlite3_column_text(statement, 0))
            names.append(name)
        }
        return names
    }

    /// Re-queues soft-deleted Transactions whose sync_status was corrupted (set to something
    /// other than 'pendingDelete' while is_deleted=1). Returns the number of rows repaired.
    /// Safe to call on every push: it only touches rows that are already is_deleted=1 AND
    /// have a ck_record_id (i.e. were synced and need a CloudKit delete to be sent).
    @discardableResult
    func repairCorruptedPendingDeletes() -> Int {
        guard isInitialized else { return 0 }
        let query = """
            UPDATE Transactions SET sync_status = 'pendingDelete'
            WHERE is_deleted = 1
              AND ck_record_id IS NOT NULL
              AND sync_status != 'pendingDelete';
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }
        sqlite3_step(statement)
        let changes = Int(sqlite3_changes(db))
        return changes
    }

    /// Deletes rows from the given table whose ck_record_id matches any of the provided names.
    func deleteOrphanedRecords(table: String, ckRecordNames: [String]) {
        guard isInitialized, syncableTables.contains(table), !ckRecordNames.isEmpty else { return }
        for name in ckRecordNames {
            executeSyncUpdate(
                "DELETE FROM \(table) WHERE ck_record_id = ?;",
                textBindings: [name]
            )
        }
    }

    func clearSystemFields(ckRecordName: String, table: String) {
        guard isInitialized, syncableTables.contains(table) else { return }
        let query = "UPDATE \(table) SET ck_system_fields = NULL, ck_record_id = NULL WHERE ck_record_id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, ckRecordName, -1, SQLITE_TRANSIENT)
        sqlite3_step(statement)
    }

    func saveSystemFields(_ data: Data, ckRecordName: String, table: String) {
        guard isInitialized, syncableTables.contains(table) else { return }
        let query = "UPDATE \(table) SET ck_system_fields = ? WHERE ck_record_id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        data.withUnsafeBytes { ptr in
            sqlite3_bind_blob(statement, 1, ptr.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
        }
        sqlite3_bind_text(statement, 2, ckRecordName, -1, SQLITE_TRANSIENT)
        sqlite3_step(statement)
    }

    // MARK: - Deterministic version (rev) accessors

    /// Reads the monotonic version + device tiebreaker for a synced record. Returns (0, nil)
    /// when the record isn't found or has no rev yet (legacy row → falls back to timestamp LWW).
    func fetchRev(table: String, ckRecordName: String) -> (rev: Int, device: String?) {
        guard isInitialized, syncableTables.contains(table) else { return (0, nil) }
        let query = "SELECT rev, rev_device FROM \(table) WHERE ck_record_id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return (0, nil) }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, ckRecordName, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW else { return (0, nil) }
        let rev = Int(sqlite3_column_int64(statement, 0))
        let device: String? = sqlite3_column_type(statement, 1) == SQLITE_NULL
            ? nil : String(cString: sqlite3_column_text(statement, 1))
        return (rev, device)
    }

    /// Reads a record's version without knowing its table (CK record names are globally unique),
    /// scanning the syncable tables until a match is found. Returns (0, nil) if not found.
    func fetchRevAnyTable(ckRecordName: String) -> (rev: Int, device: String?) {
        for table in syncableTables {
            let result = fetchRev(table: table, ckRecordName: ckRecordName)
            if result.rev > 0 { return result }
        }
        return (0, nil)
    }

    /// Persists a record's version + device. Never marks the row pending — this only tracks the
    /// version metadata, not user-facing data.
    func setRev(table: String, ckRecordName: String, rev: Int, device: String?) {
        guard isInitialized, syncableTables.contains(table) else { return }
        let query = "UPDATE \(table) SET rev = ?, rev_device = ? WHERE ck_record_id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(rev))
        if let device = device {
            sqlite3_bind_text(statement, 2, device, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, 2)
        }
        sqlite3_bind_text(statement, 3, ckRecordName, -1, SQLITE_TRANSIENT)
        sqlite3_step(statement)
    }

    /// Maps a prepared statement's column names to their indices.
    ///
    /// The transaction sync readers are positional, and their trailing columns are *optional* -
    /// `created_by_uid` at 16 and `updated_at` at 17 are only present for the callers that select
    /// them. Appending a new column positionally would therefore mean a different thing per query.
    /// Reading the business-day columns by name instead makes them independent of position: a query
    /// that does not select them simply has no entry, and the row falls back to `.exact`.
    private func columnIndices(_ statement: OpaquePointer?) -> [String: Int32] {
        var map: [String: Int32] = [:]
        for index in 0..<sqlite3_column_count(statement) {
            guard let name = sqlite3_column_name(statement, index) else { continue }
            map[String(cString: name)] = index
        }
        return map
    }

    /// The two business-day columns from wherever they happen to sit, or their defaults when the
    /// query did not ask for them.
    private func readBusinessDayColumns(
        _ statement: OpaquePointer?, _ columns: [String: Int32], dateTimestamp: Int,
        budgetMonthDate: Int
    ) -> (rule: BusinessDayRule, unadjusted: Int, seriesPeriod: Int) {
        let rule: BusinessDayRule = {
            guard let index = columns["business_day_rule"],
                sqlite3_column_type(statement, index) != SQLITE_NULL,
                let text = sqlite3_column_text(statement, index)
            else { return .exact }
            return BusinessDayRule.fromStored(String(cString: text))
        }()

        let unadjusted: Int = {
            guard let index = columns["unadjusted_date"],
                sqlite3_column_type(statement, index) != SQLITE_NULL
            else { return dateTimestamp }
            return Int(sqlite3_column_int64(statement, index))
        }()

        // Falls back to the accounting month: for every row written before this column existed, and
        // for every row that never shifts, the two are the same value.
        let seriesPeriod: Int = {
            guard let index = columns["series_period"],
                sqlite3_column_type(statement, index) != SQLITE_NULL
            else { return budgetMonthDate }
            return Int(sqlite3_column_int64(statement, index))
        }()

        return (rule, unadjusted, seriesPeriod)
    }

    // MARK: - CSV import (schema v5)

    /// Links a transaction to the CSV import batch that created it.
    ///
    /// Nullable, no default, no backfill. Every pre-existing row is correctly "not imported", and a
    /// mass UPDATE would mark the whole ledger `pending` and force a full CloudKit re-push for a
    /// feature that changes nothing until the user opts into it — the same reasoning as
    /// `migrateBusinessDayColumns`.
    ///
    /// Deliberately NOT a CloudKit field, and `CKTransactionAdapter` must never learn about it. See
    /// `CloudKitSchemaFlags`: a field the production schema doesn't have makes the server reject the
    /// whole record and abandon every remaining batch, which halts syncing for the entire app. It
    /// would also be a dangling pointer, because `ImportBatches` is local-only by design and does not
    /// exist on the receiving device.
    private func migrateImportColumns() throws {
        try addColumnIfNotExists(table: "Transactions", column: "import_batch_uuid", definition: "TEXT")
        // Partial: for the majority of users who never import, this occupies a single page.
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_tx_import_batch
                ON Transactions(import_batch_uuid) WHERE import_batch_uuid IS NOT NULL;
            """, nil, nil, nil)
    }

    /// Local-only CSV import history.
    ///
    /// These two tables are deliberately absent from `syncableTablesV1`, so the generic
    /// uuid/rev/system-fields machinery and the uuid backstop triggers never adopt them. They are a
    /// log of an action one device performed on a file only that device has; their `status` is
    /// per-device state, not shared state. Syncing them would make rollback correctness on a second
    /// device depend on both the batch record AND all its rows having arrived, and a partially
    /// hydrated batch would offer an undo button that silently under-deletes.
    ///
    /// `ImportBatchRows` is not redundant with `Transactions.import_batch_uuid`. It is the DURABLE
    /// membership list: it survives a hard delete of the transaction, which is the only reason a row
    /// that CloudKit later resurrects can still be recognised as one the user rolled back.
    ///
    /// Gated on `user_version` so the DDL runs once rather than on every open, matching
    /// `createProjectionSyncStateV3`. **Because it is gated, this CREATE never re-runs for an
    /// existing install** — a future column on either table must be added with
    /// `addColumnIfNotExists` in the additive section above. Editing the statement below would only
    /// affect fresh installs, and the two would silently diverge.
    private func createImportTablesV5() {
        guard isInitialized, schemaUserVersion() < 5 else { return }
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS ImportBatches (
                id                INTEGER PRIMARY KEY AUTOINCREMENT,
                uuid              TEXT    NOT NULL,
                user_id           TEXT,
                created_at        INTEGER NOT NULL,
                applied_at        INTEGER,
                finished_at       INTEGER,
                rolled_back_at    INTEGER,
                source_filename   TEXT    NOT NULL,
                file_hash         TEXT    NOT NULL,
                file_byte_count   INTEGER NOT NULL DEFAULT 0,
                bank_preset_id    TEXT,
                column_mapping    TEXT    NOT NULL DEFAULT '{}',
                rows_in_file      INTEGER NOT NULL DEFAULT 0,
                rows_selected     INTEGER NOT NULL DEFAULT 0,
                rows_inserted     INTEGER NOT NULL DEFAULT 0,
                rows_skipped      INTEGER NOT NULL DEFAULT 0,
                rows_failed       INTEGER NOT NULL DEFAULT 0,
                rows_removed      INTEGER NOT NULL DEFAULT 0,
                amount_total      INTEGER NOT NULL DEFAULT 0,
                date_min          INTEGER,
                date_max          INTEGER,
                status            TEXT    NOT NULL DEFAULT 'preparing',
                schema_version    INTEGER NOT NULL DEFAULT 1,
                notes             TEXT
            );
            """, nil, nil, nil)
        sqlite3_exec(db, """
            CREATE UNIQUE INDEX IF NOT EXISTS idx_import_batches_uuid ON ImportBatches(uuid);
            """, nil, nil, nil)
        // The history list is scoped by user: this database is shared across accounts, so an
        // unscoped query would show account A's imports to account B.
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_import_batches_created
                ON ImportBatches(user_id, created_at DESC);
            """, nil, nil, nil)
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS ImportBatchRows (
                batch_uuid       TEXT NOT NULL,
                transaction_uuid TEXT NOT NULL,
                source_line      INTEGER,
                row_fingerprint  TEXT NOT NULL,
                PRIMARY KEY (batch_uuid, transaction_uuid)
            );
            """, nil, nil, nil)
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_import_batch_rows_tx
                ON ImportBatchRows(transaction_uuid);
            """, nil, nil, nil)
        // Serves the "have I already imported this exact row?" dedupe tier.
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_import_batch_rows_fp
                ON ImportBatchRows(row_fingerprint);
            """, nil, nil, nil)
        setSchemaUserVersion(5)
        logWarning("[Migration] ImportBatches / ImportBatchRows created (schema v5)")
    }

    /// Inserts many imported transactions on ONE prepared statement, binding a caller-supplied
    /// `uuid` and `stampedAt` to every row. Returns the (rowid, uuid) of each row inserted, in input
    /// order.
    ///
    /// Three deliberate differences from `insertTransaction`, each of which matters at 1000 rows:
    ///
    /// 1. **It never calls `SyncChangeTracker.markDirty()`.** `markDirty` doesn't write to the
    ///    database itself, but it arms a main-queue work item that wakes `SyncEngine`, which DOES
    ///    write through `executeSyncUpdate` — the interaction documented on
    ///    `TransactionRepository.deleteBatch` as having silently lost deletes when it fired inside an
    ///    open BEGIN. The existing bulk path (`RecurringTransactionManager.materializeMissingOccurrences`)
    ///    gets away with it only on a timing margin: 0.5 s of debounce plus 2.0 s in
    ///    `handleLocalDataChange`. That margin is not worth betting a user's ledger on, and removing
    ///    the wake-up is strictly better than muting it — which is why this does NOT touch
    ///    `SyncChangeTracker.isSuppressed` either. That flag is a plain non-atomic `Bool` already
    ///    written from the CloudKit callback queue by `pushBatches` and `pushDeletes`; a third writer
    ///    races in both directions, and a throw would leave it stuck `true`, silently killing sync for
    ///    the rest of the session. The caller marks dirty exactly once, after the commit.
    ///
    /// 2. **`uuid` is bound rather than left to the backstop trigger.** `trg_transactions_uuid` fires
    ///    an extra UPDATE per row when uuid comes in NULL. The trigger is a safety net for call sites
    ///    that don't know it exists, not the fast path.
    ///
    /// 3. **`ck_modified_at` and `updated_at` take one identical `stampedAt` for the whole batch**,
    ///    rather than `Date()` per row. That is what lets rollback ask "has the user edited this row
    ///    since the import?" as an exact equality test instead of a fuzzy timestamp comparison.
    ///
    /// `sync_status` is left to its column DEFAULT of `'pending'`, so the sync engine picks these up
    /// as ordinary local changes. `shared_group_id` is never bound, so it stays NULL: personal ledger.
    func insertTransactionsBatch(
        _ models: [TransactionModel],
        uuids: [String],
        importBatchUuid: String,
        stampedAt: Int
    ) throws -> [(localId: Int, uuid: String)] {
        guard isInitialized else {
            logWarning("Database not initialized, skipping import batch insert")
            return []
        }
        guard models.count == uuids.count else {
            throw DBError.stepFailed(message: "insertTransactionsBatch: \(models.count) models but \(uuids.count) uuids")
        }
        guard !models.isEmpty else { return [] }

        let insertQuery = """
          INSERT INTO Transactions (
              title, category, type, amount, date, budget_month_date,
              is_recurring, has_installments, parent_transaction_id,
              installment_number, total_installments, original_amount,
              credit_card_id, statement_id, is_credit_card_statement,
              user_id, ck_modified_at, updated_at, created_by_uid,
              business_day_rule, unadjusted_date, series_period,
              uuid, import_batch_uuid
              ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }

        let uid = UIDUserDefaultsManager.shared.currentUserUID
        var results: [(localId: Int, uuid: String)] = []
        results.reserveCapacity(models.count)

        for (model, uuid) in zip(models, uuids) {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)

            let d = model.data
            sqlite3_bind_text(statement, 1, d.title, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(statement, 2, d.category, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(statement, 3, d.type, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(statement, 4, Int64(d.amount))
            sqlite3_bind_int64(statement, 5, Int64(d.dateTimestamp))
            sqlite3_bind_int64(statement, 6, Int64(d.budgetMonthDate))

            // Bindings 7-15 are the recurring/installment/card fields. An imported row is a plain
            // one-off, so these are expected to be nil — but they are bound from the model rather
            // than hardcoded, so this primitive stays honest about what it was handed. In particular
            // `parent_transaction_id` MUST stay NULL: a self-referencing parent is the convention
            // that flips `Transaction.mode` to `.recurring`, which would hand the row to the series
            // materializer and let it occupy a month slot belonging to a real series.
            bindOptionalBool(statement, 7, d.isRecurring)
            bindOptionalBool(statement, 8, d.hasInstallments)
            bindOptionalInt(statement, 9, d.parentTransactionId)
            bindOptionalInt(statement, 10, d.installmentNumber)
            bindOptionalInt(statement, 11, d.totalInstallments)
            bindOptionalInt(statement, 12, d.originalAmount)
            bindOptionalInt(statement, 13, d.creditCardId)
            bindOptionalInt(statement, 14, d.statementId)
            bindOptionalBool(statement, 15, d.isCreditCardStatement)

            if let uid { sqlite3_bind_text(statement, 16, uid, -1, SQLITE_TRANSIENT) }
            else { sqlite3_bind_null(statement, 16) }

            sqlite3_bind_int64(statement, 17, Int64(stampedAt))
            sqlite3_bind_int64(statement, 18, Int64(stampedAt))

            if let uid { sqlite3_bind_text(statement, 19, uid, -1, SQLITE_TRANSIENT) }
            else { sqlite3_bind_null(statement, 19) }

            sqlite3_bind_text(statement, 20, d.businessDayRule.rawValue, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(statement, 21, Int64(d.unadjustedDateTimestamp ?? d.dateTimestamp))
            sqlite3_bind_int64(statement, 22, Int64(d.seriesPeriod ?? d.budgetMonthDate))
            sqlite3_bind_text(statement, 23, uuid, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(statement, 24, importBatchUuid, -1, SQLITE_TRANSIENT)

            guard sqlite3_step(statement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
            results.append((localId: Int(sqlite3_last_insert_rowid(db)), uuid: uuid))
        }

        return results
    }

    private func bindOptionalBool(_ s: OpaquePointer?, _ idx: Int32, _ value: Bool?) {
        if let value { sqlite3_bind_int(s, idx, value ? 1 : 0) } else { sqlite3_bind_null(s, idx) }
    }

    private func bindOptionalInt(_ s: OpaquePointer?, _ idx: Int32, _ value: Int?) {
        if let value { sqlite3_bind_int64(s, idx, Int64(value)) } else { sqlite3_bind_null(s, idx) }
    }

    private func bindOptionalDate(_ s: OpaquePointer?, _ idx: Int32, _ value: Date?) {
        if let value { sqlite3_bind_int64(s, idx, Int64(value.timeIntervalSince1970)) }
        else { sqlite3_bind_null(s, idx) }
    }

    private func optionalDate(_ s: OpaquePointer?, _ idx: Int32) -> Date? {
        guard sqlite3_column_type(s, idx) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(s, idx)))
    }

    private func optionalText(_ s: OpaquePointer?, _ idx: Int32) -> String? {
        guard sqlite3_column_type(s, idx) != SQLITE_NULL,
              let c = sqlite3_column_text(s, idx) else { return nil }
        return String(cString: c)
    }

    // MARK: - Import batch records
    //
    // None of these call `SyncChangeTracker.markDirty()`. `ImportBatches` and `ImportBatchRows` are
    // not syncable tables, so a write here is not a local change the sync engine needs to hear about.

    /// The column list, shared by every read below so the decoder's indices stay in step with it.
    private static let importBatchColumns = """
        id, uuid, user_id, created_at, applied_at, finished_at, rolled_back_at,
        source_filename, file_hash, file_byte_count, bank_preset_id, column_mapping,
        rows_in_file, rows_selected, rows_inserted, rows_skipped, rows_failed, rows_removed,
        amount_total, date_min, date_max, status, schema_version, notes, rows_added
        """

    private func decodeImportBatch(_ s: OpaquePointer?) -> ImportBatch {
        ImportBatch(
            id: Int(sqlite3_column_int64(s, 0)),
            uuid: String(cString: sqlite3_column_text(s, 1)),
            userId: optionalText(s, 2),
            createdAt: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(s, 3))),
            appliedAt: optionalDate(s, 4),
            finishedAt: optionalDate(s, 5),
            rolledBackAt: optionalDate(s, 6),
            sourceFilename: String(cString: sqlite3_column_text(s, 7)),
            fileHash: String(cString: sqlite3_column_text(s, 8)),
            fileByteCount: Int(sqlite3_column_int64(s, 9)),
            bankPresetId: optionalText(s, 10),
            columnMapping: optionalText(s, 11) ?? "{}",
            rowsInFile: Int(sqlite3_column_int64(s, 12)),
            rowsSelected: Int(sqlite3_column_int64(s, 13)),
            rowsInserted: Int(sqlite3_column_int64(s, 14)),
            rowsSkipped: Int(sqlite3_column_int64(s, 15)),
            rowsFailed: Int(sqlite3_column_int64(s, 16)),
            rowsRemoved: Int(sqlite3_column_int64(s, 17)),
            amountTotal: Int(sqlite3_column_int64(s, 18)),
            dateMin: optionalDate(s, 19),
            dateMax: optionalDate(s, 20),
            // An unrecognised status means a newer build wrote it. Reading it as `.failed` keeps the
            // row visible and non-destructive rather than dropping it from history entirely.
            status: ImportBatchStatus(rawValue: optionalText(s, 21) ?? "") ?? .failed,
            schemaVersion: Int(sqlite3_column_int64(s, 22)),
            notes: optionalText(s, 23),
            rowsAdded: Int(sqlite3_column_int64(s, 24))
        )
    }

    @discardableResult
    func insertImportBatch(_ batch: ImportBatch) throws -> Int {
        guard isInitialized else { return 0 }
        let query = """
            INSERT INTO ImportBatches (
                uuid, user_id, created_at, applied_at, finished_at, rolled_back_at,
                source_filename, file_hash, file_byte_count, bank_preset_id, column_mapping,
                rows_in_file, rows_selected, rows_inserted, rows_skipped, rows_failed, rows_removed,
                amount_total, date_min, date_max, status, schema_version, notes, rows_added
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }

        sqlite3_bind_text(s, 1, batch.uuid, -1, SQLITE_TRANSIENT)
        if let uid = batch.userId { sqlite3_bind_text(s, 2, uid, -1, SQLITE_TRANSIENT) }
        else { sqlite3_bind_null(s, 2) }
        sqlite3_bind_int64(s, 3, Int64(batch.createdAt.timeIntervalSince1970))
        bindOptionalDate(s, 4, batch.appliedAt)
        bindOptionalDate(s, 5, batch.finishedAt)
        bindOptionalDate(s, 6, batch.rolledBackAt)
        sqlite3_bind_text(s, 7, batch.sourceFilename, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(s, 8, batch.fileHash, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(s, 9, Int64(batch.fileByteCount))
        if let p = batch.bankPresetId { sqlite3_bind_text(s, 10, p, -1, SQLITE_TRANSIENT) }
        else { sqlite3_bind_null(s, 10) }
        sqlite3_bind_text(s, 11, batch.columnMapping, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(s, 12, Int64(batch.rowsInFile))
        sqlite3_bind_int64(s, 13, Int64(batch.rowsSelected))
        sqlite3_bind_int64(s, 14, Int64(batch.rowsInserted))
        sqlite3_bind_int64(s, 15, Int64(batch.rowsSkipped))
        sqlite3_bind_int64(s, 16, Int64(batch.rowsFailed))
        sqlite3_bind_int64(s, 17, Int64(batch.rowsRemoved))
        sqlite3_bind_int64(s, 18, Int64(batch.amountTotal))
        bindOptionalDate(s, 19, batch.dateMin)
        bindOptionalDate(s, 20, batch.dateMax)
        sqlite3_bind_text(s, 21, batch.status.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(s, 22, Int64(batch.schemaVersion))
        if let n = batch.notes { sqlite3_bind_text(s, 23, n, -1, SQLITE_TRANSIENT) }
        else { sqlite3_bind_null(s, 23) }
        sqlite3_bind_int64(s, 24, Int64(batch.rowsAdded))

        guard sqlite3_step(s) == SQLITE_DONE else {
            throw DBError.stepFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_last_insert_rowid(db))
    }

    /// Rewrites every mutable field. Cheap (history is tens of rows) and it keeps callers from
    /// having to remember which subset of counters a given transition touches.
    func updateImportBatch(_ batch: ImportBatch) throws {
        guard isInitialized else { return }
        let query = """
            UPDATE ImportBatches SET
                applied_at = ?, finished_at = ?, rolled_back_at = ?,
                rows_in_file = ?, rows_selected = ?, rows_inserted = ?,
                rows_skipped = ?, rows_failed = ?, rows_removed = ?,
                amount_total = ?, date_min = ?, date_max = ?,
                status = ?, notes = ?, rows_added = ?
             WHERE uuid = ?;
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }

        bindOptionalDate(s, 1, batch.appliedAt)
        bindOptionalDate(s, 2, batch.finishedAt)
        bindOptionalDate(s, 3, batch.rolledBackAt)
        sqlite3_bind_int64(s, 4, Int64(batch.rowsInFile))
        sqlite3_bind_int64(s, 5, Int64(batch.rowsSelected))
        sqlite3_bind_int64(s, 6, Int64(batch.rowsInserted))
        sqlite3_bind_int64(s, 7, Int64(batch.rowsSkipped))
        sqlite3_bind_int64(s, 8, Int64(batch.rowsFailed))
        sqlite3_bind_int64(s, 9, Int64(batch.rowsRemoved))
        sqlite3_bind_int64(s, 10, Int64(batch.amountTotal))
        bindOptionalDate(s, 11, batch.dateMin)
        bindOptionalDate(s, 12, batch.dateMax)
        sqlite3_bind_text(s, 13, batch.status.rawValue, -1, SQLITE_TRANSIENT)
        if let n = batch.notes { sqlite3_bind_text(s, 14, n, -1, SQLITE_TRANSIENT) }
        else { sqlite3_bind_null(s, 14) }
        sqlite3_bind_int64(s, 15, Int64(batch.rowsAdded))
        sqlite3_bind_text(s, 16, batch.uuid, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(s) == SQLITE_DONE else {
            throw DBError.stepFailed(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    func fetchImportBatch(uuid: String) -> ImportBatch? {
        guard isInitialized else { return nil }
        var s: OpaquePointer?
        let query = "SELECT \(Self.importBatchColumns) FROM ImportBatches WHERE uuid = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, uuid, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return decodeImportBatch(s)
    }

    /// The history list. One indexed scan, no joins, and no per-row count over `Transactions` — a
    /// correlated subquery per batch is what turns a cheap list into a slow one.
    func fetchImportBatches(userId: String?, limit: Int = 100) -> [ImportBatch] {
        guard isInitialized else { return [] }
        var s: OpaquePointer?
        let scope = userId == nil ? "user_id IS NULL" : "user_id = ?"
        let query = """
            SELECT \(Self.importBatchColumns) FROM ImportBatches
             WHERE \(scope) ORDER BY created_at DESC LIMIT ?;
            """
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(s) }
        var idx: Int32 = 1
        if let userId { sqlite3_bind_text(s, idx, userId, -1, SQLITE_TRANSIENT); idx += 1 }
        sqlite3_bind_int64(s, idx, Int64(limit))

        var out: [ImportBatch] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(decodeImportBatch(s)) }
        return out
    }

    /// Batches in a state that means a write was interrupted, so they can be reconciled.
    func fetchInterruptedImportBatches(userId: String?) -> [ImportBatch] {
        fetchImportBatches(userId: userId, limit: 500)
            .filter { ImportBatchStatus.interrupted.contains($0.status) }
    }

    /// Prior imports of the same file, newest first — the "you already imported this" check.
    func fetchImportBatches(fileHash: String, userId: String?) -> [ImportBatch] {
        fetchImportBatches(userId: userId, limit: 500)
            .filter { $0.fileHash == fileHash && $0.status == .applied }
    }

    func recordImportBatchRows(_ rows: [ImportBatchRow]) throws {
        guard isInitialized, !rows.isEmpty else { return }
        let query = """
            INSERT OR REPLACE INTO ImportBatchRows
                (batch_uuid, transaction_uuid, source_line, row_fingerprint)
            VALUES (?, ?, ?, ?);
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        for row in rows {
            sqlite3_reset(s)
            sqlite3_clear_bindings(s)
            sqlite3_bind_text(s, 1, row.batchUuid, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(s, 2, row.transactionUuid, -1, SQLITE_TRANSIENT)
            bindOptionalInt(s, 3, row.sourceLine)
            sqlite3_bind_text(s, 4, row.rowFingerprint, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(s) == SQLITE_DONE else {
                throw DBError.stepFailed(message: String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    /// Every row fingerprint this user has ever imported, for the "already imported this row"
    /// dedupe tier. Excludes rolled-back batches: those rows are gone, so re-importing them is the
    /// user changing their mind, not a duplicate.
    func importedRowFingerprints(userId: String?) -> Set<String> {
        guard isInitialized else { return [] }
        let scope = userId == nil ? "b.user_id IS NULL" : "b.user_id = ?"
        let query = """
            SELECT r.row_fingerprint FROM ImportBatchRows r
              JOIN ImportBatches b ON b.uuid = r.batch_uuid
             WHERE \(scope)
               AND (b.status = 'applied'
                    -- B8: a failed or half-undone batch still counts for every row it left live,
                    -- so a retry after a failed apply cannot write the same row twice.
                    OR EXISTS (SELECT 1 FROM Transactions t
                                WHERE t.uuid = r.transaction_uuid
                                  AND (t.is_deleted IS NULL OR t.is_deleted = 0)));
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(s) }
        if let userId { sqlite3_bind_text(s, 1, userId, -1, SQLITE_TRANSIENT) }
        var out: Set<String> = []
        while sqlite3_step(s) == SQLITE_ROW {
            if let c = sqlite3_column_text(s, 0) { out.insert(String(cString: c)) }
        }
        return out
    }

    /// How many rows this batch created are still live. Detail-screen only.
    func liveTransactionCount(importBatchUuid: String) -> Int {
        guard isInitialized else { return 0 }
        let query = """
            SELECT COUNT(*) FROM Transactions
             WHERE import_batch_uuid = ? AND (is_deleted IS NULL OR is_deleted = 0);
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, importBatchUuid, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(s) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(s, 0))
    }

    /// Live rows of this batch the user can see: everything but the hidden parent of an
    /// installment series the import created. Undo-alert wording only; undo itself still removes
    /// every row `liveTransactionCount` counts.
    func liveVisibleTransactionCount(importBatchUuid: String) -> Int {
        guard isInitialized else { return 0 }
        let query = """
            SELECT COUNT(*) FROM Transactions
             WHERE import_batch_uuid = ? AND (is_deleted IS NULL OR is_deleted = 0)
               AND NOT (COALESCE(has_installments, 0) = 1 AND parent_transaction_id IS NULL);
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, importBatchUuid, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(s) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(s, 0))
    }

    /// The hidden installment parents a batch wrote, deleted ones included. The history detail
    /// leaves them out of "written", as it does of "still in your ledger".
    func hiddenParentCount(importBatchUuid: String) -> Int {
        guard isInitialized else { return 0 }
        let query = """
            SELECT COUNT(*) FROM Transactions
             WHERE import_batch_uuid = ?
               AND COALESCE(has_installments, 0) = 1 AND parent_transaction_id IS NULL;
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, importBatchUuid, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(s) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(s, 0))
    }

    /// The minimum a rollback needs to know about each row this batch created.
    struct ImportedRowState {
        let id: Int
        let uuid: String?
        let hasCKRecord: Bool
        let isDeleted: Bool
        let updatedAt: Int?
    }

    func fetchImportedRowStates(importBatchUuid: String) -> [ImportedRowState] {
        guard isInitialized else { return [] }
        let query = """
            SELECT id, uuid, ck_record_id, is_deleted, updated_at
              FROM Transactions WHERE import_batch_uuid = ?;
            """
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &s, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, importBatchUuid, -1, SQLITE_TRANSIENT)

        var out: [ImportedRowState] = []
        while sqlite3_step(s) == SQLITE_ROW {
            out.append(ImportedRowState(
                id: Int(sqlite3_column_int64(s, 0)),
                uuid: optionalText(s, 1),
                hasCKRecord: sqlite3_column_type(s, 2) != SQLITE_NULL,
                isDeleted: sqlite3_column_int(s, 3) == 1,
                updatedAt: sqlite3_column_type(s, 4) == SQLITE_NULL
                    ? nil : Int(sqlite3_column_int64(s, 4))
            ))
        }
        return out
    }

    /// Live transactions whose uuid belongs to a batch the user rolled back, and that still carry
    /// the batch's own stamp (`updated_at` equal to `applied_at`).
    ///
    /// The backstop for the one case a local rollback cannot cover on its own: a row that was
    /// mid-push when the undo ran, whose cloud copy therefore outlived it and comes back on the next
    /// full pull. `ImportBatchRows` is what makes the returning row recognisable — it survives the
    /// hard delete that removed the transaction.
    ///
    /// B18: only untouched rows are returned. A row the user edited after importing was KEPT on
    /// purpose by `.keepEdited`, and its `updated_at` no longer matches, so it is never swept.
    /// The caller deletes through `TransactionRepository`, so notifications and statements stay
    /// right. Cheap for everyone else: the guard is one indexed probe.
    func rolledBackImportOrphanIds() -> [Int] {
        guard isInitialized else { return [] }

        var probe: OpaquePointer?
        let probeQuery = "SELECT 1 FROM ImportBatches WHERE status = 'rolledBack' LIMIT 1;"
        guard sqlite3_prepare_v2(db, probeQuery, -1, &probe, nil) == SQLITE_OK else { return [] }
        let hasRolledBack = sqlite3_step(probe) == SQLITE_ROW
        sqlite3_finalize(probe)
        guard hasRolledBack else { return [] }

        return queryRows("""
            SELECT t.id AS id FROM Transactions t
              JOIN ImportBatchRows r ON r.transaction_uuid = t.uuid
              JOIN ImportBatches b ON b.uuid = r.batch_uuid
             WHERE b.status = 'rolledBack'
               AND (t.is_deleted IS NULL OR t.is_deleted = 0)
               AND b.applied_at IS NOT NULL
               AND t.updated_at = b.applied_at;
            """, []).compactMap { $0["id"] as? Int }
    }

    // MARK: - Foreign-currency income (1.7.0)

    /// Foreign-currency income. All nullable, no backfill: a NULL `fx_currency` is a normal row,
    /// exactly what every existing row already is. `amount` stays in the app currency, so no reader
    /// changes. Not gated on `user_version`, like `migrateBusinessDayColumns`.
    /// How many of the file's rows an import added (see `ImportBatch.rowsAdded`). 0 on batches
    /// written before this column, which read the fallback instead.
    private func migrateImportRowsAddedColumn() throws {
        try addColumnIfNotExists(table: "ImportBatches", column: "rows_added", definition: "INTEGER NOT NULL DEFAULT 0")
    }

    private func migrateForeignCurrencyColumns() throws {
        try addColumnIfNotExists(table: "Transactions", column: "fx_currency", definition: "TEXT")
        try addColumnIfNotExists(table: "Transactions", column: "fx_amount", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "fx_rate_micros", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "fx_rate_date", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "fx_locked_at", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "fx_entry_rate_micros", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "fx_entry_rate_date", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "fx_is_received", definition: "INTEGER")
        try addColumnIfNotExists(table: "Transactions", column: "fx_rate_source", definition: "TEXT")
        // Optional conversion fee in basis points (20 = 0.20%). NULL = none.
        try addColumnIfNotExists(table: "Transactions", column: "fx_fee_bps", definition: "INTEGER")
        // "Provider difference": app currency per 1 foreign unit, × 1,000,000 (R$ 0,05 → 50000).
        // NULL = none. Replaces the fee for new rows; old rows keep their fee.
        try addColumnIfNotExists(table: "Transactions", column: "fx_spread_micros", definition: "INTEGER")
        // The refresh and the lock pass both look for "foreign and not locked". Partial, so it is
        // one empty page for users who never use the feature.
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_tx_fx_unlocked
                ON Transactions(date) WHERE fx_currency IS NOT NULL AND fx_locked_at IS NULL;
            """, nil, nil, nil)
        // Local-only rate cache. Never synced: a rate is public data any device can fetch again.
        // `requested` is the day asked for ('latest' for the newest); `rate_date` is the provider's
        // answer date, which can be earlier.
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS FxRates (
                base        TEXT    NOT NULL,
                quote       TEXT    NOT NULL,
                requested   TEXT    NOT NULL,
                rate_date   TEXT    NOT NULL,
                rate_micros INTEGER NOT NULL,
                fetched_at  INTEGER NOT NULL,
                PRIMARY KEY (base, quote, requested)
            );
            """, nil, nil, nil)
        // 'market' (AwesomeAPI) or 'ecb' (Frankfurter fallback), and the market's quote time.
        try addColumnIfNotExists(table: "FxRates", column: "source", definition: "TEXT")
        try addColumnIfNotExists(table: "FxRates", column: "quoted_at", definition: "INTEGER")
    }

    private func bindForeign(_ foreign: ForeignAmount?, to statement: OpaquePointer?, from start: Int32) {
        func bindInt(_ index: Int32, _ value: Int?) {
            if let value = value { sqlite3_bind_int64(statement, index, Int64(value)) }
            else { sqlite3_bind_null(statement, index) }
        }
        guard let fx = foreign else {
            for offset in 0..<11 { sqlite3_bind_null(statement, start + Int32(offset)) }
            return
        }
        sqlite3_bind_text(statement, start, fx.currency, -1, SQLITE_TRANSIENT)
        bindInt(start + 1, fx.amount)
        bindInt(start + 2, fx.rateMicros)
        bindInt(start + 3, fx.rateDate)
        bindInt(start + 4, fx.lockedAt)
        bindInt(start + 5, fx.entryRateMicros)
        bindInt(start + 6, fx.entryRateDate)
        bindInt(start + 7, fx.isReceivedAmount ? 1 : nil)
        if let source = fx.rateSource {
            sqlite3_bind_text(statement, start + 8, source, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, start + 8)
        }
        bindInt(start + 9, (fx.feeBps ?? 0) > 0 ? fx.feeBps : nil)
        bindInt(start + 10, (fx.spreadMicros ?? 0) > 0 ? fx.spreadMicros : nil)
    }

    /// Every foreign row, keyed by local id. Small by construction: only income the user entered in
    /// another currency.
    func fetchForeignAmounts() -> [Int: ForeignAmount] {
        guard isInitialized else { return [:] }
        let query = """
            SELECT id, fx_currency, fx_amount, fx_rate_micros, fx_rate_date, fx_locked_at,
                   fx_entry_rate_micros, fx_entry_rate_date, fx_is_received, fx_rate_source,
                   fx_fee_bps, fx_spread_micros
            FROM Transactions WHERE fx_currency IS NOT NULL;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        func int(_ i: Int32) -> Int? {
            sqlite3_column_type(statement, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, i))
        }
        var result: [Int: ForeignAmount] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 1), let amount = int(2) else { continue }
            result[Int(sqlite3_column_int64(statement, 0))] = ForeignAmount(
                currency: String(cString: text), amount: amount,
                rateMicros: int(3), rateDate: int(4), lockedAt: int(5),
                entryRateMicros: int(6), entryRateDate: int(7),
                isReceivedAmount: int(8) == 1,
                rateSource: sqlite3_column_text(statement, 9).map { String(cString: $0) },
                feeBps: int(10), spreadMicros: int(11))
        }
        return result
    }

    /// Fills `Transaction.foreign` after any transaction query. One extra read of the (usually empty)
    /// foreign set, instead of adding eight columns to every SELECT in this file.
    func attachForeign(_ transactions: [Transaction]) -> [Transaction] {
        guard !transactions.isEmpty else { return transactions }
        let foreign = fetchForeignAmounts()
        guard !foreign.isEmpty else { return transactions }
        return transactions.map { tx in
            guard let id = tx.id, let fx = foreign[id] else { return tx }
            return tx.withForeign(fx)
        }
    }

    /// Writes the conversion of one row: its foreign columns and its app-currency `amount`, together.
    /// `foreign == nil` clears the columns (the row becomes an ordinary one).
    @discardableResult
    func updateForeign(transactionId: Int, foreign: ForeignAmount?, amount: Int) -> Bool {
        guard isInitialized else { return false }
        let query = """
            UPDATE Transactions
               SET fx_currency = ?, fx_amount = ?, fx_rate_micros = ?, fx_rate_date = ?,
                   fx_locked_at = ?, fx_entry_rate_micros = ?, fx_entry_rate_date = ?,
                   fx_is_received = ?, fx_rate_source = ?, fx_fee_bps = ?, fx_spread_micros = ?, amount = ?,
                   updated_at = ?,
                   sync_status = 'pending'
             WHERE id = ?;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            logError("[FX] prepare failed: \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        defer { sqlite3_finalize(statement) }
        bindForeign(foreign, to: statement, from: 1)
        sqlite3_bind_int64(statement, 12, Int64(amount))
        sqlite3_bind_int64(statement, 13, Int64(Date().timeIntervalSince1970))
        sqlite3_bind_int64(statement, 14, Int64(transactionId))
        guard sqlite3_step(statement) == SQLITE_DONE else {
            logError("[FX] update failed: \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        return true
    }

    func cachedFxRate(base: String, quote: String, requested: String) -> (quote: FxQuote, fetchedAt: Int)? {
        guard isInitialized else { return nil }
        let query = """
            SELECT rate_date, rate_micros, fetched_at, source, quoted_at FROM FxRates
             WHERE base = ? AND quote = ? AND requested = ?;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, base, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, quote, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, requested, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW, let date = sqlite3_column_text(statement, 0)
        else { return nil }
        let source = sqlite3_column_text(statement, 3)
            .flatMap { FxSource(rawValue: String(cString: $0)) } ?? .ecb
        let quotedAt = sqlite3_column_type(statement, 4) == SQLITE_NULL
            ? nil : Int(sqlite3_column_int64(statement, 4))
        return (
            FxQuote(base: base, quote: quote, date: String(cString: date),
                    rateMicros: Int(sqlite3_column_int64(statement, 1)),
                    source: source, quotedAt: quotedAt),
            Int(sqlite3_column_int64(statement, 2)))
    }

    func storeFxRate(_ quote: FxQuote, requested: String, fetchedAt: Int) {
        guard isInitialized else { return }
        let query = """
            INSERT OR REPLACE INTO FxRates
                (base, quote, requested, rate_date, rate_micros, fetched_at, source, quoted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, quote.base, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, quote.quote, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, requested, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 4, quote.date, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 5, Int64(quote.rateMicros))
        sqlite3_bind_int64(statement, 6, Int64(fetchedAt))
        sqlite3_bind_text(statement, 7, quote.source.rawValue, -1, SQLITE_TRANSIENT)
        if let quotedAt = quote.quotedAt {
            sqlite3_bind_int64(statement, 8, Int64(quotedAt))
        } else {
            sqlite3_bind_null(statement, 8)
        }
        sqlite3_step(statement)
    }

    // MARK: - Wallets (separate balances in another currency; docs/usd-wallet-plan.md §3)

    /// Additive and idempotent. Existing users see nothing until they create a wallet: the tables
    /// start empty and the new Transactions column is NULL on every row. Sync-shaped (uuid, ck_*,
    /// rev, sync_status) so the sync branch can add record types later without a rebuild.
    private func migrateWalletTables() throws {
        let sync = """
            user_id TEXT, created_at INTEGER, updated_at INTEGER, is_deleted INTEGER NOT NULL DEFAULT 0,
            ck_record_id TEXT, ck_modified_at INTEGER, ck_system_fields BLOB,
            sync_status TEXT DEFAULT 'pending', rev INTEGER NOT NULL DEFAULT 0, rev_device TEXT
            """
        let sql = """
            CREATE TABLE IF NOT EXISTS Wallets (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                uuid TEXT UNIQUE NOT NULL,
                name TEXT NOT NULL,
                currency TEXT NOT NULL,
                opening_balance_minor INTEGER NOT NULL DEFAULT 0,
                opening_date INTEGER NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                \(sync)
            );
            CREATE TABLE IF NOT EXISTS WalletEntries (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                uuid TEXT UNIQUE NOT NULL,
                wallet_uuid TEXT NOT NULL,
                kind TEXT NOT NULL,
                amount_minor INTEGER NOT NULL,
                date INTEGER NOT NULL,
                title TEXT,
                category TEXT,
                transfer_uuid TEXT,
                rate_micros INTEGER,
                counter_currency TEXT,
                counter_amount_minor INTEGER,
                \(sync)
            );
            CREATE INDEX IF NOT EXISTS idx_wallet_entries_wallet ON WalletEntries(wallet_uuid, date);
            CREATE INDEX IF NOT EXISTS idx_wallet_entries_transfer
                ON WalletEntries(transfer_uuid) WHERE transfer_uuid IS NOT NULL;
            CREATE TABLE IF NOT EXISTS CurrencyBudgets (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                uuid TEXT UNIQUE NOT NULL,
                currency TEXT NOT NULL,
                month_date INTEGER NOT NULL,
                amount INTEGER NOT NULL,
                \(sync)
            );
            CREATE TABLE IF NOT EXISTS CurrencyBudgetAllocations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                uuid TEXT UNIQUE NOT NULL,
                currency TEXT NOT NULL,
                month_date INTEGER NOT NULL,
                category_key TEXT NOT NULL,
                allocated_amount INTEGER NOT NULL,
                is_recurring INTEGER NOT NULL DEFAULT 1,
                \(sync)
            );
            CREATE INDEX IF NOT EXISTS idx_currency_alloc_month
                ON CurrencyBudgetAllocations(currency, month_date);
            """
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        // Per-account costs (defaults for each transfer) and the values one transfer used. Units match
        // the 1.7.0 FX columns: spread in micros per unit (`fx_spread_micros`), fee/IOF in basis points
        // (`fx_fee_bps`). Additive only: existing rows get 0 / NULL and behave as before.
        for (column, definition) in [
            ("cost_spread_micros", "INTEGER NOT NULL DEFAULT 0"), ("cost_fee_bps", "INTEGER NOT NULL DEFAULT 0"),
            ("cost_iof_bps", "INTEGER"), ("cost_fixed_fee_minor", "INTEGER NOT NULL DEFAULT 0"),
            ("cost_fixed_fee_currency", "TEXT"),
        ] {
            try addColumnIfNotExists(table: "Wallets", column: column, definition: definition)
        }
        for column in ["market_rate_micros", "cost_spread_micros", "cost_fee_bps", "cost_iof_bps",
                       "cost_fixed_fee_minor", "fee_main_minor", "iof_main_minor"] {
            try addColumnIfNotExists(table: "WalletEntries", column: column, definition: "INTEGER")
        }
        try addColumnIfNotExists(table: "WalletEntries", column: "cost_fixed_fee_currency", definition: "TEXT")
        // A part of a split income: the income's Transactions.id and the part in its currency.
        try addColumnIfNotExists(table: "WalletEntries", column: "split_of_tx_id", definition: "INTEGER")
        try addColumnIfNotExists(table: "WalletEntries", column: "split_source_minor", definition: "INTEGER")
        // Repeat, installments, card and the business-day rule on a wallet entry
        // (docs/wallet-series-plan.md §2). Additive only: NULL on every old row means a one-off entry
        // on its exact date, paid from the wallet, as before. uuid strings, no integer keys (sync-shaped).
        for (column, definition) in [
            ("series_uuid", "TEXT"), ("series_kind", "TEXT"), ("series_period", "INTEGER"),
            ("installment_number", "INTEGER"), ("total_installments", "INTEGER"),
            ("original_amount_minor", "INTEGER"), ("business_day_rule", "TEXT"), ("unadjusted_date", "INTEGER"),
            ("credit_card_uuid", "TEXT"), ("statement_uuid", "TEXT"),
            // A repeat that was stopped ("delete this and next"): the last month it keeps. The
            // top-up never makes months after it.
            ("series_end_period", "INTEGER"),
        ] {
            try addColumnIfNotExists(table: "WalletEntries", column: column, definition: definition)
        }
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_wallet_entries_series
                ON WalletEntries(series_uuid, series_period) WHERE series_uuid IS NOT NULL;
            CREATE INDEX IF NOT EXISTS idx_wallet_entries_statement
                ON WalletEntries(statement_uuid) WHERE statement_uuid IS NOT NULL;
            """, nil, nil, nil)
        // Family groups: a wallet row is personal (NULL) or one group's.
        for table in ["Wallets", "WalletEntries", "CurrencyBudgets", "CurrencyBudgetAllocations"] {
            try addColumnIfNotExists(table: table, column: "shared_group_id", definition: "TEXT")
            try addColumnIfNotExists(table: table, column: "created_by_uid", definition: "TEXT")
        }
        // One budget per plan and month in each space: a group, or one account's own. Without the
        // account, a second person on this phone wrote over the first one's amount. Looser than the
        // old indexes, so rows they accepted always fit.
        let spaceIndex = """
            DROP INDEX IF EXISTS idx_currency_budgets_month;
            DROP INDEX IF EXISTS idx_currency_budgets_space_month;
            CREATE UNIQUE INDEX IF NOT EXISTS idx_currency_budgets_owner_month
                ON CurrencyBudgets(\(Self.currencyBudgetOwner)) WHERE is_deleted = 0;
            """
        if sqlite3_exec(db, spaceIndex, nil, nil, nil) != SQLITE_OK {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        // The main-currency leg of a transfer. Set on that row only; NULL on every other row.
        try addColumnIfNotExists(table: "Transactions", column: "wallet_transfer_uuid", definition: "TEXT")
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_tx_wallet_transfer
                ON Transactions(wallet_transfer_uuid) WHERE wallet_transfer_uuid IS NOT NULL;
            """, nil, nil, nil)
        // One side of a transfer between a Personal and a family group (`FamilyTransferLink`). NULL on every other row.
        if sqlite3_exec(db, "SELECT family_transfer FROM Transactions LIMIT 0;", nil, nil, nil) != SQLITE_OK {
            try addColumnIfNotExists(table: "Transactions", column: "family_transfer", definition: "TEXT")
            adoptKeptGroupText(table: "Transactions", wire: "transactions", field: "family_transfer")
        }
        sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS idx_tx_family_transfer
                ON Transactions(shared_group_id) WHERE family_transfer IS NOT NULL;
            """, nil, nil, nil)
    }

    /// What makes a live CurrencyBudgets row unique. An upsert names it word for word.
    static let currencyBudgetOwner = """
        currency, month_date, IFNULL(shared_group_id, ''), \
        CASE WHEN shared_group_id IS NULL THEN IFNULL(user_id, '') ELSE '' END
        """

    /// How a repeating allocation repeats (`RepeatRule`, see `AllocationRepeat`). NULL: a one-month
    /// allocation or a plain monthly series, as before. No backfill, so nothing is marked for sync.
    private func migrateAllocationRepeatColumns() throws {
        for (table, wire) in [("BudgetAllocations", "budget_allocations"),
                              ("CurrencyBudgetAllocations", "currency_budget_allocations")] {
            let had = sqlite3_exec(db, "SELECT repeat_rule FROM \(table) LIMIT 0;", nil, nil, nil) == SQLITE_OK
            try addColumnIfNotExists(table: table, column: "repeat_rule", definition: "TEXT")
            if !had { adoptKeptGroupText(table: table, wire: wire, field: "repeat_rule") }
        }
    }

    /// User categories (2.0). One row per category per user; `key` is what `Transactions.category`
    /// and every `category_key` column already store, so the 27 defaults are seeded (per user, by
    /// `CategoryRepository.ensureBuiltIns`) with today's keys and no existing row changes. Rows are
    /// never hard-deleted (`is_deleted`), so a future sync has its tombstone.
    private func migrateCategoriesTable() throws {
        let sql = """
            CREATE TABLE IF NOT EXISTS Categories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                key TEXT NOT NULL,
                uuid TEXT NOT NULL,
                is_builtin INTEGER NOT NULL DEFAULT 0,
                name TEXT,
                name_language TEXT,
                icon_asset TEXT,
                color_index INTEGER,
                sort_order INTEGER NOT NULL DEFAULT 0,
                is_hidden INTEGER NOT NULL DEFAULT 0,
                user_id TEXT, created_at INTEGER, updated_at INTEGER, is_deleted INTEGER NOT NULL DEFAULT 0,
                ck_record_id TEXT, ck_modified_at INTEGER, ck_system_fields BLOB,
                sync_status TEXT DEFAULT 'pending', rev INTEGER NOT NULL DEFAULT 0, rev_device TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_alloc_category ON BudgetAllocations(category_key);
            """
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        // Never create the old (user, key) unique index again: once a group copy shares a key with a
        // personal row, that CREATE fails and the whole database stays closed (2026-12-14: A's app
        // opened empty). The (user, key, space) index below replaces it.
        // Family groups: a custom category is personal (NULL) or one group's copy. The group copy
        // keeps the key (rows point at it), so the key is unique per user AND space: a member's
        // personal row and the group copy of the same category live side by side.
        try addColumnIfNotExists(table: "Categories", column: "shared_group_id", definition: "TEXT")
        try addColumnIfNotExists(table: "Categories", column: "created_by_uid", definition: "TEXT")
        let spaceIndex = """
            DROP INDEX IF EXISTS idx_categories_user_key;
            CREATE UNIQUE INDEX IF NOT EXISTS idx_categories_user_space_key
                ON Categories(IFNULL(user_id, ''), key, IFNULL(shared_group_id, ''));
            CREATE INDEX IF NOT EXISTS idx_categories_group ON Categories(shared_group_id)
                WHERE shared_group_id IS NOT NULL;
            """
        if sqlite3_exec(db, spaceIndex, nil, nil, nil) != SQLITE_OK {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Family groups (2.0, docs/family-groups-build.md). One row per group and one per member, synced
    /// only in the group's own space (wire `groups` / `group_members`). `shared_group_id` is the
    /// group id on both, so the group space's row filter works as on every other group table.
    /// `FamilyGroupMembers`, not `GroupMembers`: that name belongs to the old 1.6.0 groups table,
    /// which has another shape and is left as it is. Additive and idempotent.
    private func createFamilyGroupTables() throws {
        let sql = """
            CREATE TABLE IF NOT EXISTS FamilyGroups (
                uuid TEXT PRIMARY KEY NOT NULL,
                name TEXT,
                currency TEXT,
                owner_uid TEXT,
                created_at INTEGER,
                is_deleted INTEGER NOT NULL DEFAULT 0,
                shared_group_id TEXT,
                user_id TEXT,
                ck_zone_owner TEXT,
                balance_offset INTEGER
            );
            CREATE TABLE IF NOT EXISTS FamilyGroupMembers (
                uuid TEXT PRIMARY KEY NOT NULL,
                uid TEXT,
                name TEXT,
                role TEXT,
                permissions TEXT,
                publishes INTEGER NOT NULL DEFAULT 0,
                device_ids TEXT,
                cloud_id TEXT,
                is_removed INTEGER NOT NULL DEFAULT 0,
                joined_at INTEGER,
                is_deleted INTEGER NOT NULL DEFAULT 0,
                shared_group_id TEXT,
                user_id TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_family_group_members_group ON FamilyGroupMembers(shared_group_id);
            """
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
        }
        // Added after the first group builds: the owner's adjusted balance of the group.
        let columns = sqlite3_exec(db, "SELECT balance_offset FROM FamilyGroups LIMIT 0;", nil, nil, nil)
        if columns != SQLITE_OK {
            if sqlite3_exec(db, "ALTER TABLE FamilyGroups ADD COLUMN balance_offset INTEGER;", nil, nil, nil) != SQLITE_OK {
                throw DBError.prepareFailed(message: String(cString: sqlite3_errmsg(db)))
            }
            adoptKeptGroupBalances()
        }
        // Moving a group from iCloud to Google Drive (2026-12-14): the owner puts the Drive invite on
        // the group row; each member asks for access with their Google email and says when their
        // phone syncs with Drive. All travel in the group space only.
        try addColumnIfNotExists(table: "FamilyGroups", column: "moved_to", definition: "TEXT")
        try addColumnIfNotExists(table: "FamilyGroupMembers", column: "move_account", definition: "TEXT")
        try addColumnIfNotExists(table: "FamilyGroupMembers", column: "moved_for", definition: "TEXT")
        // End-to-end encrypted group notices (2026-12-15, `GroupNoticeData`): the owner puts the
        // group's notice key on the group row; each member puts their phones' push addresses on
        // their own member row. A build without the columns kept them in `SyncExtraFields`.
        for (table, wire, field) in [("FamilyGroups", "groups", "notice_key"),
                                     ("FamilyGroupMembers", "group_members", "push_tokens"),
                                     // Private family sharing (`FamilyParts`).
                                     ("FamilyGroupMembers", "group_members", "access"),
                                     ("FamilyGroupMembers", "group_members", "place"),
                                     // Money between a Personal and the group (`FamilyMoney`).
                                     ("FamilyGroupMembers", "group_members", "family_notes"),
                                     ("FamilyGroupMembers", "group_members", "family_share"),
                                     ("FamilyGroups", "groups", "part_view"),
                                     ("FamilyGroups", "groups", "family_visibility"),
                                     // The Google Drive copy of an iCloud group (`GroupDriveCopy`).
                                     ("FamilyGroups", "groups", "also_in"),
                                     // Each phone's public signing key (`GroupDeviceKeys`).
                                     ("FamilyGroupMembers", "group_members", "device_keys")] {
            let had = sqlite3_exec(db, "SELECT \(field) FROM \(table) LIMIT 0;", nil, nil, nil) == SQLITE_OK
            try addColumnIfNotExists(table: table, column: field, definition: "TEXT")
            if !had { adoptKeptGroupText(table: table, wire: wire, field: field) }
        }
        // Each member's small profile photo (`GroupMemberPhotos`). A build without the column refused the
        // other members' photos (`GroupChangeGuard`) and moved its pull position past them, so every
        // group is read once more from the start. The table may not exist yet: nothing to forget.
        if sqlite3_exec(db, "SELECT photo FROM FamilyGroupMembers LIMIT 0;", nil, nil, nil) != SQLITE_OK {
            try addColumnIfNotExists(table: "FamilyGroupMembers", column: "photo", definition: "TEXT")
            adoptKeptGroupText(table: "FamilyGroupMembers", wire: "group_members", field: "photo")
            sqlite3_exec(db, "DELETE FROM SyncState WHERE key LIKE 'sync_pull_token@%:group:%';", nil, nil, nil)
        }
    }

    /// A build without the column kept a synced `balance_offset` aside in `SyncExtraFields`. Move it
    /// into the column, or the balance stays wrong until the owner changes it again. The value is
    /// stored as a one-item JSON list (`[500]`); its clock is already in `SyncFieldState`. Runs
    /// before the triggers know the column, so nothing is stamped. No such table: nothing to move.
    private func adoptKeptGroupBalances() {
        let kept = "FROM SyncExtraFields e WHERE e.tbl = 'groups' AND e.field = 'balance_offset'"
        sqlite3_exec(db, """
            UPDATE FamilyGroups
               SET balance_offset = (SELECT CAST(trim(e.value, '[]') AS INTEGER) \(kept) AND e.uuid = FamilyGroups.uuid)
             WHERE EXISTS (SELECT 1 \(kept) AND e.uuid = FamilyGroups.uuid);
            DELETE FROM SyncExtraFields WHERE tbl = 'groups' AND field = 'balance_offset';
            """, nil, nil, nil)
    }

    /// Moves a text field that a build without its column kept in `SyncExtraFields` (a one-item
    /// JSON list, `["…"]`) into the new column. Runs during the migration, before the clock
    /// triggers know the column, so nothing is stamped (the clock is already in `SyncFieldState`).
    private func adoptKeptGroupText(table: String, wire: String, field: String) {
        let kept = "FROM SyncExtraFields e WHERE e.tbl = '\(wire)' AND e.field = '\(field)'"
        sqlite3_exec(db, """
            UPDATE \(table)
               SET \(field) = (SELECT json_extract(e.value, '$[0]') \(kept) AND e.uuid = \(table).uuid)
             WHERE EXISTS (SELECT 1 \(kept) AND e.uuid = \(table).uuid);
            DELETE FROM SyncExtraFields WHERE tbl = '\(wire)' AND field = '\(field)';
            """, nil, nil, nil)
    }

    /// Ids of the main-currency legs of wallet transfers. They move money between the user's own
    /// balances, so they count in the balance but never as spending (see
    /// `TransactionRepository.statementPaymentDebitIds`).
    func walletTransferLegIds() -> Set<Int> {
        guard isInitialized else { return [] }
        let rows = queryRows("""
            SELECT id FROM Transactions
             WHERE wallet_transfer_uuid IS NOT NULL AND (is_deleted IS NULL OR is_deleted = 0);
            """, [])
        return Set(rows.compactMap { $0["id"] as? Int })
    }

    /// Rows the last write statement on this connection changed.
    var lastChangeCount: Int { Int(sqlite3_changes(db)) }

    /// Rows changed on this connection since it opened: the same number means nothing was written.
    var totalChangeCount: Int { Int(sqlite3_total_changes(db)) }

    /// True when a row of `table` (live or a tombstone) already holds `uuid`.
    func uuidIsHeld(_ uuid: String, in table: String) -> Bool {
        !queryRows("SELECT 1 AS held FROM " + table + " WHERE uuid = ? LIMIT 1;", [uuid]).isEmpty
    }

    /// Runs one write statement with ordered bindings (Int, Int64, Double, Bool, String, Data, nil).
    @discardableResult
    func runStatement(_ sql: String, _ bindings: [Any?]) -> Bool {
        guard isInitialized else { return false }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logError("[DB] prepare failed: \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        defer { sqlite3_finalize(statement) }
        bind(bindings, to: statement)
        let ok = sqlite3_step(statement) == SQLITE_DONE
        if !ok { logError("[DB] step failed: \(String(cString: sqlite3_errmsg(db)))") }
        return ok
    }

    /// Runs one read query; each row is a column-name dictionary (INTEGER → Int, REAL → Double,
    /// TEXT → String; NULL columns are left out).
    func queryRows(_ sql: String, _ bindings: [Any?]) -> [[String: Any]] {
        guard isInitialized else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logError("[DB] prepare failed: \(String(cString: sqlite3_errmsg(db)))")
            return []
        }
        defer { sqlite3_finalize(statement) }
        bind(bindings, to: statement)
        var rows: [[String: Any]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, i))
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(statement, i))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, i)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, i))
                default: break
                }
            }
            rows.append(row)
        }
        return rows
    }

    private func bind(_ bindings: [Any?], to statement: OpaquePointer?) {
        for (index, value) in bindings.enumerated() {
            let col = Int32(index + 1)
            switch value {
            case let v as Int: sqlite3_bind_int64(statement, col, Int64(v))
            case let v as Int64: sqlite3_bind_int64(statement, col, v)
            case let v as Bool: sqlite3_bind_int64(statement, col, v ? 1 : 0)
            case let v as Double: sqlite3_bind_double(statement, col, v)
            case let v as String: sqlite3_bind_text(statement, col, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_null(statement, col)
            }
        }
    }

    // MARK: - Sync field clocks (plan step 3a)

    /// Creates the clock tables and the clock triggers (see `SyncFieldClocks`). Runs on each launch.
    ///
    /// The triggers are rebuilt only when their SQL changed or one of them is missing. The device id
    /// is written on every launch, so a database restored from a backup or copied from another
    /// phone stamps this install's id, and `applying` goes back to 0 after a crash mid-apply.
    /// A month of a repeating series or an installment gets its parent's uuid in the same write that
    /// sets its parent id. It used to be filled up to seconds later, so the first push had no link:
    /// the other phones saw 37 separate new transactions and made their own months as well
    /// (duplicates). Not during an inbound apply: the cloud gives the uuid there.
    static let parentUuidFillSQL = """
        DROP TRIGGER IF EXISTS trg_tx_parent_uuid_ins;
        CREATE TRIGGER trg_tx_parent_uuid_ins AFTER INSERT ON Transactions
        WHEN NEW.parent_transaction_id IS NOT NULL AND NEW.parent_transaction_uuid IS NULL
             AND IFNULL((SELECT applying FROM SyncClock WHERE id = 1), 0) = 0
        BEGIN
            UPDATE Transactions SET parent_transaction_uuid =
                (SELECT p.uuid FROM Transactions p WHERE p.id = NEW.parent_transaction_id)
             WHERE id = NEW.id;
        END;
        DROP TRIGGER IF EXISTS trg_tx_parent_uuid_upd;
        CREATE TRIGGER trg_tx_parent_uuid_upd AFTER UPDATE OF parent_transaction_id ON Transactions
        WHEN NEW.parent_transaction_id IS NOT NULL
             AND NEW.parent_transaction_id IS NOT OLD.parent_transaction_id
             AND NEW.parent_transaction_uuid IS OLD.parent_transaction_uuid
             AND IFNULL((SELECT applying FROM SyncClock WHERE id = 1), 0) = 0
        BEGIN
            UPDATE Transactions SET parent_transaction_uuid =
                (SELECT p.uuid FROM Transactions p WHERE p.id = NEW.parent_transaction_id)
             WHERE id = NEW.id;
        END;
        DROP TRIGGER IF EXISTS trg_alloc_parent_uuid_ins;
        CREATE TRIGGER trg_alloc_parent_uuid_ins AFTER INSERT ON BudgetAllocations
        WHEN NEW.parent_allocation_id IS NOT NULL AND NEW.parent_allocation_uuid IS NULL
             AND IFNULL((SELECT applying FROM SyncClock WHERE id = 1), 0) = 0
        BEGIN
            UPDATE BudgetAllocations SET parent_allocation_uuid =
                (SELECT p.uuid FROM BudgetAllocations p WHERE p.id = NEW.parent_allocation_id)
             WHERE id = NEW.id;
        END;
        """

    private func installParentUuidFill() {
        if sqlite3_exec(db, Self.parentUuidFillSQL, nil, nil, nil) != SQLITE_OK {
            logError("[Series] Parent uuid fill not installed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    /// The local change timeline of group transactions (`GroupChangeLog`). After the clock tables.
    private func installDeleteActCounting() {
        for table in SyncFieldClocks.tables {
            let sql = DeleteAct.countingSQL(for: table, columns: columnNames(of: table.local))
            guard !sql.isEmpty else { continue }
            if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
                logError("[Sync] Delete counting for \(table.local) not installed: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    private func installGroupChangeLog() {
        if sqlite3_exec(db, GroupChangeLog.installSQL, nil, nil, nil) != SQLITE_OK {
            logError("[Groups] Change log not installed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    private func installSyncFieldClocks() {
        guard sqlite3_exec(db, SyncFieldClocks.createTablesSQL, nil, nil, nil) == SQLITE_OK else {
            logError("[Sync] Could not create the clock tables: \(String(cString: sqlite3_errmsg(db)))")
            return
        }
        runStatement("UPDATE SyncClock SET device = ?, applying = 0 WHERE id = 1;", [syncDeviceId])

        let triggerSQL = SyncFieldClocks.tables.map { table in
            SyncFieldClocks.triggersSQL(for: table, existingColumns: columnNames(of: table.local))
        }.joined(separator: "\n")
        let wantedHash = SyncFieldClocks.stableHash(triggerSQL)
        let storedHash = queryRows("SELECT value FROM SyncState WHERE key = 'clock_triggers_hash';", [])
            .first?["value"] as? String
        let wantedNames = SyncFieldClocks.tables.flatMap(SyncFieldClocks.triggerNames(for:))
        let existingNames = Set(queryRows("SELECT name FROM sqlite_master WHERE type = 'trigger';", [])
            .compactMap { $0["name"] as? String })
        if storedHash == wantedHash && wantedNames.allSatisfy(existingNames.contains) { return }

        let sql = """
            BEGIN IMMEDIATE;
            \(triggerSQL)
            INSERT OR REPLACE INTO SyncState (key, value) VALUES ('clock_triggers_hash', '\(wantedHash)');
            COMMIT;
            """
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            logError("[Sync] Could not create the clock triggers: \(String(cString: sqlite3_errmsg(db)))")
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
        }
        for table in SyncFieldClocks.tables {
            let missing = Set(table.columns).subtracting(columnNames(of: table.local))
            if !missing.isEmpty {
                logError("[Sync] \(table.local) has no column \(missing.sorted()); those fields get no clock")
            }
        }
    }

    private func columnNames(of table: String) -> Set<String> {
        Set(queryRows("SELECT name FROM pragma_table_info(?);", [table]).compactMap { $0["name"] as? String })
    }

    private func addColumnIfNotExists(table: String, column: String, definition: String) throws {
        let checkQuery = "PRAGMA table_info(\(table));"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, checkQuery, -1, &statement, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw DBError.prepareFailed(message: msg)
        }
        defer { sqlite3_finalize(statement) }

        var existingColumns: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columnName = String(cString: sqlite3_column_text(statement, 1))
            existingColumns.insert(columnName)
        }

        if !existingColumns.contains(column) {
            let alterQuery = "ALTER TABLE \(table) ADD COLUMN \(column) \(definition);"
            var alterStatement: OpaquePointer?
            guard sqlite3_prepare_v2(db, alterQuery, -1, &alterStatement, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.prepareFailed(message: msg)
            }
            defer { sqlite3_finalize(alterStatement) }
            guard sqlite3_step(alterStatement) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                throw DBError.stepFailed(message: msg)
            }
        }
    }
}
