//
//  AddTransactionViewDelegate.swift
//  FinanceApp
//
//  Created by Arthur Rios on 20/05/25.
//

import Foundation

enum PaymentMethod: Equatable {
  case cashDebit
  case creditCard(cardId: Int)
}

public struct AddTransactionData {
  let title: String
  let amount: Int
  let date: String
  let category: String
  let transactionType: String
  let creditCardId: Int?
  /// Defaulted so every existing construction site compiles unchanged.
  let businessDayRule: BusinessDayRule
  /// Foreign-currency income: the conversion to save. `amount` is then already in the app currency.
  var foreign: ForeignAmount? = nil
  /// True when the save must write the foreign columns: the row is foreign now, or was before
  /// (set back to the app currency clears them).
  var foreignTouched = false
  /// "Dividir entre carteiras": the parts to save with this income (nil = untouched).
  var splitParts: [IncomeSplitPart]? = nil
  /// Edit: the income's day before the edit, so its parts move with it.
  var splitPreviousDate: Int? = nil
  /// True when the user changed the parts in this edit (a recurring edit is then "this month only").
  var splitEdited = false
  /// Repeating: the repeat the user picked (nil = every month on the date's day, or no change).
  var repeatPattern: RepeatPattern? = nil
  /// New repeating expense: the allocation to create with it.
  var allocation: AllocationDraft? = nil
  /// Edit: other series that become part of this one.
  var joining: Set<Int> = []

  var repeatChange: RepeatChange? { repeatPattern.map { RepeatChange(pattern: $0, joining: joining) } }

  init(title: String, amount: Int, date: String, category: String, transactionType: String, creditCardId: Int? = nil, businessDayRule: BusinessDayRule = .exact) {
    self.title = title
    self.amount = amount
    self.date = date
    self.category = category
    self.transactionType = transactionType
    self.creditCardId = creditCardId
    self.businessDayRule = businessDayRule
  }
}

public struct InstallmentTransactionData {
  let title: String
  let totalAmount: Int
  let date: String
  let category: String
  let transactionType: String
  let installments: Int
  let creditCardId: Int?
  let businessDayRule: BusinessDayRule
  /// "Dividir entre carteiras" on a new installment income: the parts every installment gets.
  var splitParts: [IncomeSplitPart]? = nil
  /// New installment expense: the allocation to create with it.
  var allocation: AllocationDraft? = nil

  init(title: String, totalAmount: Int, date: String, category: String, transactionType: String, installments: Int, creditCardId: Int? = nil, businessDayRule: BusinessDayRule = .exact) {
    self.title = title
    self.totalAmount = totalAmount
    self.date = date
    self.category = category
    self.transactionType = transactionType
    self.installments = installments
    self.creditCardId = creditCardId
    self.businessDayRule = businessDayRule
  }
}

protocol AddTransactionModalViewDelegate: AnyObject {
  func handleError(title: String, message: String)
  func sendTransactionData(_ data: AddTransactionData)
  func sendRecurringTransactionData(_ data: AddTransactionData)
  func sendInstallmentTransactionData(_ data: InstallmentTransactionData)
  func updateTransactionData(id: Int, _ data: AddTransactionData)
  func updateRecurringTransactionData(id: Int, _ data: AddTransactionData)
  func updateInstallmentTransactionData(id: Int, _ data: InstallmentTransactionData)
  func updateSingleRecurringTransactionData(id: Int, _ data: AddTransactionData)
  func updateSingleInstallmentTransactionData(id: Int, _ data: InstallmentTransactionData)
  func updateRecurringTransactionDataWithOption(
    id: Int, _ data: AddTransactionData, editOption: RecurringEditOption)
  /// The view is a `UIView` and cannot present, so the picker is raised through the controller.
  func didRequestBusinessDayRulePicker(
    current: BusinessDayRule, completion: @escaping (BusinessDayRule) -> Void)
  /// Opens the repeat options (how often, which days, until when).
  func didRequestRepeatOptions(
    pattern: RepeatPattern, date: Date, workdayRule: BusinessDayRule?, editing: Transaction?,
    completion: @escaping (RepeatPattern, Set<Int>, BusinessDayRule?) -> Void)
  /// True when the category has no allocation in the month, and the user may create one.
  func canCreateAllocation(category: TransactionCategory, month: Int) -> Bool
  func didTapCreateCreditCard()
  func closeModal()
  /// No rate is cached for `currency` (offline, first use). Asks the user to type one; the
  /// completion gets the rate in micros, or nil when cancelled.
  func didRequestManualRate(currency: String, completion: @escaping (Int?) -> Void)
  /// Opens the "Dividir entre carteiras" sheet; the completion gets the edited parts.
  func didRequestSplit(income: SplitIncome, parts: [IncomeSplitPart], completion: @escaping ([IncomeSplitPart]) -> Void)
}
