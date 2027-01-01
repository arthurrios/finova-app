//
//  FamilyAlertsTests.swift
//  FinovaTests
//
//  Alerts of a limited person: only the kinds that fit what they see, each thing once.
//  The way from the owner's phone to theirs is in `FamilyPartSyncTests`.
//

import XCTest
@testable import Finova

final class FamilyAlertsTests: XCTestCase {
    private func teen(_ amount: Int = 10_000) -> FamilyAccess {
        var access = FamilyAccess(preset: .teen)
        access.setShare(.ownLimit(amount), for: "market")
        return access
    }

    private func view(used: Int, of limit: Int = 10_000) -> FamilyMemberView {
        var view = FamilyMemberView()
        view.limits = [.init(key: "market", name: "", limit: limit, used: used)]
        return view
    }

    private func check(_ access: FamilyAccess, _ view: FamilyMemberView, month: String = "2027-01",
                       _ old: FamilyAlertState?) -> (news: [FamilyAlertNews], state: FamilyAlertState) {
        FamilyAlertRules.check(access, view: view, month: month, old: old)
    }

    func testOnlyKindsThatFitWhatThePersonSeesAreOffered() {
        XCTAssertEqual(FamilyAccess(preset: .partner).availableAlerts, [], "today's alerts")
        XCTAssertEqual(FamilyAccess(preset: .teen).availableAlerts, [], "nothing chosen yet")
        XCTAssertEqual(FamilyAccess(preset: .helper).availableAlerts, [])
        XCTAssertEqual(teen().availableAlerts, [.limit, .changes])
        var child = FamilyAccess(preset: .child)
        child.setSimpleLimit(5_000)
        XCTAssertEqual(child.availableAlerts, [.limit, .changes])
        var access = teen()
        access.setShare(.progress, for: "savings")
        access.seesOthersExpenses = true
        XCTAssertEqual(access.availableAlerts, [.limit, .changes, .allocation, .activity])
        var partner = FamilyAccess(preset: .partner)
        partner.seesIncome = false
        XCTAssertEqual(partner.availableAlerts, [.allocation, .activity, .balance])
        partner.seesBalance = false
        XCTAssertFalse(partner.gets(.balance), "turned on by default, but no longer theirs to see")
    }

    func testTheOwnersChoiceIsKeptInTheSavedText() throws {
        var access = teen()
        XCTAssertTrue(access.gets(.limit))
        XCTAssertFalse(access.isCustom)
        access.setAlert(.limit, false)
        XCTAssertFalse(access.gets(.limit))
        XCTAssertTrue(access.gets(.changes))
        XCTAssertEqual(FamilyAccess(text: access.text), access)
        access.setAlerts(false)
        XCTAssertFalse(access.getsAlerts || access.gets(.changes))
        XCTAssertEqual(FamilyAccess(text: access.text), access)
        access.setAlerts(true)
        XCTAssertEqual(access, teen())
        // A kind this version does not know must not lose the whole choice, and with it the limits.
        access.alertNames = ["limit", "later"]
        XCTAssertEqual(FamilyAccess(text: access.text)?.gets(.limit), true)
    }

    func testALimitIsToldAt80PercentAndWhenUsedUpOnce() {
        var state = check(teen(), view(used: 0), nil).state
        func step(_ used: Int, month: String = "2027-01") -> [FamilyAlertNews] {
            let result = check(teen(), view(used: used), month: month, state)
            state = result.state
            return result.news
        }
        XCTAssertEqual(step(7_999), [])
        XCTAssertEqual(step(8_000), [.limit(key: "market", left: 2_000)])
        XCTAssertEqual(step(9_000), [])
        XCTAssertEqual(step(10_000), [.limit(key: "market", left: 0)])
        XCTAssertEqual(step(12_000), [])
        XCTAssertEqual(step(1_000), [])
        XCTAssertEqual(step(11_000), [.limit(key: "market", left: -1_000)])
        XCTAssertEqual(step(9_000, month: "2027-02"), [.limit(key: "market", left: 1_000)], "a new month")
    }

    func testNothingIsToldTheFirstTimeOrWhenOff() {
        XCTAssertEqual(check(teen(), view(used: 10_000), nil).news, [])
        var off = teen()
        off.setAlerts(false)
        let result = check(off, view(used: 10_000), FamilyAlertState(month: "2027-01"))
        XCTAssertEqual(result.news, [])
        XCTAssertEqual(check(teen(), view(used: 10_000), result.state).news, [], "turned on later: no old news")
    }

    func testChangedLimitsAreTold() {
        let old = check(teen(), view(used: 0), nil).state
        XCTAssertEqual(check(teen(20_000), view(used: 0, of: 20_000), old).news, [.changed(key: "market", amount: 20_000)])
        var none = FamilyAccess(preset: .teen)
        XCTAssertEqual(check(none, FamilyMemberView(), old).news, [.changed(key: "market", amount: nil)])
        none.setAlerts(false)
        XCTAssertEqual(check(none, FamilyMemberView(), old).news, [])
    }

    func testAllocationsAndBalance() {
        var access = FamilyAccess(preset: .teen)
        access.setShare(.progress, for: "savings")
        access.seesBalance = true
        var view = FamilyMemberView()
        view.progress = [.init(key: "savings", name: "", percent: 70)]
        view.forecast = 5
        let old = check(access, view, nil).state
        view.progress = [.init(key: "savings", name: "", percent: 90)]
        view.forecast = -5
        XCTAssertEqual(check(access, view, old).news, [.allocation(key: "savings", isFull: false)], "the balance is off at first")
        access.setAlert(.balance, true)
        XCTAssertEqual(check(access, view, old).news, [.allocation(key: "savings", isFull: false), .balance])
    }
}
