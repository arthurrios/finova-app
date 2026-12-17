//
//  GroupDriveFixtureTests.swift
//  FinovaTests
//
//  Android plan step 4: Drive group files match Android byte for byte. Shared fixtures in
//  `sync-fixtures/group-drive/`: `ios.json` is made here (a sealed change file, a key file, an
//  invite link) and opened by the Android test `GroupDriveKeysTest`; `android.json` is made there
//  (javax.crypto) and opened here.
//

import XCTest
@testable import Finova

final class GroupDriveFixtureTests: XCTestCase {
    private let groupId = "group-fixture-drive-0001"
    private let plain = "{\"c\":{\"title\":\"0001765000000000-0000-0000000a\"},\"id\":\"t-1\",\"s\":1,\"t\":\"transactions\",\"v\":{\"title\":\"Mercado 🛒 “Farmácia”\"}}"

    private func fixtureDir() throws -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("sync-fixtures").path) {
            let parent = dir.deletingLastPathComponent()
            guard parent.path != dir.path else { throw NSError(domain: "sync-fixtures not found", code: 1) }
            dir = parent
        }
        let out = dir.appendingPathComponent("sync-fixtures/group-drive")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    /// Made once here and checked in; Android opens it. Remake by deleting the file.
    func testIosFixtureExists() throws {
        let file = try fixtureDir().appendingPathComponent("ios.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            var chain = GroupKeyChain(key: GroupDriveCrypto.newKey())
            chain.add(GroupDriveCrypto.newKey(), epoch: 1)
            let key1 = try XCTUnwrap(chain.keys[1])
            let invite = DriveGroupInvite(groupId: groupId, folderId: "folder-fixture", ownerCloudId: "g-ana", epoch: 1,
                                          key: key1, groupName: "Casa ☀️", ownerName: "Ana")
            let fixture: [String: Any] = [
                "groupId": groupId,
                "keys": ["0": try XCTUnwrap(chain.keys[0]).base64EncodedString(), "1": key1.base64EncodedString()],
                "plain": plain,
                "sealedChanges": try GroupDriveCrypto.seal(Data(plain.utf8), key: key1, epoch: 1, groupId: groupId).base64EncodedString(),
                "keyFile": String(decoding: try GroupDriveCrypto.keyFile(chain: chain, epoch: 1, groupId: groupId), as: UTF8.self),
                "invite": invite.url.absoluteString,
                "joinSecret": GroupDriveCrypto.joinSecret(groupKey: key1),
            ]
            try JSONSerialization.data(withJSONObject: fixture, options: [.sortedKeys, .prettyPrinted]).write(to: file)
        }
        try open(file)
    }

    /// Made by the Android test `GroupDriveKeysTest`.
    func testAndroidFixtureOpensOnIos() throws {
        try open(try fixtureDir().appendingPathComponent("android.json"))
    }

    private func open(_ file: URL) throws {
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                                    "missing \(file.lastPathComponent)")
        let gid = try XCTUnwrap(fixture["groupId"] as? String)
        let keyText = try XCTUnwrap(fixture["keys"] as? [String: String])
        let k0 = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(keyText["0"])))
        let k1 = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(keyText["1"])))

        let sealed = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture["sealedChanges"] as? String)))
        XCTAssertEqual(GroupDriveCrypto.epoch(of: sealed), 1)
        let opened = try GroupDriveCrypto.open(sealed, keys: [1: k1], groupId: gid)
        XCTAssertEqual(String(data: opened, encoding: .utf8), fixture["plain"] as? String)
        XCTAssertThrowsError(try GroupDriveCrypto.open(sealed, keys: [1: k1], groupId: gid + "x"))
        let change = try XCTUnwrap(DriveSyncCloud.decodeLines(opened, name: "fixture").first)
        XCTAssertEqual(change.id, "t-1")

        let body = try JSONDecoder().decode(GroupDriveCrypto.KeyFileBody.self,
                                            from: Data(try XCTUnwrap(fixture["keyFile"] as? String).utf8))
        var old = GroupKeyChain(key: k0)
        XCTAssertTrue(GroupDriveCrypto.absorb([body], into: &old, groupId: gid))
        XCTAssertEqual(old.keys[1], k1)
        XCTAssertEqual(old.current, 1)
        var late = GroupKeyChain(key: k1, epoch: 1)
        GroupDriveCrypto.absorb([body], into: &late, groupId: gid)
        XCTAssertEqual(late.keys[0], k0)

        let invite = try XCTUnwrap(DriveGroupInvite(url: try XCTUnwrap(URL(string: try XCTUnwrap(fixture["invite"] as? String)))))
        XCTAssertEqual(invite, DriveGroupInvite(groupId: gid, folderId: "folder-fixture", ownerCloudId: "g-ana", epoch: 1,
                                                key: k1, groupName: "Casa ☀️", ownerName: "Ana"))
        XCTAssertEqual(GroupDriveCrypto.joinSecret(groupKey: k1), fixture["joinSecret"] as? String)
    }
}
