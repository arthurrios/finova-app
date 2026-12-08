//
//  AppNavigationController.swift
//  Finova
//
//  The app's root navigation stack. It only adds one rule for the open iPhone Duo held in portrait.
//
//  The Duo's status capsule (time, Wi-Fi, battery) is a block about 84 pt wide in the top right
//  corner. Closed, and open in landscape, the system reports it as a right-side safe area, so headers
//  stay short and their buttons sit to the left of the capsule. Open in portrait, it reports the same
//  block as an 82 pt top safe area instead (and lays it out wider, about 130 pt), which pushed every header down under a tall empty band.
//  Arthur: headers in that position must be as short as on the closed Duo, with the buttons to the
//  left of the capsule - the same principles. So here that top inset is taken away, and each header
//  moves its trailing buttons left of the capsule (`UIWindow.cornerCapsuleWidth`). The page itself
//  keeps its full width: below the header nothing sits under the capsule.
//
//  No other iPhone has a top safe area this tall (the Dynamic Island's is about 62 pt), so they, and
//  the iPad, are not touched.
//

import UIKit

final class AppNavigationController: UINavigationController, UINavigationControllerDelegate {
  // MARK: Bottom menu on the tab screens (Orçamentos, Carteiras, Perfil)

  /// The dashboard draws its own copy of the menu (it shares the screen with the month carousel);
  /// this one shows on the other three tab screens, at the same place.
  private let tabBar = FinovaTabBar.makeMain()
  private var tabIndexes: [ObjectIdentifier: Int] = [:]
  var onSelectTab: ((Int) -> Void)?
  var onPlus: (() -> Void)?

  override func viewDidLoad() {
    super.viewDidLoad()
    delegate = self
    tabBar.isHidden = true
    view.addSubview(tabBar)
    NSLayoutConstraint.activate([
      tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing4),
      tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing4),
      tabBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    tabBar.onSelect = { [weak self] index in self?.onSelectTab?(index) }
    tabBar.onPlus = { [weak self] in self?.onPlus?() }
  }

  /// Marks a screen as the root of a tab: the menu shows on it, and its content gets bottom space
  /// so nothing hides behind the menu.
  func markTabRoot(_ viewController: UIViewController, index: Int) {
    tabIndexes[ObjectIdentifier(viewController)] = index
    if let screen = viewController as? TabRootScreen {
      viewController.loadViewIfNeeded()
      screen.hideBackButtonForTabRoot()
    }
    viewController.additionalSafeAreaInsets.bottom = FinovaTabBar.height + Metrics.spacing2
  }

  func navigationController(
    _ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool
  ) {
    updateTabBar(for: viewController)
  }

  private func updateTabBar(for viewController: UIViewController) {
    tabIndexes = tabIndexes.filter { key, _ in viewControllers.contains { ObjectIdentifier($0) == key } }
    if let index = tabIndexes[ObjectIdentifier(viewController)] {
      tabBar.select(index)
      tabBar.isHidden = false
      view.bringSubviewToFront(tabBar)
    } else {
      tabBar.isHidden = true
    }
  }

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    moveCornerCapsuleToTheSide()
  }

  private func moveCornerCapsuleToTheSide() {
    guard let window = view.window else { return }
    let wanted = window.cornerCapsuleWidth > 0
      ? UIEdgeInsets(top: -window.safeAreaInsets.top, left: 0, bottom: 0, right: 0)
      : .zero
    if additionalSafeAreaInsets != wanted {
      additionalSafeAreaInsets = wanted
    }
    // A turn from landscape to portrait can reach a header before the window reports the new
    // insets, so headers also listen for this.
    let capsule = window.cornerCapsuleWidth
    if capsule != lastCapsuleWidth {
      lastCapsuleWidth = capsule
      NotificationCenter.default.post(name: .cornerCapsuleDidChange, object: nil)
    }
  }

  private var lastCapsuleWidth: CGFloat = 0
}

extension Notification.Name {
  /// The open Duo's portrait status capsule appeared or went away (see `AppNavigationController`).
  static let cornerCapsuleDidChange = Notification.Name("cornerCapsuleDidChange")
}

extension UIWindow {
  /// A top safe area at least this tall can only be the Duo's corner capsule.
  private static let capsuleTopInset: CGFloat = 75
  /// In portrait the capsule lays the time and Wi-Fi side by side, about 130 pt wide; this keeps a
  /// small gap to its left.
  private static let portraitCapsuleWidth: CGFloat = 136

  /// How far a header's trailing buttons move in to clear the open Duo's portrait capsule; 0 on every
  /// other device and position (there the system's own side safe area already does it).
  var cornerCapsuleWidth: CGFloat {
    let system = safeAreaInsets
    guard traitCollection.userInterfaceIdiom == .phone, system.top >= Self.capsuleTopInset,
          system.left == 0, system.right == 0
    else { return 0 }
    return Self.portraitCapsuleWidth
  }
}

extension UIView {
  /// Moves a header row's trailing margin in by the capsule's width, or back. `base` is the margin
  /// the row uses everywhere else.
  func keepTrailingClearOfCornerCapsule(base: CGFloat) {
    let trailing = base + (window?.cornerCapsuleWidth ?? 0)
    if directionalLayoutMargins.trailing != trailing {
      directionalLayoutMargins.trailing = trailing
    }
  }
}

/// A screen that can be the root of a bottom-menu tab. As a tab root it has no back button: the menu
/// is the navigation.
protocol TabRootScreen: AnyObject {
  func hideBackButtonForTabRoot()
}

extension UIView {
  /// Hides this header button and closes its gap, so `next` (the title) moves to where it was.
  func collapseHeaderButton(followedBy next: UIView) {
    isHidden = true
    constraints.filter { $0.firstAttribute == .width && $0.secondItem == nil }.forEach { $0.constant = 0 }
    superview?.constraints
      .filter { ($0.firstItem as? UIView) === next && $0.firstAttribute == .leading && ($0.secondItem as? UIView) === self }
      .forEach { $0.constant = 0 }
  }
}
