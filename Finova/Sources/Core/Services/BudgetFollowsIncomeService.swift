//
//  BudgetFollowsIncomeService.swift
//  Finova
//
//  "Budget follows income": when on, a month's budget is that month's income × a percent.
//
//  The budgets it sets are ordinary rows in `Budgets`, so every reader (dashboard card, ledger,
//  budget history, balance warnings) sees them with no change. The service only keeps those rows
//  in step with income: it recomputes on every `.transactionDataChanged` (add, edit, delete,
//  recurring top-up, fx rate refresh and fx lock all post it) and when the dashboard refreshes.
//
//  Rules (Arthur, 2026-11-26):
//  - One global switch and one percent (default 100).
//  - It applies from the month it was turned on; past months only if the user picked that.
//  - A single month can opt out: it then keeps a fixed budget, typed as before.
//  - A month with no income gets a budget of 0.
//  - Turning it off leaves the rows as they are (they become fixed budgets).
//  - One month can follow on its own, with the switch off or before its start month (Arthur,
//    2026-12-26): saving a month with "Use income" links it to 100% of its income.
//  - Months saved from income before links existed are linked once, without a new save: their
//    budget equals their income to the cent (`linkMonthsSavedFromIncome`). Not for a user who
//    turned the switch off.
//  - A linked month whose budget was changed elsewhere (typed on another device, a restore) is
//    unlinked, never written over.
//

import Foundation

final class BudgetFollowsIncomeService {
    static let shared = BudgetFollowsIncomeService()

    // MARK: - Settings (per signed-in user)

    struct Settings: Equatable {
        var isEnabled = false
        /// Whole percent of income, e.g. 80 for 80%.
        var percent = 100
        /// First month anchor it applies to.
        var startMonth = 0
        /// Months that keep a fixed budget while the switch is on.
        var optedOutMonths: Set<Int> = []
        /// Months linked to their income one by one (at 100%), whatever the switch says.
        var linkedMonths: Set<Int> = []

        /// Whether the switch itself covers this month.
        func switchCovers(_ month: Int) -> Bool {
            isEnabled && month >= startMonth && !optedOutMonths.contains(month)
        }
        /// The percent of income this month's budget gets.
        func percent(forMonth month: Int) -> Int { linkedMonths.contains(month) ? 100 : percent }
    }

    static let percentRange = 1...200

    private let defaults: UserDefaults
    private let budgetRepo: BudgetRepository
    private let transactionRepo: TransactionRepository
    private let db: DBHelper
    /// Which user's settings to read; injectable for tests.
    private let userKey: () -> String

    init(
        defaults: UserDefaults = .standard,
        budgetRepo: BudgetRepository = BudgetRepository(),
        transactionRepo: TransactionRepository = TransactionRepository(),
        db: DBHelper = .shared,
        userKey: @escaping () -> String = { UIDUserDefaultsManager.shared.currentUserUID ?? "local" }
    ) {
        self.defaults = defaults
        self.budgetRepo = budgetRepo
        self.transactionRepo = transactionRepo
        self.db = db
        self.userKey = userKey
    }

    private func key(_ name: String) -> String { "budgetFollowsIncome.\(name).\(userKey())" }

    /// Linked months are kept per space: a month linked in a group must not write over the same
    /// month of the personal space, or the other way round.
    private var linkedKey: String {
        spaceKey("linked")
    }

    private func spaceKey(_ name: String) -> String {
        key(name) + (transactionRepo.scope.groupId.map { ".\($0)" } ?? "")
    }

    /// The budget each linked month had after the last recompute, by month anchor.
    private var linkedAmounts: [Int: Int] {
        get {
            let stored = defaults.dictionary(forKey: spaceKey("linkedAmounts")) as? [String: Int] ?? [:]
            return stored.reduce(into: [:]) { out, entry in Int(entry.key).map { out[$0] = entry.value } }
        }
        set {
            defaults.set(
                Dictionary(uniqueKeysWithValues: newValue.map { (String($0.key), $0.value) }),
                forKey: spaceKey("linkedAmounts"))
        }
    }

    /// Whether this space's older months were already looked at (`linkMonthsSavedFromIncome`).
    private var didLinkOlderMonths: Bool {
        get { defaults.bool(forKey: spaceKey("didLinkOlderMonths")) }
        set { defaults.set(newValue, forKey: spaceKey("didLinkOlderMonths")) }
    }

    var settings: Settings {
        get {
            var s = Settings()
            s.isEnabled = defaults.bool(forKey: key("enabled"))
            let percent = defaults.integer(forKey: key("percent"))
            s.percent = Self.percentRange.contains(percent) ? percent : 100
            s.startMonth = defaults.integer(forKey: key("startMonth"))
            s.optedOutMonths = Set((defaults.array(forKey: key("optedOut")) as? [Int]) ?? [])
            s.linkedMonths = Set((defaults.array(forKey: linkedKey) as? [Int]) ?? [])
            return s
        }
        set {
            defaults.set(newValue.isEnabled, forKey: key("enabled"))
            defaults.set(min(max(newValue.percent, Self.percentRange.lowerBound), Self.percentRange.upperBound),
                         forKey: key("percent"))
            defaults.set(newValue.startMonth, forKey: key("startMonth"))
            defaults.set(newValue.optedOutMonths.sorted(), forKey: key("optedOut"))
            defaults.set(newValue.linkedMonths.sorted(), forKey: linkedKey)
        }
    }

    // MARK: - Observing

    private var isObserving = false
    private var isRecomputing = false
    private let lock = NSRecursiveLock()

    /// Call once at launch. Recomputes on every transaction change, on the posting thread, so the
    /// new budgets are in place before the screens that react to the same notice reload.
    func start() {
        guard !isObserving else { return }
        isObserving = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(transactionsChanged), name: .transactionDataChanged, object: nil)
    }

    /// Stops observing (tests use their own instance).
    func stop() {
        NotificationCenter.default.removeObserver(self, name: .transactionDataChanged, object: nil)
        isObserving = false
    }

    @objc private func transactionsChanged() {
        #if DEMO
        guard !DemoSeedGenerator.isSeeding else { return }
        #endif
        recomputeIfEnabled()
    }

    // MARK: - Public actions

    /// Turns the switch on. `includePastMonths` also applies it to every earlier month with income.
    func enable(percent: Int, includePastMonths: Bool, today: Date = Date()) {
        var s = settings
        s.isEnabled = true
        s.percent = percent
        let current = today.monthAnchor
        s.startMonth = includePastMonths
            ? min(current, countedIncome().map(\.budgetMonthDate).min() ?? current)
            : current
        // Months typed by hand before keep their opt-out only from here on.
        s.optedOutMonths = s.optedOutMonths.filter { $0 >= s.startMonth }
        // The switch, with its percent, takes over the months it covers.
        s.linkedMonths = s.linkedMonths.filter { !s.switchCovers($0) }
        settings = s
        didLinkOlderMonths = true
        recomputeIfEnabled(today: today)
    }

    /// Turns the switch off. The budgets already written stay, as fixed budgets.
    func disable() {
        var s = settings
        s.isEnabled = false
        settings = s
        // The rows it leaves equal their income, but the user just asked for fixed budgets.
        didLinkOlderMonths = true
    }

    func setPercent(_ percent: Int) {
        var s = settings
        s.percent = percent
        settings = s
        recomputeIfEnabled()
    }

    /// The month keeps a fixed budget (the user typed one, or deleted its budget).
    func optOut(month: Int) {
        var s = settings
        s.linkedMonths.remove(month)
        if s.isEnabled { s.optedOutMonths.insert(month) }
        settings = s
    }

    /// Links one month to its income: its budget changes each time that income changes.
    func link(month: Int) {
        var s = settings
        s.linkedMonths.insert(month)
        s.optedOutMonths.remove(month)
        settings = s
        linkedAmounts[month] = nil  // the user asked for income: nothing older to protect
        recomputeIfEnabled()
    }

    /// The month follows income again.
    func optIn(month: Int) {
        var s = settings
        s.optedOutMonths.remove(month)
        s.linkedMonths.remove(month)
        settings = s
        recomputeIfEnabled()
    }

    /// Whether this month's budget is set from income right now. It matches the months `targets`
    /// writes: a past month with no income keeps its old budget, and so does a month after both
    /// this month and the last month with income. Neither counts as following.
    func follows(month: Int, today: Date = Date()) -> Bool {
        let s = settings
        guard s.linkedMonths.contains(month) || s.switchCovers(month) else { return false }
        lock.lock()
        let byMonth = lastIncomeByMonth
        lock.unlock()
        return Self.follows(month: month, incomeByMonth: byMonth, currentMonth: today.monthAnchor)
    }

    /// The month-range part of `follows(month:)`, kept the same as the range `targets` covers.
    static func follows(month: Int, incomeByMonth: [Int: Int], currentMonth: Int) -> Bool {
        if month < currentMonth { return (incomeByMonth[month] ?? 0) > 0 }
        let lastMonth = max(currentMonth, incomeByMonth.keys.max() ?? currentMonth)
        return month <= lastMonth
    }

    /// Income per month from the last recompute, for `follows(month:)`.
    private var lastIncomeByMonth: [Int: Int] = [:]

    // MARK: - Recompute

    /// Brings every following month's budget in line with its income. Returns the months changed.
    @discardableResult
    func recomputeIfEnabled(today: Date = Date()) -> [Int] {
        var s = settings
        guard s.isEnabled || !s.linkedMonths.isEmpty || !didLinkOlderMonths else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard !isRecomputing else { return [] }
        isRecomputing = true
        defer { isRecomputing = false }

        // The repository caches rows across the process; read what was just written.
        TransactionRepository.invalidateCache()
        let income = countedIncome()
        let outflow = walletTransfersOutByMonth()
        lastIncomeByMonth = WalletService.netAvailable(inflow: Self.incomeByMonth(income), outflow: outflow)
        let existing = Dictionary(
            budgetRepo.fetchBudgets().map { ($0.monthDate, $0.amount) }, uniquingKeysWith: { a, _ in a })
        linkMonthsSavedFromIncome(&s, existing: existing, income: lastIncomeByMonth)
        unlinkMonthsChangedElsewhere(&s, existing: existing, income: lastIncomeByMonth)
        let targets = Self.targets(
            income: income, settings: s, existing: existing, currentMonth: today.monthAnchor,
            outflowsByMonth: outflow)
        guard !targets.isEmpty else {
            rememberLinkedAmounts(s, budgets: existing)
            return []
        }

        do {
            try budgetRepo.setBudgetAmounts(targets)
        } catch {
            logError("[BudgetFollowsIncome] Could not write budgets: \(error)")
            return []
        }
        rememberLinkedAmounts(s, budgets: existing.merging(targets) { _, new in new })
        // Balance warnings read budgets; re-check them with the new values.
        DispatchQueue.global(qos: .utility).async {
            BalanceMonitorManager.shared.forceTriggerBalanceMonitoring()
        }
        return targets.keys.sorted()
    }

    /// Once per space: links the months whose budget is their income to the cent. No amount changes
    /// here. It waits until the space has budgets and income, so an empty first launch does not use
    /// up the one time.
    private func linkMonthsSavedFromIncome(_ s: inout Settings, existing: [Int: Int], income: [Int: Int]) {
        guard !didLinkOlderMonths, !existing.isEmpty, !income.isEmpty else { return }
        didLinkOlderMonths = true
        let saved = Self.monthsSavedFromIncome(existing: existing, income: income, settings: s)
        guard !saved.isEmpty else { return }
        s.linkedMonths.formUnion(saved)
        settings = s
    }

    static func monthsSavedFromIncome(existing: [Int: Int], income: [Int: Int], settings s: Settings) -> Set<Int> {
        // Turned off after being used (`enable` always sets the start month): the user chose fixed
        // budgets, so nothing starts to follow again on its own (Arthur, 2026-12-26).
        guard s.isEnabled || s.startMonth == 0 else { return [] }
        return Set(existing.filter { month, amount in
            // An opted-out month was typed by hand: it stays fixed.
            amount > 0 && income[month] == amount && !s.switchCovers(month) && !s.optedOutMonths.contains(month)
        }.keys)
    }

    /// A linked month that no longer holds what the last recompute left, nor its income, was set by
    /// something else: that amount stays.
    private func unlinkMonthsChangedElsewhere(_ s: inout Settings, existing: [Int: Int], income: [Int: Int]) {
        let last = linkedAmounts
        let changed = s.linkedMonths.filter { month in
            guard let left = last[month] else { return false }
            return existing[month] != left
                && existing[month] != Self.budget(income: income[month] ?? 0, percent: s.percent(forMonth: month))
        }
        guard !changed.isEmpty else { return }
        s.linkedMonths.subtract(changed)
        if s.isEnabled { s.optedOutMonths.formUnion(changed) }
        settings = s
    }

    private func rememberLinkedAmounts(_ s: Settings, budgets: [Int: Int]) {
        let amounts = budgets.filter { s.linkedMonths.contains($0.key) }
        if linkedAmounts != amounts { linkedAmounts = amounts }
    }

    // MARK: - Pure rules (unit tested in BudgetFollowsIncomeTests)

    /// `income × percent`, rounded half up to whole minor units.
    static func budget(income: Int, percent: Int) -> Int {
        guard income > 0, percent > 0 else { return 0 }
        return (income * percent + 50) / 100
    }

    /// Income per month anchor from rows already filtered by `isCountedIncome`.
    static func incomeByMonth(_ rows: [Transaction]) -> [Int: Int] {
        rows.reduce(into: [:]) { $0[$1.budgetMonthDate, default: 0] += $1.amount }
    }

    /// Money that came in during a month. Card rows are left out (a card refund is not money
    /// received), and so are rows that only balance another row: the credit side of a statement
    /// payment, cancellation refunds and early-payment settlements. A foreign-currency income
    /// counts with its reais `amount`.
    static func isCountedIncome(_ tx: Transaction, excludedIds: Set<Int>) -> Bool {
        guard tx.type == .income, tx.creditCardId == nil else { return false }
        if let id = tx.id, excludedIds.contains(id) { return false }
        return true
    }

    /// The budget each following month must have, only for months whose stored value differs.
    /// Covers every month from the start through the later of this month and the last month with
    /// income. A current or future month with no income gets 0; a PAST month with no income is
    /// left as it is (its old budget stays, or it stays empty).
    ///
    /// `outflowsByMonth`: reais sent to wallets (Q4 = (b), docs/usd-wallet-plan.md §5). They lower
    /// the money available that month; a negative month carries into the next. Reais received from
    /// a wallet are already in `rows` (an income row). Empty for users with no wallet: no change.
    static func targets(
        income rows: [Transaction], settings s: Settings, existing: [Int: Int], currentMonth: Int,
        outflowsByMonth: [Int: Int] = [:]
    ) -> [Int: Int] {
        guard s.isEnabled || !s.linkedMonths.isEmpty else { return [:] }
        let byMonth = WalletService.netAvailable(inflow: incomeByMonth(rows), outflow: outflowsByMonth)
        let lastMonth = max(currentMonth, byMonth.keys.max() ?? currentMonth)
        let start = s.startMonth > 0 ? s.startMonth : currentMonth
        var out: [Int: Int] = [:]
        let covered = s.isEnabled
            ? BudgetsViewModel.monthAnchors(from: start, through: lastMonth).filter { !s.optedOutMonths.contains($0) }
            : []
        for month in s.linkedMonths.union(covered) {
            let income = byMonth[month] ?? 0
            if month < currentMonth, income <= 0 { continue }
            let target = budget(income: income, percent: s.percent(forMonth: month))
            if existing[month] != target { out[month] = target }
        }
        return out
    }

    // MARK: - Reading income

    /// The rows that count as income, the same set the ledger reads (early-paid installments
    /// already removed), minus card rows and balancing rows.
    func countedIncome() -> [Transaction] {
        let excluded = Self.balancingRowIds(db: db)
        return transactionRepo.fetchAllTransactions()
            .excludingEarlyPaidInstallments(settled: db.settledInstallmentIds())
            .filter { Self.isCountedIncome($0, excludedIds: excluded) }
    }

    /// Reais sent to wallets per budget month (the main legs of main→wallet transfers), in the
    /// space on screen: a group's copied transfers never count against the personal income.
    func walletTransfersOutByMonth() -> [Int: Int] {
        db.queryRows("""
            SELECT budget_month_date AS month, SUM(amount) AS total FROM Transactions
             WHERE wallet_transfer_uuid IS NOT NULL AND type = 'expense'
               AND (is_deleted IS NULL OR is_deleted = 0)
               AND IFNULL(shared_group_id, '') = ?
             GROUP BY budget_month_date;
            """, [transactionRepo.scope.groupId ?? ""]).reduce(into: [:]) { out, row in
            if let m = row["month"] as? Int, let t = row["total"] as? Int { out[m] = t }
        }
    }

    /// Ids of rows that only balance another row. Read with `GROUP_CONCAT` so no new DBHelper
    /// API is needed.
    static func balancingRowIds(db: DBHelper) -> Set<Int> {
        let sql = """
            SELECT GROUP_CONCAT(id) FROM Transactions
             WHERE statement_payment_id IS NOT NULL
                OR COALESCE(is_statement_payment, 0) = 1
                OR COALESCE(is_cancellation_refund, 0) = 1
                OR COALESCE(is_early_payment, 0) = 1;
            """
        guard let list = db.fetchSingleString(sql, orderedBindings: []) else { return [] }
        return Set(list.split(separator: ",").compactMap { Int($0) })
    }
}
