//
//  GiftList.swift
//  Finova
//
//  Subscriptions (2.0): Arthur's gift list. Firestore `gifts/<lowercased sign-in email>` (or
//  `gifts/<Firebase uid>`, for Apple "Hide My Email" and email+password accounts) gives
//  a person Plus or Family with no purchase (relatives, testers). Fields: tier ("plus" | "family"),
//  until (timestamp, optional = no end), note (optional, never read by the app).
//  Read through the Firestore REST address with the user's Firebase ID token, so no Firestore SDK
//  is needed. firestore.rules lets a signed-in user read only the doc of their own uid or verified email.
//  See docs/gift-list.md. Mirrors android/.../data/purchases/GiftList.kt.
//

import Foundation

/// One gift, as the app remembers it.
struct Gift: Codable, Equatable {
    let tier: PlanTier
    /// nil = no end.
    let until: Date?
    /// When Firestore last gave this gift.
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

    /// A Firestore REST document → Gift. nil for an unknown tier or a gift that has already ended.
    static func parse(_ data: Data, checkedAt: Date) -> Gift? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = json["fields"] as? [String: Any],
              let tierText = (fields["tier"] as? [String: Any])?["stringValue"] as? String else { return nil }
        let tier: PlanTier
        switch tierText.trimmingCharacters(in: .whitespaces).lowercased() {
        case "plus": tier = .plus
        case "family": tier = .familyOwner // a gifted Family may own a group, like a buyer
        default: return nil
        }
        var until: Date?
        if let untilField = fields["until"] as? [String: Any], let text = untilField["timestampValue"] as? String {
            guard let date = parseTimestamp(text) else { return nil } // a broken date gives nothing, never "forever"
            until = date
        }
        if let until, checkedAt >= until { return nil }
        return Gift(tier: tier, until: until, checkedAt: checkedAt)
    }

    static func parseTimestamp(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }

    /// The email doc and the uid doc together: the better gift wins (higher tier, then the later end).
    /// Any failure with no gift found = `.failed` (keep the remembered gift).
    static func merge(_ results: [GiftFetchResult]) -> GiftFetchResult {
        let found = results.compactMap { result -> Gift? in
            if case .gift(let gift) = result { return gift }
            return nil
        }
        if let best = found.max(by: { a, b in
            a.tier != b.tier ? a.tier < b.tier : (a.until ?? .distantFuture) < (b.until ?? .distantFuture)
        }) { return .gift(best) }
        return results.contains(.failed) ? .failed : .none
    }

    /// Reads the signed-in person's email doc and uid doc.
    static func fetch(projectID: String, email: String?, uid: String, idToken: String, session: URLSession = .shared) async -> GiftFetchResult {
        var results: [GiftFetchResult] = []
        if let email { results.append(await fetchDoc(projectID: projectID, docID: documentID(email: email), idToken: idToken, session: session)) }
        results.append(await fetchDoc(projectID: projectID, docID: uid, idToken: idToken, session: session))
        return merge(results)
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
