//
//  DashboardViewDelegate.swift
//  FinanceApp
//
//  Created by Arthur Rios on 09/05/25.
//

import Foundation

protocol DashboardViewDelegate: AnyObject {
  func didTapAddTransaction()
  /// A bottom-menu tab other than Início.
  func didSelectTab(_ index: Int)
  /// The header switcher: nil = the main balance, or a wallet currency.
  func didSelectAccount(_ walletUuid: String?)
  func didTapProfile()
  func didTapNotifications()
  func dashboardViewDidRequestRefresh(_ dashboardView: DashboardView)
}
