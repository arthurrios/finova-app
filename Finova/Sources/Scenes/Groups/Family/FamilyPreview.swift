//
//  FamilyPreview.swift
//  Finova
//
//  A made-up family, in memory only, to see and try the "what each person sees" screens before their
//  data is connected. It never reads or writes the ledger, a group, iCloud or Google Drive.
//

import UIKit

/// A card of the group the owner can let someone use.
struct FamilyCardChoice: Equatable {
    /// The card's uuid.
    let id: String
    let name: String
}

/// The group the family screens show and change.
class FamilyStore {
    private(set) var plan: FamilyPlan
    private(set) var ledger: FamilyLedger
    private var listeners: [(owner: () -> AnyObject?, call: () -> Void)] = []

    init(plan: FamilyPlan, ledger: FamilyLedger) {
        self.plan = plan
        self.ledger = ledger
    }

    // What the real group answers differently (`GroupFamilyStore`).

    /// The month "See as" opens on.
    var month: Date { FamilyPreview.storyMonth() }
    /// A real group: changes wait for Save, and "See as" only looks.
    var isReal: Bool { false }
    /// The people whose settings were changed and not saved yet.
    var changed: [FamilyPerson] { [] }
    func save() async throws {}
    func discard() {}
    var cards: [FamilyCardChoice] { [FamilyCardChoice(id: "family-card", name: FamilyPreview.cardName)] }
    func photo(of person: FamilyPerson) -> UIImage? { FamilyPreview.photo(person.photoName) }
    /// Under a person's photo.
    func caption(of person: FamilyPerson) -> String { FamilyUI.presetName(person.access) }

    func replace(_ plan: FamilyPlan, ledger: FamilyLedger) {
        self.plan = plan
        self.ledger = ledger
        onChange()
    }

    /// `call` runs after every change, for as long as `owner` lives.
    func observe(_ owner: AnyObject, _ call: @escaping () -> Void) {
        listeners.append(({ [weak owner] in owner }, call))
    }

    private func onChange() {
        listeners.removeAll { $0.owner() == nil }
        listeners.forEach { $0.call() }
    }

    func update(_ change: (inout FamilyPlan) -> Void) {
        change(&plan)
        onChange()
    }

    func setVisibility(_ shown: Bool?, of entryId: String, for personId: String) {
        guard let index = ledger.entries.firstIndex(where: { $0.id == entryId }) else { return }
        ledger.entries[index].visibility[personId] = shown
        onChange()
    }

    func remove(_ entryId: String) {
        ledger.entries.removeAll { $0.id == entryId }
        onChange()
    }

    func view(for personId: String, month: Date? = nil) -> FamilyMemberView {
        let ledger = month.map { self.ledger(in: $0) } ?? self.ledger
        return plan.person(personId).map { FamilyMemberView.make(for: $0, in: ledger) } ?? FamilyMemberView(isSettingUp: true)
    }

    /// One month of the group: its expenses, and the balance at the end of each of its days.
    func ledger(in month: Date, today: Date = Date()) -> FamilyLedger {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let days = calendar.range(of: .day, in: .month, for: month)?.count else { return ledger }
        var copy = ledger
        copy.entries = ledger.entries.filter { interval.contains($0.date) && $0.date < interval.end }
        copy.dayBalances = (1...days).map { day in
            let end = calendar.date(byAdding: .day, value: day, to: interval.start) ?? interval.end
            // `balance` counts every entry, so take off the ones after this day.
            return ledger.entries.filter { $0.date >= end }.reduce(ledger.balance) { $0 + ($1.isIncome ? -$1.amount : $1.amount) }
        }
        let isCurrent = calendar.isDate(month, equalTo: today, toGranularity: .month)
        copy.forecast = copy.dayBalances.last ?? ledger.balance
        copy.balance = isCurrent ? copy.dayBalances[calendar.component(.day, from: today) - 1] : copy.forecast
        return copy
    }
}

enum FamilyPreview {
    static let dad = "dad", mom = "mom", ana = "ana", leo = "leo", nina = "nina"

    private static var isPortuguese: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("pt") ?? false }
    private static func text(_ en: String, _ pt: String) -> String { isPortuguese ? pt : en }

    static var cardName: String { text("Family card", "Cartão da família") }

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

    /// The month the made-up expenses fall in: this one from day 20 on, else the month before, so the
    /// list is never empty.
    static func storyMonth(today: Date = Date()) -> Date {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .month, for: today)?.start ?? today
        return calendar.component(.day, from: today) >= 20
            ? start : calendar.date(byAdding: .month, value: -1, to: start) ?? start
    }

    private static func entry(_ id: String, _ title: String, _ key: String?, _ amount: Int, _ author: String, _ day: Int,
                              income: Bool = false) -> FamilyEntry {
        let date = Calendar.current.date(byAdding: .hour, value: (day - 1) * 24 + 12, to: storyMonth()) ?? storyMonth()
        return FamilyEntry(id: id, title: title, categoryKey: key, amount: minor(amount), isIncome: income, authorId: author, date: date)
    }

    /// The group just set up in the preview, with sample expenses so each choice can be seen: the
    /// owner's, and one of each other person.
    static func open(_ plan: FamilyPlan) -> FamilyStore {
        var plan = plan
        let amounts = [market: 1_000, school: 120, fun: 100, savings: 500, housing: 1_200]
        plan.setAllocations(plan.allocations.map {
            FamilyAllocation(key: $0.key, name: $0.name, amount: max(minor(amounts[$0.key] ?? 0),
                                                                     FamilyAccessRules.givenOut($0.key, people: plan.people)))
        })
        var entries = ownerEntries
        for (index, person) in plan.invited.enumerated() {
            let key = plan.allocations.first {
                if case .ownLimit = person.access?.share($0.key) { return true }
                return false
            }?.key ?? market
            entries.append(entry("own-\(person.id)", text("Snacks", "Lanche"), key, 12 + index, person.id, 15 + index % 5))
        }
        return FamilyStore(plan: plan, ledger: FamilyLedger(
            balance: minor(4_200), forecast: minor(4_200), allocations: plan.allocations, entries: entries))
    }

    private static var ownerEntries: [FamilyEntry] {
        [
            entry("month", text("Monthly shopping", "Compras do mês"), market, 272, dad, 7),
            entry("saved", text("Monthly deposit", "Depósito do mês"), savings, 200, dad, 6),
            entry("rent", text("Rent", "Aluguel"), housing, 1_200, dad, 5),
            entry("salary", text("Salary", "Salário"), nil, 3_000, dad, 1, income: true),
        ]
    }

    /// The Silva family in one month. Everyone joined but Nina.
    static func family() -> FamilyStore {
        var plan = newPlan(filled: true)
        plan.setAllocations([(market, 1_000), (school, 120), (fun, 100), (savings, 500), (housing, 1_200)]
            .map { FamilyAllocation(key: $0.0, name: name($0.0), amount: minor($0.1)) })
        plan.markJoined([mom, ana, leo])

        let entries = [
            entry("ice", text("Ice cream", "Sorvete"), fun, 20, ana, 20),
            entry("snacks", text("Snacks for school", "Lanche da escola"), market, 78, ana, 18),
            entry("weekly", text("Weekly shopping", "Compras da semana"), market, 210, mom, 16),
            entry("supplies", text("School supplies", "Material escolar"), school, 85, ana, 15),
            entry("toy", text("Board game", "Jogo de tabuleiro"), fun, 45, leo, 14),
            entry("fruit", text("Fruit", "Frutas"), market, 50, ana, 9),
        ] + ownerEntries
        return FamilyStore(plan: plan, ledger: FamilyLedger(
            balance: minor(4_200), forecast: minor(4_200), allocations: plan.allocations, entries: entries))
    }
}
