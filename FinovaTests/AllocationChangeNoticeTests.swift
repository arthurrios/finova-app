//
//  AllocationChangeNoticeTests.swift
//  FinovaTests
//
//  Many allocation writes in a row must cause one screen rebuild, not one per row. A first sync on
//  the Mac queued about one full carousel rebuild per row and froze the app for 15+ minutes.
//

import XCTest

@testable import Finova

final class AllocationChangeNoticeTests: XCTestCase {
    private var db: DBHelper!
    private var dbPath: URL!

    override func setUp() {
        super.setUp()
        UIDUserDefaultsManager.shared.currentUserUID = "notice_\(UUID().uuidString)"
        dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinovaNotice-\(UUID().uuidString).sqlite")
        db = DBHelper(path: dbPath)
    }

    override func tearDown() {
        db = nil
        try? FileManager.default.removeItem(at: dbPath)
        super.tearDown()
    }

    private func countPosts(during work: () -> Void) -> Int {
        var posts = 0
        let token = NotificationCenter.default.addObserver(
            forName: .allocationDataChanged, object: nil, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        work()
        // Wait for the main queue to reach a marker queued after the work: the notice is queued
        // before it, so it has been delivered. A fixed 0.3 s was too short on a busy machine.
        let drained = XCTestExpectation(description: "main queue")
        DispatchQueue.main.async { drained.fulfill() }
        XCTAssertEqual(XCTWaiter().wait(for: [drained], timeout: 30), .completed)
        return posts
    }

    func testManyWritesInARowPostOnce() {
        let repo = BudgetAllocationRepository(db: db)
        let posts = countPosts {
            for month in 0..<40 {
                _ = try? repo.insertAllocation(
                    BudgetAllocationModel(
                        monthDate: 1_790_000_000 + month * 2_700_000,
                        categoryKey: TransactionCategory.market.key, allocatedAmount: 10_000))
            }
        }
        XCTAssertEqual(posts, 1, "40 writes before the main queue runs: one rebuild")
    }

    func testAWriteAfterThePostPostsAgain() {
        let repo = BudgetAllocationRepository(db: db)
        let first = countPosts {
            _ = try? repo.insertAllocation(
                BudgetAllocationModel(
                    monthDate: 1_790_000_000, categoryKey: TransactionCategory.market.key,
                    allocatedAmount: 10_000))
        }
        let second = countPosts {
            _ = try? repo.insertAllocation(
                BudgetAllocationModel(
                    monthDate: 1_792_700_000, categoryKey: TransactionCategory.market.key,
                    allocatedAmount: 10_000))
        }
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1, "a later change still reaches the screen")
    }
}
