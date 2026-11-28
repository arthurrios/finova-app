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
  /// a header's colour reaches the top. Even then, on a phone the content stays inside the side safe
  /// area (`respectingSideSafeArea`): the iPhone Duo's outer screen has its status capsule (time,
  /// Wi-Fi) on the right edge, about 70 pt wide, and it covered cards and titles. Every other iPhone
  /// is portrait-only with no side inset, so there the side constraints change nothing. The iPad keeps
  /// full-width content. The dashboard opts out: it handles the capsule itself.
  func setupContentViewToBounds(
    contentView: UIView, respectingSafeArea: Bool = true, respectingSideSafeArea: Bool = true
  ) {
    view.addSubview(contentView)
    contentView.translatesAutoresizingMaskIntoConstraints = false

    let top = respectingSafeArea ? view.safeAreaLayoutGuide.topAnchor : view.topAnchor
    let bottom = view.bottomAnchor
    let lead = respectingSafeArea ? view.safeAreaLayoutGuide.leadingAnchor : view.leadingAnchor
    let trail = respectingSafeArea ? view.safeAreaLayoutGuide.trailingAnchor : view.trailingAnchor

    let leading = contentView.leadingAnchor.constraint(equalTo: lead)
    let trailing = contentView.trailingAnchor.constraint(equalTo: trail)
    var constraints = [
      contentView.topAnchor.constraint(equalTo: top),
      contentView.bottomAnchor.constraint(equalTo: bottom),
      leading,
      trailing,
    ]
    if !respectingSafeArea, respectingSideSafeArea, UIDevice.current.userInterfaceIdiom == .phone {
      // The edge pins give way to the safe area only where they disagree (the Duo's outer screen).
      // What shows in a side inset the content leaves free. Phones only, so the iPad is untouched.
      if view.backgroundColor == nil { view.backgroundColor = contentView.backgroundColor }
      leading.priority = UILayoutPriority(999)
      trailing.priority = UILayoutPriority(999)
      constraints += [
        contentView.leadingAnchor.constraint(
          greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor),
        contentView.trailingAnchor.constraint(
          lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor),
      ]
    }
    NSLayoutConstraint.activate(constraints)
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

  @objc private func keyboardWillShow(notification: Notification) {
    guard
      let keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let shift = keyboardFrame.height / 2
    UIView.animate(withDuration: 1) {
      self.view.frame.origin.y = -shift
    }
  }

  @objc private func keyboardWillHide(notification: Notification) {
    UIView.animate(withDuration: 1) {
      self.view.frame.origin.y = 0
    }
  }
}
