//
//  AllWalletsScreensTests.swift
//  FinovaTests
//
//  The screens of "All wallets", with made-up accounts: the dashboard, the form that splits a total,
//  a category's sheet, the wallets that count, a card's account, and an expense on a wallet's card.
//
//  Set TEST_RUNNER_FINOVA_SNAPSHOT_DIR to collect the PNGs; the XCTAttachments are always produced.
//

import UIKit
import XCTest

@testable import Finova

@MainActor
final class AllWalletsScreensTests: XCTestCase {
    private var window: UIWindow!
    private var uid = ""
    private var nubank: Wallet!
    private var bradesco: Wallet!
    private var card = 0
    private var service: WalletService { .shared }
    private var month: Int { Date().monthAnchor }

    override func setUp() async throws {
        try await super.setUp()
        removeTestRows()
        uid = "test_all_\(UUID().uuidString)"
        UIDUserDefaultsManager.shared.currentUserUID = uid
        TransactionRepository.invalidateCache()
        UserDefaults.standard.set(true, forKey: "plus.founderWelcomeShown.\(uid)")
        // A window with no scene draws white pictures.
        let frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        let main = service.mainCurrency
        nubank = try service.createWallet(name: "Nubank", currency: main, openingBalanceMinor: 250_000)
        bradesco = try service.createWallet(name: "Bradesco", currency: main, openingBalanceMinor: 120_000)
        card = try XCTUnwrap(CreditCardRepository().insertCard(CreditCard(
            name: "Nubank Visa", lastFourDigits: "4242", cardBrand: .visa, closingDay: 20, dueDay: 28,
            creditLimit: 500_000, cardColor: .purple, userId: uid, isDeleted: false, isDefault: true,
            createdAt: Date(), updatedAt: Date())))
        try service.setAccount(nubank.uuid, ofCard: card, isNew: true)
        let form = AddTransactionModalViewModel(transactionRepo: TransactionRepository())
        let today = DateFormatter.fullDateFormatter.string(from: Date())
        _ = form.addTransaction(
            title: "Salary", amount: 800_000, dateString: today, categoryKey: "salary", typeRaw: "income")
        _ = form.addTransaction(
            title: "Market", amount: 42_000, dateString: today, categoryKey: "groceries", typeRaw: "expense")
        _ = form.addTransaction(
            title: "Bakery", amount: 9_000, dateString: today, categoryKey: "groceries", typeRaw: "expense",
            creditCardId: card)
        try service.addEntry(
            walletUuid: bradesco.uuid, kind: .expense, amountMinor: 15_000, date: Date(), title: "Fuel",
            category: "transportation")
    }

    override func tearDown() async throws {
        window.isHidden = true
        window.rootViewController = nil
        TransactionRepository().clearAllTransactionsForTesting()
        removeTestRows()
        UserDefaults.standard.removeObject(forKey: "plus.founderWelcomeShown.\(uid)")
        UIDUserDefaultsManager.shared.signOut()
        try await super.tearDown()
    }

    // MARK: - Tools

    /// Only this class's made-up users.
    private func removeTestRows() {
        for table in ["CurrencyBudgets", "CurrencyBudgetAllocations", "WalletEntries", "Wallets", "CreditCards", "SyncSettings"] {
            XCTAssertTrue(DBHelper.shared.runStatement("DELETE FROM \(table) WHERE user_id LIKE 'test\\_all\\_%' ESCAPE '\\';", []), table)
        }
    }

    private func show(_ screen: UIViewController, inNavigation: Bool = true, height: CGFloat = 852) {
        window.frame.size.height = height
        let root = inNavigation ? UINavigationController(rootViewController: screen) : screen
        (root as? UINavigationController)?.setNavigationBarHidden(true, animated: false)
        window.rootViewController = root
        window.makeKeyAndVisible()
        settle()
    }

    private func settle() {
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        window.layoutIfNeeded()
    }

    private func all<T: UIView>(_ type: T.Type) -> [T] {
        func find(_ view: UIView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(find) }
        return find(window)
    }

    private func texts(_ view: UIView? = nil) -> [String] {
        let view: UIView = view ?? window
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return [(view as? UILabel)?.text, view.accessibilityLabel].compactMap { $0 } + view.subviews.flatMap { texts($0) }
    }

    /// True for a picture with nothing drawn on it.
    private func isOneColor(_ image: UIImage) -> Bool {
        let side = 64
        var pixels = [UInt32](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { bytes in
            guard let source = image.cgImage, let context = CGContext(
                data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return Set(pixels).count < 2
    }

    private func picture(_ name: String) throws {
        let raw = texts().filter {
            $0.hasPrefix("allWallets.") || $0.hasPrefix("addCreditCard.") || $0.hasPrefix("wallet.") || $0.hasPrefix("budgetsTab.")
                || $0.hasPrefix("walletView.")
        }
        XCTAssertEqual(raw, [], "a text has no translation")
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        XCTAssertFalse(isOneColor(image), "\(name) is an empty picture")
        let data = try XCTUnwrap(image.pngData())
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] else { return }
        let language = Locale.preferredLanguages.first?.prefix(2) ?? "en"
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(language).png"))
    }

    private var mainMonth: AllWallets.MainMonth {
        var own = AllWallets.MainMonth()
        own.allocations = BudgetAllocationService().getAllocationsWithUsage(forMonth: month, in: .active)
        own.spending = BudgetAllocationService().getUnallocatedCategoriesWithSpending(forMonth: month, in: .active)
        own.used = 42_000
        return own
    }

    /// A total of 2,000.00 for groceries: 800.00 for Main and 600.00 for Nubank.
    private func planGroceries() throws {
        let subject = PlanSplit.Subject.category(.groceries)
        for (key, amount) in [(BudgetKey.total, 200_000), (service.mainCurrency, 80_000), (BudgetKey.wallet(nubank.uuid), 60_000)] {
            try service.planRows(key).save(amount, for: subject, month: month, reach: .repeating(.everyMonth))
        }
    }

    private func groceries() throws -> AllWallets.Line {
        let view = AllWallets(service: service).month(month, main: mainMonth)
        return try XCTUnwrap(view.lines.first { $0.category == .groceries })
    }

    // MARK: - Screens

    func testTheSplitFormLimitsEachSliderToWhatIsLeft() throws {
        try planGroceries()
        let form = PlanSplitFormViewController(subject: .category(.groceries), month: month, main: mainMonth, opensSplit: true)
        show(form, height: 1_000)
        try picture("split-sliders")
        let sliders = all(PlanSlider.self)
        XCTAssertEqual(sliders.count, 3)
        // Bradesco takes all it can: 2,000.00 less the 1,400.00 of the others.
        let last = try XCTUnwrap(sliders.last)
        last.value = last.maximumValue
        last.sendActions(for: .valueChanged)
        last.sendActions(for: .touchUpInside)
        settle()
        try picture("split-full")
        form.didTapSave()
        let saved = expectation(description: "saved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { saved.fulfill() }
        wait(for: [saved], timeout: 5)
        let line = try groceries()
        XCTAssertEqual(line.allocated, 200_000)
        XCTAssertEqual(line.notInAWallet, 0)
        XCTAssertEqual(line.parts.first { $0.key == BudgetKey.wallet(bradesco.uuid) }?.allocated, 60_000)
    }

    func testANewTotalOpensWithTheSplitClosed() throws {
        show(PlanSplitFormViewController(subject: .limit, month: month, main: mainMonth))
        try picture("split-closed")
    }

    func testEqualPartsFillTheForm() throws {
        try planGroceries()
        service.setSplitPreset(.equal)
        show(PlanSplitFormViewController(subject: .category(.groceries), month: month, main: mainMonth, opensSplit: true), height: 1_000)
        let equal = try XCTUnwrap(all(PlanChip.self).first { $0.title(for: .normal) == "allWallets.preset.equal".localized })
        equal.sendActions(for: .touchUpInside)
        settle()
        try picture("split-equal")
        let percent = try XCTUnwrap(all(PlanChip.self).first { $0.title(for: .normal) == "allWallets.preset.percent".localized })
        percent.sendActions(for: .touchUpInside)
        settle()
        try picture("split-percent")
    }

    func testTheCategorySheetShowsEachPart() throws {
        try planGroceries()
        show(PlanCategoryViewController(line: try groceries(), month: month, note: nil))
        XCTAssertTrue(texts().contains { $0.contains("allWallets.split.notInAWallet".localized) })
        try picture("category")
    }

    func testTheWalletsThatCount() throws {
        show(WalletsInViewViewController())
        try picture("wallets-in-view")
    }

    func testACardSaysItsAccount() throws {
        let flow = AppFlowController()
        let saved = try XCTUnwrap(CreditCardRepository().fetchCard(byId: card))
        show(ViewControllersFactory().makeAddCreditCardViewController(flowDelegate: flow, cardToEdit: saved), height: 1_000)
        XCTAssertTrue(all(UITextField.self).contains { $0.text == "Nubank" })
        try picture("card-account")
    }

    /// A new card with several wallets starts with none, and can't be saved like that.
    func testANewCardMustChooseItsWallet() throws {
        let form = ViewControllersFactory().makeAddCreditCardViewController(flowDelegate: AppFlowController(), cardToEdit: nil)
        show(form, height: 1_000)
        XCTAssertNil(form.contentView.accountIndex)
        form.contentView.nameInput.text = "New card"
        form.contentView.lastFourInput.text = "1111"
        form.contentView.closingDayInput.text = "10"
        form.contentView.dueDayInput.text = "20"
        XCTAssertFalse(form.contentView.validateInputs())
        try picture("card-account-empty")
        let wallet = try input(placeholder: "addTransactionModal.wallet.choose".localized)
        pick(2, in: wallet)
        XCTAssertEqual(form.contentView.accountIndex, 2)
        XCTAssertTrue(form.contentView.validateInputs())
    }

    private func input(placeholder: String) throws -> Input {
        try XCTUnwrap(all(Input.self).first { $0.placeholder == placeholder })
    }

    private func field(_ target: CoachMarkTarget) throws -> Input {
        try XCTUnwrap(all(Input.self).first { $0.accessibilityIdentifier == target.rawValue })
    }

    /// What the wheel and its Done do.
    private func pick(_ row: Int, in input: Input) {
        input.selectPickerValue(at: row)
        input.textField.sendActions(for: .editingChanged)
        input.textField.sendActions(for: .editingDidEnd)
        settle()
    }

    private func newEntry(in account: String) -> AddTransactionModalViewController {
        let form = ViewControllersFactory().makeAddTransactionModalViewController(flowDelegate: AppFlowController())
        form.contentView.startNew(in: account)
        show(form, inNavigation: false)
        return form
    }

    private func payByCard(_ form: AddTransactionModalViewController) throws {
        form.contentView.expenseSelectorButton.variant = .selected
        form.contentView.showPaymentMethodSection(true)
        let title = "addTransactionModal.paymentMethod.creditCard".localized
        try XCTUnwrap(all(PaymentMethodOptionView.self).first { view in
            view.accessibilityLabel == title || allLabels(in: view).contains(title)
        }).onTap?()
        settle()
    }

    private func allLabels(in view: UIView) -> [String] {
        [(view as? UILabel)?.text].compactMap { $0 } + view.subviews.flatMap(allLabels)
    }

    func testTheCardOfAWalletIsPickedInItsForm() throws {
        let form = newEntry(in: nubank.uuid)
        try payByCard(form)
        XCTAssertEqual(form.contentView.getSelectedCreditCardId(), card)
        XCTAssertEqual(form.contentView.chosenAccount, nubank.uuid)
        XCTAssertTrue(texts().contains("addTransactionModal.wallet.ofCard".localized("Nubank")))
        try picture("wallet-expense")
    }

    func testTheCardAndTheWalletFollowEachOther() throws {
        // Bradesco has no card: none is picked alone.
        let form = newEntry(in: bradesco.uuid)
        try payByCard(form)
        XCTAssertNil(form.contentView.getSelectedCreditCardId())
        XCTAssertEqual(form.contentView.chosenAccount, bradesco.uuid)
        // Nubank's card moves the purchase to Nubank.
        pick(0, in: try input(placeholder: "addTransactionModal.paymentMethod.selectCard".localized))
        XCTAssertEqual(form.contentView.getSelectedCreditCardId(), card)
        XCTAssertEqual(form.contentView.chosenAccount, nubank.uuid)
        // Another wallet by hand takes the card away, and says so.
        pick(2, in: try input(placeholder: "addTransactionModal.wallet.choose".localized))
        XCTAssertEqual(form.contentView.chosenAccount, bradesco.uuid)
        XCTAssertNil(form.contentView.getSelectedCreditCardId())
        XCTAssertTrue(texts().contains("addTransactionModal.wallet.cardDropped".localized("Nubank Visa", "Nubank")))
        try picture("wallet-card-dropped")
    }

    func testAnotherWalletKeepsWhatWasTyped() throws {
        let yen = try service.createWallet(name: "Wise", currency: "JPY", openingBalanceMinor: 0)
        let form = newEntry(in: WalletService.mainAccountId)
        let title = try field(.transactionTitle), amount = try field(.transactionAmount)
        title.text = "Dinner"
        amount.setCentsValue(5_000)
        let wallet = try input(placeholder: "addTransactionModal.wallet.choose".localized)
        pick(3, in: wallet)
        XCTAssertEqual(form.contentView.lockedWalletUuid, yen.uuid)
        XCTAssertEqual(amount.currencyCode, "JPY")
        XCTAssertEqual(amount.centsValue, 50, "the number, not a conversion")
        XCTAssertEqual(title.text, "Dinner")
        form.contentView.expenseSelectorButton.variant = .selected
        form.contentView.showPaymentMethodSection(true)
        settle()
        try picture("wallet-other-currency")
        pick(0, in: wallet)
        XCTAssertNil(form.contentView.lockedWalletUuid)
        XCTAssertEqual(amount.currencyCode, service.mainCurrency)
        XCTAssertEqual(amount.centsValue, 5_000)
    }

    /// Archived on another phone while the form is open: it asks again instead of using Main.
    func testAWalletThatIsGoneIsAskedAgain() throws {
        let form = newEntry(in: bradesco.uuid)
        try service.setArchived(uuid: bradesco.uuid, true)
        form.contentView.saveButton.sendActions(for: .touchUpInside)
        XCTAssertNil(form.contentView.chosenAccount)
    }

    func testWithOnlyTheMainAccountThereIsNoField() throws {
        try service.setArchived(uuid: nubank.uuid, true)
        try service.setArchived(uuid: bradesco.uuid, true)
        _ = newEntry(in: WalletService.mainAccountId)
        XCTAssertNil(all(Input.self).first { $0.placeholder == "addTransactionModal.wallet.choose".localized })
    }

    func testTheDashboardOfEveryWallet() throws {
        try planGroceries()
        let flow = AppFlowController()
        let dashboard = ViewControllersFactory().makeDashboardViewController(flowDelegate: flow)
        show(dashboard)
        dashboard.selectAccount(AllWallets.accountId, animated: false)
        settle()
        try picture("dashboard-all")
        dashboard.selectAccount(nubank.uuid, animated: false)
        settle()
        XCTAssertTrue(texts().contains { $0.contains("Bakery") }, "the card purchase is in its wallet's list")
        try picture("dashboard-nubank")
    }

    /// Nubank and Main in a view of their own, next to "All wallets".
    private func makeView() throws -> WalletView {
        try XCTUnwrap(service.createView(name: "Daily banks", accounts: [WalletService.mainAccountId, nubank.uuid]))
    }

    func testTheDashboardOfAView() throws {
        try planGroceries()
        let view = try makeView()
        try service.planRows(view.id).save(150_000, for: .category(.groceries), month: month, reach: .repeating(.everyMonth))
        let flow = AppFlowController()
        let dashboard = ViewControllersFactory().makeDashboardViewController(flowDelegate: flow)
        show(dashboard)
        dashboard.selectAccount(view.id, animated: false)
        settle()
        XCTAssertTrue(texts().contains("Daily banks"), "the chip says the view's name")
        XCTAssertTrue(texts().contains { $0.contains("Bakery") })
        XCTAssertFalse(texts().contains { $0.contains("Fuel") }, "Bradesco is not in it")
        try picture("dashboard-view")
        try service.deleteView(view)
        settle()
        XCTAssertTrue(texts().contains { $0.contains("Fuel") }, "All wallets opens when the view is gone")
    }

    func testTheSwitcherPutsAViewsWalletsInsideIt() throws {
        _ = try makeView()
        let switcher = AccountSwitcher()
        switcher.refresh(selected: AllWallets.accountId)
        func buttons(_ view: UIView) -> [UIButton] { [view as? UIButton].compactMap { $0 } + view.subviews.flatMap(buttons) }
        let menu = try XCTUnwrap(buttons(switcher).first?.menu)
        let titles = menu.children.compactMap { ($0 as? UIAction)?.title }
        let trimmed = titles.map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(trimmed, ["budgetsTab.all".localized, "Daily banks", service.mainAccountName, "Nubank", "Bradesco"])
        let steps = titles.map { title in title.prefix { $0.isWhitespace }.count }
        XCTAssertEqual(steps.map { $0 / max(steps[1], 1) }, [0, 1, 2, 2, 1])
    }

    func testTheViewForm() throws {
        let view = try makeView()
        let form = WalletViewFormViewController(view: view)
        show(form)
        let shown = texts()
        for text in ["Nubank", "Bradesco", "walletView.count".localized(2), "walletView.delete".localized] {
            XCTAssertTrue(shown.contains { $0.contains(text) }, text)
        }
        try picture("view-form")
        show(WalletViewFormViewController(view: nil))
        try picture("view-form-new")
        show(PlanSplitFormViewController(subject: .category(.groceries), month: month, main: mainMonth, view: view, opensSplit: true))
        XCTAssertFalse(texts().contains { $0.contains("Bradesco") })
        try picture("view-split")
    }

    func testTheBudgetsTabOfAView() throws {
        try planGroceries()
        let view = try makeView()
        try service.planRows(view.id).save(300_000, for: .limit, month: month, reach: .repeating(.everyMonth))
        let budgets = BudgetsTabViewController(allCurrenciesAllowed: { true })
        show(budgets, height: 1_400)
        budgets.show(.view(view.id), month: nil)
        settle()
        XCTAssertEqual(budgets.selected, .view(view.id))
        try picture("budgets-tab-view")
    }

    func testTheBudgetsTab() throws {
        try planGroceries()
        try service.planRows(BudgetKey.total).save(500_000, for: .limit, month: month, reach: .repeating(.everyMonth))
        try service.planRows(BudgetKey.wallet(nubank.uuid)).save(150_000, for: .limit, month: month, reach: .repeating(.everyMonth))
        // The screen is SwiftUI, so `texts()` does not see its amounts.
        let budgets = AllCurrenciesBudgetViewModel()
        budgets.load()
        let shown = try XCTUnwrap(budgets.summary.pastMonths.first { $0.monthAnchor == month })
        XCTAssertEqual(shown.totalBudget, 500_000)
        show(BudgetsTabViewController(allCurrenciesAllowed: { true }), height: 1_400)
        try picture("budgets-tab")
    }
}
