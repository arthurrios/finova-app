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
}
