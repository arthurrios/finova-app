import XCTest
@testable import Finova

/// The multi-file import queue: order, "file N of M", and the month the dashboard opens on.
final class ImportFileQueueTests: XCTestCase {

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: d))!
    }

    func testOneFileHasNoPosition() {
        var queue = ImportFileQueue<String>()
        queue.start(["a"])
        XCTAssertEqual(queue.next(), "a")
        XCTAssertNil(queue.position)
        XCTAssertFalse(queue.hasMore)
    }

    func testFourFilesCountOneToFour() {
        var queue = ImportFileQueue<String>()
        queue.start(["a", "b", "c", "d"])
        for (index, name) in ["a", "b", "c", "d"].enumerated() {
            XCTAssertEqual(queue.next(), name)
            XCTAssertEqual(queue.position?.current, index + 1)
            XCTAssertEqual(queue.position?.total, 4)
        }
        XCTAssertFalse(queue.hasMore)
        XCTAssertNil(queue.next())
        XCTAssertNil(queue.position)
    }

    func testANewPickReplacesTheOldOne() {
        var queue = ImportFileQueue<String>()
        queue.start(["a", "b"])
        _ = queue.next()
        queue.noteAdded(newest: day(2026, 9, 1))
        queue.start(["c"])
        XCTAssertNil(queue.newestAddedDate)
        XCTAssertEqual(queue.next(), "c")
        XCTAssertFalse(queue.hasMore)
    }

    func testNewestAddedDateIsTheMaxOverAllFiles() {
        var queue = ImportFileQueue<String>()
        queue.start(["a", "b", "c"])
        queue.noteAdded(newest: day(2026, 9, 26))
        queue.noteAdded(newest: day(2023, 5, 31))
        queue.noteAdded(newest: nil) // a file with nothing added
        queue.noteAdded(newest: day(2026, 12, 7))
        XCTAssertEqual(queue.newestAddedDate, day(2026, 12, 7))
    }
}
