//
//  CloudKitThrottleTests.swift
//  FinovaTests
//

import CloudKit
import XCTest
@testable import Finova

final class CloudKitThrottleTests: XCTestCase {
    /// iCloud's "slow down" answers wait the asked time (1 to 60 s); other errors do not retry
    /// (real run, 2026-12-11: rate limited halfway through a first upload, and the run stopped).
    func testSlowDownAnswersWaitTheAskedTime() {
        let limited = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1.8])
        XCTAssertEqual(CloudKitSyncCloud.throttleDelay(limited) ?? -1, 1.8, accuracy: 0.001)
        let busy = CKError(.serviceUnavailable, userInfo: [CKErrorRetryAfterKey: 600.0])
        XCTAssertEqual(CloudKitSyncCloud.throttleDelay(busy), 60, "capped")
        XCTAssertEqual(CloudKitSyncCloud.throttleDelay(CKError(.zoneBusy)), 5, "no time given: 5 s")
        XCTAssertNil(CloudKitSyncCloud.throttleDelay(CKError(.permissionFailure)))
        XCTAssertNil(CloudKitSyncCloud.throttleDelay(NSError(domain: "x", code: 1)))
    }
}
