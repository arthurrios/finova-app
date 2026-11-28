//
//  ViewController+Ext.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import UIKit

extension UIViewController {
  /// Pins a screen's content view to the screen.
  ///
  /// `respectingSafeArea: false` lets the content run under the status bar and to the side edges, so
  /// a header's and the page's colour reach the screen edge. On a phone the screen's scroll area then
  /// moves inside the side safe area (`respectingSideSafeArea`): the iPhone Duo's outer screen has its
  /// status capsule (time, Wi-Fi) on the right edge, about 70 pt wide, and it covered cards and
  /// titles. Only the scroll area moves, so the header and footer backgrounds still reach the edge
  /// and their buttons already keep clear through their layout margins. Every other iPhone is
  /// portrait-only with no side inset, so nothing moves there. The iPad keeps full-width content. The
  /// dashboard opts out: it handles the capsule itself.
  func setupContentViewToBounds(
    contentView: UIView, respectingSafeArea: Bool = true, respectingSideSafeArea: Bool = true
  ) {
    view.addSubview(contentView)
    contentView.translatesAutoresizingMaskIntoConstraints = false

    let top = respectingSafeArea ? view.safeAreaLayoutGuide.topAnchor : view.topAnchor
    let bottom = view.bottomAnchor
    let lead = respectingSafeArea ? view.safeAreaLayoutGuide.leadingAnchor : view.leadingAnchor
    let trail = respectingSafeArea ? view.safeAreaLayoutGuide.trailingAnchor : view.trailingAnchor

    NSLayoutConstraint.activate([
      contentView.topAnchor.constraint(equalTo: top),
      contentView.bottomAnchor.constraint(equalTo: bottom),
      contentView.leadingAnchor.constraint(equalTo: lead),
      contentView.trailingAnchor.constraint(equalTo: trail),
    ])
    if !respectingSafeArea, respectingSideSafeArea, UIDevice.current.userInterfaceIdiom == .phone,
       !(contentView is KeepsScrollAreaFullWidth) {
      contentView.pinScrollAreasToSideSafeArea()
    }
  }
}

/// A screen whose header scrolls inside its scroll area, so moving the whole scroll area in would cut
/// the header's colour short. It keeps its own content clear of the side safe area instead.
protocol KeepsScrollAreaFullWidth: UIView {}

extension UIView {
  /// Moves each direct scroll view (tables included) from this view's side edges to its side safe
  /// area, keeping each pin's constant. A safe area with no side inset makes this a no-op.
  func pinScrollAreasToSideSafeArea() {
    let guide = safeAreaLayoutGuide
    for constraint in constraints where constraint.isActive && constraint.relation == .equal
      && constraint.multiplier == 1
    {
      let pairs: [(item: AnyObject?, attribute: NSLayoutConstraint.Attribute)] = [
        (constraint.firstItem, constraint.firstAttribute),
        (constraint.secondItem, constraint.secondAttribute),
      ]
      guard pairs[0].attribute == pairs[1].attribute,
            pairs[0].attribute == .leading || pairs[0].attribute == .trailing,
            let scrollIndex = pairs.firstIndex(where: {
              ($0.item as? UIScrollView)?.superview === self
            }),
            pairs[1 - scrollIndex].item === self,
            let scroll = pairs[scrollIndex].item as? UIScrollView
      else { continue }
      // `scroll = self + c` or `self = scroll + c`: the same offset from the safe area.
      let offset = scrollIndex == 0 ? constraint.constant : -constraint.constant
      let replacement = pairs[0].attribute == .leading
        ? scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: offset)
        : scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: offset)
      replacement.priority = constraint.priority
      constraint.isActive = false
      replacement.isActive = true
    }
  }
}

extension UIViewController {
  func showConfirmation(
    title: String,
    message: String,
    okTitle: String = "alert.ok".localized,
    cancelTitle: String = "alert.cancel".localized,
    onOk: @escaping () -> Void = {},
    onCancel: @escaping () -> Void = {}
  ) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(.init(title: okTitle, style: .destructive) { _ in onOk() })
    alert.addAction(.init(title: cancelTitle, style: .cancel) { _ in onCancel() })
    DispatchQueue.main.async { self.present(alert, animated: true) }
  }

  func startKeyboardObservers() {
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(keyboardWillShow(notification:)),
      name: UIResponder.keyboardWillShowNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(keyboardWillHide(notification:)),
      name: UIResponder.keyboardWillHideNotification,
      object: nil
    )
  }

  func hideKeyboardWhenTappedAround() {
    let tap = UITapGestureRecognizer(
      target: self,
      action: #selector(UIViewController.dismissKeyboard)
    )
    tap.cancelsTouchesInView = false
    view.addGestureRecognizer(tap)
  }

  @objc private func dismissKeyboard() {
    view.endEditing(true)
  }

  /// Lifts the whole screen just enough to keep the focused field 16 pt above the keyboard. It
  /// used to lift by half the keyboard height, which on a short screen (the iPhone Duo's outer
  /// screen) left the lower fields under the keyboard and on a tall one lifted the top off screen.
  @objc private func keyboardWillShow(notification: Notification) {
    guard let keyboardTop = UIView.keyboardTopInWindow(notification, window: view.window),
          let field = view.focusedInput
    else { return }
    let lift = view.keyboardLift(toShow: field, keyboardTop: keyboardTop)
    let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
    UIView.animate(withDuration: duration ?? 0.25) {
      self.view.transform = CGAffineTransform(translationX: 0, y: -lift)
    }
  }

  @objc private func keyboardWillHide(notification: Notification) {
    let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
    UIView.animate(withDuration: duration ?? 0.25) {
      self.view.transform = .identity
    }
  }
}

extension NSLayoutConstraint {
  /// The same constraint at `priority`, for use inside `NSLayoutConstraint.activate([...])`.
  func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
    self.priority = priority
    return self
  }
}
