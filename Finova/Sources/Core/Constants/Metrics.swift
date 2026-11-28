//
//  Metrics.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import UIKit

enum Metrics {

  private var isSmallScreen: Bool {
    return UIScreen.main.bounds.height <= 900
  }

  // Spacing
  static let spacing1: CGFloat = 4
  static let spacing2: CGFloat = 8
  static let spacing3: CGFloat = 12
  static let spacing4: CGFloat = 16
  static let spacing5: CGFloat = 20
  static let spacing6: CGFloat = 24
  static let spacing7: CGFloat = 28
  static let spacing8: CGFloat = 32
  static let spacing9: CGFloat = 36
  static let spacing10: CGFloat = 40
  static let spacing11: CGFloat = 44
  static let spacing12: CGFloat = 48
  static let spacing13: CGFloat = 52
  static let spacing14: CGFloat = 56
  static let spacing15: CGFloat = 60
  static let spacing16: CGFloat = 64
  static let spacing17: CGFloat = 68

  // Component Sizes
  static let buttonHeight: CGFloat = 48
  static let inputHeight: CGFloat = 48
  static let logoutButtonSize: CGFloat = 24
  static let backButtonSize: CGFloat = 24
  static let inputIconSize: CGFloat = 20
  static let loginHeroHeight: CGFloat = 324
  static let profileImageSize: CGFloat = 40
  static let profileIconSize: CGFloat = 20
  static let profileLargeImageSize: CGFloat = 80
  static let profileLargeIconSize: CGFloat = 40
  /// Matches the circular glass back button, so the two line up on either side of a header.
  static let hideValuesButtonSize: CGFloat = 36
  static let hideValuesIconSize: CGFloat = 24
  static var headerHeight: CGFloat {
    let keyWindow = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    let topInset = keyWindow?.safeAreaInsets.top ?? 0
    // Dynamic Island devices have a top inset of 59
    let hasDynamicIsland = topInset >= 59
    return hasDynamicIsland ? 136 : 116
  }
  /// The header height for a given top safe area. Every iPhone and iPad today has a top inset between
  /// 20 and 70 and keeps the height above. An iPhone Duo goes outside that range: 0 on its outer screen
  /// (no status bar on top) and 82 on its inner screen. There the header is the inset plus just its
  /// content with equal padding above and below (Arthur: "the same padding top and bottom"): the
  /// header's 12 pt top margin, the 40 pt avatar, and 12 pt again.
  static func headerHeight(forTopInset topInset: CGFloat) -> CGFloat {
    if (20...70).contains(topInset) {
      return topInset >= 59 ? 136 : 116
    }
    return topInset + spacing3 + profileImageSize + spacing3
  }
  static let settingsHeaderHeight: CGFloat = 120
  static let cardHeaderHeight: CGFloat = 44
  static let tableEmptyViewHeight: CGFloat = 68
  static let addButtonSize: CGFloat = 48
  static let monthCardShimmerHeight: CGFloat = 254  // Increased by 40 to accommodate day slider
  static let budgetsTableHeight: CGFloat = 400

  // MARK: - Dashboard Screen
  static let transactionsTableHeight: CGFloat = 250  // Reduced by 40 to accommodate day slider

  // MARK: - Budgets Screen
  static let newBudgetContentContainerHeight: CGFloat = 158

  // MARK: - Add Transaction Screen
  static let arrowSize: CGFloat = 16
}
