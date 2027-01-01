//
//  GroupFamilyScreensTests.swift
//  FinovaTests
//
//  The family screens on a real group in a test database: the group screen's people, choosing what one
//  sees, Save, and "See as". Reads what is really drawn.
//

import CloudKit
import UIKit
import XCTest

@testable import Finova

final class GroupFamilyScreensTests: XCTestCase {
    private let group = "group-screens"
    private let dad = "acct-dad", ana = "acct-ana"
    private var db: DBHelper!
    private var path: URL!
    private var window: UIWindow!

    override func setUpWithError() throws {
        try super.setUpWithError()
        ValueVisibilityStore.shared.setHidden(false)
        GroupOwnershipGate.ownerForTests = true
        path = FileManager.default.temporaryDirectory.appendingPathComponent("GroupFamily-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: "0000000c")
        var family = FamilyGroup(id: group, name: "Casa", ownerUid: dad, ownerName: "Dad",
                                 currency: AppConfig.currencyCode, createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        family.members.append(GroupMember(uid: ana, name: "Ana Silva", joinedAt: Date(timeIntervalSince1970: 1_790_000_100), cloudId: "_ana"))
        XCTAssertTrue(GroupSpaceStore.save(family, db: db, account: dad, zoneOwner: CKCurrentUserDefaultName))
        for (title, category, amount, type) in [("Salary", TransactionCategory.salary, 912_345, "income"),
                                                ("Market", .groceries, 20_000, "expense")] {
            let id = try TransactionRepository(db: db).insertTransactionAndGetId(
                TransactionTestFixtures.makeTransactionModel(title: title, category: category.key, amount: amount, type: type))
            XCTAssertTrue(db.runStatement("UPDATE Transactions SET shared_group_id = ?, user_id = ?, created_by_uid = ? WHERE id = ?;",
                                          [group, dad, dad, id]))
        }
        XCTAssertTrue(db.runStatement("""
            INSERT INTO BudgetAllocations (month_date, category_key, allocated_amount, is_recurring, shared_group_id)
            VALUES (?, ?, 120000, 0, ?);
            """, [Date().monthAnchor, TransactionCategory.groceries.key, group]))
        TransactionRepository.invalidateCache()
        // Without a scene an animated scroll never moves.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
    }

    override func tearDown() {
        UIDUserDefaultsManager.shared.currentUserUID = nil
        GroupOwnershipGate.ownerForTests = nil
        window.isHidden = true
        window = nil
        db = nil
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        TransactionRepository.invalidateCache()
        super.tearDown()
    }

    private func show(_ screen: UIViewController) {
        window.rootViewController = screen
        window.makeKeyAndVisible()
        settle()
    }

    private func settle() {
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        window.layoutIfNeeded()
    }

    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func texts(in view: UIView) -> [String] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return [(view as? UILabel)?.text, view.accessibilityLabel, view.accessibilityValue].compactMap { $0 } + view.subviews.flatMap(texts)
    }

    private func store() throws -> GroupFamilyStore { try XCTUnwrap(GroupFamilyStore(groupId: group, account: dad, db: db)) }
    private var savedAccess: FamilyAccess? { FamilyGroupStore.member(ana, groupId: group, db: db)?.access }

    private func saveButton() throws -> Button {
        try XCTUnwrap(all(Button.self, in: window).first { $0.label == "groups.save".localized })
    }

    func testTheGroupScreenShowsPeopleAsPhotosAndOpensOne() throws {
        let model = GroupDetailsViewModel(groupId: group, account: dad, db: db, hydrated: { _, _ in true })
        var opened: String?
        show(GroupsUI.sheet(GroupDetailsViewController(viewModel: model) { opened = $0; return UIViewController() }))
        let carousel = try XCTUnwrap(all(FamilyPeopleCarousel.self, in: window).first)
        let people = all(UIControl.self, in: carousel).compactMap(\.accessibilityLabel)
        XCTAssertEqual(people.count, 3, "me, Ana, and the + to invite: \(people)")
        all(UIControl.self, in: carousel).first { $0.accessibilityLabel?.hasPrefix("Ana") == true }?.sendActions(for: .touchUpInside)
        XCTAssertEqual(opened, ana)
        XCTAssertFalse(texts(in: window).contains { $0.hasPrefix("family.") || $0.hasPrefix("groups.") }, "a text has no translation")
    }

    func testAPresetWaitsForSave() throws {
        let store = try store()
        show(GroupsUI.sheet(FamilyAccessViewController(store: store, personId: ana)))
        XCTAssertFalse(try saveButton().isEnabled)
        XCTAssertFalse(texts(in: window).contains { $0.hasPrefix("family.") }, "a text has no translation")
        let chips = try XCTUnwrap(all(FamilyChips.self, in: window).first)
        let teen = try XCTUnwrap(FamilyPreset.allCases.firstIndex(of: .teen))
        all(UIButton.self, in: chips)[teen].sendActions(for: .touchUpInside)
        settle()
        XCTAssertTrue(try saveButton().isEnabled)
        XCTAssertNil(savedAccess)
        XCTAssertTrue(texts(in: window).contains(TransactionCategory.groceries.displayName), "the group's own allocations")
        try saveButton().sendActions(for: .touchUpInside)
        settle()
        XCTAssertNil(savedAccess, "first it says when this takes effect")
        XCTAssertTrue(window.rootViewController?.presentedViewController is UIAlertController)
    }

    /// No keyboard appears in a test, so its news is posted, with the page as small as it gets.
    func testTheFieldBeingTypedInIsInView() throws {
        let store = try store()
        let keys = [TransactionCategory.utilities, .salary, .groceries].map(\.key)
        for key in keys {
            XCTAssertTrue(db.runStatement("""
                INSERT OR IGNORE INTO BudgetAllocations (month_date, category_key, allocated_amount, is_recurring, shared_group_id)
                VALUES (?, ?, 90000, 0, ?);
                """, [Date().monthAnchor, key, group]))
        }
        store.reload()
        store.update { $0.setPreset(.teen, for: self.ana) }
        store.update { $0.updateAccess(of: self.ana) { access in keys.forEach { access.setShare(.ownLimit(10_000), for: $0) } } }
        window.frame.size.height = 480
        let screen = FamilyAccessViewController(store: store, personId: ana)
        show(GroupsUI.sheet(screen))
        for field in all(UITextField.self, in: screen.stack) {
            XCTAssertTrue(field.becomeFirstResponder())
            // The simulator's hardware keyboard sends its own "will hide" first.
            settle()
            NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
            settle()
            XCTAssertTrue(screen.carousel.isHidden, "room for the field")
            let place = field.convert(field.bounds, to: screen.scroll)
            XCTAssertTrue(screen.scroll.bounds.contains(CGPoint(x: place.midX, y: place.minY + 1)), "\(place) in \(screen.scroll.bounds)")
            XCTAssertTrue(screen.scroll.bounds.contains(CGPoint(x: place.midX, y: place.maxY - 1)), "\(place) in \(screen.scroll.bounds)")
        }
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        XCTAssertFalse(screen.carousel.isHidden)
    }

    func testAlertSwitchesFitWhatThePersonSees() throws {
        let store = try store()
        store.update { $0.setPreset(.teen, for: self.ana) }
        show(GroupsUI.sheet(FamilyAccessViewController(store: store, personId: ana)))
        XCTAssertTrue(texts(in: window).contains("family.alerts.none".localized("Ana")))
        store.update { $0.updateAccess(of: self.ana) { $0.setShare(.ownLimit(50_000), for: TransactionCategory.groceries.key) } }
        show(GroupsUI.sheet(FamilyAccessViewController(store: store, personId: ana)))
        func toggle(_ key: String) -> UISwitch? { all(UISwitch.self, in: window).first { $0.accessibilityLabel == key.localized } }
        XCTAssertEqual(toggle("family.alerts.limit")?.isOn, true)
        XCTAssertNil(toggle("family.alerts.balance"))
        XCTAssertNil(toggle("family.alerts.activity"))
        let main = try XCTUnwrap(all(UISwitch.self, in: window).first { $0.accessibilityLabel == "family.alerts.on".localized("Ana") })
        main.isOn = false
        main.sendActions(for: .valueChanged)
        settle()
        XCTAssertNil(toggle("family.alerts.limit"))
        XCTAssertEqual(store.plan.person(ana)?.access?.getsAlerts, false)
        XCTAssertNil(savedAccess)
    }

    func testSeeAsShowsTheDraftAndNothingHidden() throws {
        let store = try store()
        store.update { $0.setPreset(.teen, for: self.ana) }
        store.update { $0.updateAccess(of: self.ana) { $0.setShare(.ownLimit(50_000), for: TransactionCategory.groceries.key) } }
        show(FamilyDashboardViewController(store: store, personId: ana))
        let found = texts(in: window)
        XCTAssertTrue(found.contains("family.seeAs.title".localized("Ana")), "\(found)")
        XCTAssertFalse(found.contains { $0.contains("Salary") || $0.contains("Market") })
        XCTAssertFalse(found.contains { $0.filter(\.isNumber).contains("912345") })
        XCTAssertNil(savedAccess)
    }

    func testTheMonthCardOfALimitedPersonHasNoBalance() {
        let month = MonthBudgetCardType(date: Date(), month: "", usedValue: 20_000, budgetLimit: 120_000, finalBalance: 892_345,
                                        currentBalance: 892_345, previousBalance: 1)
        var access = FamilyAccess(preset: .teen)
        access.setShare(.ownLimit(50_000), for: "groceries")
        var view = FamilyMemberView()
        view.limits = [.init(key: "groceries", name: "", limit: 50_000, used: 1_500)]
        let card = FamilyCard.make(for: FamilyPerson(id: ana, name: "Ana", email: "", access: access), view: view, allocations: [])
        let limited = month.limited(to: card)
        XCTAssertEqual([limited.usedValue, limited.budgetLimit], [1_500, 50_000])
        XCTAssertNil(limited.finalBalance)
        XCTAssertNil(limited.currentBalance)
        XCTAssertNil(limited.previousBalance)
    }

    // MARK: - An adult with their own money

    private func money(_ account: String) -> FamilyMoneyService {
        let space = ActiveSpace(db: self.db, defaults: UserDefaults(suiteName: "GroupFamilyScreens-\(UUID().uuidString)")!,
                                account: { account }, isHydrated: { _, _ in true })
        XCTAssertTrue(space.switchTo(.group(group)))
        UIDUserDefaultsManager.shared.currentUserUID = account
        return FamilyMoneyService(account: account, db: db, space: space)
    }

    private func makeAnaIndependent(_ change: (inout FamilyAccess) -> Void = { _ in }) {
        var access = FamilyAccess(preset: .independent)
        change(&access)
        XCTAssertTrue(FamilyGroupStore.save(access, uid: ana, groupId: group, db: db))
        GroupLocalStore.registerZone(.part(groupId: group, zoneName: "GroupPart-\(group)-TEST"), account: ana, db: db)
    }

    private func button(_ label: String) throws -> Button {
        try XCTUnwrap(all(Button.self, in: window).first { $0.title(for: .normal) == label || $0.label == label }, "no \(label)")
    }

    private func assertTranslated(file: StaticString = #filePath, line: UInt = #line) {
        let missing = texts(in: window).filter { $0.hasPrefix("family.") || $0.hasPrefix("groups.") || $0.hasPrefix("wallet.") }
        XCTAssertEqual(missing, [], file: file, line: line)
    }

    private var transfers: [Int] {
        db.queryRows("SELECT amount FROM Transactions WHERE family_transfer IS NOT NULL AND is_deleted = 0;", []).compactMap { $0["amount"] as? Int }
    }

    func testTheFormSendsForTheOwnerAndAsksForEveryoneElse() throws {
        makeAnaIndependent()
        let form = try XCTUnwrap(FamilyTransferViewController(service: money(dad), groupId: group))
        show(form)
        XCTAssertEqual(form.act, .take)
        form.set(from: .personal, to: .group(group))
        XCTAssertEqual(form.act, .give)
        XCTAssertTrue(texts(in: window).contains("family.transfer.hint.give".localized("Casa")))
        assertTranslated()

        let hers = try XCTUnwrap(FamilyTransferViewController(service: money(ana), groupId: group))
        show(hers)
        XCTAssertEqual(hers.act, .give, "hers starts from her own money")
        hers.set(from: .group(group), to: .personal)
        settle()
        XCTAssertEqual(hers.act, .ask)
        try XCTUnwrap(all(Input.self, in: window).first).setCentsValue(5_000)
        try button("family.transfer.ask".localized).sendActions(for: .touchUpInside)
        XCTAssertEqual(transfers, [], "a question moves nothing")
        XCTAssertEqual(money(ana).requests(groupId: group).map(\.request.amount), [5_000])
    }

    func testSendingToSomeoneWaitsForTheirAnswer() throws {
        makeAnaIndependent()
        let form = try XCTUnwrap(FamilyTransferViewController(service: money(dad), groupId: group, person: ana))
        show(form)
        XCTAssertEqual(form.act, .send(ana))
        try XCTUnwrap(all(Input.self, in: window).first).setCentsValue(7_000)
        try button("wallet.transfer.save".localized).sendActions(for: .touchUpInside)
        XCTAssertEqual(transfers, [7_000], "only the group's row")

        let service = money(ana)
        let item = try XCTUnwrap(service.waiting(groupId: group).first)
        show(try XCTUnwrap(FamilyMoneyPrompt.screen(item, service: service)))
        // The sheet's title is drawn in capitals.
        let title = "family.money.incoming.title".localized("Casa")
        XCTAssertTrue(texts(in: window).contains { $0.caseInsensitiveCompare(title) == .orderedSame }, "\(texts(in: window))")
        XCTAssertTrue(texts(in: window).contains(WalletText.money(7_000, AppConfig.currencyCode)))
        assertTranslated()
        try button("family.money.incoming.add".localized).sendActions(for: .touchUpInside)
        XCTAssertEqual(transfers, [7_000, 7_000], "now in Personal too")
        XCTAssertEqual(service.waiting(groupId: group), [])
    }

    func testTheGroupScreenListsWhatWaitsAndHowMuchIsShared() throws {
        makeAnaIndependent()
        _ = try money(dad).move(.groupTo(ana), groupId: group, amount: 7_000, date: Date(), note: nil)
        _ = money(ana)
        let model = GroupDetailsViewModel(groupId: group, account: ana, db: db, hydrated: { _, _ in true })
        show(GroupsUI.sheet(GroupDetailsViewController(viewModel: model) { _ in UIViewController() }))
        let found = texts(in: window)
        let row = try XCTUnwrap(model.moneyRows.first)
        XCTAssertTrue(found.contains(model.moneyText(row)), "\(found)")
        XCTAssertTrue(found.contains("family.sharing.row".localized("family.sharing.nothing".localized)), "\(found)")
        assertTranslated()
    }

    func testTheAdultChoosesWhatTheOwnerSees() throws {
        makeAnaIndependent()
        let service = money(ana)
        let screen = try XCTUnwrap(FamilyShareMoneyViewController(service: service, groupId: group))
        show(screen)
        XCTAssertEqual(screen.level, .nothing)
        assertTranslated()
        XCTAssertNil(FamilyShareMoneyViewController(service: money(dad), groupId: group), "the owner has nothing to share")
        try service.share(.totals, groupId: group)
        XCTAssertEqual(try XCTUnwrap(FamilyShareMoneyViewController(service: service, groupId: group)).level, .totals)
    }

    /// The bill, the card's limit and the others' purchases are not on the page of a shared card.
    func testASharedCardShowsOnlyTheirOwnPurchases() {
        let card = CreditCard(id: 7, name: "Family card", lastFourDigits: "1234", cardBrand: .visa, closingDay: 5, dueDay: 12, creditLimit: nil,
                              cardColor: .allCases[0], userId: dad, isDeleted: false, isDefault: false, createdAt: Date(), updatedAt: Date())
        func row(_ id: Int, _ title: String, _ amount: Int, by: String) -> Transaction {
            Transaction(data: UITransactionData(
                id: id, title: title, amount: amount, dateTimestamp: Int(Date().timeIntervalSince1970), budgetMonthDate: Date().monthAnchor,
                isRecurring: nil, hasInstallments: nil, parentTransactionId: nil, installmentNumber: nil, totalInstallments: nil,
                originalAmount: nil, creditCardId: 7, createdByUid: by, category: .groceries, type: .expense))
        }
        show(FamilyCardViewController(card: card, account: ana) { [dad] in
            [row(1, "Notebook", 60_000, by: "acct-ana"), row(2, "Dad's tools", 77_000, by: dad)]
        })
        let found = texts(in: window)
        XCTAssertTrue(found.contains("Notebook"), "\(found)")
        XCTAssertFalse(found.contains("Dad's tools"))
        XCTAssertFalse(found.contains { $0.filter(\.isNumber).contains("137000") }, "no total of everyone")
        assertTranslated()
    }

    // MARK: - Pictures

    private func picture(_ screen: UIViewController, _ name: String) {
        window.overrideUserInterfaceStyle = .light
        show(screen)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] ?? NSTemporaryDirectory()
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        try? image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("family-\(name)-\(language).png"))
        assertTranslated()
    }

    /// Writes what Ana's phone would send: her own money, as the owner's phone holds it.
    private func shareAnasMoney() throws {
        let pt = Bundle.main.preferredLocalizations.first?.hasPrefix("pt") ?? false
        func entry(_ id: String, _ title: String, _ key: String?, _ amount: Int, income: Bool = false) -> FamilyEntry {
            FamilyEntry(id: id, title: title, categoryKey: key, amount: amount, isIncome: income, authorId: ana, date: Date())
        }
        let month = FamilyShared.Month(income: 250_000, expenses: 96_500, balance: 184_300, entries: [
            entry("pay", pt ? "Estágio" : "Internship", TransactionCategory.salary.key, 250_000, income: true),
            entry("books", pt ? "Livros" : "Books", TransactionCategory.education.key, 36_500),
            entry("trip", pt ? "Viagem" : "Weekend trip", TransactionCategory.entertainment.key, 60_000),
        ])
        let shared = FamilyShared(level: .everything, currency: AppConfig.currencyCode, months: [FamilyPartView.monthKey(Date()): month])
        let zone = FamilyParts.zoneName(groupId: group, uid: ana)
        _ = FamilyPartMirror.load(zone: zone, db: db)
        XCTAssertTrue(db.runStatement("INSERT INTO FamilyPartRows (zone, tbl, uuid, payload, clocks) VALUES (?, ?, ?, ?, ?);", [
            zone, GroupWire.membersTable, GroupWire.memberRowUuid(groupId: group, uid: ana),
            SyncCloudRecordFormat.encodePayload([GroupWire.share: .text(try XCTUnwrap(FamilyText.write(shared)))]),
            SyncCloudRecordFormat.encodeClocks([:]),
        ]))
    }

    /// Every screen of an adult with their own money, for the eye (set FINOVA_SNAPSHOT_DIR to keep them).
    func testPicturesOfAnIndependentAdult() throws {
        let pt = Bundle.main.preferredLocalizations.first?.hasPrefix("pt") ?? false
        makeAnaIndependent { $0.setShare(.ownLimit(50_000), for: TransactionCategory.groceries.key) }
        picture(GroupsUI.sheet(FamilyAccessViewController(store: try store(), personId: ana)), "independent-access")

        let owner = try XCTUnwrap(FamilyTransferViewController(service: money(dad), groupId: group, person: ana))
        show(owner)
        try XCTUnwrap(all(Input.self, in: window).first).setCentsValue(7_000)
        picture(owner, "independent-transfer-owner")
        for (name, from, to) in [("give", FamilyTransferViewController.Side.personal, FamilyTransferViewController.Side.group(group)),
                                 ("take", .group(group), .personal)] {
            let form = try XCTUnwrap(FamilyTransferViewController(service: money(dad), groupId: group))
            show(form)
            form.set(from: from, to: to)
            try XCTUnwrap(all(Input.self, in: window).first).setCentsValue(30_000)
            picture(form, "independent-transfer-\(name)")
        }
        let ask = try XCTUnwrap(FamilyTransferViewController(service: money(ana), groupId: group))
        show(ask)
        ask.set(from: .group(group), to: .personal)
        try XCTUnwrap(all(Input.self, in: window).first).setCentsValue(5_000)
        picture(ask, "independent-transfer-ask")

        _ = try money(dad).move(.groupTo(ana), groupId: group, amount: 7_000, date: Date(), note: nil)
        let hers = money(ana)
        picture(try XCTUnwrap(FamilyMoneyPrompt.screen(try XCTUnwrap(hers.waiting(groupId: group).first), service: hers)), "independent-money-from-group")

        try shareAnasMoney()
        let his = money(dad)
        let card = try XCTUnwrap(FamilyLinkedAccounts.card(service: his, groupId: group, open: { _ in }, total: { 892_345 }))
        let page = UIViewController()
        page.view.backgroundColor = Colors.gray200
        card.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing5),
            card.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: Metrics.spacing5),
            card.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -Metrics.spacing5),
        ])
        picture(page, "independent-linked-card")
        picture(try XCTUnwrap(FamilyLinkedAccountViewController(service: his, groupId: group, uid: ana)), "independent-linked-account")
        picture(FamilyTogetherViewController(service: his, group: try XCTUnwrap(GroupSpaceStore.load(groupId: group, db: db)), groupBalance: 892_345),
                "independent-together")

        let shared = CreditCard(id: 7, name: pt ? "Cartão da família" : "Family card", lastFourDigits: "1234", cardBrand: .visa, closingDay: 5,
                                dueDay: 12, creditLimit: nil, cardColor: .allCases[0], userId: dad, isDeleted: false, isDefault: false,
                                createdAt: Date(), updatedAt: Date())
        func row(_ id: Int, _ title: String, _ amount: Int, _ category: TransactionCategory, month: Int = 0, number: Int? = nil) throws -> Transaction {
            let date = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: month, to: Date()))
            return Transaction(data: UITransactionData(
                id: id, title: title, amount: amount, dateTimestamp: Int(date.timeIntervalSince1970), budgetMonthDate: date.monthAnchor,
                isRecurring: nil, hasInstallments: nil, parentTransactionId: nil, installmentNumber: number, totalInstallments: number == nil ? nil : 3,
                originalAmount: nil, creditCardId: 7, createdByUid: ana, category: category, type: .expense))
        }
        let rows = try [row(1, pt ? "Mercado" : "Market", 8_450, .groceries)]
            + (0..<3).map { try row(2 + $0, pt ? "Fone de ouvido" : "Headphones", 12_000, .entertainment, month: $0, number: $0 + 1) }
        picture(FamilyCardViewController(card: shared, account: ana) { rows }, "independent-shared-card")
    }
}
