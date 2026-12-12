//
//  BudgetsViewDelegate.swift
//  FinanceApp
//
//  Created by Arthur Rios on 16/05/25.
//

import Foundation

public protocol BudgetsViewDelegate: AnyObject {
    func didTapAddBudgetButton(monthYearDate: String, budgetAmount: Int)
    /// Save the same amount from the typed month through `endMonth` (a month anchor).
    func didTapAddBudgets(monthYearDate: String, budgetAmount: Int, endMonth: Int)
    /// The switch is on: save income × percent from the typed month (through `endMonth` when set).
    func didTapAddFollowingIncome(monthYearDate: String, endMonth: Int?)
    func didToggleFollowIncome(isOn: Bool)
    func didPickFollowIncomePercent(_ percent: Int)
    func didTapCustomFollowIncomePercent()
    func didTapBackButton()
    func didTapManageTags()
}
