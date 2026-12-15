//
//  GiftListTests.swift
//  FinovaTests
//
//  The gift list (docs/gift-list.md): Firestore doc parsing, expiry, revoke and the store mix.
//

import XCTest
@testable import Finova

final class GiftListTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!
    private let day: TimeInterval = 24 * 60 * 60

    private func doc(_ fields: String) -> Data {
        Data(#"{"name":"projects/p/databases/(default)/documents/gifts/a@b.com","fields":{\#(fields)}}"#.utf8)
    }

    // MARK: Parsing

    func testPlusWithNoEnd() {
        let gift = GiftList.parse(doc(#""tier":{"stringValue":"plus"},"note":{"stringValue":"Mom"}"#), checkedAt: now)
        XCTAssertEqual(gift, Gift(tier: .plus, until: nil, checkedAt: now))
    }

    func testFamilyGiftOwnsAGroupOnIOS() {
        let gift = GiftList.parse(doc(#""tier":{"stringValue":" Family "}"#), checkedAt: now)
        XCTAssertEqual(gift?.tier, .familyOwner)
        let plan = EntitlementPolicy.combine(store: .free, gift: EntitlementPolicy.giftTier(gift, now: now))
        XCTAssertTrue(EntitlementPolicy.canOwnGroup(.init(tier: plan.tier, now: now)))
    }

    func testUntilWithAndWithoutFraction() {
        let a = GiftList.parse(doc(#""tier":{"stringValue":"plus"},"until":{"timestampValue":"2027-03-01T03:00:00Z"}"#), checkedAt: now)
        let b = GiftList.parse(doc(#""tier":{"stringValue":"plus"},"until":{"timestampValue":"2027-03-01T03:00:00.250Z"}"#), checkedAt: now)
        XCTAssertEqual(a?.until, ISO8601DateFormatter().date(from: "2027-03-01T03:00:00Z"))
        XCTAssertNotNil(b?.until)
    }

    func testUnknownTierBrokenDateOrEndedGiveNothing() {
        XCTAssertNil(GiftList.parse(doc(#""tier":{"stringValue":"gold"}"#), checkedAt: now))
        XCTAssertNil(GiftList.parse(doc(#""note":{"stringValue":"no tier"}"#), checkedAt: now))
        XCTAssertNil(GiftList.parse(doc(#""tier":{"stringValue":"plus"},"until":{"timestampValue":"soon"}"#), checkedAt: now))
        XCTAssertNil(GiftList.parse(doc(#""tier":{"stringValue":"plus"},"until":{"timestampValue":"2026-12-01T00:00:00Z"}"#), checkedAt: now))
        XCTAssertNil(GiftList.parse(Data("not json".utf8), checkedAt: now))
    }

    // MARK: HTTP answers (revoke)

    func testAnswers() {
        let ok = doc(#""tier":{"stringValue":"plus"}"#)
        XCTAssertEqual(GiftList.interpret(status: 200, data: ok, now: now), .gift(Gift(tier: .plus, until: nil, checkedAt: now)))
        XCTAssertEqual(GiftList.interpret(status: 404, data: Data(), now: now), .none, "doc removed = gift revoked")
        XCTAssertEqual(GiftList.interpret(status: 403, data: Data(), now: now), .none, "rules said no")
        XCTAssertEqual(GiftList.interpret(status: 503, data: Data(), now: now), .failed, "keep the remembered gift")
        XCTAssertEqual(GiftList.interpret(status: 200, data: doc(#""tier":{"stringValue":"x"}"#), now: now), .none)
    }

    func testDocumentAddress() {
        let url = GiftList.documentURL(projectID: "mybudget-9ac94", docID: GiftList.documentID(email: " Ana.Silva+t@Gmail.com "))
        XCTAssertEqual(url?.absoluteString,
                       "https://firestore.googleapis.com/v1/projects/mybudget-9ac94/databases/(default)/documents/gifts/ana.silva+t@gmail.com")
        // A uid keeps its case.
        XCTAssertEqual(GiftList.documentURL(projectID: "p", docID: "AbC123xyz")?.absoluteString,
                       "https://firestore.googleapis.com/v1/projects/p/databases/(default)/documents/gifts/AbC123xyz")
        XCTAssertNil(GiftList.documentURL(projectID: "p", docID: "  "))
    }

    func testEmailDocAndUidDocTogether() {
        let plus = GiftFetchResult.gift(Gift(tier: .plus, until: now.addingTimeInterval(day), checkedAt: now))
        let plusLonger = GiftFetchResult.gift(Gift(tier: .plus, until: nil, checkedAt: now))
        let family = GiftFetchResult.gift(Gift(tier: .familyOwner, until: now.addingTimeInterval(day), checkedAt: now))
        XCTAssertEqual(GiftList.merge([.none, plus]), plus, "Apple Hide My Email: the uid doc counts")
        XCTAssertEqual(GiftList.merge([plusLonger, family]), family)
        XCTAssertEqual(GiftList.merge([plus, plusLonger]), plusLonger, "same tier: the later end")
        XCTAssertEqual(GiftList.merge([.failed, plus]), plus)
        XCTAssertEqual(GiftList.merge([.none, .failed]), .failed, "keep the remembered gift")
        XCTAssertEqual(GiftList.merge([.none, .none]), .none)
    }

    // MARK: Expiry and offline trust

    func testExpiryAndOfflineLimit() {
        let gift = Gift(tier: .plus, until: now.addingTimeInterval(5 * day), checkedAt: now)
        XCTAssertEqual(EntitlementPolicy.giftTier(gift, now: now.addingTimeInterval(4 * day)), .plus)
        XCTAssertNil(EntitlementPolicy.giftTier(gift, now: now.addingTimeInterval(5 * day)), "ends on its date")
        let forever = Gift(tier: .plus, until: nil, checkedAt: now)
        XCTAssertEqual(EntitlementPolicy.giftTier(forever, now: now.addingTimeInterval(13 * day)), .plus)
        XCTAssertNil(EntitlementPolicy.giftTier(forever, now: now.addingTimeInterval(14 * day)), "not checked for 14 days")
        XCTAssertNil(EntitlementPolicy.giftTier(nil, now: now))
    }

    // MARK: Gift and store together

    func testHigherOfTheTwoWins() {
        XCTAssertTrue(EntitlementPolicy.combine(store: nil, gift: .plus) == (.plus, true))
        XCTAssertTrue(EntitlementPolicy.combine(store: .free, gift: .plus) == (.plus, true))
        XCTAssertTrue(EntitlementPolicy.combine(store: .plus, gift: .plus) == (.plus, false), "a buyer shows as a buyer")
        XCTAssertTrue(EntitlementPolicy.combine(store: .plus, gift: .familyOwner) == (.familyOwner, true))
        XCTAssertTrue(EntitlementPolicy.combine(store: .familyOwner, gift: .plus) == (.familyOwner, false))
        XCTAssertTrue(EntitlementPolicy.combine(store: .free, gift: nil) == (.free, false))
    }

    func testGiftOpensPlusAndHidesAds() {
        let plan = EntitlementPolicy.combine(store: .free, gift: .plus)
        let s = EntitlementPolicy.State(tier: plan.tier, planFromGift: plan.fromGift, now: now)
        XCTAssertTrue(EntitlementPolicy.hasPlus(s))
        XCTAssertTrue(EntitlementPolicy.hidesAds(s))
        XCTAssertTrue(EntitlementPolicy.canSync(s))
        XCTAssertTrue(EntitlementPolicy.canCreateWallet(s, existing: 3))
        XCTAssertFalse(EntitlementPolicy.canOwnGroup(s))
        // Revoked: back to Free with ads.
        let revoked = EntitlementPolicy.State(tier: EntitlementPolicy.combine(store: .free, gift: nil).tier, now: now)
        XCTAssertFalse(EntitlementPolicy.hasPlus(revoked))
    }

    // MARK: driveGroups (Google Drive family groups for picked people)

    private func drive(until: Date? = nil, checked: Date? = nil) -> DriveGroupsGift {
        DriveGroupsGift(until: until, checkedAt: checked ?? now)
    }

    func testDriveGroupsWithNoTierGivesNoPlan() {
        let gift = GiftList.parse(doc(#""driveGroups":{"booleanValue":true}"#), checkedAt: now)
        XCTAssertEqual(gift, Gift(tier: nil, until: nil, checkedAt: now, driveGroups: drive()))
        XCTAssertNil(EntitlementPolicy.giftTier(gift, now: now), "No tier = no free plan")
        XCTAssertTrue(GiftList.allowsDriveGroups(gift, now: now))
    }

    func testDriveGroupsWithATier() {
        let gift = GiftList.parse(doc(#""tier":{"stringValue":"family"},"driveGroups":{"booleanValue":true}"#), checkedAt: now)
        XCTAssertEqual(gift?.tier, .familyOwner)
        XCTAssertTrue(GiftList.allowsDriveGroups(gift, now: now))
    }

    func testNoOrFalseDriveGroupsIsOff() {
        let plus = GiftList.parse(doc(#""tier":{"stringValue":"plus"}"#), checkedAt: now)
        XCTAssertFalse(GiftList.allowsDriveGroups(plus, now: now))
        let off = GiftList.parse(doc(#""tier":{"stringValue":"plus"},"driveGroups":{"booleanValue":false}"#), checkedAt: now)
        XCTAssertFalse(GiftList.allowsDriveGroups(off, now: now))
        XCTAssertNil(GiftList.parse(doc(#""driveGroups":{"booleanValue":false}"#), checkedAt: now))
        XCTAssertNil(GiftList.parse(doc(#""driveGroups":{"stringValue":"true"}"#), checkedAt: now), "Only a real boolean")
        XCTAssertFalse(GiftList.allowsDriveGroups(nil, now: now))
    }

    func testDriveGroupsEndsLikeTheGift() {
        let parsed = GiftList.parse(doc(#""driveGroups":{"booleanValue":true},"until":{"timestampValue":"2026-12-17T12:00:00Z"}"#), checkedAt: now)
        XCTAssertTrue(GiftList.allowsDriveGroups(parsed, now: now))
        XCTAssertFalse(GiftList.allowsDriveGroups(parsed, now: now.addingTimeInterval(2 * day)), "until passed")
        let forever = Gift(tier: nil, until: nil, checkedAt: now, driveGroups: drive())
        XCTAssertTrue(GiftList.allowsDriveGroups(forever, now: now.addingTimeInterval(13 * day)))
        XCTAssertFalse(GiftList.allowsDriveGroups(forever, now: now.addingTimeInterval(15 * day)), "offline max 14 days")
        // Removed doc: the app forgets the gift, so Drive groups go off.
        XCTAssertEqual(GiftList.interpret(status: 404, data: Data(), now: now), .none)
    }

    func testMergeKeepsDriveGroupsFromEitherDoc() {
        let plus = GiftFetchResult.gift(Gift(tier: .plus, until: nil, checkedAt: now))
        let driveOnly = GiftFetchResult.gift(Gift(tier: nil, until: nil, checkedAt: now, driveGroups: drive()))
        let both = GiftFetchResult.gift(Gift(tier: .plus, until: nil, checkedAt: now, driveGroups: drive()))
        XCTAssertEqual(GiftList.merge([plus, driveOnly]), both)
        XCTAssertEqual(GiftList.merge([driveOnly, plus]), both)
        XCTAssertEqual(GiftList.merge([driveOnly, .none]), driveOnly)
        XCTAssertEqual(GiftList.merge([plus, .none]), plus)
    }

    /// Each part keeps its own doc's end, in both orders.
    func testMergeKeepsEachEndDate() throws {
        let soon = now.addingTimeInterval(4 * day)
        // A: plan with no end + Drive groups until soon → Drive groups stop at soon, plan goes on.
        let planForever = GiftFetchResult.gift(Gift(tier: .plus, until: nil, checkedAt: now))
        let driveSoon = GiftFetchResult.gift(Gift(tier: nil, until: soon, checkedAt: now, driveGroups: drive(until: soon)))
        for results in [[planForever, driveSoon], [driveSoon, planForever]] {
            guard case .gift(let a) = GiftList.merge(results) else { return XCTFail("gift") }
            XCTAssertNil(a.until)
            XCTAssertFalse(GiftList.allowsDriveGroups(a, now: soon.addingTimeInterval(1)), "Arthur's end date counts")
            XCTAssertEqual(EntitlementPolicy.giftTier(a, now: soon.addingTimeInterval(1)), .plus)
        }
        // B: plan until soon + Drive groups with no end → Drive groups go on after the plan ends.
        let planSoon = GiftFetchResult.gift(Gift(tier: .plus, until: soon, checkedAt: now))
        let driveForever = GiftFetchResult.gift(Gift(tier: nil, until: nil, checkedAt: now, driveGroups: drive()))
        for results in [[planSoon, driveForever], [driveForever, planSoon]] {
            guard case .gift(let b) = GiftList.merge(results) else { return XCTFail("gift") }
            XCTAssertTrue(GiftList.allowsDriveGroups(b, now: soon.addingTimeInterval(day)))
            XCTAssertNil(EntitlementPolicy.giftTier(b, now: soon.addingTimeInterval(1)))
        }
    }

    /// One doc fails (network): the remembered Drive groups stay; the 14 days count from the last
    /// real answer.
    func testAFailedDocKeepsTheRememberedDriveGroups() {
        let earlier = now.addingTimeInterval(-3 * day)
        let remembered = Gift(tier: .plus, until: nil, checkedAt: earlier, driveGroups: drive(checked: earlier))
        let plus = GiftFetchResult.gift(Gift(tier: .plus, until: nil, checkedAt: now))
        guard case .gift(let kept) = GiftList.merge([plus, .failed], remembered: remembered) else { return XCTFail("gift") }
        XCTAssertEqual(kept.driveGroups, drive(checked: earlier))
        XCTAssertTrue(GiftList.allowsDriveGroups(kept, now: now))
        XCTAssertFalse(GiftList.allowsDriveGroups(kept, now: earlier.addingTimeInterval(15 * day)))
        // Both docs answered with no driveGroups: it is off (removed by Arthur).
        guard case .gift(let off) = GiftList.merge([plus, .none], remembered: remembered) else { return XCTFail("gift") }
        XCTAssertNil(off.driveGroups)
        // Everything failed: keep the whole remembered gift.
        XCTAssertEqual(GiftList.merge([.failed, .failed], remembered: remembered), .failed)
    }

    func testAnOldSavedGiftStillReads() throws {
        // Saved before `driveGroups` existed.
        let old = Data(#"{"tier":"plus","checkedAt":0}"#.utf8)
        let gift = try JSONDecoder().decode(Gift.self, from: old)
        XCTAssertEqual(gift.tier, .plus)
        XCTAssertNil(gift.driveGroups)
        XCTAssertFalse(GiftList.allowsDriveGroups(gift, now: now))
    }
}
