//
//  GroupsDemo.swift
//  Finova
//
//  DEBUG / DEMO builds only, never Release: a family groups demo for screenshots on a simulator
//  with no iCloud (the "Finova Demo" build has no iCloud entitlement on purpose).
//
//  Turn it on with the launch argument `-GroupsDemo`. Then:
//  - The CloudKit backend and every group zone are in-memory fakes (`GroupsDemoBackend`,
//    `GroupsDemoZone`). Everything above them is the real code: `GroupCloudKitService`,
//    `GroupSyncController`, `GroupGuardedCloud` (the guard), `GroupActivityNotifier`.
//  - On auto-login it seeds "Casa" (owned by the signed-in user; Ana, Pedro and a former member;
//    a few months of transactions, budgets, an allocation and a card, some rows made by Ana and
//    Pedro) and "Viagem" (owned by Ana, joined through the real join path).
//  - Other people's phones are scratch databases with their own device ids. What they write is
//    pushed into the fake zone stamped with their fake iCloud user, and this phone pulls it
//    through the real guarded group sync: "Simulate Ana's change" fires a real activity notice.
//  - The invite shows a clearly labelled demo sheet instead of `UICloudSharingController`.
//
//  The zones live in memory only. Pull tokens carry a launch id, so after a relaunch every zone
//  is read from its (empty) start again and nothing local is lost.
//

#if DEBUG || DEMO
import CloudKit
import Foundation

enum GroupsDemo {
    static let launchArgument = "-GroupsDemo"

    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains(launchArgument) }

    struct Person {
        let uid: String
        let name: String
        let device: String
        let cloudId: String
    }

    static let myCloudId = "_demoMe"
    static let ana = Person(uid: "demo-ana", name: "Ana", device: "a0a0a0a0", cloudId: "_demoAna")
    static let pedro = Person(uid: "demo-pedro", name: "Pedro", device: "b0b0b0b0", cloudId: "_demoPedro")
    static let bruno = Person(uid: "demo-bruno", name: "Bruno", device: "c0c0c0c0", cloudId: "_demoBruno")
    static let formerUid = "demo-lucas"

    static let casaId = "demo-casa"
    static let viagemId = "demo-viagem"
    static let familiaId = "demo-familia"

    private static let seedVersion = 4
    private static func seedKey(_ account: String) -> String { "groupsDemo.seedVersion:\(account)" }
    private static let queue = DispatchQueue(label: "com.finova.groups-demo", qos: .userInitiated)

    static let backend = GroupsDemoBackend()

    /// The cloud of one group zone as this phone reaches it.
    static func cloud(for target: GroupZoneTarget) -> GroupZoneCloud {
        GroupsDemoZoneView(zone: backend.zone(target.zoneID), saver: myCloudId)
    }

    private static var isPortuguese: Bool {
        Locale.preferredLanguages.first?.hasPrefix("pt") ?? false
    }

    private static func text(_ en: String, _ pt: String) -> String { isPortuguese ? pt : en }

    // MARK: - Seed

    /// Seeds the demo groups when they are missing (first run, or after the personal demo reseed
    /// emptied the ledger), then calls `completion` on the main queue.
    static func prepare(account: String, ownerName: String, completion: @escaping () -> Void) {
        queue.async {
            if needsSeed(account: account) {
                do {
                    try seed(account: account, ownerName: ownerName)
                    UserDefaults.standard.set(seedVersion, forKey: seedKey(account))
                } catch {
                    logError("[GroupsDemo] Seed failed: \(error)")
                }
            }
            DispatchQueue.main.async(execute: completion)
        }
    }

    private static func needsSeed(account: String) -> Bool {
        let db = DBHelper.shared
        guard UserDefaults.standard.integer(forKey: seedKey(account)) == seedVersion,
              GroupSpaceStore.load(groupId: casaId, db: db) != nil,
              GroupLocalStore.zone(groupId: casaId, account: account, db: db) != nil else { return true }
        let rows = db.queryRows("SELECT COUNT(*) AS n FROM Transactions WHERE shared_group_id = ?;", [casaId])
        return (rows.first?["n"] as? Int ?? 0) == 0
    }

    private static func seed(account: String, ownerName: String) throws {
        let db = DBHelper.shared
        let started = Date()
        ActiveSpace.shared.switchTo(.personal)
        for id in [casaId, viagemId, familiaId] {
            _ = try? GroupLocalStore.removeGroupLocally(groupId: id, account: account, db: db,
                                                       backup: { _ in true }, reason: "demo-reset")
            db.runStatement("DELETE FROM FamilyGroupMembers WHERE shared_group_id = ?;", [id])
            db.runStatement("DELETE FROM FamilyGroups WHERE uuid = ?;", [id])
        }
        backend.reset()

        try seedCasa(account: account, ownerName: ownerName, db: db)
        try seedViagem(account: account, ownerName: ownerName)
        ActiveSpace.shared.switchTo(.personal)
        NotificationCenter.default.post(name: .familyGroupsChanged, object: nil)
        logInfo("[GroupsDemo] Seeded in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
    }

    private static func monthsAgo(_ months: Int, day: Int) -> Date {
        let cal = Calendar.current
        let first = cal.date(from: cal.dateComponents([.year, .month], from: Date())) ?? Date()
        let month = cal.date(byAdding: .month, value: -months, to: first) ?? first
        let days = cal.range(of: .day, in: .month, for: month)?.count ?? 28
        var comps = cal.dateComponents([.year, .month], from: month)
        comps.day = min(day, days)
        comps.hour = 12
        let date = cal.date(from: comps) ?? month
        return min(date, Date())
    }

    private static func minor(_ major: Double) -> Int {
        let digits = CurrencyUtils.fractionDigits(for: AppConfig.currencyCode)
        return Int((major * pow(10, Double(digits))).rounded())
    }

    /// Casa: owned here. Members Ana (Member default), Pedro (Full access) and one former member.
    private static func seedCasa(account: String, ownerName: String, db: DBHelper) throws {
        let created = monthsAgo(3, day: 2)
        var group = FamilyGroup(id: casaId, name: "Casa", ownerUid: account, ownerName: ownerName,
                                currency: AppConfig.currencyCode, createdAt: created)
        group.members[0].deviceIds = [db.syncDeviceId]
        group.members[0].cloudId = myCloudId
        group.members.append(GroupMember(uid: ana.uid, name: ana.name, permissions: .memberDefault,
                                         joinedAt: created.addingTimeInterval(3_600),
                                         deviceIds: [ana.device], cloudId: ana.cloudId))
        group.members.append(GroupMember(uid: pedro.uid, name: pedro.name, permissions: .fullAccess,
                                         joinedAt: created.addingTimeInterval(7_200),
                                         deviceIds: [pedro.device], cloudId: pedro.cloudId))
        group.members.append(GroupMember(uid: formerUid, name: "Lucas",
                                         joinedAt: created.addingTimeInterval(10_800), isRemoved: true,
                                         deviceIds: ["d0d0d0d0"], cloudId: "_demoFormer"))
        guard GroupSpaceStore.save(group, db: db, account: account, zoneOwner: CKCurrentUserDefaultName) else {
            throw SyncStoreError.writeFailed("demo Casa")
        }
        let target = GroupZoneTarget(groupId: casaId, zoneOwner: CKCurrentUserDefaultName)
        try backend.createZone(target.zoneID)
        GroupLocalStore.registerZone(target, account: account, db: db)
        // First run: the (empty) zone is read in full, then the group rows go up.
        try GroupSyncController.shared.run(target, account: account)

        guard ActiveSpace.shared.switchTo(.group(casaId)) else { throw GroupServiceError.unknownGroup }
        defer { ActiveSpace.shared.switchTo(.personal) }

        let cardRepo = CreditCardRepository()
        let today = Calendar.current.component(.day, from: Date())
        let closing = ((today + 6) - 1) % 28 + 1
        let card = CreditCard(
            id: nil, name: text("Home card", "Cartão da casa"), lastFourDigits: "2048", cardBrand: .mastercard,
            closingDay: closing, dueDay: (closing + 7 - 1) % 28 + 1, creditLimit: minor(6_000),
            cardColor: .purple, userId: account, isDeleted: false, isDefault: false,
            createdAt: created, updatedAt: created)
        let cardId = cardRepo.insertCard(card)

        let viewModel = AddTransactionModalViewModel()
        func add(_ title: String, _ amount: Double, _ category: TransactionCategory, monthsBack: Int,
                 day: Int, type: String = "expense", onCard: Bool = false) {
            let date = monthsAgo(monthsBack, day: day)
            let result = viewModel.addTransaction(
                title: title, amount: minor(amount), dateString: DateFormatter.fullDateFormatter.string(from: date),
                categoryKey: category.key, typeRaw: type, creditCardId: onCard ? cardId : nil)
            if case .failure(let error) = result { logError("[GroupsDemo] '\(title)' failed: \(error)") }
        }

        let rent = text("Rent", "Aluguel"), market = text("Groceries", "Mercado")
        let power = text("Electricity", "Conta de luz"), net = "Internet"
        let pharmacy = text("Pharmacy", "Farmácia"), dinner = text("Dinner out", "Jantar fora")
        let bakery = text("Bakery", "Padaria"), cleaning = text("Cleaning supplies", "Produtos de limpeza")
        let salary = text("Shared income", "Renda da casa")
        for back in 0...3 {
            add(salary, 7_800, .salary, monthsBack: back, day: 1, type: "income")
            add(rent, 2_400, .homeMaintenance, monthsBack: back, day: 5)
            add(net, 119.9, .communication, monthsBack: back, day: 10)
            add(power, 186 + Double(back) * 23.4, .utilities, monthsBack: back, day: 12)
            add(market, 412.37 + Double(back) * 31, .groceries, monthsBack: back, day: 3)
            add(market, 286.15 + Double(back) * 12, .groceries, monthsBack: back, day: 16, onCard: true)
            add(bakery, 38.5, .meals, monthsBack: back, day: 8)
            add(pharmacy, 74.9 + Double(back) * 6, .healthcare, monthsBack: back, day: 14, onCard: true)
            add(dinner, 168, .meals, monthsBack: back, day: 20)
            add(cleaning, 92.4, .market, monthsBack: back, day: 23)
        }

        let budgetRepo = BudgetRepository()
        var anchors = (0...3).map { monthsAgo($0, day: 1).monthAnchor }
        if let next = Calendar.current.date(byAdding: .month, value: 1, to: monthsAgo(0, day: 1)) {
            anchors.append(next.monthAnchor)
        }
        for anchor in anchors {
            try? budgetRepo.insert(budget: BudgetModel(monthDate: anchor, amount: minor(5_200)))
        }
        _ = try? BudgetAllocationService(transactionRepo: TransactionRepository()).createAllocation(
            category: .groceries, amount: minor(900), monthAnchor: monthsAgo(3, day: 1).monthAnchor, isRecurring: true)

        // Rows made by Ana and Pedro (they are the group's, whoever made them).
        let byAna = [market, bakery, pharmacy]
        let byPedro = [power, cleaning]
        for (person, titles) in [(ana, byAna), (pedro, byPedro)] {
            let marks = Array(repeating: "?", count: titles.count).joined(separator: ", ")
            db.runStatement("""
                UPDATE Transactions SET created_by_uid = ?, user_id = ?
                 WHERE shared_group_id = ? AND title IN (\(marks));
                """, [person.uid, person.uid, casaId] + titles)
        }
        TransactionRepository.invalidateCache()
        try GroupSyncController.shared.run(target, account: account)
        try seedCasaHistory(target: target, account: account)
    }

    /// Ana adds a vet bill on her phone with a category of her own ("Pets", made in the group),
    /// Pedro fixes the amount the next day, and Ana renames it today. This phone pulls it all
    /// through the real guarded sync: the details show who added it and who changed what.
    private static func seedCasaHistory(target: GroupZoneTarget, account: String) throws {
        let phone = try ScratchPhone(person: ana)
        defer { phone.remove() }
        let petsKey = "custom_demo-pets"
        phone.db.runStatement("""
            INSERT INTO Categories (key, uuid, is_builtin, name, name_language, icon_asset, color_index, sort_order,
                                    user_id, shared_group_id, created_by_uid)
            VALUES (?, 'demo-pets-casa', 0, 'Pets', ?, 'lucide_iconDog', 4, 90, ?, ?, ?);
            """, [petsKey, isPortuguese ? "pt-BR" : "en", ana.uid, casaId, ana.uid])
        let made = Date().addingTimeInterval(-2 * 86_400)
        phone.addTransaction(groupId: casaId, title: text("Vet", "Veterinário"), category: TransactionCategory(key: petsKey),
                             amount: minor(180), date: made)
        guard let vet = phone.db.queryRows("SELECT uuid FROM Transactions WHERE category = ?;", [petsKey])
            .first?["uuid"] as? String else { throw SyncStoreError.writeFailed("demo vet") }
        func at(_ date: Date, _ person: Person) -> HybridLogicalClock {
            HybridLogicalClock(millis: Int64(date.timeIntervalSince1970 * 1000), counter: 0, device: person.device)
        }
        // Made two days ago (the scratch phone stamps "now").
        let added = phone.dirtyChanges(groupId: casaId).map { change in
            SyncChange(table: change.table, id: change.id, values: change.values,
                       clocks: change.clocks.mapValues { _ in at(made, ana) }, schema: change.schema)
        }
        let zone = backend.zone(target.zoneID)
        zone.push(added, saver: ana.cloudId)
        // This phone pulls after each step, as a real phone would: a change to a row it has not
        // seen yet would be judged as a new row made by the wrong person.
        try GroupSyncController.shared.run(target, account: account)
        let fixed = Date().addingTimeInterval(-86_400)
        zone.push([SyncChange(table: "transactions", id: vet, values: ["amount": .int(Int64(minor(214.5)))],
                              clocks: ["amount": at(fixed, pedro)], schema: 1)], saver: pedro.cloudId)
        try GroupSyncController.shared.run(target, account: account)
        let renamed = Date().addingTimeInterval(-2 * 3_600)
        zone.push([SyncChange(table: "transactions", id: vet,
                              values: ["title": .text(text("Vet + vaccine", "Veterinário + vacina"))],
                              clocks: ["title": at(renamed, ana)], schema: 1)], saver: ana.cloudId)
        try GroupSyncController.shared.run(target, account: account)
    }

    /// Viagem: owned by Ana on her phone, joined here through the real join path.
    private static func seedViagem(account: String, ownerName: String) throws {
        let phone = try ScratchPhone(person: ana)
        defer { phone.remove() }
        var group = FamilyGroup(id: viagemId, name: text("Trip", "Viagem"), ownerUid: ana.uid, ownerName: ana.name,
                                currency: AppConfig.currencyCode, createdAt: monthsAgo(1, day: 4))
        group.members[0].deviceIds = [ana.device]
        group.members[0].cloudId = ana.cloudId
        guard GroupSpaceStore.save(group, db: phone.db, account: ana.uid) else { throw SyncStoreError.writeFailed("demo Viagem") }
        phone.addTransaction(groupId: viagemId, title: text("Flights", "Passagens"), category: .travel,
                             amount: minor(2_380), date: monthsAgo(1, day: 6))
        phone.addTransaction(groupId: viagemId, title: text("Hotel deposit", "Sinal do hotel"), category: .travel,
                             amount: minor(640), date: monthsAgo(1, day: 18))
        phone.addTransaction(groupId: viagemId, title: text("Travel insurance", "Seguro viagem"), category: .insurance,
                             amount: minor(189.9), date: monthsAgo(0, day: 2))
        let target = GroupZoneTarget(groupId: viagemId, zoneOwner: ana.cloudId)
        backend.zone(target.zoneID).push(phone.dirtyChanges(groupId: viagemId), saver: ana.cloudId)
        try GroupCloudKitService.shared.completeJoin(target, account: account, memberName: ownerName)
    }

    // MARK: - Simulated people

    /// Ana (Member default in Casa) adds a transaction on her phone. This phone pulls it through
    /// the real guarded group sync, so the activity notice is the real one.
    @discardableResult
    static func simulateAnaChange(account: String) throws -> SyncRunReport {
        guard let target = GroupLocalStore.zone(groupId: casaId, account: account, db: .shared) else {
            throw GroupServiceError.unknownGroup
        }
        let phone = try ScratchPhone(person: ana)
        defer { phone.remove() }
        let titles = [text("Groceries", "Mercado"), text("Bakery", "Padaria"), text("Pet shop", "Pet shop"),
                      text("Fruit market", "Hortifruti")]
        let title = titles.randomElement() ?? titles[0]
        phone.addTransaction(groupId: casaId, title: title, category: .groceries,
                             amount: minor(Double(Int.random(in: 30...240)) + 0.9), date: Date())
        backend.zone(target.zoneID).push(phone.dirtyChanges(groupId: casaId), saver: ana.cloudId)
        return try GroupSyncController.shared.run(target, account: account)
    }

    /// Bruno accepts the owner's invite to `groupId` on his phone: his member row goes up with the
    /// cloud's proof, and this (owner's) phone pulls it through the guard ("Bruno joined Casa").
    static func simulateInviteAccepted(groupId: String, account: String) throws {
        guard let target = GroupLocalStore.zone(groupId: groupId, account: account, db: .shared) else {
            throw GroupServiceError.unknownGroup
        }
        let phone = try ScratchPhone(person: bruno)
        defer { phone.remove() }
        let member = GroupMember(uid: bruno.uid, name: bruno.name, role: .member, permissions: .memberDefault,
                                 joinedAt: Date(), deviceIds: [bruno.device], cloudId: bruno.cloudId)
        GroupSpaceStore.saveMember(member, groupId: groupId, db: phone.db, account: bruno.uid)
        backend.zone(target.zoneID).push(phone.dirtyChanges(groupId: groupId), saver: bruno.cloudId)
        try GroupSyncController.shared.run(target, account: account)
    }

    /// An invite from Pedro to his group "Família Souza", ready in his zone. Nothing is joined yet.
    static func prepareInvite() throws -> GroupInvite {
        let phone = try ScratchPhone(person: pedro)
        defer { phone.remove() }
        let name = text("Souza Family", "Família Souza")
        var group = FamilyGroup(id: familiaId, name: name, ownerUid: pedro.uid, ownerName: pedro.name,
                                currency: AppConfig.currencyCode, createdAt: monthsAgo(6, day: 1))
        group.members[0].deviceIds = [pedro.device]
        group.members[0].cloudId = pedro.cloudId
        guard GroupSpaceStore.save(group, db: phone.db, account: pedro.uid) else { throw SyncStoreError.writeFailed("demo invite") }
        let items: [(String, TransactionCategory, Double)] = [
            (text("Groceries", "Mercado"), .groceries, 389.4), (text("Rent", "Aluguel"), .homeMaintenance, 1_900),
            (text("Electricity", "Conta de luz"), .utilities, 142.7), (text("Water", "Conta de água"), .utilities, 88.2),
            (text("Pharmacy", "Farmácia"), .healthcare, 63.5), (text("School", "Escola"), .education, 980),
        ]
        for back in 0...5 {
            for (index, item) in items.enumerated() {
                phone.addTransaction(groupId: familiaId, title: item.0, category: item.1,
                                     amount: minor(item.2 + Double(back * 3 + index)), date: monthsAgo(back, day: 3 + index * 4))
            }
        }
        let target = GroupZoneTarget(groupId: familiaId, zoneOwner: pedro.cloudId)
        let zone = backend.zone(target.zoneID)
        zone.reset()
        zone.push(phone.dirtyChanges(groupId: familiaId), saver: pedro.cloudId)
        return GroupInvite(groupName: name, ownerName: pedro.name, target: target, accept: nil)
    }

    /// Joins a demo invite through the real join (full pull through the guard, then this login's
    /// member row). The fake zone hands out small, slow pages so the progress shows.
    static func acceptInvite(_ invite: GroupInvite, account: String, memberName: String) throws {
        let zone = backend.zone(invite.target.zoneID)
        zone.pageDelay = 0.35
        zone.pageLimit = 6
        defer { zone.pageDelay = 0; zone.pageLimit = nil }
        try GroupCloudKitService.shared.completeJoin(invite.target, account: account, memberName: memberName)
    }
}

// MARK: - Another person's phone

/// A throw-away database with another person's device id: what they write gets their clocks.
private final class ScratchPhone {
    let db: DBHelper
    let person: GroupsDemo.Person
    private let path: URL

    init(person: GroupsDemo.Person) throws {
        self.person = person
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GroupsDemo", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("\(person.uid)-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: person.device)
    }

    func addTransaction(groupId: String, title: String, category: TransactionCategory, amount: Int, date: Date) {
        let now = Int(Date().timeIntervalSince1970)
        db.runStatement("""
            INSERT INTO Transactions (title, category, type, amount, date, budget_month_date, user_id,
                                      ck_modified_at, updated_at, created_by_uid, shared_group_id)
            VALUES (?, ?, 'expense', ?, ?, ?, ?, ?, ?, ?, ?);
            """, [title, category.key, amount, Int(date.timeIntervalSince1970), date.monthAnchor,
                  person.uid, now, now, person.uid, groupId])
    }

    func dirtyChanges(groupId: String) -> [SyncChange] {
        GroupSpaceStore.syncStore(db: db, account: person.uid, groupId: groupId, backup: { _ in true }).dirtyChanges()
    }

    func remove() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
    }
}

// MARK: - Fake iCloud

/// One group zone in "iCloud": one merged row per key, and who saved it last (CloudKit's
/// `lastModifiedUserRecordID`, the join proof the guard checks).
final class GroupsDemoZone {
    private let lock = NSLock()
    private var rows: [SyncRowKey: (row: SyncRowState, seq: Int, savedBy: String)] = [:]
    private var seq = 0
    var deleted = false
    /// Slows pulls down so a join's progress can be seen.
    var pageDelay: TimeInterval = 0
    var pageLimit: Int?

    /// Tokens of an earlier launch start from the beginning: the zone was empty at launch.
    private static let launchId = String(UUID().uuidString.prefix(8))

    func reset() {
        lock.withLock { rows = [:]; seq = 0; deleted = false }
    }

    func push(_ changes: [SyncChange], saver: String) {
        lock.withLock {
            for change in changes {
                let key = SyncRowKey(table: change.table, id: change.id)
                let merged = SyncCloudRecordFormat.merge(server: rows[key]?.row ?? SyncRowState(), ours: change)
                seq += 1
                rows[key] = (merged, seq, saver)
            }
        }
    }

    func pull(after token: String?, limit: Int) -> SyncPullPage {
        if pageDelay > 0 { Thread.sleep(forTimeInterval: pageDelay) }
        let parts = token?.split(separator: ":")
        let from = parts?.count == 2 && String(parts![0]) == Self.launchId ? Int(parts![1]) ?? 0 : 0
        let size = min(limit, pageLimit ?? limit)
        return lock.withLock {
            let newer = rows.filter { $0.value.seq > from }.sorted { $0.value.seq < $1.value.seq }
            let page = newer.prefix(size)
            return SyncPullPage(
                changes: page.map { SyncChange(table: $0.key.table, id: $0.key.id, values: $0.value.row.values,
                                               clocks: $0.value.row.clocks, schema: 1, savedBy: $0.value.savedBy) },
                nextToken: "\(Self.launchId):\(page.last?.value.seq ?? from)",
                hasMore: newer.count > size)
        }
    }
}

/// The zone as one iCloud user reaches it.
final class GroupsDemoZoneView: GroupZoneCloud {
    let zone: GroupsDemoZone
    let saver: String

    init(zone: GroupsDemoZone, saver: String) {
        self.zone = zone
        self.saver = saver
    }

    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}
    func push(_ changes: [SyncChange], from device: String) throws { zone.push(changes, saver: saver) }
    func pull(after token: String?, limit: Int) throws -> SyncPullPage { zone.pull(after: token, limit: limit) }
    var zoneWasDeleted: Bool { zone.deleted }
    func clearFlags() { zone.deleted = false }
    func beginRun() {}
}

/// `GroupCloudBackend` with no iCloud: zones and shares in memory.
final class GroupsDemoBackend: GroupCloudBackend {
    private let lock = NSLock()
    private var zones: [CKRecordZone.ID: GroupsDemoZone] = [:]
    private var shares: [CKRecordZone.ID: CKShare] = [:]

    func reset() {
        lock.withLock { zones = [:]; shares = [:] }
    }

    func zone(_ zoneID: CKRecordZone.ID) -> GroupsDemoZone {
        lock.withLock {
            if let zone = zones[zoneID] { return zone }
            let zone = GroupsDemoZone()
            zones[zoneID] = zone
            return zone
        }
    }

    func currentUserRecordName() throws -> String { GroupsDemo.myCloudId }
    func createZone(_ zoneID: CKRecordZone.ID) throws { _ = zone(zoneID) }
    func deleteZone(_ zoneID: CKRecordZone.ID) throws { zone(zoneID).reset() }

    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? {
        lock.withLock {
            if let share = shares[zoneID] { return share }
            guard zoneID.ownerName == CKCurrentUserDefaultName else { return nil }
            let share = CKShare(recordZoneID: zoneID)
            share.publicPermission = .none
            shares[zoneID] = share
            return share
        }
    }

    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare {
        lock.withLock { shares[share.recordID.zoneID] = share }
        return share
    }

    func leaveShare(zoneID: CKRecordZone.ID) throws {}
    func accept(_ metadata: CKShare.Metadata) throws {}

    /// The zones this phone registered (the fake cloud has no list of its own across launches).
    private func registered() -> [GroupZoneTarget] {
        guard let account = UIDUserDefaultsManager.shared.currentUserUID else { return [] }
        return GroupLocalStore.registeredZones(account: account, db: .shared)
    }

    func sharedZoneIDs() throws -> [CKRecordZone.ID] { registered().filter { !$0.ownedHere }.map(\.zoneID) }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] { registered().filter(\.ownedHere).map(\.zoneID) }
    func ensureSharedSubscription() throws {}

    var container: CKContainer {
        fatalError("Groups demo: no iCloud container. The demo invite sheet replaces the share sheet.")
    }
}
#endif
