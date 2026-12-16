//
//  GroupNoticeBox.swift
//  Finova
//
//  The encrypted "bank style" group notice (functions/notice.js). The maker's phone puts the notice
//  text in a box only group members can open; our server, Google and Apple carry it but can not
//  read it. The Notification Service Extension opens it and shows the text.
//
//  - Key: HKDF-SHA256 of the group's notice key (32 random bytes in the group data), info
//    "nituva-notice-v1". Never the raw group key, so a box key can not open anything else.
//  - Box: AES-256-GCM over ONE fixed size (1,536 bytes: 2-byte length, JSON, zero fill), so every
//    box has the same length (2,088 base64 characters) and says nothing about the text.
//  - Too long: lines drop from the end, then the body is cut. The group id is inside the box.
//
//  Shared by the app and the extension: Foundation and CryptoKit only.
//

import CryptoKit
import Foundation

/// What the box carries.
struct GroupNoticeContent: Codable, Equatable {
    /// Format version.
    var v: Int = 1
    /// Group id (the tap opens it; the extension uses it as the thread).
    var g: String
    /// Notice id, so the app and the extension agree on one notice (no duplicate).
    var id: String
    /// The text, in the maker's language.
    var b: String
    /// One line per change, for a summary.
    var d: [String] = []
    /// Row keys ("table|id") the notice covers, so the receiving app skips its own notice for them.
    var r: [String] = []
    /// Not a notice: a View only member's push address, for the owner's phone to write in the group
    /// (the member can not write there). Sent as a quiet push (`kind: "address"`).
    var a: GroupNoticeAddress? = nil
}

extension GroupNoticeContent {
    /// What the push shows (the notice extension). One change: its sentence. Several: the summary
    /// ("Ana made 2 changes in Casa") as the title and one line per change below it. A pushed alert
    /// is one notification, so the lines go in its text (the app's own local notices post them apart).
    var display: (title: String, body: String) {
        d.isEmpty ? ("", b) : (b, d.joined(separator: "\n"))
    }
}

/// A View only member's phone and its push address: uid, sync device id, FCM address; then the
/// phone's public signing key, the time and the signature (`GroupDeviceKeys`).
struct GroupNoticeAddress: Codable, Equatable {
    var u: String
    var d: String
    var t: String
    var k: String? = nil
    var ts: Int? = nil
    var s: String? = nil
}

enum GroupNoticeBox {
    static let paddedSize = 1536
    /// 12 nonce + 1,536 + 16 tag = 1,564 bytes, as base64.
    static let boxLength = 2088
    private static let info = Data("nituva-notice-v1".utf8)

    enum Failure: Error { case badKey, badBox, tooLong }

    /// The key that seals and opens boxes of one group.
    static func boxKey(noticeKey: Data) throws -> SymmetricKey {
        guard noticeKey.count == 32 else { throw Failure.badKey }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: noticeKey), info: info, outputByteCount: 32)
    }

    /// The membership proof the relay checks (same as the Drive relay): HMAC(key, "wake-join") as hex.
    static func joinSecret(noticeKey: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("wake-join".utf8), using: SymmetricKey(data: noticeKey))
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Fits the content in the fixed size: lines drop from the end, then the body and the row list
    /// are cut.
    static func fitted(_ content: GroupNoticeContent) -> GroupNoticeContent {
        var fit = content
        func size(_ c: GroupNoticeContent) -> Int { ((try? JSONEncoder().encode(c))?.count ?? .max) + 2 }
        while size(fit) > paddedSize, !fit.r.isEmpty { fit.r.removeLast() }
        while size(fit) > paddedSize, !fit.d.isEmpty { fit.d.removeLast() }
        while size(fit) > paddedSize, !fit.b.isEmpty { fit.b = String(fit.b.dropLast(max(1, fit.b.count / 8))) }
        return fit
    }

    static func seal(_ content: GroupNoticeContent, noticeKey: Data) throws -> String {
        let json = try JSONEncoder().encode(fitted(content))
        guard json.count + 2 <= paddedSize else { throw Failure.tooLong }
        var plain = Data([UInt8(json.count >> 8), UInt8(json.count & 0xff)])
        plain.append(json)
        plain.append(Data(count: paddedSize - plain.count))
        let sealed = try AES.GCM.seal(plain, using: boxKey(noticeKey: noticeKey))
        guard let combined = sealed.combined else { throw Failure.badBox }
        return combined.base64EncodedString()
    }

    static func open(_ box: String, noticeKey: Data) throws -> GroupNoticeContent {
        guard box.count == boxLength, let data = Data(base64Encoded: box) else { throw Failure.badBox }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: boxKey(noticeKey: noticeKey))
        guard plain.count == paddedSize else { throw Failure.badBox }
        let length = Int(plain[plain.startIndex]) << 8 | Int(plain[plain.startIndex + 1])
        guard length <= paddedSize - 2 else { throw Failure.badBox }
        return try JSONDecoder().decode(GroupNoticeContent.self,
                                        from: plain.subdata(in: plain.startIndex + 2 ..< plain.startIndex + 2 + length))
    }
}
