//
//  GiftList.swift
//  Finova
//
//  Subscriptions (2.0): Arthur's gift list. Firestore `gifts/<lowercased sign-in email>` (or
//  `gifts/<Firebase uid>`, for Apple "Hide My Email" and email+password accounts) gives
//  a person Plus or Family with no purchase (relatives, testers). Fields: tier ("plus" | "family"),
//  until (timestamp, optional = no end), note (optional, never read by the app), driveGroups
//  (boolean, optional: true = this person sees Google Drive family groups while they are hidden for
//  everyone else, `SyncPlace.driveGroupsEnabled`). A doc may have driveGroups with no tier.
//  Read through the Firestore REST address with the user's Firebase ID token, so no Firestore SDK
//  is needed. firestore.rules lets a signed-in user read only the doc of their own uid or verified email.
//  See docs/gift-list.md. Mirrors android/.../data/purchases/GiftList.kt.
//

import Foundation

/// One gift, as the app remembers it.
struct Gift: Codable, Equatable {
    /// nil = no plan from the gift (a doc with only `driveGroups`).
    let tier: PlanTier?
    /// nil = no end.
    let until: Date?
    /// When Firestore last gave this gift.
    let checkedAt: Date
    /// `driveGroups: true` in a doc: Google Drive groups on for this person. nil (old saved
    /// gifts, no field) = off. Its own end and check time: the plan may come from the other doc.
    var driveGroups: DriveGroupsGift? = nil
}

/// The `driveGroups: true` part of the gift list.
struct DriveGroupsGift: Codable, Equatable {
    /// The `until` of the doc(s) that turned it on. nil = no end.
    let until: Date?
    /// When Firestore last said `driveGroups: true`.
    let checkedAt: Date
}

enum GiftFetchResult: Equatable {
    case gift(Gift)
    /// No gift for this person (no doc, ended, unknown tier, or the rules said no).
    case none
    /// No answer (offline, server error): keep what the app remembers.
    case failed
}

enum GiftList {
    static let collection = "gifts"

    /// The doc id: the sign-in email in lower case.
    static func documentID(email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// `docID` as it is: a lowercased email (`documentID(email:)`) or a uid (case kept).
    static func documentURL(projectID: String, docID: String) -> URL? {
        let id = docID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !projectID.isEmpty,
              let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "@._-+"))) else { return nil }
        return URL(string: "https://firestore.googleapis.com/v1/projects/\(projectID)/databases/(default)/documents/\(collection)/\(encoded)")
    }

    /// The HTTP answer → result. 404 (no doc) and 403 (rules said no) both mean "no gift".
    static func interpret(status: Int, data: Data, now: Date) -> GiftFetchResult {
        switch status {
        case 200: return parse(data, checkedAt: now).map { .gift($0) } ?? .none
        case 403, 404: return .none
        default: return .failed
        }
    }

    /// A Firestore REST document → Gift. nil when it gives nothing (no known tier and no
    /// `driveGroups: true`) or has already ended.
    static func parse(_ data: Data, checkedAt: Date) -> Gift? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = json["fields"] as? [String: Any] else { return nil }
        var tier: PlanTier?
        if let tierText = (fields["tier"] as? [String: Any])?["stringValue"] as? String {
            switch tierText.trimmingCharacters(in: .whitespaces).lowercased() {
            case "plus": tier = .plus
            case "family": tier = .familyOwner // a gifted Family may own a group, like a buyer
            default: tier = nil
            }
        }
        let driveGroups = (fields["driveGroups"] as? [String: Any])?["booleanValue"] as? Bool == true
        guard tier != nil || driveGroups else { return nil }
        var until: Date?
        if let untilField = fields["until"] as? [String: Any], let text = untilField["timestampValue"] as? String {
            guard let date = parseTimestamp(text) else { return nil } // a broken date gives nothing, never "forever"
            until = date
        }
        if let until, checkedAt >= until { return nil }
        return Gift(tier: tier, until: until, checkedAt: checkedAt,
                    driveGroups: driveGroups ? DriveGroupsGift(until: until, checkedAt: checkedAt) : nil)
    }

    /// A remembered gift turns Drive groups on now: `driveGroups: true`, not ended, and checked within
    /// the last `EntitlementPolicy.giftOfflineDays` (the same trust as the gift's plan).
    static func allowsDriveGroups(_ gift: Gift?, now: Date) -> Bool {
        guard let drive = gift?.driveGroups else { return false }
        if let until = drive.until, now >= until { return false }
        let trusted = drive.checkedAt.addingTimeInterval(TimeInterval(EntitlementPolicy.giftOfflineDays) * 24 * 60 * 60)
        return now < trusted
    }

    static func parseTimestamp(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }

    /// The email doc and the uid doc together: the better gift wins (higher tier, then the later end).
    /// `driveGroups` is on when either doc has it, with the later end of those docs. Any failure with
    /// no gift found = `.failed` (keep the remembered gift). A failure next to a found gift keeps the
    /// remembered `driveGroups` when no answered doc has it (one network error must not drop it).
    static func merge(_ results: [GiftFetchResult], remembered: Gift? = nil) -> GiftFetchResult {
        let found = results.compactMap { result -> Gift? in
            if case .gift(let gift) = result { return gift }
            return nil
        }
        // A doc with no tier (only `driveGroups`) ranks below every plan.
        let lower: (Gift, Gift) -> Bool = { a, b in
            switch (a.tier, b.tier) {
            case let (x?, y?) where x != y: return x < y
            case (nil, _?): return true
            case (_?, nil): return false
            default: return (a.until ?? .distantFuture) < (b.until ?? .distantFuture)
            }
        }
        guard let best = found.max(by: lower) else { return results.contains(.failed) ? .failed : .none }
        var drive = found.compactMap(\.driveGroups).max { ($0.until ?? .distantFuture) < ($1.until ?? .distantFuture) }
        if drive == nil, results.contains(.failed) { drive = remembered?.driveGroups }
        return .gift(Gift(tier: best.tier, until: best.until, checkedAt: best.checkedAt, driveGroups: drive))
    }

    /// Reads the signed-in person's email doc and uid doc.
    static func fetch(projectID: String, email: String?, uid: String, idToken: String, remembered: Gift? = nil,
                      session: URLSession = .shared) async -> GiftFetchResult {
        var results: [GiftFetchResult] = []
        if let email { results.append(await fetchDoc(projectID: projectID, docID: documentID(email: email), idToken: idToken, session: session)) }
        results.append(await fetchDoc(projectID: projectID, docID: uid, idToken: idToken, session: session))
        return merge(results, remembered: remembered)
    }

    private static func fetchDoc(projectID: String, docID: String, idToken: String, session: URLSession) async -> GiftFetchResult {
        guard let url = documentURL(projectID: projectID, docID: docID) else { return .none }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        return interpret(status: http.statusCode, data: data, now: Date())
    }
}
