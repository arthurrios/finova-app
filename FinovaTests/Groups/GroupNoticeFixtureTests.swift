//
//  GroupNoticeFixtureTests.swift
//  FinovaTests
//
//  Android plan step 7b: the notice box and signed addresses match Android byte for byte. Shared
//  fixtures in `sync-fixtures/group-notices/`: `ios.json` is made here and opened by the Android
//  test `GroupNoticeBoxTest`; `android.json` is made there and opened here.
//

import CryptoKit
import XCTest
@testable import Finova

final class GroupNoticeFixtureTests: XCTestCase {
    private let key = Data(repeating: 7, count: 32)
    private let groupId = "group-fixture-0001"
    private var content: GroupNoticeContent {
        GroupNoticeContent(g: groupId, id: "notice-fixture-0001", b: "Ana fez 2 mudanças em Casa",
                           d: ["Apagou “Farmácia/Drogaria” · R$ 12,50", "Adicionou Mercado 🛒"],
                           r: ["transactions|t-1", "transactions|t-2"])
    }

    private func fixtureDir() throws -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("sync-fixtures").path) {
            let parent = dir.deletingLastPathComponent()
            guard parent.path != dir.path else { throw NSError(domain: "sync-fixtures not found", code: 1) }
            dir = parent
        }
        let out = dir.appendingPathComponent("sync-fixtures/group-notices")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    private func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ value: Any?) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: try XCTUnwrap(value)))
    }

    /// Made once here and checked in; Android opens it. Remake by deleting the file.
    func testIosFixtureExists() throws {
        let file = try fixtureDir().appendingPathComponent("ios.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            let signing = P256.Signing.PrivateKey()
            let address = GroupDeviceKeys.signed(
                GroupNoticeAddress(u: "uid-bruno", d: "device-01", t: "fcm-address-of-bruno-0000"),
                groupId: groupId, key: signing)
            let fixture: [String: Any] = [
                "groupId": groupId,
                "noticeKey": key.base64EncodedString(),
                "content": try object(content),
                "box": try GroupNoticeBox.seal(content, noticeKey: key),
                "address": try object(address),
            ]
            try JSONSerialization.data(withJSONObject: fixture, options: [.sortedKeys]).write(to: file)
        }
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(try GroupNoticeBox.open(try XCTUnwrap(fixture["box"] as? String), noticeKey: key), content)
    }

    /// Made by the Android test `GroupNoticeBoxTest`: a box from javax.crypto, a signature from Java.
    func testAndroidFixtureOpensOnIos() throws {
        let file = try fixtureDir().appendingPathComponent("android.json")
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                                    "run the Android GroupNoticeBoxTest once")
        let androidKey = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture["noticeKey"] as? String)))
        let opened = try GroupNoticeBox.open(try XCTUnwrap(fixture["box"] as? String), noticeKey: androidKey)
        XCTAssertEqual(opened, try decode(GroupNoticeContent.self, fixture["content"]))
        let address = try decode(GroupNoticeAddress.self, fixture["address"])
        let time = try XCTUnwrap(address.ts)
        XCTAssertTrue(GroupDeviceKeys.verify(address, groupId: try XCTUnwrap(fixture["groupId"] as? String),
                                             now: Date(timeIntervalSince1970: TimeInterval(time))))
    }
}
