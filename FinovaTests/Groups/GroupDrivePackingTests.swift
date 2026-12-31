import XCTest
@testable import Finova

/// The small form of a change file in a slot (the same sample as Android `GroupDrivePackingTest`).
final class GroupDrivePackingTests: XCTestCase {
    private let plain = Data(String(repeating: "{\"t\":\"transactions\",\"id\":\"T1\",\"v\":{\"title\":\"Café\"}}\n", count: 3).utf8)
    /// Made by another program (Python zlib): both apps must read it.
    private let sample = Data(base64Encoded: "AatWKlGyUiopSswrTkwuyczPK1bSUcpMAYqFGAJZZUpW1UolmSU5qUAR58S0wyuVamu5qummCQA=")!

    func testReadsWhatAnotherProgramPacked() throws {
        XCTAssertEqual(try GroupDrivePacking.unpack(sample), plain)
    }

    func testWhatIsPackedComesBackAndIsSmaller() throws {
        let big = plain + plain + plain
        let packed = try GroupDrivePacking.pack(big)
        XCTAssertLessThan(packed.count, big.count / 3)
        XCTAssertEqual(try GroupDrivePacking.unpack(packed), big)
        XCTAssertEqual(try GroupDrivePacking.unpack(GroupDrivePacking.pack(Data())), Data())
        print("PACKED-IOS \(packed.base64EncodedString())")
    }

    func testPlainFilesAreReadAsTheyAre() throws {
        XCTAssertEqual(try GroupDrivePacking.unpack(plain), plain)
    }

    func testABrokenFileIsAnErrorNotACrash() {
        for bad in [sample.prefix(20), Data([1]), Data([1, 255, 255, 255])] {
            XCTAssertThrowsError(try GroupDrivePacking.unpack(Data(bad)))
        }
    }
}
