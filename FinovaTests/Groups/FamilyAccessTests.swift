//
//  FamilyAccessTests.swift
//  FinovaTests
//
//  What a limited family member may see, spend and change. Made-up people and amounts.
//

import XCTest
#if canImport(Finova)
@testable import Finova
#endif

final class FamilyAccessTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_798_000_000)

    private func person(_ id: String, _ preset: FamilyPreset?, owner: Bool = false,
                        _ change: (inout FamilyAccess) -> Void = { _ in }) -> FamilyPerson {
        var access = preset.map(FamilyAccess.init(preset:))
        if var value = access { change(&value); access = value }
        return FamilyPerson(id: id, name: id, email: "\(id)@example.com", isOwner: owner, hasJoined: true, access: access)
    }

    private func entry(_ id: String, _ key: String?, _ amount: Int, by author: String, income: Bool = false,
                       visibility: [String: Bool] = [:]) -> FamilyEntry {
        FamilyEntry(id: id, title: id, categoryKey: key, amount: amount, isIncome: income, authorId: author,
                    date: day, visibility: visibility)
    }

    private var ana: FamilyPerson {
        person("ana", .teen) {
            $0.setShare(.ownLimit(20_000), for: "market")
            $0.setShare(.ownLimit(12_000), for: "school")
            $0.setShare(.ownLimit(5_000), for: "fun")
            $0.setShare(.progress, for: "savings")
        }
    }

    private var ledger: FamilyLedger {
        FamilyLedger(balance: 420_000, forecast: 344_000, allocations: [
            FamilyAllocation(key: "market", name: "Market", amount: 100_000),
            FamilyAllocation(key: "school", name: "School", amount: 12_000),
            FamilyAllocation(key: "fun", name: "Fun", amount: 10_000),
            FamilyAllocation(key: "savings", name: "Family savings", amount: 50_000),
            FamilyAllocation(key: "housing", name: "Housing", amount: 120_000),
        ], entries: [
            entry("snacks", "market", 7_800, by: "ana"), entry("fruit", "market", 5_000, by: "ana"),
            entry("supplies", "school", 8_500, by: "ana"), entry("ice cream", "fun", 2_000, by: "ana"),
            entry("weekly shopping", "market", 21_000, by: "mom"), entry("rent", "housing", 120_000, by: "dad"),
            entry("saved", "savings", 20_000, by: "dad"), entry("salary", nil, 300_000, by: "dad", income: true),
        ])
    }

    // MARK: - What a limited member sees

    func testTeenSeesOwnLimitsAndOwnExpensesOnly() {
        let view = FamilyMemberView.make(for: ana, in: ledger)
        XCTAssertEqual(view.limits.map(\.name), ["Market", "School", "Fun"])
        XCTAssertEqual(view.limits.map(\.used), [12_800, 8_500, 2_000])
        XCTAssertEqual(view.totalLimit, 37_000)
        XCTAssertEqual(view.totalLeft, 13_700)
        XCTAssertEqual(view.entries.map(\.id), ["snacks", "fruit", "supplies", "ice cream"])
        XCTAssertEqual(view.progress, [.init(key: "savings", name: "Family savings", percent: 40)])
        XCTAssertNil(view.balance)
        XCTAssertNil(view.forecast)
    }

    /// Two groups that differ only in hidden data look exactly the same to the member.
    func testHiddenDataNeverChangesWhatTheMemberGets() throws {
        let before = FamilyMemberView.make(for: ana, in: ledger)
        var generator = SystemRandomNumberGenerator()
        for round in 0..<300 {
            var other = ledger
            other.balance = Int.random(in: -1_000_000...9_000_000, using: &generator)
            other.forecast = Int.random(in: -1_000_000...9_000_000, using: &generator)
            for index in other.allocations.indices where other.allocations[index].key != "savings" {
                other.allocations[index].amount = Int.random(in: 1...9_000_000, using: &generator)
            }
            other.allocations.removeAll { $0.key == "housing" }
            other.allocations.append(FamilyAllocation(key: "secret\(round)", name: "Secret", amount: round + 1))
            other.entries.removeAll { ["rent", "salary", "weekly shopping"].contains($0.id) }
            for index in 0..<Int.random(in: 0...6, using: &generator) {
                let keys = ["market", "school", "fun", "housing", "secret\(round)", nil]
                other.entries.append(entry("x\(index)", keys.randomElement(using: &generator)!,
                                           Int.random(in: 1...500_000, using: &generator), by: ["dad", "mom", "leo"][index % 3],
                                           income: index % 4 == 0, visibility: ["ana": false, "leo": true]))
            }
            XCTAssertEqual(FamilyMemberView.make(for: ana, in: other), before)
        }
        let text = String(decoding: try JSONEncoder().encode(before), as: UTF8.self)
        for secret in ["420000", "344000", "100000", "50000", "120000", "300000", "rent", "Housing", "weekly", "mom", "dad"] {
            XCTAssertFalse(text.contains(secret), "\(secret) reached the member")
        }
    }

    func testNoPresetYetMeansNothingIsSent() {
        XCTAssertEqual(FamilyMemberView.make(for: person("ana", nil), in: ledger), FamilyMemberView(isSettingUp: true))
    }

    func testOwnerAndPartnerSeeEverything() {
        for full in [person("dad", nil, owner: true), person("mom", .partner)] {
            let view = FamilyMemberView.make(for: full, in: ledger)
            XCTAssertEqual(view.entries, ledger.entries)
            XCTAssertEqual(view.balance, 420_000)
        }
    }

    func testPartnerWithASwitchTurnedOffIsLimitedAtOnce() {
        let mom = person("mom", .partner) { $0.seesBalance = false }
        XCTAssertFalse(mom.seesEverything)
        let view = FamilyMemberView.make(for: mom, in: ledger)
        XCTAssertNil(view.balance)
        XCTAssertNil(view.forecast)
        XCTAssertEqual(view.dayBalances, [])
    }

    /// One switch off takes away that one thing, and leaves the rest of a Partner's view as it was.
    func testEachPartnerSwitchTakesAwayOnlyItsOwnPart() {
        func view(_ change: (inout FamilyAccess) -> Void) -> FamilyMemberView {
            FamilyMemberView.make(for: person("mom", .partner, change), in: ledger)
        }
        let noBalance = view { $0.seesBalance = false }
        XCTAssertEqual(noBalance.entries, ledger.entries)
        XCTAssertEqual(noBalance.whole.map(\.limit), ledger.allocations.map(\.amount))
        XCTAssertEqual(noBalance.whole.first?.used, 33_800)
        let noIncome = view { $0.seesIncome = false }
        XCTAssertEqual(noIncome.entries.map(\.id), ledger.entries.filter { !$0.isIncome }.map(\.id))
        XCTAssertEqual(noIncome.balance, 420_000)
        let noOthers = view { $0.seesOthersExpenses = false }
        XCTAssertEqual(noOthers.entries.map(\.id), ["weekly shopping", "salary"])
        XCTAssertEqual(noOthers.whole.count, 5)
        let hidden = view { $0.seesBalance = false; $0.setShare(.hidden, for: "housing") }
        XCTAssertFalse(hidden.whole.contains { $0.key == "housing" })
        XCTAssertFalse(hidden.entries.contains { $0.id == "rent" })
    }

    // MARK: - The month card

    // MARK: - One allocation's details

    private func detail(_ access: FamilyAccess?, isOwner: Bool = false) -> FamilyAllocationDetail? {
        let owner = FamilyPerson(id: "owner", name: "Owner", email: "", isOwner: true)
        var member = FamilyPerson(id: "member", name: "Member", email: "")
        member.access = access
        let date = Date(timeIntervalSince1970: 0)
        func entry(_ id: String, _ key: String, _ amount: Int, _ author: String) -> FamilyEntry {
            FamilyEntry(id: id, title: id, categoryKey: key, amount: amount, isIncome: false, authorId: author, date: date)
        }
        let ledger = FamilyLedger(
            balance: 9_999, forecast: 9_999, allocations: [FamilyAllocation(key: "market", name: "Market", amount: 1_000)],
            entries: [entry("a", "market", 130, "member"), entry("b", "market", 480, "owner"), entry("c", "fun", 7, "member")])
        return .make("market", for: isOwner ? owner : member, people: [owner, member], ledger: ledger)
    }

    func testDetailsDivideTheAllocationForWhoSeesEverything() {
        var teen = FamilyAccess(preset: .teen)
        teen.setShare(.ownLimit(200), for: "market")
        let owner = detail(teen, isOwner: true)
        XCTAssertEqual(owner?.amounts, .group(limit: 1_000, used: 610))
        XCTAssertEqual(owner?.parts, [.init(personId: "member", limit: 200, used: 130), .init(personId: nil, limit: 800, used: 480)])
        XCTAssertEqual(owner?.entries.map(\.id), ["a", "b"])
        XCTAssertEqual(detail(FamilyAccess(preset: .teen), isOwner: true)?.parts, [], "nobody has a part")
    }

    func testDetailsOfALimitedMemberHoldOnlyTheirPart() {
        var access = FamilyAccess(preset: .teen)
        XCTAssertNil(detail(access), "hidden")
        XCTAssertNil(detail(nil), "no preset yet")
        for (share, amounts) in [(FamilyShare.ownLimit(200), FamilyAllocationDetail.Amounts.own(limit: 200, used: 130)),
                                 (.progress, .percent(60)), (.addOnly, .spent(130))] {
            access.setShare(share, for: "market")
            let found = detail(access)
            XCTAssertEqual(found?.amounts, amounts)
            XCTAssertEqual(found?.parts, [])
            XCTAssertEqual(found?.entries.map(\.id), ["a"])
        }
    }

    /// A Partner with something turned off keeps the whole allocation, but not how others are limited.
    func testDetailsOfAPartnerWithoutTheBalance() {
        var access = FamilyAccess(preset: .partner)
        access.seesBalance = false
        XCTAssertEqual(detail(access)?.amounts, .group(limit: 1_000, used: 610))
        XCTAssertEqual(detail(access)?.parts, [])
    }

    func testCardHasABalanceOnlyForWhoMaySeeIt() {
        var group = ledger
        group.dayBalances = [1, 2, 420_000]
        let nobody = person("nina", .helper)
        let cases: [(FamilyPerson, FamilyCard.Kind, Int)] = [
            (person("dad", nil, owner: true), .balance, 420_000), (person("mom", .partner), .balance, 420_000),
            (person("mom", .partner) { $0.seesBalance = false }, .groupLimit, 292_000 - 184_300),
            (ana, .ownLimit, 13_700), (person("leo", .child) { $0.setSimpleLimit(5_000) }, .ownLimit, 5_000),
            (nobody, .spent, 0),
        ]
        for (who, kind, headline) in cases {
            let card = FamilyCard.make(for: who, view: .make(for: who, in: group), allocations: group.allocations)
            XCTAssertEqual(card.kind, kind, who.id)
            XCTAssertEqual(card.headline, headline, who.id)
            if kind != .balance {
                XCTAssertNil(card.balance)
                XCTAssertNil(card.forecast)
                XCTAssertEqual(card.dayBalances, [])
            }
        }
        for who in [ana, nobody] {
            var open = who
            open.access?.seesBalance = true
            let card = FamilyCard.make(for: open, view: .make(for: open, in: group), allocations: group.allocations)
            XCTAssertEqual(card.kind, .balance, "turning the balance on shows it")
            XCTAssertEqual(card.balance, 420_000)
        }
    }

    func testChildHasOneLimitForAllTheirExpenses() {
        let leo = person("leo", .child) { $0.setSimpleLimit(5_000) }
        var group = ledger
        group.entries += [entry("toy", "fun", 1_500, by: "leo"), entry("candy", nil, 500, by: "leo")]
        let view = FamilyMemberView.make(for: leo, in: group)
        XCTAssertEqual(view.limits, [.init(key: nil, name: "", limit: 5_000, used: 2_000)])
        XCTAssertEqual(view.entries.map(\.id), ["toy", "candy"])
    }

    func testHelperGetsPlacesToAddAndNoAmounts() {
        let nina = person("nina", .helper) { $0.setShare(.addOnly, for: "market") }
        let view = FamilyMemberView.make(for: nina, in: ledger)
        XCTAssertEqual(view.addOnly, [.init(key: "market", name: "Market")])
        XCTAssertTrue(view.limits.isEmpty && view.progress.isEmpty && view.entries.isEmpty)
        XCTAssertEqual(FamilySpendCheck.make(amount: 100, categoryKey: "market", view: view), .noLimit)
    }

    // MARK: - One transaction's own setting

    func testTransactionSettingWinsOverItsAllocation() {
        var group = ledger
        group.entries[5].visibility = ["ana": true]
        let view = FamilyMemberView.make(for: ana, in: group)
        XCTAssertTrue(view.entries.contains { $0.id == "rent" })
        XCTAssertEqual(view.entries.first { $0.id == "rent" }?.visibility, [:])
        XCTAssertFalse(view.progress.contains { $0.key == "housing" })
    }

    func testOwnExpenseCannotBeHiddenFromItsAuthor() {
        var group = ledger
        group.entries[0].visibility = ["ana": false]
        XCTAssertEqual(FamilyMemberView.make(for: ana, in: group).entries.count, 4)
    }

    func testOthersExpensesShowOnlyInSharedAllocations() {
        var open = ana
        open.access?.seesOthersExpenses = true
        let ids = FamilyMemberView.make(for: open, in: ledger).entries.map(\.id)
        XCTAssertTrue(ids.contains("weekly shopping"))
        XCTAssertFalse(ids.contains("rent"))
        XCTAssertFalse(ids.contains("saved"), "progress only shows no amounts")
        XCTAssertFalse(ids.contains("salary"))
    }

    // MARK: - Progress

    func testProgressIsRoundedAndHonestAtTheEnds() {
        XCTAssertEqual(FamilyMemberView.roundedPercent(used: 0, of: 1_000), 0)
        XCTAssertEqual(FamilyMemberView.roundedPercent(used: 1, of: 1_000), 10)
        XCTAssertEqual(FamilyMemberView.roundedPercent(used: 449, of: 1_000), 40)
        XCTAssertEqual(FamilyMemberView.roundedPercent(used: 999, of: 1_000), 90)
        XCTAssertEqual(FamilyMemberView.roundedPercent(used: 1_000, of: 1_000), 100)
        XCTAssertEqual(FamilyMemberView.roundedPercent(used: 5_000, of: 1_000), 100)
        XCTAssertEqual(FamilyMemberView.roundedPercent(used: 5, of: 0), 100)
    }

    // MARK: - Before saving

    func testSpendCheck() {
        let view = FamilyMemberView.make(for: ana, in: ledger)
        XCTAssertEqual(FamilySpendCheck.make(amount: 3_000, categoryKey: "market", view: view), .fits(4_200))
        XCTAssertEqual(FamilySpendCheck.make(amount: 7_200, categoryKey: "market", view: view), .fits(0))
        XCTAssertEqual(FamilySpendCheck.make(amount: 9_000, categoryKey: "market", view: view), .over(1_800))
        XCTAssertEqual(FamilySpendCheck.make(amount: 9_000, categoryKey: "housing", view: view), .noLimit)
        XCTAssertEqual(FamilySpendCheck.make(amount: 9_000, categoryKey: nil, view: view), .noLimit)
        XCTAssertEqual(FamilySpendCheck.make(amount: 8_000, categoryKey: "market", view: view, replacing: 7_800), .fits(7_000))
    }

    func testSpendCheckWhenAlreadyOver() {
        let view = FamilyMemberView(limits: [.init(key: "fun", name: "Fun", limit: 1_000, used: 1_500)])
        XCTAssertEqual(FamilySpendCheck.make(amount: 100, categoryKey: "fun", view: view), .over(600))
    }

    // MARK: - Who may change it

    func testWhoMayChangeWhatOthersSee() {
        let dad = person("dad", nil, owner: true)
        let mom = person("mom", .partner)
        let trusted = person("mom", .partner) { $0.setChangeAccess(true) }
        XCTAssertTrue(FamilyAccessRules.canChange(actor: dad, target: ana))
        XCTAssertFalse(FamilyAccessRules.canChange(actor: mom, target: ana))
        XCTAssertTrue(FamilyAccessRules.canChange(actor: trusted, target: ana))
        XCTAssertFalse(FamilyAccessRules.canChange(actor: trusted, target: trusted))
        XCTAssertFalse(FamilyAccessRules.canChange(actor: trusted, target: dad))
        XCTAssertFalse(FamilyAccessRules.canChange(actor: ana, target: mom))
        XCTAssertTrue(FamilyAccessRules.canGrantChangeAccess(actor: dad, target: mom))
        XCTAssertFalse(FamilyAccessRules.canGrantChangeAccess(actor: trusted, target: mom))
        XCTAssertFalse(FamilyAccessRules.canGrantChangeAccess(actor: dad, target: ana))
    }

    func testChangeAccessIsLostWithFullSight() {
        var teen = FamilyAccess(preset: .teen)
        XCTAssertFalse(teen.setChangeAccess(true))
        var partner = FamilyAccess(preset: .partner)
        XCTAssertTrue(partner.setChangeAccess(true))
        partner.seesIncome = false
        XCTAssertFalse(partner.mayChangeAccess)
    }

    func testEditing() {
        let theirs = entry("a", "market", 1, by: "mom"), mine = entry("b", "market", 1, by: "ana")
        XCTAssertTrue(FamilyAccessRules.canEdit(mine, person: ana))
        XCTAssertFalse(FamilyAccessRules.canEdit(theirs, person: ana))
        XCTAssertTrue(FamilyAccessRules.canEdit(mine, person: person("mom", .partner)))
        XCTAssertFalse(FamilyAccessRules.canEdit(mine, person: person("ana", nil)))
    }

    func testBalanceWarning() {
        var access = FamilyAccess(preset: .teen)
        XCTAssertFalse(access.nearlyRevealsBalance)
        access.seesIncome = true
        access.seesOthersExpenses = true
        XCTAssertTrue(access.nearlyRevealsBalance)
        XCTAssertTrue(access.isCustom)
        access.seesBalance = true
        XCTAssertFalse(access.nearlyRevealsBalance)
    }

    func testLimitsGivenOutStayInsideTheAllocation() {
        let leo = person("leo", .teen) { $0.setShare(.ownLimit(15_000), for: "market") }
        let market = ledger.allocations[0]
        XCTAssertEqual(FamilyAccessRules.givenOut("market", people: [ana, leo]), 35_000)
        XCTAssertEqual(FamilyAccessRules.largestLimit(for: ana, in: market, people: [ana, leo]), 85_000)
        XCTAssertEqual(FamilyAccess(preset: .teen).totalLimit, nil)
    }

    // MARK: - Onboarding

    private func plan() -> FamilyPlan {
        FamilyPlan(currency: "USD", owner: FamilyPerson(id: "dad", name: "Dad", email: "dad@example.com"))
    }

    func testOnboardingNeverWaitsForAnInvite() throws {
        var plan = plan()
        XCTAssertFalse(plan.canContinue(from: .name))
        plan.name = "  Silva "
        XCTAssertTrue(plan.canContinue(from: .name))
        try plan.invite(name: "Ana", email: "ana@example.com", id: "ana")
        for step in FamilyPlan.Step.allCases { XCTAssertTrue(plan.canContinue(from: step)) }
        XCTAssertFalse(plan.person("ana")!.hasJoined)
        plan.setPreset(.teen, for: "ana")
        XCTAssertEqual(plan.next(after: .presets), .limits)
    }

    func testStepsSkipWhatHasNothingToAsk() throws {
        var plan = plan()
        XCTAssertEqual(plan.next(after: .people), .ready)
        XCTAssertEqual(plan.previous(before: .ready), .people)
        try plan.invite(name: "Mom", email: "mom@example.com", id: "mom")
        plan.setPreset(.partner, for: "mom")
        XCTAssertEqual(plan.next(after: .presets), .ready)
        XCTAssertEqual(plan.previous(before: .ready), .presets)
        XCTAssertNil(plan.next(after: .ready))
        XCTAssertNil(plan.previous(before: .name))
    }

    func testInviteChecks() throws {
        var plan = plan()
        for bad in ["", "ana", "ana@", "@x.com", "ana@x", "a na@x.com", "a@b@c.com", "a@.com", "a@com."] {
            XCTAssertThrowsError(try plan.invite(name: "Ana", email: bad), bad) { XCTAssertEqual($0 as? FamilyPlan.AddError, .badEmail) }
        }
        XCTAssertThrowsError(try plan.invite(name: " ", email: "a@x.com")) { XCTAssertEqual($0 as? FamilyPlan.AddError, .noName) }
        try plan.invite(name: "Ana", email: "Ana@Example.com ")
        XCTAssertThrowsError(try plan.invite(name: "Ana", email: "ana@example.com")) { XCTAssertEqual($0 as? FamilyPlan.AddError, .duplicate) }
        XCTAssertThrowsError(try plan.invite(name: "Me", email: "DAD@example.com")) { XCTAssertEqual($0 as? FamilyPlan.AddError, .duplicate) }
    }

    func testPresetAgainKeepsLimitsAndAnotherStartsClean() throws {
        var plan = plan()
        try plan.invite(name: "Ana", email: "ana@example.com", id: "ana")
        plan.setPreset(.teen, for: "ana")
        plan.updateAccess(of: "ana") { $0.setShare(.ownLimit(100), for: "market") }
        plan.setPreset(.teen, for: "ana")
        XCTAssertEqual(plan.person("ana")?.access?.totalLimit, 100)
        plan.setPreset(.child, for: "ana")
        XCTAssertNil(plan.person("ana")?.access?.totalLimit)
    }

    func testOwnerCannotBeRemovedOrLimited() {
        var plan = plan()
        plan.remove("dad")
        plan.setPreset(.child, for: "dad")
        XCTAssertEqual(plan.people.count, 1)
        XCTAssertNil(plan.owner.access)
    }

    func testLimitsMakeTheAllocations() throws {
        var plan = plan()
        for id in ["ana", "leo"] {
            try plan.invite(name: id, email: "\(id)@example.com", id: id)
            plan.setPreset(.teen, for: id)
            plan.updateAccess(of: id) { $0.setShare(.ownLimit(10_000), for: "market") }
        }
        plan.setAllocations([FamilyAllocation(key: "market", name: "Market", amount: 0),
                             FamilyAllocation(key: "fun", name: "Fun", amount: 0),
                             FamilyAllocation(key: "school", name: "School", amount: 500)])
        XCTAssertEqual(plan.allocationsToSave().map(\.amount), [20_000, 500])
    }

    // MARK: - An adult with their own money

    /// A build that does not know the word "independent" must read a limited person, not lose the choice.
    func testAnIndependentIsSavedAsALimitedPerson() throws {
        var access = FamilyAccess(preset: .independent)
        access.setCard("card-1", true)
        let data = try JSONEncoder().encode(access)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(raw["preset"] as? String, "teen")
        let back = try JSONDecoder().decode(FamilyAccess.self, from: data)
        XCTAssertEqual(back, access)
        XCTAssertEqual(back.preset, .independent)
        XCTAssertFalse(back.seesEverything)
        XCTAssertFalse(back.isCustom)
        XCTAssertTrue(back.usesCard("card-1"))
        XCTAssertFalse(back.usesCard("card-2"))
    }
}
