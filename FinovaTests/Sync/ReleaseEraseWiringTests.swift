//
//  ReleaseEraseWiringTests.swift
//  FinovaTests
//
//  Tests run in Debug only, so a Release-only branch around the account-delete cloud erase would
//  never run here. It would compile silently and skip the erase in TestFlight and the App Store (a
//  privacy bug nobody sees). This test reads the source and fails on any build condition there.
//

import XCTest

final class ReleaseEraseWiringTests: XCTestCase {
    /// The default `eraseCloudCopy` of SettingsViewModel, from its declaration to its closing brace.
    private func eraseBlock() throws -> String {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = tests.deletingLastPathComponent()
            .appendingPathComponent("Finova/Sources/Scenes/Settings/ViewModel/SettingsViewModel.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "var eraseCloudCopy:"), "eraseCloudCopy not found")
        let rest = source[start.lowerBound...]
        let end = try XCTUnwrap(rest.range(of: "\n  }\n"), "end of eraseCloudCopy not found")
        return String(rest[..<end.upperBound])
    }

    func testEveryBuildCallsTheRealCloudErase() throws {
        let block = try eraseBlock()
        XCTAssertTrue(block.contains("SyncController.shared.eraseCloudCopy(account: account, done: done)"),
                      "the default must call the real erase")
        for condition in ["#if", "#else", "#elseif", "#endif"] {
            XCTAssertFalse(block.contains(condition),
                           "a build condition in eraseCloudCopy can skip the cloud erase in Release")
        }
        XCTAssertFalse(block.contains("CloudEraseResult()"),
                       "the default must never report success without erasing")
    }
}
