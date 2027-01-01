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

  /// Bottom bar placement (phones, narrow windows).
  private lazy var barConstraints: [NSLayoutConstraint] = [
    tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing4),
    tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing4),
    tabBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
  ]
  /// Side rail placement (P10: iPad, open iPhone Duo): on the RIGHT edge. The dashboard's header and
  /// month row run to the right edge, and only the content below them leaves `railRoom` for the
  /// rail (Arthur); see `movePagesBesideRail` for the other tab pages.
  /// Open Duo: the rail is centred top to bottom, under the status column.
  private lazy var railCentred = tabBar.centerYAnchor.constraint(
    equalTo: view.safeAreaLayoutGuide.centerYAnchor)
  /// iPad: the rail stands at the bottom of the right edge (thumb reach), the same margin up from
  /// the safe area's bottom (home indicator) as in from the right edge (Arthur).
  private lazy var railAtBottom = tabBar.bottomAnchor.constraint(
    equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Metrics.spacing4)
  /// iPad: the rail stands a margin in from the right edge.
  private lazy var railAtEdge = tabBar.trailingAnchor.constraint(
    equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4)
  /// Open Duo: the system keeps a right strip for the status column (clock, Wi-Fi, battery). The
  /// rail stands in that strip, its centre in line with the column's (Arthur).
  private lazy var railInStatusColumn = tabBar.centerXAnchor.constraint(equalTo: view.trailingAnchor)
  /// How far the content of a tab page ends before the right edge so the rail never covers it. 0
  /// with the bottom bar.
  private(set) var railRoom: CGFloat = 0
  /// The Duo draws its status column a little left of the middle of its 84 pt strip: the clock and
  /// Wi-Fi centres sit 48 pt from the right edge (measured on the open Duo).
  private static let statusColumnShift: CGFloat = 6
  /// True while the menu is a side rail. It switches live when the Duo opens or closes, or the iPad
  /// window changes size.
  private(set) var usesRail = false

  override func viewDidLoad() {
    super.viewDidLoad()
    delegate = self
    // The strip behind the side rail shows this view: the pages' own colour.
    view.backgroundColor = Colors.gray200
    tabBar.isHidden = true
    view.addSubview(tabBar)
    NSLayoutConstraint.activate(barConstraints)
    tabBar.onSelect = { [weak self] index in self?.onSelectTab?(index) }
    tabBar.onPlus = { [weak self] in
      // On the dashboard the + follows the account shown (a wallet's + adds to that wallet).
      if let dashboard = self?.topViewController as? DashboardViewController {
        dashboard.didTapAddTransaction()
      } else {
        self?.onPlus?()
      }
    }
  }

  /// Marks a screen as the root of a tab: the menu shows on it, and its content gets bottom space
  /// so nothing hides behind the menu.
  func markTabRoot(_ viewController: UIViewController, index: Int) {
    tabIndexes[ObjectIdentifier(viewController)] = index
    if let screen = viewController as? TabRootScreen {
      viewController.loadViewIfNeeded()
      screen.hideBackButtonForTabRoot()
    }
    viewController.additionalSafeAreaInsets.bottom = usesRail ? 0 : FinovaTabBar.height + Metrics.spacing2
  }

  func navigationController(
    _ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool
  ) {
    updateTabBar(for: viewController)
  }

  func navigationController(
    _ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool
  ) {
    // A pop sets the page frame back to full width at its end, after the last layout pass.
    movePagesBesideRail()
  }

  private func updateTabBar(for viewController: UIViewController) {
    tabIndexes = tabIndexes.filter { key, _ in viewControllers.contains { ObjectIdentifier($0) == key } }
    if usesRail {
      // Same rule as the bottom bar: the rail shows on the dashboard and the tab screens only. A
      // pushed screen (details, settings, history) gets the full width and its own back button.
      let onDashboard = viewController is DashboardViewController
      let tab = tabIndexes[ObjectIdentifier(viewController)]
      let shows = onDashboard || tab != nil
      tabBar.select(tab ?? 0)
      // The coach mark for the dashboard + finds this copy while the dashboard's own bar is hidden.
      tabBar.plusButton.accessibilityIdentifier = onDashboard ? CoachMarkTarget.dashboardAdd.rawValue : nil
      tabBar.button(at: 2)?.accessibilityIdentifier = onDashboard ? CoachMarkTarget.dashboardWallets.rawValue : nil
      if tabBar.isHidden == shows { view.setNeedsLayout() }
      tabBar.isHidden = !shows
      view.bringSubviewToFront(tabBar)
    } else if let index = tabIndexes[ObjectIdentifier(viewController)] {
      tabBar.select(index)
      tabBar.isHidden = false
      view.bringSubviewToFront(tabBar)
    } else {
      tabBar.isHidden = true
    }
    if !usesRail {
      tabBar.plusButton.accessibilityIdentifier = nil
      tabBar.button(at: 2)?.accessibilityIdentifier = nil
    }
  }

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    moveCornerCapsuleToTheSide()
    switchRailIfNeeded()
    placeRail()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    movePagesBesideRail()
  }

  /// The dashboard keeps its full width: its header and month row run to the right edge and only
  /// its cards and lists leave `railRoom` (`DashboardView`). Orçamentos does the same
  /// (`LeavesRoomForRailItself`). The other tab pages (Carteiras, Perfil) lay out from their own
  /// edges, so there the whole page ends `railRoom` before the right edge. The navigation
  /// controller lays its views out first; this runs after.
  private func movePagesBesideRail() {
    let fullWidth = topViewController is DashboardViewController || topViewController is LeavesRoomForRailItself
    let inset = !tabBar.isHidden && !fullWidth ? railRoom : 0
    let wanted = CGRect(x: 0, y: 0, width: view.bounds.width - inset, height: view.bounds.height)
    for sub in view.subviews where sub !== tabBar && !(sub is UINavigationBar) {
      if sub.frame != wanted { sub.frame = wanted }
    }
    // A pop places the page at the width the stack had when it started. Fit the page, and each
    // wrapper above it, to its holder again.
    var page = topViewController?.view
    while let current = page, let holder = current.superview, holder !== view {
      if current.frame != holder.bounds { current.frame = holder.bounds }
      page = holder
    }
  }

  /// Bottom bar or side rail, from the window's width.
  private func switchRailIfNeeded() {
    let width = view.window?.bounds.width ?? view.bounds.width
    let rail = FinovaTabBar.usesRail(windowWidth: width)
    guard rail != usesRail else { return }
    usesRail = rail
    if rail {
      // `placeRail` picks the rail's spot (Duo status column or iPad bottom edge) and its shape.
      NSLayoutConstraint.deactivate(barConstraints)
    } else {
      NSLayoutConstraint.deactivate([railCentred, railAtBottom, railAtEdge, railInStatusColumn])
      tabBar.setRail(false)
      NSLayoutConstraint.activate(barConstraints)
    }
    for viewController in viewControllers where tabIndexes[ObjectIdentifier(viewController)] != nil {
      viewController.additionalSafeAreaInsets.bottom = rail ? 0 : FinovaTabBar.height + Metrics.spacing2
    }
    if let top = topViewController { updateTabBar(for: top) }
    NotificationCenter.default.post(name: .tabRailDidChange, object: nil)
  }

  /// Puts the rail at the edge or in the Duo's status strip, and works out the room the pages
  /// leave for it. Runs on every layout pass: the strip comes and goes as the Duo opens or turns.
  private func placeRail() {
    let side = view.safeAreaInsets.right
    var room: CGFloat = 0
    if usesRail {
      let inColumn = side >= FinovaTabBar.plusSize
      if inColumn {
        NSLayoutConstraint.deactivate([railAtEdge, railAtBottom])
        tabBar.setRail(true, plusLast: false)
        railInStatusColumn.constant = -(side / 2 + Self.statusColumnShift)
        NSLayoutConstraint.activate([railInStatusColumn, railCentred])
        room = side + Metrics.spacing2
      } else {
        NSLayoutConstraint.deactivate([railInStatusColumn, railCentred])
        tabBar.setRail(true, plusLast: true)
        NSLayoutConstraint.activate([railAtEdge, railAtBottom])
        room = FinovaTabBar.railInset + side
      }
    }
    guard room != railRoom else { return }
    railRoom = room
    NotificationCenter.default.post(name: .tabRailDidChange, object: nil)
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

/// A tab page that keeps the full width, like the dashboard: its header background runs to the
/// right edge and the page itself ends its content `railRoom` before it (see `movePagesBesideRail`).
protocol LeavesRoomForRailItself: UIViewController {}

extension UIViewController {
  /// The room the app's side rail takes on the right; 0 with the bottom bar.
  var tabRailRoom: CGFloat { (navigationController as? AppNavigationController)?.railRoom ?? 0 }
}

extension Notification.Name {
  /// The open Duo's portrait status capsule appeared or went away (see `AppNavigationController`).
  static let cornerCapsuleDidChange = Notification.Name("cornerCapsuleDidChange")
  /// The menu switched between the bottom bar and the side rail (see `AppNavigationController`).
  static let tabRailDidChange = Notification.Name("tabRailDidChange")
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
  /// The part of the open Duo's portrait capsule that reaches over this view's trailing edge. A page
  /// that ends left of the side rail is already partly or fully clear of it.
  var cornerCapsuleOverlap: CGFloat {
    guard let window else { return 0 }
    let capsule = window.cornerCapsuleWidth
    guard capsule > 0 else { return 0 }
    let gap = window.bounds.width - convert(bounds, to: window).maxX
    return max(0, capsule - gap)
  }

  /// Moves a header row's trailing margin in by the capsule's width, or back. `base` is the margin
  /// the row uses everywhere else.
  func keepTrailingClearOfCornerCapsule(base: CGFloat) {
    let trailing = base + cornerCapsuleOverlap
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
