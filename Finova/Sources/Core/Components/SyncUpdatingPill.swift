//
//  SyncUpdatingPill.swift
//  Finova
//
//  "Updating…" near the bottom of every screen while the sync asked on app open runs: the data on screen
//  may be older than what another member or device wrote (Arthur 2026-12-16).
//

import UIKit

final class SyncUpdatingPill {
  static let shared = SyncUpdatingPill()

  /// A run that ends sooner shows nothing (no flicker); a run that hangs stops being announced.
  private let showAfter: TimeInterval
  private let hideAfter: TimeInterval

  init(showAfter: TimeInterval = 0.4, hideAfter: TimeInterval = 30) {
    self.showAfter = showAfter
    self.hideAfter = hideAfter
  }

  /// Tests: whether the mark is on screen.
  var isShown: Bool { view != nil }

  private weak var window: UIWindow?
  private var view: UIView?
  private var updating = false
  private var generation = 0
  private var observer: NSObjectProtocol?

  func install(in window: UIWindow) {
    self.window = window
    view?.removeFromSuperview()
    view = nil
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .syncUpdatingChanged, object: nil, queue: .main
    ) { [weak self] note in
      self?.set(note.userInfo?["updating"] as? Bool ?? false)
    }
  }

  func set(_ value: Bool) {
    updating = value
    generation += 1
    let mine = generation
    guard value else { return hide() }
    DispatchQueue.main.asyncAfter(deadline: .now() + showAfter) { [weak self] in
      guard let self, self.generation == mine, self.updating else { return }
      self.show()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + showAfter + hideAfter) { [weak self] in
      guard let self, self.generation == mine else { return }
      self.hide()
    }
  }

  private func show() {
    guard view == nil, let window else { return }
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.color = Colors.gray100
    spinner.startAnimating()
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray100
    label.text = "sync.updating".localized
    let stack = UIStackView(arrangedSubviews: [spinner, label])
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
  }

  private func hide() {
    view?.removeFromSuperview()
    view = nil
  }
}
