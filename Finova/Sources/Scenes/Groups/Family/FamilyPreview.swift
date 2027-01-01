//
//  FamilyPreview.swift
//  Finova
//
//  A made-up family, in memory only, to see and try the "what each person sees" screens before their
//  data is connected. It never reads or writes the ledger, a group, iCloud or Google Drive.
//

import UIKit

/// The group the family screens show and change.
final class FamilyStore {
    private(set) var plan: FamilyPlan
    private(set) var ledger: FamilyLedger
    /// Called after every change.
    var onChange: (() -> Void)?

    init(plan: FamilyPlan, ledger: FamilyLedger) {
        self.plan = plan
        self.ledger = ledger
    }

    func update(_ change: (inout FamilyPlan) -> Void) {
        change(&plan)
        onChange?()
    }

    func setVisibility(_ shown: Bool?, of entryId: String, for personId: String) {
        guard let index = ledger.entries.firstIndex(where: { $0.id == entryId }) else { return }
        ledger.entries[index].visibility[personId] = shown
        onChange?()
    }

    func view(for personId: String) -> FamilyMemberView {
        plan.person(personId).map { FamilyMemberView.make(for: $0, in: ledger) } ?? FamilyMemberView(isSettingUp: true)
    }
}

enum FamilyPreview {
    static let dad = "dad", mom = "mom", ana = "ana", leo = "leo", nina = "nina"

    private static var isPortuguese: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("pt") ?? false }
    private static func text(_ en: String, _ pt: String) -> String { isPortuguese ? pt : en }

    private static func minor(_ major: Int) -> Int {
        major * Int(pow(10, Double(CurrencyUtils.fractionDigits(for: AppConfig.currencyCode))))
    }

    /// Sample faces are not in the app: a simulator reads them from the folder in `FAMILY_PHOTOS`.
    /// Everywhere else the people show their initials.
    static func photo(_ name: String?) -> UIImage? {
        guard let name, let folder = ProcessInfo.processInfo.environment["FAMILY_PHOTOS"] else { return nil }
        return UIImage(contentsOfFile: folder + "/\(name).png")
    }

    static let market = TransactionCategory.groceries.key
    static let school = TransactionCategory.education.key
    static let fun = TransactionCategory.entertainment.key
    static let savings = TransactionCategory.savings.key
    static let housing = TransactionCategory.homeMaintenance.key

    private static func name(_ key: String) -> String { TransactionCategory(key: key).displayName }

    private static var owner: FamilyPerson {
        FamilyPerson(id: dad, name: text("Dad", "Pai"), email: "dad@example.com", photoName: dad)
    }

    /// An empty onboarding, or one already filled in, to open any step.
    static func newPlan(filled: Bool) -> FamilyPlan {
        var plan = FamilyPlan(currency: AppConfig.currencyCode, owner: owner)
        plan.setAllocations([market, school, fun, savings, housing].map { FamilyAllocation(key: $0, name: name($0), amount: 0) })
        guard filled else { return plan }
        plan.name = text("Silva family", "Família Silva")
        for (id, name) in [(mom, text("Mom", "Mãe")), (ana, "Ana"), (leo, "Leo"), (nina, "Nina")] {
            _ = try? plan.invite(name: name, email: "\(id)@example.com", id: id, photoName: id == nina ? nil : id)
        }
        plan.setPreset(.partner, for: mom)
        plan.setPreset(.teen, for: ana)
        plan.setPreset(.child, for: leo)
        plan.setPreset(.helper, for: nina)
        plan.updateAccess(of: ana) {
            $0.setShare(.ownLimit(minor(200)), for: market)
            $0.setShare(.ownLimit(minor(120)), for: school)
            $0.setShare(.ownLimit(minor(50)), for: fun)
            $0.setShare(.progress, for: savings)
        }
        plan.updateAccess(of: leo) { $0.setSimpleLimit(minor(50)) }
        plan.updateAccess(of: nina) { $0.setShare(.addOnly, for: market) }
        return plan
    }

    /// The Silva family in the middle of a month. Everyone joined but Nina.
    static func family() -> FamilyStore {
        var plan = newPlan(filled: true)
        plan.setAllocations([(market, 1_000), (school, 120), (fun, 100), (savings, 500), (housing, 1_200)]
            .map { FamilyAllocation(key: $0.0, name: name($0.0), amount: minor($0.1)) })
        plan.markJoined([mom, ana, leo])

        let today = Date()
        func entry(_ id: String, _ title: String, _ key: String?, _ amount: Int, _ author: String, _ daysAgo: Int,
                   income: Bool = false) -> FamilyEntry {
            FamilyEntry(id: id, title: title, categoryKey: key, amount: minor(amount), isIncome: income, authorId: author,
                        date: Calendar.current.date(byAdding: .day, value: -daysAgo, to: today) ?? today)
        }
        let entries = [
            entry("ice", text("Ice cream", "Sorvete"), fun, 20, ana, 1),
            entry("snacks", text("Snacks for school", "Lanche da escola"), market, 78, ana, 4),
            entry("weekly", text("Weekly shopping", "Compras da semana"), market, 210, mom, 9),
            entry("supplies", text("School supplies", "Material escolar"), school, 85, ana, 16),
            entry("toy", text("Board game", "Jogo de tabuleiro"), fun, 45, leo, 17),
            entry("fruit", text("Fruit", "Frutas"), market, 50, ana, 22),
            entry("month", text("Monthly shopping", "Compras do mês"), market, 272, dad, 24),
            entry("saved", text("Savings", "Poupança"), savings, 200, dad, 25),
            entry("rent", text("Rent", "Aluguel"), housing, 1_200, dad, 26),
            entry("salary", text("Salary", "Salário"), nil, 3_000, dad, 30, income: true),
        ]
        return FamilyStore(plan: plan, ledger: FamilyLedger(
            balance: minor(4_200), forecast: minor(3_440), allocations: plan.allocations, entries: entries))
    }
}
