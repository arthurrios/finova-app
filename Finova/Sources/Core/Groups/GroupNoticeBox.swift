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
    /// Not a notice: a part of a View only member's photo, sent the same way (`GroupPhotoRelay`).
    var p: GroupNoticePhotoPart? = nil
    /// When the change was made: the newest field clock of its rows, Unix seconds (2026-12-17). An
    /// older box has none. Optional fields stay out of the JSON when nil, so older builds still open
    /// new boxes and new builds old ones.
    var t: Int? = nil
    /// The stacked form of several changes (2026-12-17): the group name (the alert title) ...
    var n: String? = nil
    /// ... and line 1 without the group ("Ana made 32 changes"). `d` then holds lines 2 and 3 (counts,
    /// examples), so an older build shows `b` over those two lines. Nil: `d` is one sentence per change.
    var w: String? = nil
    /// The in-app sublist, grouped by kind (headers and lines). Cut first when the box is full.
    var e: [GroupNoticeLine]? = nil
}

/// One line of a stacked notice's sublist (in-app Notifications list).
struct GroupNoticeLine: Codable, Equatable {
    /// "h" a kind header, else the kind of the change: "a" added, "e" edited, "d" deleted.
    var k: String
    /// The text ("Netflix, R$ 28,90", "DELETED (30)", "and 2 more").
    var x: String
    /// The row ("transactions|<uuid>") a tap opens. Only for added and edited transactions.
    var r: String? = nil

    init(k: String, x: String, r: String? = nil) {
        self.k = k
        self.x = x
        self.r = r
    }

    var isHeader: Bool { k == "h" }

    /// userInfo form (a property list).
    var plist: [String: String] {
        var out = ["k": k, "x": x]
        if let r { out["r"] = r }
        return out
    }

    init?(plist: Any) {
        guard let dict = plist as? [String: String], let k = dict["k"], let x = dict["x"] else { return nil }
        self.init(k: k, x: x, r: dict["r"])
    }
}

extension GroupNoticeContent {
    /// What the push shows (the notice extension). One change: its sentence. Several (stacked):
    /// the group name as the title and three lines (who and how many, counts, examples). Several
    /// from an older build: its summary as the title and one line per change.
    /// `suffix`: the edit time for line 1 ("(yesterday, 10:04 PM)"), when it is old.
    func shown(suffix: String?) -> (title: String, body: String) {
        func withTime(_ line: String) -> String { suffix.map { "\(line) \($0)" } ?? line }
        if let w { return (n ?? "", ([withTime(w)] + d).joined(separator: "\n")) }
        return d.isEmpty ? ("", withTime(b)) : (withTime(b), d.joined(separator: "\n"))
    }

    var display: (title: String, body: String) { shown(suffix: nil) }

    /// What a group alert carries for the app, from the local poster and the notice extension alike
    /// (keys: `GroupActivityNotifier.groupIdKey` and the rest). The in-app list reads it
    /// (`NotificationHistoryManager.entry`).
    var alertUserInfo: [String: Any] {
        var info: [String: Any] = ["groupId": g, "type": "GROUP_ACTIVITY"]
        if !r.isEmpty { info["groupRows"] = r }
        if let t { info["groupTime"] = t }
        if w != nil {
            info["groupHeadline"] = b
            info["groupStack"] = d
            if let e, !e.isEmpty { info["groupLines"] = e.map(\.plist) }
        } else if !d.isEmpty {
            info["groupDetails"] = d
        }
        return info
    }
}

/// When a group change was made, told on the phone that shows it (2026-12-17: edits at 22:00
/// reached the other phone the next day at lunch, with no hint of when they were made).
enum GroupNoticeTime {
    /// Older than this: line 1 gets the edit time.
    static let showTimeAfter: TimeInterval = 60 * 60
    /// Older than this: no phone alert, only the in-app list (under its real date).
    static let alertWindow: TimeInterval = 7 * 24 * 60 * 60

    /// Too old for a phone alert.
    static func isStale(_ t: Int?, now: Date) -> Bool {
        guard let t else { return false }
        return now.timeIntervalSince1970 - TimeInterval(t) > alertWindow
    }

    /// "(today, 9:15 AM)", "(yesterday, 10:04 PM)", "(Dec 12, 10:04 PM)"; pt-BR "(hoje, 09:15)",
    /// "(ontem, 22:04)", "(12/12, 22:04)". Nil when the change is under an hour old (or has no time).
    /// `text`: key to format (the app's string catalog; tests pass one language).
    static func suffix(_ t: Int?, now: Date, calendar: Calendar = .current, locale: Locale = .current,
                       text: (String) -> String = { NSLocalizedString($0, comment: "") }) -> String? {
        guard let t else { return nil }
        let made = Date(timeIntervalSince1970: TimeInterval(t))
        guard now.timeIntervalSince(made) > showTimeAfter else { return nil }
        let clock = DateFormatter()
        clock.locale = locale
        clock.calendar = calendar
        clock.timeZone = calendar.timeZone
        clock.dateStyle = .none
        clock.timeStyle = .short
        let time = plain(clock.string(from: made))
        if calendar.isDate(made, inSameDayAs: now) {
            return String(format: text("groups.activity.time.today"), time)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(made, inSameDayAs: yesterday) {
            return String(format: text("groups.activity.time.yesterday"), time)
        }
        let day = DateFormatter()
        day.locale = locale
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.setLocalizedDateFormatFromTemplate(locale.language.languageCode?.identifier == "pt" ? "ddMM" : "MMMd")
        return String(format: text("groups.activity.time.date"), plain(day.string(from: made)), time)
    }

    /// The formatters put a narrow no-break space before AM/PM; the alert uses a plain space.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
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

/// One part of a View only member's photo: uid, sync device id, the photo's SHA-256 (hex), this part
/// and how many there are, the text (base64url, no "="), the time and the phone's signature.
struct GroupNoticePhotoPart: Codable, Equatable {
    var u: String
    var d: String
    var h: String
    var i: Int
    var n: Int
    var x: String
    var ts: Int
    var s: String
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

    /// Fits the content in the fixed size: the in-app sublist drops lines from the end first, then
    /// the row list, then the lines under the body, and last the body is cut. So a stacked notice
    /// keeps its three alert lines whole.
    static func fitted(_ content: GroupNoticeContent) -> GroupNoticeContent {
        var fit = content
        func size(_ c: GroupNoticeContent) -> Int { ((try? JSONEncoder().encode(c))?.count ?? .max) + 2 }
        guard size(fit) > paddedSize else { return fit }
        if var lines = fit.e {
            while size(fit) > paddedSize, !lines.isEmpty {
                lines.removeLast(max(1, lines.count / 8))
                // A header with nothing under it says nothing.
                while lines.last?.isHeader == true { lines.removeLast() }
                fit.e = lines.isEmpty ? nil : lines
            }
        }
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
