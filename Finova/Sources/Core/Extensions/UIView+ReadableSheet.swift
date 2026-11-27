//
//  UIView+ReadableSheet.swift
//  Finova
//

import UIKit

extension UIView {
  /// Horizontal constraints for a hand-made bottom sheet.
  ///
  /// The sheet fills the container's width, like the old leading/trailing pins, up to
  /// `LayoutMetrics.readableWidth`, and stays centred. Every iPhone is narrower than that limit,
  /// so on a phone the sheet is exactly as wide as before. On an iPad or the open Duo it stops at a
  /// readable width instead of stretching across the whole screen.
  func readableSheetHorizontalConstraints(in container: UIView) -> [NSLayoutConstraint] {
    let fillWidth = widthAnchor.constraint(equalTo: container.widthAnchor)
    fillWidth.priority = UILayoutPriority(999)
    return [
      centerXAnchor.constraint(equalTo: container.centerXAnchor),
      widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor),
      widthAnchor.constraint(lessThanOrEqualToConstant: LayoutMetrics.readableWidth),
      fillWidth,
    ]
  }
}
