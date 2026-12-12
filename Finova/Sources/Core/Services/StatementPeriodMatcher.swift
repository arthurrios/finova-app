//
//  StatementPeriodMatcher.swift
//  Finova
//
//  Which live statement of a card a purchase belongs to, read from the statements the card already
//  has. Pure: no database, no card rules.
//
//  Used for purchases whose statement link is dead (it points at a statement that no longer exists).
//  The old iCloud recovery re-made statements under new local ids and some purchases kept the old
//  ones, with no statement uuid to resolve them by (Arthur's phone, 2026-12-11: 19 purchases,
//  R$ 4,916.28, which "If fully used" then counted as still owed in every month ahead).
//
//  The statements a card has are the truth here, not the card's current closing day: a card whose
//  closing day changed keeps its old statements on their old dates, and an old purchase belongs to
//  the statement that was open when it was made.
//

import Foundation

enum StatementPeriodMatcher {

    struct Statement: Equatable {
        let id: Int
        let closingDate: Date
        let dueDate: Date
    }

    /// The statement `date` belongs to, or nil when none of `statements` clearly holds it.
    ///
    /// - An installment's date is its statement's due date (installments are dated to the due date
    ///   they are paid on), so it matches the statement due that same day.
    /// - Any other purchase belongs to the statement whose period holds it: on or after the previous
    ///   statement's closing day and before its own. A purchase made on a closing day is on the next
    ///   statement, as `CreditCardService.calculateClosingDate` routes it.
    /// - The card's first statement has no previous one, so it takes purchases from at most one
    ///   month before its closing day.
    static func statement(
        for date: Date, isInstallment: Bool, in statements: [Statement],
        calendar: Calendar = .current
    ) -> Statement? {
        let day = calendar.startOfDay(for: date)
        if isInstallment {
            let due = statements.filter { calendar.isDate($0.dueDate, inSameDayAs: day) }
            return due.count == 1 ? due[0] : nil
        }
        let ordered = statements.sorted { ($0.closingDate, $0.id) < ($1.closingDate, $1.id) }
        for (index, statement) in ordered.enumerated() {
            let closing = calendar.startOfDay(for: statement.closingDate)
            guard day < closing else { continue }
            let opens: Date
            if index > 0 {
                opens = calendar.startOfDay(for: ordered[index - 1].closingDate)
            } else {
                guard let monthBefore = calendar.date(byAdding: .month, value: -1, to: closing) else { return nil }
                opens = monthBefore
            }
            guard day >= opens else { return nil }
            // Two live statements closing the same day: ambiguous, leave it.
            let sameDay = ordered.filter { calendar.isDate($0.closingDate, inSameDayAs: closing) }
            return sameDay.count == 1 ? statement : nil
        }
        return nil
    }
}
