//
//  TransactionRepresentable.swift
//  FinanceApp
//
//  Created by Arthur Rios on 06/06/25.
//

import Foundation

struct TransactionData<C, T>: Codable where C: Codable, T: Codable {
    let id: Int?
    let title: String
    let amount: Int
    let dateTimestamp: Int
    let budgetMonthDate: Int
    let isRecurring: Bool?
    let hasInstallments: Bool?
    let parentTransactionId: Int?
    let installmentNumber: Int?
    let totalInstallments: Int?
    let originalAmount: Int?
    
    var creditCardId: Int? = nil
    var statementId: Int? = nil
    var isCreditCardStatement: Bool? = nil
    var updatedAt: Date? = nil
    var createdByUid: String? = nil

    /// What to do when this transaction's date lands on a weekend or holiday. Carried on the row, not
    /// read from a setting, so a series keeps the rule it was created with.
    var businessDayRule: BusinessDayRule = .exact
    /// The occurrence date before `businessDayRule` moved it. `nil` on every row written before the
    /// column existed, and read as `dateTimestamp` in that case.
    ///
    /// Regeneration always re-derives from this, never from `dateTimestamp`: deriving from an already
    /// shifted date would let a series walk a few days further every time a month was materialised.
    var unadjustedDateTimestamp: Int? = nil
    /// Which occurrence of its series this row is: the month anchor it was SCHEDULED for.
    ///
    /// Separate from `budgetMonthDate`, which is the month it actually counts in. They differ only
    /// when a business-day rule pushed the date across a month boundary. `nil` on rows written before
    /// the column existed, and read as `budgetMonthDate` in that case.
    var seriesPeriod: Int? = nil
    /// Set when the income was received in another currency (1.7.0). `amount` stays in the app
    /// currency; this only says where it came from. `nil` on every other row.
    var foreign: ForeignAmount? = nil

    let category: C
    let type: T
}

enum TransactionError: Error, Equatable {
    case invalidDateFormat
    case invalidCategory
    case invalidType
    case invalidInstallmentCount
    case databaseError
    case transactionNotFound
    case notARecurringTransaction
    case parentTransactionNotFound
    case concurrentModificationError
    case repositoryUnavailable
    /// The end date is before the first day the repeat would fall on.
    case repeatHasNoDates
}

enum TransactionMode: Int, CaseIterable, Codable {
    case normal = 0
    case recurring = 1
    case installments = 2
    
    var title: String {
        switch self {
        case .normal:
            return "transactionMode.normal.title".localized
        case .recurring:
            return "transactionMode.recurring.title".localized
        case .installments:
            return "transactionMode.installments.title".localized
        }
    }
}

enum TransactionComplexityType {
    case simple
    case recurringParent
    case recurringInstance
    case installmentParent
    case installmentInstance

    /// The kind of a row that points to another row that exists (`parent`).
    ///
    /// A recurring parent makes it a repeat month. Otherwise the ROW's own fields decide, not the
    /// parent's repeat flag alone: a month with no installment number under a parent with no
    /// installments is the month of a stopped repeat series (`repairDanglingSeriesLinks` stops a
    /// series whose first row lost its own parent; it keeps its months but makes no new ones).
    /// Reading it as an installment gave the wrong edit and delete choices.
    static func instance(of child: Transaction, parent: Transaction) -> TransactionComplexityType {
        if parent.isRecurring == true { return .recurringInstance }
        if child.installmentNumber != nil || parent.hasInstallments == true { return .installmentInstance }
        return .recurringInstance
    }
}
