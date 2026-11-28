//
//  LayoutMetrics.swift
//  Finova
//

import UIKit

/// Width rules for large screens (iPad, the open iPhone Duo, Split View).
///
/// Every screen keeps its phone layout below `wideMinWidth`. That is the whole iPhone range
/// (the widest iPhone is 440 pt), so nothing here may change how an iPhone looks. Above it a screen
/// may switch to a wide layout (two columns) or keep its content at `readableWidth`.
enum LayoutMetrics {
  /// Narrowest width that gets a wide layout. Below this, the phone layout is used unchanged.
  static let wideMinWidth: CGFloat = 700

  /// Widest a single column of form content gets on a large screen.
  static let readableWidth: CGFloat = 640
  /// The widest a hand-made bottom sheet gets (iPad landscape). See `readableSheetHorizontalConstraints`.
  static let sheetMaxWidth: CGFloat = 820

  /// Gap between the two columns of a wide layout.
  static let columnGap: CGFloat = Metrics.spacing6

  /// Share of the width the left (summary) column takes in a two-column layout.
  static let leadingColumnFraction: CGFloat = 0.42

  static func isWide(_ width: CGFloat) -> Bool {
    width >= wideMinWidth
  }

  /// The widest iPhone screen's short side (Pro Max, Plus).
  static let widestIPhoneWidth: CGFloat = 440

  /// The iPhone Duo, closed (466 x 678) or open (669 x 951): a phone whose screen is wider than any
  /// iPhone on its short side. Every iPhone, in any orientation, is 440 pt or narrower there.
  static func isIPhoneDuo(_ window: UIWindow?) -> Bool {
    guard let window, window.traitCollection.userInterfaceIdiom == .phone else { return false }
    let size = window.windowScene?.screen.bounds.size ?? window.bounds.size
    return min(size.width, size.height) > widestIPhoneWidth
  }

  /// The open iPhone Duo: a phone with a wide window. Its dashboard shows one card on the left and
  /// the one list that belongs to it on the right (Arthur's balanced layout), and flips like a phone.
  /// An iPad keeps both cards stacked on the left.
  static func showsOneCard(width: CGFloat, idiom: UIUserInterfaceIdiom) -> Bool {
    isWide(width) && idiom == .phone
  }
}
