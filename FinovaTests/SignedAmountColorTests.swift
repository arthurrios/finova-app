import XCTest
@testable import Finova

/// Arthur's rule (2026-12-10): where a positive amount is green, a negative one is red. Zero is neutral.
final class SignedAmountColorTests: XCTestCase {
    func testPositiveIsGreen() {
        XCTAssertEqual(Colors.signedAmount(1), Colors.mainGreen)
        XCTAssertEqual(Colors.signedAmount(Int64(123_456)), Colors.mainGreen)
    }

    func testNegativeIsRedNotGreyOrBlack() {
        XCTAssertEqual(Colors.signedAmount(-1), Colors.mainRed)
        XCTAssertEqual(Colors.signedAmount(Int64(-123_456)), Colors.mainRed)
    }

    func testZeroIsNeutral() {
        XCTAssertEqual(Colors.signedAmount(0), Colors.gray700)
        XCTAssertEqual(Colors.signedAmount(0, neutral: Colors.gray500), Colors.gray500)
    }
}
