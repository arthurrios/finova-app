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
        
        // Any key is accepted and kept: a custom category's key is not known at compile time, and a
        // key the catalog does not know yet must survive a round trip (see `TransactionCategory`).
        let category = TransactionCategory(key: categoryString)
        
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
        // Legacy spellings ("category.market", "Market") normalize to the built-in key; empty is
        // miscellaneous. Anything else is KEPT as stored, never replaced by miscellaneous: a custom
        // category the catalog has not loaded yet would otherwise be rewritten on the next save.
        let finalCategory = TransactionCategory(key: db.category)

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

/// A transaction's category: the stable text key stored in the database (`"market"`, or
/// `"custom_<uuid>"` for one the user made).
///
/// This used to be a closed enum. It is a value now so a user-made category can flow through every
/// budget, chart, tag and filter exactly like a default. Rules:
/// - `key` never changes for a category and is never reused; renaming changes only the name shown.
/// - An unknown key is KEPT, never replaced by `.miscellaneous`. Display resolves it; storage does
///   not touch it. (A silent fallback here would rewrite the real key on the next save.)
/// - The 27 defaults are `BuiltInCategory`; they keep the static members below, so `.creditCard`,
///   `.transfer` and friends still read as before.
struct TransactionCategory: Hashable, Codable, CustomStringConvertible {
    let key: String

    /// Normalizes legacy spellings of a built-in (`"category.market"`, `"Market"`); empty becomes
    /// miscellaneous; any other key is kept exactly.
    init(key raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            key = BuiltInCategory.miscellaneous.rawValue
        } else if let builtIn = BuiltInCategory.matching(trimmed) {
            key = builtIn.rawValue
        } else {
            key = raw
        }
    }

    init(_ builtIn: BuiltInCategory) { key = builtIn.rawValue }

    init(from decoder: Decoder) throws {
        self.init(key: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }

    /// The default this key names, or nil for a user-made category.
    var builtIn: BuiltInCategory? { BuiltInCategory(rawValue: key) }
    var isBuiltIn: Bool { builtIn != nil }

    /// The name shown on screen, in the phone's language.
    var displayName: String { CategoryCatalog.shared.displayName(for: self) }
    var description: String { displayName }

    var iconName: String { CategoryCatalog.shared.iconName(for: self) }

    func iconName(for transactionType: TransactionType) -> String {
        if self == .creditCard {
            return "lucide_iconCreditCard"
        } else if self == .transfer {
            let suffix = transactionType == .income ? "Down" : "Up"
            let transferIconName = "lucide_iconTransfer" + suffix
            return UIImage(named: transferIconName) != nil ? transferIconName : "lucide_iconDollar"
        } else {
            return iconName
        }
    }

    /// The tint for this category's icon. Magenta unless the user picked a colour.
    var color: UIColor { CategoryCatalog.shared.color(for: self) }

    /// Every category the user can pick from, in the user's order. Hidden ones are left out.
    static var allCases: [TransactionCategory] { CategoryCatalog.shared.visibleCategories }

    static var allValues: [String] { allCases.map(\.key) }

    /// A category named by a stored row: nil only for an empty key. Unknown keys are kept, so a
    /// row is never re-filed under another category by being read and saved.
    static func stored(_ key: String?) -> TransactionCategory? {
        guard let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return TransactionCategory(key: key)
    }

    /// A category named by an outside source (import rules, the on-device model, a saved import
    /// override): nil unless it is a default or a live category of this user.
    static func lookup(_ key: String) -> TransactionCategory? {
        let category = TransactionCategory(key: key)
        if category.isBuiltIn { return category }
        guard let entry = CategoryCatalog.shared.entry(for: category), !entry.isDeleted else { return nil }
        return category
    }

    static let market = TransactionCategory(.market)
    static let meals = TransactionCategory(.meals)
    static let gifts = TransactionCategory(.gifts)
    static let salary = TransactionCategory(.salary)
    static let utilities = TransactionCategory(.utilities)
    static let entertainment = TransactionCategory(.entertainment)
    static let transportation = TransactionCategory(.transportation)
    static let healthcare = TransactionCategory(.healthcare)
    static let subscriptions = TransactionCategory(.subscriptions)
    static let education = TransactionCategory(.education)
    static let travel = TransactionCategory(.travel)
    static let groceries = TransactionCategory(.groceries)
    static let insurance = TransactionCategory(.insurance)
    static let savings = TransactionCategory(.savings)
    static let investments = TransactionCategory(.investments)
    static let taxes = TransactionCategory(.taxes)
    static let loans = TransactionCategory(.loans)
    static let donations = TransactionCategory(.donations)
    static let miscellaneous = TransactionCategory(.miscellaneous)
    static let clothing = TransactionCategory(.clothing)
    static let personalCare = TransactionCategory(.personalCare)
    static let homeMaintenance = TransactionCategory(.homeMaintenance)
    static let communication = TransactionCategory(.communication)
    static let fitness = TransactionCategory(.fitness)
    static let transfer = TransactionCategory(.transfer)
    static let bankSlip = TransactionCategory(.bankSlip)
    static let creditCard = TransactionCategory(.creditCard)
}

/// The 27 default categories. `rawValue` is the stored key; the order is the default order.
enum BuiltInCategory: String, CaseIterable {
    case market, meals, gifts, salary, utilities, entertainment, transportation, healthcare
    case subscriptions, education, travel, groceries, insurance, savings, investments, taxes, loans
    case donations, miscellaneous, clothing, personalCare, homeMaintenance, communication, fitness
    case transfer, bankSlip, creditCard

    /// Accepts the key, the localization key (`category.market`) and any letter case.
    static func matching(_ raw: String) -> BuiltInCategory? {
        if let exact = BuiltInCategory(rawValue: raw) { return exact }
        let stripped = raw.hasPrefix("category.") ? String(raw.dropFirst("category.".count)) : raw
        if let exact = BuiltInCategory(rawValue: stripped) { return exact }
        let lower = stripped.lowercased()
        return allCases.first { $0.rawValue.lowercased() == lower }
    }

    /// The key in `Localizable.xcstrings`.
    var localizationKey: String { "category." + rawValue }
    var localizedName: String { localizationKey.localized }

    /// The default icon: the Lucide asset named after the category, else the dollar glyph.
    var defaultIconName: String {
        let generated = "lucide_icon" + rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        return UIImage(named: generated) != nil ? generated : "lucide_iconDollar"
    }

    /// Kept for the import review row, the one place that has always tinted defaults per category.
    var legacyColor: UIColor {
        switch self {
        case .market: return UIColor(red: 0.35, green: 0.65, blue: 0.95, alpha: 1.0)
        case .meals: return UIColor(red: 0.95, green: 0.55, blue: 0.35, alpha: 1.0)
        case .gifts: return UIColor(red: 0.90, green: 0.45, blue: 0.65, alpha: 1.0)
        case .salary: return UIColor(red: 0.35, green: 0.75, blue: 0.55, alpha: 1.0)
        case .utilities: return UIColor(red: 0.55, green: 0.55, blue: 0.75, alpha: 1.0)
        case .entertainment: return UIColor(red: 0.85, green: 0.35, blue: 0.55, alpha: 1.0)
        case .transportation: return UIColor(red: 0.45, green: 0.70, blue: 0.85, alpha: 1.0)
        case .healthcare: return UIColor(red: 0.95, green: 0.35, blue: 0.35, alpha: 1.0)
        case .subscriptions: return UIColor(red: 0.65, green: 0.45, blue: 0.85, alpha: 1.0)
        case .education: return UIColor(red: 0.35, green: 0.55, blue: 0.85, alpha: 1.0)
        case .travel: return UIColor(red: 0.25, green: 0.75, blue: 0.75, alpha: 1.0)
        case .groceries: return UIColor(red: 0.55, green: 0.80, blue: 0.35, alpha: 1.0)
        case .insurance: return UIColor(red: 0.45, green: 0.45, blue: 0.65, alpha: 1.0)
        case .savings: return UIColor(red: 0.35, green: 0.85, blue: 0.65, alpha: 1.0)
        case .investments: return UIColor(red: 0.85, green: 0.75, blue: 0.35, alpha: 1.0)
        case .taxes: return UIColor(red: 0.75, green: 0.35, blue: 0.35, alpha: 1.0)
        case .loans: return UIColor(red: 0.85, green: 0.55, blue: 0.55, alpha: 1.0)
        case .donations: return UIColor(red: 0.75, green: 0.55, blue: 0.85, alpha: 1.0)
        case .miscellaneous: return UIColor(red: 0.60, green: 0.60, blue: 0.60, alpha: 1.0)
        case .clothing: return UIColor(red: 0.85, green: 0.45, blue: 0.75, alpha: 1.0)
        case .personalCare: return UIColor(red: 0.95, green: 0.65, blue: 0.75, alpha: 1.0)
        case .homeMaintenance: return UIColor(red: 0.65, green: 0.55, blue: 0.45, alpha: 1.0)
        case .communication: return UIColor(red: 0.35, green: 0.65, blue: 0.75, alpha: 1.0)
        case .fitness: return UIColor(red: 0.95, green: 0.45, blue: 0.45, alpha: 1.0)
        case .transfer: return UIColor(red: 0.55, green: 0.65, blue: 0.75, alpha: 1.0)
        case .bankSlip: return UIColor(red: 0.45, green: 0.55, blue: 0.55, alpha: 1.0)
        case .creditCard: return UIColor(red: 0.55, green: 0.35, blue: 0.85, alpha: 1.0)
        }
    }
}

extension Transaction {
    /// Installment 1 standing for the whole card purchase (`MonthList`). Display only; never written back.
    func asWholePurchase(dateTimestamp: Int, amount: Int) -> Transaction {
        let d = data
        let copy = UITransactionData(
            id: d.id, title: d.title, amount: amount, dateTimestamp: dateTimestamp,
            budgetMonthDate: d.budgetMonthDate, isRecurring: d.isRecurring, hasInstallments: true,
            parentTransactionId: d.parentTransactionId, installmentNumber: nil,
            totalInstallments: d.totalInstallments, originalAmount: d.originalAmount,
            creditCardId: d.creditCardId, statementId: d.statementId,
            isCreditCardStatement: d.isCreditCardStatement, updatedAt: d.updatedAt, createdByUid: d.createdByUid,
            businessDayRule: d.businessDayRule, unadjustedDateTimestamp: d.unadjustedDateTimestamp,
            seriesPeriod: d.seriesPeriod, foreign: d.foreign, category: d.category, type: d.type)
        return Transaction(data: copy)
    }
}
