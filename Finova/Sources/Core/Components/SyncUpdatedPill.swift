//
//  SyncUpdatedPill.swift
//  Finova
//
//  "Updated" near the bottom of the screen, for a moment, when the sync asked on app open brought
//  new data: what was on screen a second ago was older. Nothing when nothing changed (Arthur
//  2026-12-16).
//

import UIKit

final class SyncUpdatedPill {
  static let shared = SyncUpdatedPill()

  private let hideAfter: TimeInterval
  private weak var window: UIWindow?
  private var view: UIView?
  private var generation = 0
  private var observer: NSObjectProtocol?

  init(hideAfter: TimeInterval = 2.5) { self.hideAfter = hideAfter }

  /// Tests: whether the mark is on screen.
  var isShown: Bool { view != nil }

  func install(in window: UIWindow) {
    self.window = window
    hide()
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .syncDataUpdated, object: nil, queue: .main
    ) { [weak self] _ in self?.show() }
  }

  func show() {
    generation += 1
    let mine = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + hideAfter) { [weak self] in
      guard let self, self.generation == mine else { return }
      self.hide()
    }
    guard view == nil, let window else { return }
    let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    check.tintColor = Colors.gray100
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray100
    label.text = "sync.updated".localized
    let stack = UIStackView(arrangedSubviews: [check, label])
    stack.spacing = Metrics.spacing2
    stack.alignment = .center
    stack.isLayoutMarginsRelativeArrangement = true
    stack.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: Metrics.spacing1, leading: Metrics.spacing3, bottom: Metrics.spacing1, trailing: Metrics.spacing3)
    stack.backgroundColor = Colors.gray700
    stack.layer.cornerRadius = 16
    stack.layer.masksToBounds = true
    stack.isUserInteractionEnabled = false
    stack.isAccessibilityElement = true
    stack.accessibilityLabel = label.text
    stack.translatesAutoresizingMaskIntoConstraints = false
    window.addSubview(stack)
    NSLayoutConstraint.activate([
      // Above the floating tab bar: at the top it covered the greeting.
      stack.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -84),
      stack.centerXAnchor.constraint(equalTo: window.centerXAnchor),
      stack.heightAnchor.constraint(equalToConstant: 32),
    ])
    view = stack
    UIAccessibility.post(notification: .announcement, argument: label.text)
  }

  private func hide() {
    view?.removeFromSuperview()
    view = nil
  }
}
