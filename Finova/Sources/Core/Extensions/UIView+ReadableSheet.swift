//
//  UIView+ReadableSheet.swift
//  Finova
//

import UIKit

extension UIView {
  /// Horizontal constraints for a hand-made bottom sheet.
  ///
  /// The sheet is 80% of the container's width, never narrower than `LayoutMetrics.readableWidth`
  /// (640 pt) and never wider than `LayoutMetrics.sheetMaxWidth`, and stays centred. It used to stop
  /// at 640 pt, which on a 13-inch iPad (1024 pt) looked like a phone sheet in the middle of the
  /// screen. Every phone is narrower than 640 pt, so the "at least 640" pull cannot be met and the
  /// sheet fills the phone's width exactly as before.
  ///
  /// iPad 13" portrait: 819 pt. iPad 11" portrait: 656 pt. Open Duo: 761 pt. iPad landscape: 820 pt.
  func readableSheetHorizontalConstraints(in container: UIView) -> [NSLayoutConstraint] {
    let atLeastReadable = widthAnchor.constraint(
      greaterThanOrEqualToConstant: LayoutMetrics.readableWidth)
    atLeastReadable.priority = UILayoutPriority(999)
    let share = widthAnchor.constraint(equalTo: container.widthAnchor, multiplier: 0.8)
    share.priority = UILayoutPriority(998)
    return [
      centerXAnchor.constraint(equalTo: container.centerXAnchor),
      widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor),
      widthAnchor.constraint(lessThanOrEqualToConstant: LayoutMetrics.sheetMaxWidth),
      atLeastReadable,
      share,
    ]
  }
}
