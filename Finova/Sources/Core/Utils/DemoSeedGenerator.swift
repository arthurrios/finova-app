//
//  DemoSeedGenerator.swift
//  Finova
//
//  Created by Arthur Rios on 12/02/26.
//

#if DEBUG || DEMO
import Foundation
import UIKit
import UserNotifications

/// Wipes the local ledger and writes a showcase one: twelve months of history, so budget history
/// offers its longer range, an open month with spending on any date, the next five months planned and the sixth with no budget, two credit cards with paid, closed and open statements, installment purchases (one paid
/// early, one cancelled), recurring bills, category allocations and monthly budgets. No family group
/// and no sync data: this version has neither. The content comes from `DemoDataset`: the Brazilian
/// ledger for BRL (the default), the American one for any other currency.
///
/// Everything is written through the paths the app itself uses (`AddTransactionModalViewModel`,
/// `StatementPaymentService`, `BudgetAllocationService`...), so statements, installment due dates
/// and totals agree the way they would after a user typed it all in.
///
/// Destructive by design: only ever run it in a sandbox whose data is disposable (Finova Demo, or a
/// DEBUG build with the seed switch on).
struct DemoSeedGenerator {

    // MARK: - State

    /// The dataset on disk ("BRL" or "USD" — `DemoDataset.currency`), not the app currency.
    private static let seededDatasetKey = "demoSeededDataset"
    private static let seededMonthKey = "demoSeededMonth"
    /// Bumped when the showcase itself changes, so an install seeded by an older build is redone.
    /// 2: no family group (this version has none).
    /// 3: twelve months of history, and an open month that has categories over and left so far.
    private static let seedVersionKey = "demoSeedVersion"
    /// 4: five months of budgets ahead, a sixth left without one, and recurring bills outside allocations,
    /// for the forecast on budget history.
    /// 5: a US$ salary two days ahead (foreign-currency income, 1.7.0).
    /// 6: a € salary for the American ledger too, and both rates frozen for the store captures.
    /// 7: made-up merchants and banks, no English in the Portuguese ledger, seeded tags, and budgets
    /// that fit the current month and the months ahead.
    /// 8–9: a foreign wallet with a budget (2.0), and a sixth month ahead planned.
    /// 10 (2.0): two more user-made categories with Lucide icons from the grouped picker (Café/Coffee,
    /// Plantas/Plants), Lucide icons on the two tags, and the foreign wallet gets a monthly repeat on
    /// the previous-business-day rule plus a three-installment purchase.
    private static let seedVersion = 10
    private static let seedQueue = DispatchQueue(label: "com.finova.demoseed", qos: .userInitiated)
    private static let lock = NSLock()
    private static var _isSeeding = false

    /// True while a seed is writing. Lets per-row observers (the balance monitor) sit it out instead
    /// of recomputing — and rescheduling notifications — once per inserted row.
    static var isSeeding: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isSeeding
    }

    private static func setSeeding(_ value: Bool) {
        lock.lock(); _isSeeding = value; lock.unlock()
    }

    // MARK: - Demo policy

    /// Finova Demo's first launch picks BRL, so the default showcase is the Brazilian one. After that
    /// the user's own choice in Settings (including "auto") is left alone.
    static func applyDemoDefaultsIfNeeded() {
        guard UserDefaults.standard.string(forKey: seededDatasetKey) == nil,
              UserDefaultsManager.isUsingAutoCurrency() else { return }
        UserDefaultsManager.setCurrencyCode("BRL")
    }

    /// Whether the ledger on disk is not the one for the current currency and month — i.e. first
    /// launch, a switch between BRL and anything else, a new month (so "this month" is never empty),
    /// or a seed written by an older showcase.
    static var needsSeed: Bool {
        #if DEMO
        if CoachMarkFreshUserMode.isActive { return false }
        // "Empty account" (Settings > Demo account): never reseed, not on first launch, not when
        // the month turns, not when the currency changes. All three paths come through here.
        if accountMode == .empty { return false }
        #endif
        return UserDefaults.standard.string(forKey: seededDatasetKey)
            != DemoDataset.forCurrency(AppConfig.currencyCode).currency
            || UserDefaults.standard.integer(forKey: seededMonthKey) != Date().monthAnchor
            || UserDefaults.standard.integer(forKey: seedVersionKey) != seedVersion
    }

    #if DEMO
    private static var isWatchingCurrency = false

    /// In Finova Demo, switching the currency in Settings swaps in that currency's showcase. The
    /// reseed runs from a fresh splash so no data screen is alive while the rows are rewritten.
    static func startWatchingCurrencyChanges() {
        guard !isWatchingCurrency else { return }
        isWatchingCurrency = true
        NotificationCenter.default.addObserver(
            forName: .currencyDidChange, object: nil, queue: .main
        ) { _ in
            guard needsSeed else { return }
            logInfo("[DemoSeed] Currency is now \(AppConfig.currencyCode) — restarting to reseed")
            restartAppFlow()
        }
    }

    static func restartAppFlow() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first,
              let sceneDelegate = scene.delegate as? SceneDelegate,
              let window = sceneDelegate.window
        else { return }
        let restart = {
            let flow = AppFlowController()
            sceneDelegate.flowController = flow
            window.rootViewController = flow.startFlow()
        }
        if let presented = window.rootViewController?.presentedViewController {
            presented.dismiss(animated: false, completion: restart)
        } else {
            restart()
        }
    }
    #endif

    // MARK: - Entry Point

    /// Seeds on a background queue and calls `completion` on the main queue when done. Background
    /// because creating a recurring card charge completes asynchronously on the main queue, and
    /// because a few thousand rows would otherwise freeze the splash.
    static func seed(for userUID: String, completion: @escaping () -> Void) {
        seedQueue.async {
            let started = Date()
            setSeeding(true)
            // On a fresh install this pass may still be queued at background priority. Left there, it
            // could land mid-seed and delete the rows written so far, which once took the salary.
            // After this call the queued pass finds it done (the manager locks it) and does nothing.
            DataCleanupManager.shared.performGlobalDataCleanup()
            let dataset = DemoDataset.forCurrency(AppConfig.currencyCode)
            logInfo("[DemoSeed] Seeding \(dataset.currency) for UID: \(userUID)")

            clearAll()
            Writer(dataset: dataset, userUID: userUID).run()

            UserDefaults.standard.set(dataset.currency, forKey: seededDatasetKey)
            UserDefaults.standard.set(Date().monthAnchor, forKey: seededMonthKey)
            UserDefaults.standard.set(seedVersion, forKey: seedVersionKey)
            setSeeding(false)
            TransactionRepository.invalidateCache()
            StatementNotificationManager.shared.rescheduleAllNotifications()
            logInfo("[DemoSeed] Seed complete in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")

            DispatchQueue.main.async {
                for name: Notification.Name in [
                    .transactionDataChanged, .budgetDataChanged, .creditCardDataChanged,
                    .allocationDataChanged,
                ] {
                    NotificationCenter.default.post(name: name, object: nil)
                }
                completion()
            }
        }
    }

    // MARK: - Clear Phase

    /// Hard-deletes the whole ledger in a handful of statements. Going row by row through the
    /// repositories cancelled each row's notifications with its own synchronous XPC round-trip —
    /// the ~90 s first-launch stall — so notifications are dropped in one call instead.
    /// Every table `clearAll()` empties, whole (no account filter). The sync test panel's
    /// `seed-demo` checks the same list before it runs.
    static let clearedTables = [
        "Transactions", "Budgets", "BudgetAllocations", "CreditCardStatements", "CreditCards",
        "GroupMembers", "GroupInvitations", "BudgetGroups", "ImportBatchRows", "ImportBatches",
        "WalletEntries", "Wallets", "CurrencyBudgetAllocations", "CurrencyBudgets",
    ]

    private static func clearAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()

        let db = DBHelper.shared
        // The group tables are emptied too: an install seeded by a build that had family groups keeps
        // no group, member or invitation after a reseed.
        for table in clearedTables {
            db.executeSyncUpdate("DELETE FROM \(table);")
        }
        UserDefaults.standard.removeObject(forKey: "budgetAllocations")
        ProfileImageManager.shared.removeProfileImage()
        // A reset, not a user edit: it must not sync a clocked 0 over another device's offset.
        UIDUserDefaultsManager.shared.setCurrentUserBalanceOffset(0, syncs: false)
        TransactionRepository.invalidateCache()
    }
}

// MARK: - Demo account (Nituva Demo only)

#if DEMO
/// Settings > Demo account: sample data or an empty account to try statement (PDF) import on.
/// Compiled into the DEMO build only — never DEBUG — because every path here deletes the ledger.
extension DemoSeedGenerator {
    enum AccountMode: String {
        case sample
        case empty
    }

    private static let accountModeKey = "demoAccountMode"

    static var accountMode: AccountMode {
        get {
            UserDefaults.standard.string(forKey: accountModeKey).flatMap(AccountMode.init) ?? .sample
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: accountModeKey) }
    }

    /// Switches mode and restarts from a fresh splash. Both directions wipe first; `.sample` then
    /// reseeds on that splash, because the wipe forgets which dataset was on disk (`needsSeed`).
    static func switchAccount(to mode: AccountMode, completion: (() -> Void)? = nil) {
        accountMode = mode
        wipeEverything {
            completion?()
            restartAppFlow()
        }
    }

    /// "Clear empty account": wipes again and restarts, so the same PDF imports from zero.
    static func clearEmptyAccount(completion: (() -> Void)? = nil) {
        guard accountMode == .empty else { return }
        wipeEverything {
            completion?()
            restartAppFlow()
        }
    }

    /// Everything the seed clears, plus what an import leaves behind (history, batch rows and the
    /// matched-row log `ImportMatchedRows`), the user-made categories and tags, and the cached FX
    /// rates (the seed stores a frozen far-future quote). Pending notifications go in the one bulk
    /// call inside `clearAll()`; per-row cancelling hangs on a synchronous XPC round-trip.
    private static func wipeEverything(completion: @escaping () -> Void) {
        seedQueue.async {
            setSeeding(true)
            clearAll()
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            let db = DBHelper.shared
            for table in ["ImportMatchedRows", "ImportBatchRows", "ImportBatches", "FxRates", "Categories"] {
                db.executeSyncUpdate("DELETE FROM \(table);")
            }
            let tags = AllocationTagService.shared
            tags.invalidateCache()
            for tag in tags.tags {
                tags.deleteTag(id: tag.id)
            }
            for key in [seededDatasetKey, seededMonthKey, seedVersionKey] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            CategoryCatalog.shared.reload()
            setSeeding(false)
            TransactionRepository.invalidateCache()
            logInfo("[DemoAccount] Wiped the demo ledger (mode: \(accountMode.rawValue))")
            DispatchQueue.main.async {
                for name: Notification.Name in [
                    .transactionDataChanged, .budgetDataChanged, .creditCardDataChanged,
                    .allocationDataChanged, .categoriesDidChange,
                ] {
                    NotificationCenter.default.post(name: name, object: nil)
                }
                completion()
            }
        }
    }
}
#endif

// MARK: - Writer

private struct Writer {
    let dataset: DemoDataset
    let userUID: String

    private let cal = Calendar.current
    private let now = Date()
    private let txRepo = TransactionRepository()
    private let cardRepo = CreditCardRepository()
    private let stmtRepo = StatementRepository()
    private let historyOffsets = Array(-11...0)
    private let seededOffsets = Array(-11...5)

    init(dataset: DemoDataset, userUID: String) {
        self.dataset = dataset
        self.userUID = userUID
    }

    func run() {
        let viewModel = AddTransactionModalViewModel(transactionRepo: txRepo)
        let cards = insertCards()
        insertPetsCategory()

        for item in dataset.items {
            write(item, cards: cards, viewModel: viewModel)
        }
        payEarly()
        cancelPurchase()
        payPastStatements(cards: cards)
        insertForeignSalary(viewModel: viewModel)
        insertAllocationsAndBudgets()
        insertTags()
        insertForeignWallet()
    }

    /// One foreign wallet with a budget, so the Budgets tab has "All wallets" and a second currency:
    /// US$ next to a BRL ledger, € next to a USD one. Four months of spending and one month ahead.
    private func insertForeignWallet() {
        let currency = dataset.currency == "BRL" ? "USD" : "EUR"
        let wallets = WalletService.shared
        do {
            let wallet = try wallets.createWallet(
                name: dataset.currency == "BRL" ? "Conta em dólar" : "Euro account", currency: currency, openingBalanceMinor: 450_000, date: date(day: 1, monthOffset: -4))
            let start = BudgetsViewModel.monthAnchor(Date().monthAnchor, plusMonths: -3)
            try wallets.setBudget(currency: currency, month: start, amount: 130_000)
            try wallets.createAllocation(
                currency: currency, month: start, categoryKey: TransactionCategory.travel.key, amount: 40_000,
                isRecurring: true)
            let spending: [(Int, Int, Int, String, TransactionCategory)] = [
                (-3, 6, 25_000, "Hotel", .travel), (-3, 18, 15_000, "Restaurant", .meals),
                (-2, 4, 38_000, "Flights", .travel), (-2, 20, 27_000, "Groceries", .groceries),
                (-1, 9, 45_000, "Airbnb", .travel), (-1, 22, 35_000, "Dinner", .meals),
                (0, 3, 18_000, "Museum", .travel), (0, 5, 11_790, "Coffee", .meals),
                (1, 12, 42_000, "Flights", .travel),
            ]
            for (offset, day, amount, title, category) in spending {
                _ = try wallets.addEntry(
                    walletUuid: wallet.uuid, kind: .expense, amountMinor: amount,
                    date: date(day: day, monthOffset: offset), title: title, category: category.key)
            }
            // Seed v10: a monthly repeat on the previous-business-day rule, and a purchase in three
            // installments, both through the same engine the wallet sheet uses.
            let isBRL = dataset.currency == "BRL"
            try wallets.addRecurring(WalletService.SeriesDraft(
                walletUuid: wallet.uuid, kind: .expense, amountMinor: 2_500,
                pickedDate: date(day: 15, monthOffset: -2), rule: .previousBusinessDay,
                title: isBRL ? "Coworking – Lisboa" : "Coworking – Berlin",
                category: TransactionCategory.subscriptions.key))
            try wallets.addInstallments(WalletService.SeriesDraft(
                walletUuid: wallet.uuid, kind: .expense, amountMinor: 89_900,
                pickedDate: date(day: 7, monthOffset: -1),
                title: isBRL ? "Notebook – loja online" : "Laptop – online store",
                category: TransactionCategory.miscellaneous.key), count: 3)
        } catch {
            print("Demo seed: foreign wallet failed: \(error)")
        }
    }

    /// The user-made category the screenshots show. Fixed key, upserted, so a reseed reuses it.
    private func insertPetsCategory() {
        let paw = "lucide_iconPets"
        let icon = UIImage(named: paw) != nil ? paw : BuiltInCategory.donations.defaultIconName
        CategoryCatalog.shared.upsertSeeded(
            DemoDataset.pets, name: dataset.petsName, iconAsset: icon, colorIndex: 2,
            language: dataset.petsLanguage)
        // Seed v10: the other user-made categories, each with an icon from the Lucide set.
        for custom in dataset.customCategories {
            let asset = UIImage(named: custom.icon) != nil ? custom.icon : nil
            CategoryCatalog.shared.upsertSeeded(
                custom.category, name: custom.name, iconAsset: asset, colorIndex: custom.colorIndex,
                language: dataset.petsLanguage)
        }
    }

    /// Replaces the tag book with the dataset's tags. A reseed would otherwise keep tags typed for
    /// the other ledger (or none at all), and the budget card's tag strip is part of the showcase.
    private func insertTags() {
        let service = AllocationTagService.shared
        service.invalidateCache()
        for tag in service.tags {
            service.deleteTag(id: tag.id)
        }
        for spec in dataset.tags {
            guard let tag = service.createTag(name: spec.name) else { continue }
            if let icon = spec.icon, UIImage(named: icon) != nil {
                service.setIconAssetName(icon, forTagId: tag.id)
            }
            for category in spec.categories {
                service.assign(categoryKey: category.key, toTagId: tag.id)
            }
        }
    }

    /// One foreign-currency income two days ahead, so it is live and shows the % badge: US$ 5,000
    /// for the Brazilian ledger, €4,500 for the American one. The rate pair is seeded too, so the
    /// screenshot needs no network, and it is frozen: the newest quote is stored as fetched in the far
    /// future, so `ForeignCurrencyService.latest` keeps serving it instead of the live market and
    /// the store captures always show the same numbers. Quoted at 08:30, before the status bar's 09:41.
    private func insertForeignSalary(viewModel: AddTransactionModalViewModel) {
        let spec: (base: String, amount: Int, entry: Int, latest: Int, title: String)
        switch dataset.currency {
        case "BRL": spec = ("USD", 500_000, 5_338_100, 5_765_100, "Salário – Acme Inc.")
        case "USD": spec = ("EUR", 450_000, 1_042_000, 1_081_000, "Salary – Acme GmbH")
        default: return
        }
        let today = FxDay.string(from: now, calendar: cal)
        let entryDay = cal.date(byAdding: .day, value: -14, to: now) ?? now
        var quoted = cal.dateComponents([.year, .month, .day], from: now)
        quoted.hour = 8
        quoted.minute = 30
        let quotedAt = Int((cal.date(from: quoted) ?? now).timeIntervalSince1970)
        let frozenUntil = Int(now.timeIntervalSince1970) + 10 * 365 * 24 * 3600
        let latest = FxQuote(
            base: spec.base, quote: dataset.currency, date: today, rateMicros: spec.latest,
            source: .market, quotedAt: quotedAt)
        DBHelper.shared.storeFxRate(latest, requested: "latest", fetchedAt: frozenUntil)
        let foreign = ForeignAmount(
            currency: spec.base, amount: spec.amount, entryRateMicros: spec.entry,
            entryRateDate: FxDay.epoch(of: FxDay.string(from: entryDay, calendar: cal), calendar: cal))
        let payday = cal.date(byAdding: .day, value: 2, to: now) ?? now
        let result = viewModel.addTransaction(
            title: spec.title,
            amount: FxConversion.convert(
                fxAmount: spec.amount, currency: spec.base, rateMicros: latest.rateMicros,
                appCurrency: dataset.currency),
            dateString: dateString(payday), categoryKey: TransactionCategory.salary.key,
            typeRaw: String(describing: TransactionType.income), foreign: foreign)
        if case .failure(let error) = result {
            logError("[DemoSeed] foreign salary failed: \(error)")
        }
    }

    // MARK: Dates

    private var firstOfThisMonth: Date {
        cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? now
    }

    private func date(day: Int, monthOffset: Int) -> Date {
        let month = cal.date(byAdding: .month, value: monthOffset, to: firstOfThisMonth) ?? now
        let days = cal.range(of: .day, in: .month, for: month)?.count ?? 28
        var comps = cal.dateComponents([.year, .month], from: month)
        comps.day = min(max(day, 1), days)
        comps.hour = 12
        return cal.date(from: comps) ?? month
    }

    private func dateString(_ date: Date) -> String {
        DateFormatter.fullDateFormatter.string(from: date)
    }

    private func minor(_ amount: Double) -> Int {
        DemoAmounts.minor(amount, currency: dataset.currency)
    }

    /// Day-to-day spending: the base amount with a stable wobble.
    private func variedMinor(_ item: DemoDataset.Item, salt: Int) -> Int {
        minor(item.amount * DemoAmounts.jitter(item.title, salt))
    }

    // MARK: Cards

    /// Closing and due days are chosen from today, so on any date the `.open` card's current
    /// statement is still open and the `.closed` card's has closed but is not yet due.
    private func insertCards() -> [CreditCard] {
        let today = cal.component(.day, from: now)
        func wrap(_ day: Int) -> Int { ((day - 1) % 28 + 28) % 28 + 1 }

        return dataset.cards.enumerated().compactMap { index, def in
            let closing = def.role == .open ? wrap(today + 7) : wrap(today - 5)
            let due = wrap(closing + (def.role == .open ? 7 : 9))
            let card = CreditCard(
                id: nil, name: def.name, lastFourDigits: def.lastFour, cardBrand: def.brand,
                closingDay: closing, dueDay: due, creditLimit: minor(def.limit),
                cardColor: def.color, userId: userUID, isDeleted: false, isDefault: index == 0,
                createdAt: now, updatedAt: now)
            guard let id = cardRepo.insertCard(card) else {
                logError("[DemoSeed] Failed to insert card \(def.name)")
                return nil
            }
            return cardRepo.fetchCard(byId: id)
        }
    }

    private func cardId(_ index: Int?, _ cards: [CreditCard]) -> Int? {
        guard let index = index, cards.indices.contains(index) else { return nil }
        return cards[index].id
    }

    // MARK: Items

    private func write(_ item: DemoDataset.Item, cards: [CreditCard],
                       viewModel: AddTransactionModalViewModel) {
        let typeRaw = String(describing: item.type)
        let categoryKey = item.category.key

        func addOneOff(_ date: Date, amount: Int, card: Int?) {
            let result = viewModel.addTransaction(
                title: item.title, amount: amount, dateString: dateString(date),
                categoryKey: categoryKey, typeRaw: typeRaw, creditCardId: cardId(card, cards))
            if case .failure(let error) = result {
                logError("[DemoSeed] '\(item.title)' failed: \(error)")
            }
        }

        switch item.schedule {
        case .recurring(let day, let card):
            let start = dateString(date(day: day, monthOffset: historyOffsets[0]))
            if let id = cardId(card, cards) {
                // The only creation path that puts a recurring charge on a card. It finishes on the
                // main queue, which is free because the seed runs on its own queue.
                let done = DispatchSemaphore(value: 0)
                viewModel.addRecurringTransactionAsync(
                    title: item.title, amount: minor(item.amount), dateString: start,
                    categoryKey: categoryKey, typeRaw: typeRaw, creditCardId: id
                ) { result in
                    if case .failure(let error) = result {
                        logError("[DemoSeed] recurring '\(item.title)' failed: \(error)")
                    }
                    done.signal()
                }
                _ = done.wait(timeout: .now() + 60)
            } else {
                let result = viewModel.addTransaction(
                    title: item.title, amount: minor(item.amount), dateString: start,
                    categoryKey: categoryKey, typeRaw: typeRaw, isRecurring: true)
                if case .failure(let error) = result {
                    logError("[DemoSeed] recurring '\(item.title)' failed: \(error)")
                }
            }

        case .monthly(let days, let months, let card):
            for offset in historyOffsets where months?.contains(offset) ?? true {
                for (index, day) in days.enumerated() {
                    let when = date(day: day, monthOffset: offset)
                    guard when <= now else { continue }
                    addOneOff(when, amount: variedMinor(item, salt: offset * 31 + index), card: card)
                }
            }

        case .installments(let count, let monthOffset, let day, let card):
            let data = InstallmentTransactionData(
                title: item.title, totalAmount: minor(item.amount),
                date: dateString(date(day: day, monthOffset: monthOffset)),
                category: categoryKey, transactionType: typeRaw, installments: count,
                creditCardId: cardId(card, cards))
            if case .failure(let error) = viewModel.addTransactionWithInstallments(data) {
                logError("[DemoSeed] installments '\(item.title)' failed: \(error)")
            }

        case .today:
            addOneOff(now, amount: minor(item.amount), card: nil)

        case .yearly(let month, let day, let card):
            for offset in seededOffsets {
                let when = date(day: day, monthOffset: offset)
                guard cal.component(.month, from: when) == month else { continue }
                addOneOff(when, amount: minor(item.amount), card: card)
            }
        }
    }

    // MARK: Early payment & cancellation

    private func firstInstallment(titled title: String?) -> Transaction? {
        guard let title = title else { return nil }
        return txRepo.fetchAllTransactions()
            .filter { $0.title == title && $0.installmentNumber != nil }
            .min { ($0.installmentNumber ?? 0) < ($1.installmentNumber ?? 0) }
    }

    /// Pays the last two installments of one purchase ahead of time.
    private func payEarly() {
        guard let title = dataset.earlyPaidTitle, let installment = firstInstallment(titled: title)
        else { return }
        let service = EarlyPaymentService(transactionRepo: txRepo)
        let lastTwo = Array(service.payableInstallments(for: installment).suffix(2))
        guard !lastTwo.isEmpty else { return }
        let paidOn = cal.date(byAdding: .day, value: -3, to: now) ?? now
        do {
            try service.payEarly(installments: lastTwo, paymentDate: paidOn,
                                 destination: .standalone, seriesTitle: title)
        } catch {
            logError("[DemoSeed] Early payment of '\(title)' failed: \(error)")
        }
    }

    /// Cancels one purchase after its first installments, which books the estorno on the card. The
    /// refund is then retitled in the dataset's language: the service titles it in the phone's.
    private func cancelPurchase() {
        guard let installment = firstInstallment(titled: dataset.cancelledTitle) else { return }
        do {
            try InstallmentCancellationService(transactionRepo: txRepo).cancelPurchase(for: installment)
        } catch {
            logError("[DemoSeed] Cancelling '\(installment.title)' failed: \(error)")
            return
        }
        let title = installment.title
        let wanted = String(format: dataset.refundTitleFormat, title)
        let serviceTitle = String(format: "cancellation.transaction.title".localized, title)
        for row in txRepo.fetchAllTransactions()
        where row.title != wanted && row.title != title && row.title == serviceTitle {
            guard let id = row.id else { continue }
            txRepo.updateDescriptors(
                transactionId: id, title: wanted, category: row.category.key,
                type: String(describing: row.type))
        }
    }

    // MARK: Statements

    /// Every statement already due is paid in full two days before its due date, through the same
    /// service the "Pay statement" screen uses. What remains: the `.closed` card's current statement
    /// (closed, awaiting payment) and every open or future one.
    private func payPastStatements(cards: [CreditCard]) {
        let service = StatementPaymentService(transactionRepo: txRepo, statementRepo: stmtRepo)
        for card in cards {
            guard let cardId = card.id else { continue }
            for statement in stmtRepo.fetchStatements(forCardId: cardId)
            where statement.dueDate < now && !statement.isPaid {
                guard let id = statement.id else { continue }
                let owed = service.remainingBalance(statementId: id)
                guard owed > 0 else { continue }
                let paidOn = min(cal.date(byAdding: .day, value: -2, to: statement.dueDate) ?? statement.dueDate, now)
                do {
                    try service.pay(statement: statement, card: card, amount: owed, paymentDate: paidOn)
                } catch {
                    logError("[DemoSeed] Paying statement \(id) failed: \(error)")
                }
            }
        }
    }

    // MARK: Allocations & budgets

    /// Allocations are sized from what the history actually spent in each category, then pulled
    /// tight on the everyday categories (so some months go over) and left roomy on the rest. The
    /// monthly budget sits a little above the average month, so most months land just under it.
    /// Closed months only: the open month's size depends on the day the seed runs.
    private func insertAllocationsAndBudgets() {
        let historyAnchors = Set(historyOffsets.filter { $0 < 0 }.map { date(day: 1, monthOffset: $0).monthAnchor })
        let spending = txRepo.fetchAllTransactions().filter {
            $0.type == .expense && $0.category != .creditCard && $0.isCreditCardStatement != true
                && historyAnchors.contains($0.budgetMonthDate) && $0.amount > 0
        }
        let months = Double(historyAnchors.count)
        // Averaged over the months a category was used: a yearly purchase spread over twelve months
        // would leave an allocation too small to read.
        let perCategory = Dictionary(grouping: spending, by: { $0.category })
            .mapValues { rows in
                Double(rows.reduce(0) { $0 + $1.amount }) / Double(Set(rows.map(\.budgetMonthDate)).count)
            }
        let digits = Double(CurrencyUtils.fractionDigits(for: dataset.currency))
        let scale = pow(10, digits)
        let tight: Set<TransactionCategory> = [.meals, .transportation, .entertainment, .clothing, .groceries]
        // Recurring bills with no allocation, so the months ahead have expected costs outside allocations.
        let leftOutside: Set<TransactionCategory> = [.insurance, .communication, .subscriptions, .fitness]

        let service = BudgetAllocationService(transactionRepo: txRepo)
        let startAnchor = date(day: 1, monthOffset: historyOffsets[0]).monthAnchor
        for (category, average) in perCategory.sorted(by: { $0.key.key < $1.key.key })
        where !leftOutside.contains(category) {
            let major = DemoAmounts.round(average / scale * (tight.contains(category) ? 0.9 : 1.05))
            guard major > 0 else { continue }
            _ = try? service.createAllocation(
                category: category, amount: minor(major), monthAnchor: startAnchor, isRecurring: true)
        }

        // The dashboard's "used" also counts card-statement payments, so the budget has to as well.
        let allSpending = txRepo.fetchAllTransactions().filter {
            $0.type == .expense && $0.isCreditCardStatement != true
                && historyAnchors.contains($0.budgetMonthDate)
        }
        let averageMonth = Double(allSpending.reduce(0) { $0 + $1.amount }) / months / scale
        let budget = minor(DemoAmounts.round(averageMonth * 1.08))

        // The open month and the months ahead get room for everything already on them, so the
        // dashboard does not open over budget, no month plans more than it budgets ("Unallocated"
        // stays positive) and the forecast reads "left", never "short". History keeps the flat
        // budget, so past months still land on both sides of it.
        let allocated = BudgetAllocationService(transactionRepo: txRepo)
        let rows = txRepo.fetchAllTransactions().filter { $0.type == .expense }
        let budgetRepo = BudgetRepository()
        var lastAmount = budget
        for offset in seededOffsets {
            let anchor = date(day: 1, monthOffset: offset).monthAnchor
            var amount = budget
            if offset >= 0 {
                let monthRows = rows.filter { $0.budgetMonthDate == anchor }
                let allocations = allocated.getAllocationsWithUsage(forMonth: anchor, in: .personal)
                let planned = allocations.reduce(0) { $0 + $1.allocatedAmount }
                let allocatedKeys = Set(allocations.map(\.category))
                let used = monthRows.filter { $0.isCreditCardStatement != true }
                    .reduce(0) { $0 + $1.amount }
                let outside = monthRows.filter {
                    $0.isCreditCardStatement != true && $0.category != .creditCard
                        && !allocatedKeys.contains($0.category)
                }.reduce(0) { $0 + $1.amount }
                let insideOverrun = Dictionary(grouping: monthRows.filter {
                    $0.isCreditCardStatement != true && allocatedKeys.contains($0.category)
                }, by: \.category).reduce(0) { sum, entry in
                    let spent = entry.value.reduce(0) { $0 + $1.amount }
                    let plan = allocations.filter { $0.category == entry.key }.reduce(0) { $0 + $1.allocatedAmount }
                    return sum + max(0, spent - plan)
                }
                if offset == 0 {
                    // The open month stays under the card's 75% amber line, so it opens calm. `used`
                    // also counts card purchases the card's "used" leaves for their statement, so
                    // this lands near two thirds on the card.
                    amount = max(budget, roundUp(Double(used) / 0.82))
                } else {
                    amount = max(budget, roundUp(Double(planned + outside + insideOverrun) * 1.04))
                }
            }
            try? budgetRepo.insert(budget: BudgetModel(monthDate: anchor, amount: amount))
            lastAmount = amount
        }
        // The Budgets tab projects six months ahead, one past the seeded rows. That month keeps the
        // last plan, or "All wallets" would count only the foreign wallet's budget there.
        if let last = seededOffsets.last {
            let anchor = date(day: 1, monthOffset: last + 1).monthAnchor
            try? budgetRepo.insert(budget: BudgetModel(monthDate: anchor, amount: lastAmount))
        }
    }

    /// Minor units rounded up to two significant digits of major units, so a budget never lands
    /// below what it was sized for.
    private func roundUp(_ minorAmount: Double) -> Int {
        let scale = pow(10, Double(CurrencyUtils.fractionDigits(for: dataset.currency)))
        let major = minorAmount / scale
        guard major > 0 else { return 0 }
        let step = pow(10, floor(log10(major)) - 1)
        return minor((major / step).rounded(.up) * step)
    }
}
#endif
