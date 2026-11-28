//
//  UIView+KeyboardLift.swift
//  Finova
//
//  How far a bottom-pinned form must move up so the field being typed in stays above the keyboard.
//

import UIKit

extension UIView {
  /// The keyboard's top edge in window coordinates. The notification gives the frame in screen
  /// coordinates; on an iPad window that is not full screen the two differ.
  static func keyboardTopInWindow(_ notification: Notification, window: UIWindow?) -> CGFloat? {
    guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return nil }
    guard let window else { return frame.minY }
    return window.convert(frame, from: window.screen.coordinateSpace).minY
  }

  /// How far up this view (moved with a transform) must go so `field` ends `margin` above
  /// `keyboardTop` (window coordinates). Zero when the field is already clear.
  ///
  /// It is measured, not computed. Moving a form up takes it out of the bottom safe area (the
  /// home-indicator strip). A form whose bottom padding follows the safe area then gets that much
  /// shorter, so the field rises 34 pt less than the form and stays under the keyboard. Trying the
  /// move, laying out and measuring again catches that and any other layout change the move causes.
  func keyboardLift(toShow field: UIView, keyboardTop: CGFloat, margin: CGFloat = 16) -> CGFloat {
    let saved = transform
    defer {
      transform = saved
      superview?.layoutIfNeeded()
    }
    var lift: CGFloat = 0
    for _ in 0..<3 {
      transform = CGAffineTransform(translationX: 0, y: -lift)
      superview?.layoutIfNeeded()
      let overlap = field.convert(field.bounds, to: nil).maxY - (keyboardTop - margin)
      guard abs(overlap) > 0.5 else { break }
      lift = max(0, lift + overlap)
      if lift == 0 { break }
    }
    return lift
  }

  /// The text field or text view that has focus inside this view, if any.
  var focusedInput: UIView? {
    if isFirstResponder { return self }
    for sub in subviews {
      if let found = sub.focusedInput { return found }
    }
    return nil
  }
}

/// Keeps the focused field of a scrolling screen above the keyboard.
///
/// A screen made of one scroll view (a form, a settings list) does not need to move: it needs room
/// under its content and the focused field scrolled into view. The keyboard covers the bottom of the
/// scroll view, so this adds that much bottom inset while the keyboard shows and scrolls the field
/// 16 pt clear. It finds the scroll view from the focused field (the nearest scroll view around it),
/// so a screen only creates one and keeps it. At rest it changes nothing.
final class KeyboardScrollAvoider {
  private weak var root: UIView?
  private weak var adjustedScrollView: UIScrollView?
  private var originalBottomInset: CGFloat = 0
  private var keyboardTop: CGFloat?
  private var observers: [NSObjectProtocol] = []

  init(root: UIView) {
    self.root = root
    let center = NotificationCenter.default
    observers.append(center.addObserver(
      forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
    ) { [weak self] in self?.keyboardWillChange($0) })
    for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        // Moving between fields with the keyboard already up sends no keyboard notification.
        DispatchQueue.main.async { self?.revealFocusedField(animated: true) }
      })
    }
  }

  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  private func keyboardWillChange(_ notification: Notification) {
    guard let root, let window = root.window,
          let top = UIView.keyboardTopInWindow(notification, window: window)
    else { return }
    keyboardTop = top < window.bounds.maxY ? top : nil
    guard keyboardTop != nil, let scroll = root.focusedInput?.enclosingScrollView else {
      restore()
      return
    }
    if adjustedScrollView !== scroll {
      restore()
      adjustedScrollView = scroll
      originalBottomInset = scroll.contentInset.bottom
    }
    // The part of the scroll view under the keyboard, less what the safe-area inset already leaves.
    let covered = scroll.convert(scroll.bounds, to: nil).maxY - top
    let alreadyInset = scroll.adjustedContentInset.bottom - scroll.contentInset.bottom
    scroll.contentInset.bottom = originalBottomInset + max(0, covered - alreadyInset)
    scroll.verticalScrollIndicatorInsets.bottom = scroll.contentInset.bottom
    revealFocusedField(animated: true)
  }

  private func revealFocusedField(animated: Bool) {
    guard keyboardTop != nil, let field = root?.focusedInput,
          let scroll = field.enclosingScrollView, scroll === adjustedScrollView
    else { return }
    let rect = field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -16)
    scroll.scrollRectToVisible(rect, animated: animated)
  }

  private func restore() {
    guard let scroll = adjustedScrollView else { return }
    scroll.contentInset.bottom = originalBottomInset
    scroll.verticalScrollIndicatorInsets.bottom = originalBottomInset
    adjustedScrollView = nil
  }
}

private extension UIView {
  /// The nearest scroll view around this view that scrolls up and down. A sideways strip (an icon
  /// picker) and a text view are skipped: they are not the screen's scroll area.
  var enclosingScrollView: UIScrollView? {
    var view = superview
    while let current = view {
      if let scroll = current as? UIScrollView, !(scroll is UITextView),
         scroll.contentSize.width <= scroll.bounds.width + 1 {
        return scroll
      }
      view = current.superview
    }
    return nil
  }
}
