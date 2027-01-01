//
//  FamilyMoney.swift
//  Finova
//
//  Money between a person's Personal and a family group (Arthur, 2027-01-01). Pure values; the database
//  work is in `FamilyMoneyService`.
//
//  A transfer is two ordinary transactions, one in each place, with the same `FamilyTransferLink`. The
//  group's row is the one that counts: the row in Personal follows it. Each phone writes only its own
//  login's Personal, so money from the group waits until the person takes it.
//
//  - Anyone who may add expenses can send from their Personal to the group.
//  - Only the owner, or a Partner who sees everything, can send from the group to a Personal. Everyone
//    else asks (`FamilyNotes.requests`).
//

import Foundation

/// `Transactions.family_transfer`, on both rows of a transfer.
struct FamilyTransferLink: Equatable, Codable {
    let id: String
    let groupId: String
    /// The login whose Personal the money left. Nil: it left the group.
    var from: String?
    /// The login whose Personal gets the money. Nil: the group gets it.
    var to: String?
    var note: String?
    /// The `FamilyRequest` this answers.
    var request: String?

    /// The login with a row in Personal.
    var person: String? { from ?? to }
    /// The same on every phone, so nothing makes a row twice.
    var groupRow: String { DeterministicIdentity.v5("familytransfer|\(id)|group") }
    var personalRow: String { DeterministicIdentity.v5("familytransfer|\(id)|personal") }
}

/// Someone who may not take money from the group asks for it.
struct FamilyRequest: Equatable, Codable {
    let id: String
    var amount: Int
    /// Seconds.
    var date: Int
    var note: String?
}

/// What a member says about money, on their own member row (`family_notes`).
struct FamilyNotes: Equatable, Codable {
    enum Answer: String, Codable { case added, returned }

    var requests: [FamilyRequest]?
    /// By transfer id: what this person did with money the group sent them.
    var answers: [String: Answer]?
    /// Requests this person said no to (the owner or a Partner).
    var refused: [String]?
    /// In Google Drive: the folder this person's phone reads the group from, so the owner's phone knows it moved.
    var at: String?

    var isEmpty: Bool { (requests ?? []).isEmpty && (answers ?? [:]).isEmpty && (refused ?? []).isEmpty }
}

/// What an adult with their own money lets the owner see (`family_share`). It stays in that person's own
/// part: the group's zone, which the Partners read, never has it.
struct FamilyShared: Equatable, Codable {
    enum Level: String, Codable, CaseIterable { case nothing, totals, everything }

    struct Month: Equatable, Codable {
        var income = 0
        var expenses = 0
        /// At the end of the month; today's in the current month.
        var balance = 0
        /// Only with `everything`.
        var entries: [FamilyEntry]?
    }

    var level: Level = .nothing
    /// `FamilyAccess.askedToSee` when the person last chose: the same question is not shown again.
    var answered: Int?
    var currency: String?
    /// By `FamilyPartView.monthKey`.
    var months: [String: Month]?
}

/// What the whole family has: the group, and everyone who shares. Not a real account.
struct FamilyTogether: Equatable {
    struct Part: Equatable {
        /// Nil is the group.
        let personId: String?
        let balance: Int
    }
    let parts: [Part]
    /// Money between the two places is never in both balances, so nothing is counted twice.
    var total: Int { parts.reduce(0) { $0 + $1.balance } }

    /// Someone with another currency is left out: amounts in two currencies do not add up.
    static func make(groupBalance: Int, currency: String, shared: [(id: String, shared: FamilyShared)], month: String) -> FamilyTogether {
        FamilyTogether(parts: [Part(personId: nil, balance: groupBalance)] + shared.compactMap { person in
            guard person.shared.level != .nothing, person.shared.currency == currency,
                  let balance = person.shared.months?[month]?.balance else { return nil }
            return Part(personId: person.id, balance: balance)
        })
    }
}

/// The texts these values are stored as. Sorted, so the same value is the same text and is not sent again.
enum FamilyText {
    static func read<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
        text.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    static func write<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
