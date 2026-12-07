//
//  Transaction.swift
//  FinanceApp
//
//  Created by Arthur Rios on 11/05/25.
//

import Foundation
import UIKit

typealias UITransactionData = TransactionData<TransactionCategory, TransactionType>

struct Transaction: Codable {
    private let data: UITransactionData
    
    var date: Date {
        Date(timeIntervalSince1970: TimeInterval(dateTimestamp))
    }
    
    var mode: TransactionMode {
        // First check if this is a recurring transaction (parent or instance)
        if isRecurring == true {
            return .recurring
        }
        
        // Check if this is an installment transaction (parent)
        if hasInstallments == true {
            return .installments
        }
        
        // Check if this is an installment instance
        if parentTransactionId != nil && installmentNumber != nil && totalInstallments != nil {
            return .installments
        }
        
        // Check if this is a recurring instance (has parent but no installment fields)
        if parentTransactionId != nil && installmentNumber == nil && totalInstallments == nil {
            return .recurring
        }
        
        return .normal
    }
    
    var id: Int? { data.id }
    var title: String { data.title }
    var amount: Int { data.amount }
    var dateTimestamp: Int { data.dateTimestamp }
    var budgetMonthDate: Int { data.budgetMonthDate }
    var isRecurring: Bool? { data.isRecurring }
    var hasInstallments: Bool? { data.hasInstallments }
    var parentTransactionId: Int? { data.parentTransactionId }
    var installmentNumber: Int? { data.installmentNumber }
    var totalInstallments: Int? { data.totalInstallments }
    var originalAmount: Int? { data.originalAmount }
    var category: TransactionCategory { data.category }
    var type: TransactionType { data.type }
    var creditCardId: Int? { data.creditCardId }
    var statementId: Int? { data.statementId }
    var isCreditCardStatement: Bool? { data.isCreditCardStatement }
    var updatedAt: Date? { data.updatedAt }
    var createdByUid: String? { data.createdByUid }
    var businessDayRule: BusinessDayRule { data.businessDayRule }
    var unadjustedDateTimestamp: Int? { data.unadjustedDateTimestamp }
    /// The occurrence slot this row occupies, falling back to its accounting month.
    var seriesPeriod: Int { data.seriesPeriod ?? data.budgetMonthDate }
    /// Received in another currency; `nil` for every ordinary row.
    var foreign: ForeignAmount? { data.foreign }

    /// The occurrence date before the business-day rule moved it, falling back to the stored date for
    /// rows written before the column existed. Regeneration derives from this, never from `date`.
    var unadjustedDate: Date {
        Date(timeIntervalSince1970: TimeInterval(unadjustedDateTimestamp ?? dateTimestamp))
    }

    init(data: UITransactionData) {
        self.data = data
    }

    // Custom Codable implementation to serialize/deserialize correctly
    enum CodingKeys: String, CodingKey {
        case id, title, amount, dateTimestamp, budgetMonthDate
        case isRecurring, hasInstallments, parentTransactionId
        case installmentNumber, totalInstallments, originalAmount
        case creditCardId, statementId, isCreditCardStatement
        case category, type, updatedAt, createdByUid
        case businessDayRule, unadjustedDateTimestamp, seriesPeriod
        case foreign
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        let id = try container.decodeIfPresent(Int.self, forKey: .id)
        let title = try container.decode(String.self, forKey: .title)
        let amount = try container.decode(Int.self, forKey: .amount)
        let dateTimestamp = try container.decode(Int.self, forKey: .dateTimestamp)
        let budgetMonthDate = try container.decode(Int.self, forKey: .budgetMonthDate)
        let isRecurring = try container.decodeIfPresent(Bool.self, forKey: .isRecurring)
        let hasInstallments = try container.decodeIfPresent(Bool.self, forKey: .hasInstallments)
        let parentTransactionId = try container.decodeIfPresent(Int.self, forKey: .parentTransactionId)
        let installmentNumber = try container.decodeIfPresent(Int.self, forKey: .installmentNumber)
        let totalInstallments = try container.decodeIfPresent(Int.self, forKey: .totalInstallments)
        let originalAmount = try container.decodeIfPresent(Int.self, forKey: .originalAmount)
        let creditCardId = try container.decodeIfPresent(Int.self, forKey: .creditCardId)
        let statementId = try container.decodeIfPresent(Int.self, forKey: .statementId)
        let isCreditCardStatement = try container.decodeIfPresent(Bool.self, forKey: .isCreditCardStatement)
        let updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        let createdByUid = try container.decodeIfPresent(String.self, forKey: .createdByUid)
        // `decodeIfPresent` on both: a payload written before these existed has neither key, and a
        // rule string from a newer build naming a case we do not implement collapses to `.exact`.
        let businessDayRule = BusinessDayRule.fromStored(
            try container.decodeIfPresent(String.self, forKey: .businessDayRule))
        let unadjustedDateTimestamp = try container.decodeIfPresent(
            Int.self, forKey: .unadjustedDateTimestamp)
        let seriesPeriod = try container.decodeIfPresent(Int.self, forKey: .seriesPeriod)
        let foreign = try container.decodeIfPresent(ForeignAmount.self, forKey: .foreign)

        // Decode category and type as strings, then convert to enums
        let categoryString = try container.decode(String.self, forKey: .category)
        let typeString = try container.decode(String.self, forKey: .type)
        
        // Debug: Log the decoded values
        guard let category = TransactionCategory.allCases.first(where: { $0.key == categoryString })
        else {
            logError("Failed to find category for key: '\(categoryString)'")
            throw TransactionError.invalidCategory
        }
        
        guard let type = TransactionType.allCases.first(where: { String(describing: $0) == typeString })
        else {
            logError("Failed to find type for key: '\(typeString)'")
            throw TransactionError.invalidType
        }
        
        let uiData = UITransactionData(
            id: id,
            title: title,
            amount: amount,
            dateTimestamp: dateTimestamp,
            budgetMonthDate: budgetMonthDate,
            isRecurring: isRecurring,
            hasInstallments: hasInstallments,
            parentTransactionId: parentTransactionId,
            installmentNumber: installmentNumber,
            totalInstallments: totalInstallments,
            originalAmount: originalAmount,
            creditCardId: creditCardId,
            statementId: statementId,
            isCreditCardStatement: isCreditCardStatement,
            updatedAt: updatedAt,
            createdByUid: createdByUid,
            businessDayRule: businessDayRule,
            unadjustedDateTimestamp: unadjustedDateTimestamp,
            seriesPeriod: seriesPeriod,
            foreign: foreign,
            category: category,
            type: type
        )

        self.data = uiData
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        
        try container.encodeIfPresent(data.id, forKey: .id)
        try container.encode(data.title, forKey: .title)
        try container.encode(data.amount, forKey: .amount)
        try container.encode(data.dateTimestamp, forKey: .dateTimestamp)
        try container.encode(data.budgetMonthDate, forKey: .budgetMonthDate)
        try container.encodeIfPresent(data.isRecurring, forKey: .isRecurring)
        try container.encodeIfPresent(data.hasInstallments, forKey: .hasInstallments)
        try container.encodeIfPresent(data.parentTransactionId, forKey: .parentTransactionId)
        try container.encodeIfPresent(data.installmentNumber, forKey: .installmentNumber)
        try container.encodeIfPresent(data.totalInstallments, forKey: .totalInstallments)
        try container.encodeIfPresent(data.originalAmount, forKey: .originalAmount)
        try container.encodeIfPresent(data.creditCardId, forKey: .creditCardId)
        try container.encodeIfPresent(data.statementId, forKey: .statementId)
        try container.encodeIfPresent(data.isCreditCardStatement, forKey: .isCreditCardStatement)
        try container.encodeIfPresent(data.updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(data.createdByUid, forKey: .createdByUid)
        try container.encode(data.businessDayRule.rawValue, forKey: .businessDayRule)
        try container.encodeIfPresent(
            data.unadjustedDateTimestamp, forKey: .unadjustedDateTimestamp)
        try container.encodeIfPresent(data.seriesPeriod, forKey: .seriesPeriod)
        try container.encodeIfPresent(data.foreign, forKey: .foreign)

        // Encode category and type as strings
        try container.encode(data.category.key, forKey: .category)
        try container.encode(String(describing: data.type), forKey: .type)
    }
}

typealias DBTransactionData = TransactionData<String, String>

struct TransactionModel {
    let data: DBTransactionData
    
    init(
        id: Int? = nil,
        title: String,
        category: String,
        amount: Int,
        type: String,
        dateTimestamp: Int,
        budgetMonthDate: Int,
        isRecurring: Bool? = nil,
        hasInstallments: Bool? = nil,
        parentTransactionId: Int? = nil,
        originalAmount: Int? = nil,
        installmentNumber: Int? = nil,
        totalInstallments: Int? = nil,
        creditCardId: Int? = nil,
        statementId: Int? = nil,
        isCreditCardStatement: Bool? = nil,
        updatedAt: Date? = nil,
        // Appended, and defaulted, so the several dozen existing labelled call sites are unchanged.
        businessDayRule: BusinessDayRule = .exact,
        unadjustedDateTimestamp: Int? = nil,
        seriesPeriod: Int? = nil,
        foreign: ForeignAmount? = nil
    ) {
        self.data = DBTransactionData(
            id: id,
            title: title,
            amount: amount,
            dateTimestamp: dateTimestamp,
            budgetMonthDate: budgetMonthDate,
            isRecurring: isRecurring,
            hasInstallments: hasInstallments,
            parentTransactionId: parentTransactionId,
            installmentNumber: installmentNumber,
            totalInstallments: totalInstallments,
            originalAmount: originalAmount,
            creditCardId: creditCardId,
            statementId: statementId,
            isCreditCardStatement: isCreditCardStatement,
            updatedAt: updatedAt,
            businessDayRule: businessDayRule,
            unadjustedDateTimestamp: unadjustedDateTimestamp,
            seriesPeriod: seriesPeriod,
            foreign: foreign,
            category: category,
            type: type
        )
    }
}

extension Transaction {
    /// The same row with its foreign-currency conversion attached (see `DBHelper.attachForeign`).
    func withForeign(_ foreign: ForeignAmount?) -> Transaction {
        var copy = data
        copy.foreign = foreign
        return Transaction(data: copy)
    }
}

extension Transaction {
    /// A split income as the main list shows it: only the part that stayed in the main account
    /// (`mainMinor` and `sourceMinor` went to wallets). Display only; never written back.
    func keepingSplitRest(mainMinor: Int, sourceMinor: Int) -> Transaction {
        let d = data
        var foreign = d.foreign
        if var fx = foreign {
            fx.amount = max(0, fx.amount - sourceMinor)
            foreign = fx
        }
        let copy = UITransactionData(
            id: d.id, title: d.title, amount: max(0, d.amount - mainMinor), dateTimestamp: d.dateTimestamp,
            budgetMonthDate: d.budgetMonthDate, isRecurring: d.isRecurring, hasInstallments: d.hasInstallments,
            parentTransactionId: d.parentTransactionId, installmentNumber: d.installmentNumber,
            totalInstallments: d.totalInstallments, originalAmount: d.originalAmount,
            creditCardId: d.creditCardId, statementId: d.statementId,
            isCreditCardStatement: d.isCreditCardStatement, updatedAt: d.updatedAt, createdByUid: d.createdByUid,
            businessDayRule: d.businessDayRule, unadjustedDateTimestamp: d.unadjustedDateTimestamp,
            seriesPeriod: d.seriesPeriod, foreign: foreign, category: d.category, type: d.type)
        return Transaction(data: copy)
    }
}

extension UITransactionData {
    init(from db: DBTransactionData) throws {
        var cat: TransactionCategory?
        
        // Handle empty or nil categories by defaulting to miscellaneous
        let categoryKey = db.category.isEmpty ? "miscellaneous" : db.category
        
        cat = TransactionCategory.allCases.first(where: { $0.key == categoryKey })
        
        if cat == nil {
            cat = TransactionCategory.allCases.first(where: { $0.rawValue == categoryKey })
        }
        
        if cat == nil {
            cat = TransactionCategory.allCases.first(where: {
                $0.key.lowercased() == categoryKey.lowercased()
            })
        }
        
        if cat == nil {
            let cleanCategory = categoryKey.replacingOccurrences(of: "category.", with: "")
            cat = TransactionCategory.allCases.first(where: {
                $0.key.lowercased() == cleanCategory.lowercased()
            })
        }
        
        let finalCategory: TransactionCategory
        if let category = cat {
            finalCategory = category
        } else {
            logWarning("Failed to find category for key: '\(db.category)', using fallback: miscellaneous")
            finalCategory = .miscellaneous
        }
        
        let finalType: TransactionType
        if let ty = TransactionType.allCases.first(where: { String(describing: $0) == db.type }) {
            finalType = ty
        } else {
            logWarning("Failed to find transaction type for key: '\(db.type)', using fallback: expense")
            finalType = .expense
        }
        
        self = .init(
            id: db.id,
            title: db.title,
            amount: db.amount,
            dateTimestamp: db.dateTimestamp,
            budgetMonthDate: db.budgetMonthDate,
            isRecurring: db.isRecurring,
            hasInstallments: db.hasInstallments,
            parentTransactionId: db.parentTransactionId,
            installmentNumber: db.installmentNumber,
            totalInstallments: db.totalInstallments,
            originalAmount: db.originalAmount,
            creditCardId: db.creditCardId,
            statementId: db.statementId,
            isCreditCardStatement: db.isCreditCardStatement,
            updatedAt: db.updatedAt,
            createdByUid: db.createdByUid,
            businessDayRule: db.businessDayRule,
            unadjustedDateTimestamp: db.unadjustedDateTimestamp,
            seriesPeriod: db.seriesPeriod,
            foreign: db.foreign,
            category: finalCategory,
            type: finalType
        )
    }
}

enum TransactionCategory: String, CaseIterable, Codable {
    case market = "category.market"
    case meals = "category.meals"
    case gifts = "category.gifts"
    case salary = "category.salary"
    case utilities = "category.utilities"
    case entertainment = "category.entertainment"
    case transportation = "category.transportation"
    case healthcare = "category.healthcare"
    case subscriptions = "category.subscriptions"
    case education = "category.education"
    case travel = "category.travel"
    case groceries = "category.groceries"
    case insurance = "category.insurance"
    case savings = "category.savings"
    case investments = "category.investments"
    case taxes = "category.taxes"
    case loans = "category.loans"
    case donations = "category.donations"
    case miscellaneous = "category.miscellaneous"
    case clothing = "category.clothing"
    case personalCare = "category.personalCare"
    case homeMaintenance = "category.homeMaintenance"
    case communication = "category.communication"
    case fitness = "category.fitness"
    case transfer = "category.transfer"
    case bankSlip = "category.bankSlip"
    case creditCard = "category.creditCard"
    
    var iconName: String {
        let caseName = String(describing: self)
        let generatedIconName =
        "lucide_" + "icon" + caseName.prefix(1).uppercased() + caseName.dropFirst()
        
        if UIImage(named: generatedIconName) != nil {
            return generatedIconName
        } else {
            return "lucide_" + "iconDollar"
        }
    }
    
    func iconName(for transactionType: TransactionType) -> String {
        if self == .creditCard {
            return "lucide_iconCreditCard"
        } else if self == .transfer {
            let suffix = transactionType == .income ? "Down" : "Up"
            let transferIconName = "lucide_iconTransfer" + suffix

            if UIImage(named: transferIconName) != nil {
                return transferIconName
            } else {
                return "lucide_" + "iconDollar"
            }
        } else {
            return self.iconName
        }
    }
    
    var key: String {
        String(describing: self)
    }
    
    var description: String {
        return self.rawValue.localized
    }
    
    static var allValues: [String] {
        return allCases.map { String(describing: $0) }
    }
    
    var displayName: String {
        return self.rawValue.localized
    }
    
    var color: UIColor {
        switch self {
        case .market: return UIColor(red: 0.35, green: 0.65, blue: 0.95, alpha: 1.0)       // Blue
        case .meals: return UIColor(red: 0.95, green: 0.55, blue: 0.35, alpha: 1.0)        // Orange
        case .gifts: return UIColor(red: 0.90, green: 0.45, blue: 0.65, alpha: 1.0)        // Pink
        case .salary: return UIColor(red: 0.35, green: 0.75, blue: 0.55, alpha: 1.0)       // Green
        case .utilities: return UIColor(red: 0.55, green: 0.55, blue: 0.75, alpha: 1.0)    // Purple-gray
        case .entertainment: return UIColor(red: 0.85, green: 0.35, blue: 0.55, alpha: 1.0) // Magenta
        case .transportation: return UIColor(red: 0.45, green: 0.70, blue: 0.85, alpha: 1.0) // Cyan
        case .healthcare: return UIColor(red: 0.95, green: 0.35, blue: 0.35, alpha: 1.0)   // Red
        case .subscriptions: return UIColor(red: 0.65, green: 0.45, blue: 0.85, alpha: 1.0) // Purple
        case .education: return UIColor(red: 0.35, green: 0.55, blue: 0.85, alpha: 1.0)    // Indigo
        case .travel: return UIColor(red: 0.25, green: 0.75, blue: 0.75, alpha: 1.0)       // Teal
        case .groceries: return UIColor(red: 0.55, green: 0.80, blue: 0.35, alpha: 1.0)    // Lime
        case .insurance: return UIColor(red: 0.45, green: 0.45, blue: 0.65, alpha: 1.0)    // Slate
        case .savings: return UIColor(red: 0.35, green: 0.85, blue: 0.65, alpha: 1.0)      // Emerald
        case .investments: return UIColor(red: 0.85, green: 0.75, blue: 0.35, alpha: 1.0)  // Gold
        case .taxes: return UIColor(red: 0.75, green: 0.35, blue: 0.35, alpha: 1.0)        // Dark red
        case .loans: return UIColor(red: 0.85, green: 0.55, blue: 0.55, alpha: 1.0)        // Salmon
        case .donations: return UIColor(red: 0.75, green: 0.55, blue: 0.85, alpha: 1.0)    // Lavender
        case .miscellaneous: return UIColor(red: 0.60, green: 0.60, blue: 0.60, alpha: 1.0) // Gray
        case .clothing: return UIColor(red: 0.85, green: 0.45, blue: 0.75, alpha: 1.0)     // Fuchsia
        case .personalCare: return UIColor(red: 0.95, green: 0.65, blue: 0.75, alpha: 1.0) // Light pink
        case .homeMaintenance: return UIColor(red: 0.65, green: 0.55, blue: 0.45, alpha: 1.0) // Brown
        case .communication: return UIColor(red: 0.35, green: 0.65, blue: 0.75, alpha: 1.0) // Steel blue
        case .fitness: return UIColor(red: 0.95, green: 0.45, blue: 0.45, alpha: 1.0)      // Coral
        case .transfer: return UIColor(red: 0.55, green: 0.65, blue: 0.75, alpha: 1.0)     // Blue-gray
        case .bankSlip: return UIColor(red: 0.45, green: 0.55, blue: 0.55, alpha: 1.0)     // Dark cyan
        case .creditCard: return UIColor(red: 0.55, green: 0.35, blue: 0.85, alpha: 1.0)  // Deep purple
        }
    }
}
