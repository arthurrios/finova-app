//
//  SyncProgressTests.swift
//  FinovaTests
//
//  The first-sync progress screen (Arthur, 2026-12-10): shown on a device's first sync, or when
//  a run brings in more than 1,000 records; never on a small day-to-day sync.
//

import XCTest
@testable import Finova

final class SyncProgressTests: XCTestCase {

    // MARK: - When the screen shows

    func testAFirstSyncShowsTheScreenFromTheStartToTheEnd() {
        var presenter = SyncProgressPresenter()
        let checking = presenter.handle(.started(firstSync: true))
        XCTAssertEqual(checking?.title, "sync.progress.startTitle".localized, "no download title before anything arrives")
        XCTAssertEqual(presenter.handle(.downloading(received: 0))?.title, "sync.progress.startTitle".localized)
        XCTAssertEqual(presenter.handle(.downloading(received: 1))?.title, "sync.progress.title".localized)
        XCTAssertNil(checking?.fraction, "no total yet: a spinner")
        XCTAssertNotNil(presenter.handle(.downloading(received: 5)))
        XCTAssertEqual(presenter.handle(.saving(saved: 3, total: 5))?.fraction ?? -1, 0.6, accuracy: 0.001)
        let sending = presenter.handle(.sending(sent: 1, total: 2))
        XCTAssertEqual(sending?.title, "sync.progress.sendingTitle".localized)
        XCTAssertEqual(sending?.fraction ?? -1, 0.5, accuracy: 0.001)
        XCTAssertNil(presenter.handle(.finished))
    }

    /// On Google Drive the screen names Google Drive, never iCloud.
    func testOnGoogleDriveTheTextsNameGoogleDrive() {
        var presenter = SyncProgressPresenter(place: "Google Drive")
        let shown = [
            presenter.handle(.started(firstSync: true)),
            presenter.handle(.downloading(received: 3)),
            presenter.handle(.sending(sent: 1, total: 2)),
        ].compactMap { $0 }
        XCTAssertEqual(shown.count, 3)
        for display in shown {
            XCTAssertFalse(display.title.contains("iCloud"), display.title)
            XCTAssertFalse(display.detail.contains("iCloud"), display.detail)
        }
        XCTAssertTrue(shown[0].title.contains("Google Drive"), shown[0].title)
    }

    func testASmallDayToDaySyncNeverShowsTheScreen() {
        var presenter = SyncProgressPresenter()
        XCTAssertNil(presenter.handle(.started(firstSync: false)))
        XCTAssertNil(presenter.handle(.downloading(received: 1_000)))
        XCTAssertNil(presenter.handle(.saving(saved: 1_000, total: 1_000)))
        XCTAssertNil(presenter.handle(.sending(sent: 50, total: 50)))
        XCTAssertNil(presenter.handle(.finished))
    }

    func testMoreThan1000IncomingRecordsShowTheScreenUntilTheRunEnds() {
        var presenter = SyncProgressPresenter()
        XCTAssertNil(presenter.handle(.started(firstSync: false)))
        XCTAssertNotNil(presenter.handle(.downloading(received: 1_001)))
        XCTAssertNotNil(presenter.handle(.saving(saved: 1_001, total: 1_001)))
        XCTAssertNotNil(presenter.handle(.sending(sent: 1, total: 1)), "stays up while this device sends")
        XCTAssertNil(presenter.handle(.finished))
        XCTAssertNil(presenter.handle(.started(firstSync: false)), "the next small run starts hidden")
    }

    func testTheLiveCountShowsHowManyRecordsCameIn() {
        // CloudKit reports each fetched batch as `.downloading(received:)` (CloudKitSyncCloud.onFetched).
        var presenter = SyncProgressPresenter()
        _ = presenter.handle(.started(firstSync: true))
        for received in [400, 1200, 2299] {
            let display = presenter.handle(.downloading(received: received))
            XCTAssertEqual(display?.detail,
                           "sync.progress.received".localized(SyncProgressPresenter.number(received)))
            XCTAssertNil(display?.fraction, "the total is not known while iCloud still sends")
        }
    }

    /// Only the count rolls on screen: the words and the total come apart from it (Arthur, 2026-12-10).
    func testTheCountIsSplitFromTheWordsAndTheTotal() {
        var presenter = SyncProgressPresenter()
        _ = presenter.handle(.started(firstSync: true))
        for display in [presenter.handle(.downloading(received: 1200)),
                        presenter.handle(.saving(saved: 1200, total: 5381))] {
            guard let display, let count = display.count else { return XCTFail("no count") }
            XCTAssertEqual(count, 1200)
            XCTAssertEqual(display.countPrefix + SyncProgressPresenter.number(count) + display.countSuffix,
                           display.detail)
            XCTAssertFalse(display.countPrefix.contains("%@") || display.countSuffix.contains("%@"))
        }
        let saving = presenter.handle(.saving(saved: 1300, total: 5381))
        XCTAssertTrue(saving?.countSuffix.contains(SyncProgressPresenter.number(5381)) == true,
                      "the total stays in the still part")
        XCTAssertNil(presenter.handle(.started(firstSync: true))?.count, "\"Checking iCloud\" has no count")
    }

    func testCountsUseThePhonesNumberFormat() {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = .current
        XCTAssertEqual(SyncProgressPresenter.number(2347), formatter.string(from: 2347))
    }

    // MARK: - What a run reports

    func testARunReportsEveryPageItDownloadsAndSaves() throws {
        let cloud = FakeSyncCloud()
        let first = InMemorySyncStore(account: "acct-p", firstPullDone: false, pullToken: nil)
        let firstClock = HybridLogicalClockGenerator(device: "0000000a")
        for n in 1...3 {
            first.write(SyncRowKey(table: "transactions", id: "T\(n)"),
                        ["title": .text("Row \(n)"), "amount": .int(Int64(n))], clock: firstClock.next())
        }
        var sent: [SyncProgress] = []
        let sender = SyncSession(store: first, cloud: cloud, clock: firstClock, pageSize: 2)
        sender.onProgress = { sent.append($0) }
        _ = try sender.run()
        XCTAssertEqual(sent.first, .started(firstSync: true))
        XCTAssertTrue(sent.contains(.sending(sent: 3, total: 3)))
        XCTAssertEqual(sent.last, .finished)

        let empty = InMemorySyncStore(account: "acct-p", firstPullDone: false, pullToken: nil)
        var received: [SyncProgress] = []
        let receiver = SyncSession(store: empty, cloud: cloud, clock: HybridLogicalClockGenerator(device: "0000000b"),
                                   pageSize: 2)
        receiver.onProgress = { received.append($0) }
        let report = try receiver.run()
        XCTAssertEqual(received, [
            .started(firstSync: true),
            .downloading(received: 2), .downloading(received: 3),
            .saving(saved: 2, total: 3), .saving(saved: 3, total: 3),
            .finished,
        ])
        XCTAssertGreaterThanOrEqual(report.seconds.download, 0)
    }

    // MARK: - Toast

    func testAnEmptyCheckShowsNoToast() {
        var toast = SyncToastTracker()
        XCTAssertNil(toast.handle(.started(firstSync: false), screenVisible: false))
        XCTAssertNil(toast.handle(.downloading(received: 0), screenVisible: false))
        XCTAssertNil(toast.handle(.finished, screenVisible: false))
        XCTAssertNil(toast.finish(failed: false), "a 30 s check with nothing to do stays silent")
    }

    func testAnEditShowsSyncingThenSynced() {
        var toast = SyncToastTracker()
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertEqual(toast.handle(.sending(sent: 0, total: 1), screenVisible: false), .syncing)
        XCTAssertNil(toast.handle(.sending(sent: 1, total: 1), screenVisible: false), "shown once per run")
        XCTAssertEqual(toast.finish(failed: false), .synced)
        XCTAssertEqual(toast.finish(failed: true), .failed)
    }

    func testTheToastNeverShowsUnderTheProgressScreen() {
        var toast = SyncToastTracker()
        _ = toast.handle(.started(firstSync: true), screenVisible: true)
        XCTAssertNil(toast.handle(.saving(saved: 0, total: 500), screenVisible: true))
        XCTAssertNil(toast.finish(failed: false))
    }

    func testANewRunStartsWithTheToastHidden() {
        var toast = SyncToastTracker()
        _ = toast.handle(.downloading(received: 3), screenVisible: false)
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertNil(toast.finish(failed: false))
    }

    func testACheckRunNeverShowsTheScreenEvenWithManyRows() {
        var presenter = SyncProgressPresenter(place: "Google Drive", check: true)
        XCTAssertNil(presenter.handle(.started(firstSync: false)))
        XCTAssertNil(presenter.handle(.downloading(received: 3_500)))
        XCTAssertNil(presenter.handle(.saving(saved: 3_500, total: 3_500)))
        XCTAssertNil(presenter.handle(.sending(sent: 900, total: 900)))
        XCTAssertNil(presenter.handle(.finished))
    }

    func testACatchUpWithManyRowsStillShowsTheScreen() {
        var presenter = SyncProgressPresenter(place: "Google Drive", check: false)
        XCTAssertNil(presenter.handle(.started(firstSync: false)))
        XCTAssertNotNil(presenter.handle(.downloading(received: 3_500)))
    }

    func testThePassToastStaysUpUntilTheLastCloudEnds() {
        let toast = SyncPassToast()
        XCTAssertNil(toast.handle(.started(firstSync: false), screenVisible: false))
        XCTAssertEqual(toast.handle(.downloading(received: 3), screenVisible: false), .syncing)
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil), "iCloud ended: no Synced yet")
        XCTAssertNil(toast.handle(.started(firstSync: false), screenVisible: false), "Drive starts")
        XCTAssertNil(toast.handle(.sending(sent: 0, total: 5), screenVisible: false), "not shown twice")
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        XCTAssertEqual(toast.finish(), .show(.synced), "Synced shows once, after both")
    }

    func testThePassToastShowsWhenOnlyTheSecondCloudHasWork() {
        let toast = SyncPassToast()
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertEqual(toast.handle(.downloading(received: 2), screenVisible: false), .syncing)
        XCTAssertEqual(toast.finish(), .show(.synced))
    }

    func testAFailedCloudMakesThePassEndFailed() {
        let toast = SyncPassToast()
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        _ = toast.handle(.downloading(received: 2), screenVisible: false)
        XCTAssertNil(toast.cloudEnded(failed: true, problem: nil))
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        XCTAssertEqual(toast.finish(), .show(.failed))
    }

    func testAProblemToastIsNotCoveredAtTheEnd() {
        let toast = SyncPassToast()
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        _ = toast.handle(.downloading(received: 2), screenVisible: false)
        XCTAssertEqual(toast.cloudEnded(failed: true, problem: "Drive is full"), .problem("Drive is full"))
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        XCTAssertEqual(toast.finish(), .none)
    }

    func testNoSyncingCoversAProblemFromTheFirstCloud() {
        let toast = SyncPassToast()
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertEqual(toast.cloudEnded(failed: true, problem: "iCloud is off"), .problem("iCloud is off"))
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertNil(toast.handle(.downloading(received: 40), screenVisible: false),
                     "a Syncing… here would replace the problem and never hide")
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        XCTAssertEqual(toast.finish(), .none, "the problem toast hides itself")
    }

    func testAStoppedPassHidesSyncingAndNeverSaysSynced() {
        let toast = SyncPassToast()
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertEqual(toast.handle(.downloading(received: 5), screenVisible: false), .syncing)
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        XCTAssertEqual(toast.finish(stoppedEarly: true), .hide, "Drive never ran")
    }

    func testAQuietPassShowsNothing() {
        let toast = SyncPassToast()
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        _ = toast.handle(.started(firstSync: false), screenVisible: false)
        XCTAssertNil(toast.cloudEnded(failed: false, problem: nil))
        XCTAssertEqual(toast.finish(), .none)
        XCTAssertEqual(toast.finish(stoppedEarly: true), .none, "nothing showed, nothing to hide")
    }
}
