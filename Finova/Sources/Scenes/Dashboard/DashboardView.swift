//
//  DashboardView.swift
//  FinanceApp
//
//  Created by Arthur Rios on 09/05/25.
//

import Foundation
import ShimmerView
import UIKit

final class DashboardView: UIView {
  public weak var delegate: DashboardViewDelegate?
  public var monthCarouselHeightConstraint: NSLayoutConstraint?

  let headerContainerView: UIView = {
    let view = UIView()
    view.backgroundColor = Colors.gray100
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  /// Follows the top safe area (see `Metrics.headerHeight(forTopInset:)`), which changes when an
  /// iPhone Duo opens or closes.
  private lazy var headerHeightConstraint = headerContainerView.heightAnchor.constraint(
    equalToConstant: Metrics.headerHeight)

  let headerItemsView: UIView = {
    let view = UIView()
    view.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: Metrics.spacing3, leading: Metrics.spacing5, bottom: Metrics.spacing6,
      trailing: Metrics.spacing5)
    // The dashboard sets the side margins itself from its own safe area (`applyHeaderMargins`).
    // Left to UIKit, a fold of the iPhone Duo left a stale camera inset in the leading margin and
    // pushed the avatar to the middle of the closed screen.
    view.insetsLayoutMarginsFromSafeArea = false
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  let avatar = Avatar()

  let welcomeTitleLabel: UILabel = {
    let label = UILabel()
    label.fontStyle = Fonts.titleSM
    label.textColor = Colors.gray700
    label.textAlignment = .left
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  let accountContextLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSM.font
    label.textColor = Colors.accentText
    // The active space (family groups step 6a): "Personal" or the group's name.
    label.text = "dashboard.context.personal".localized
    label.textAlignment = .left
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let accountContextChevron: UIImageView = {
    let imageView = UIImageView()
    let config = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    imageView.image = UIImage(systemName: "chevron.down", withConfiguration: config)
    imageView.tintColor = Colors.mainMagenta
    imageView.contentMode = .scaleAspectFit
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let profileTapArea: UIView = {
    let view = UIView()
    view.backgroundColor = .clear
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private let profileTapButton: UIButton = {
    let btn = UIButton(type: .custom)
    btn.backgroundColor = .clear
    btn.translatesAutoresizingMaskIntoConstraints = false
    return btn
  }()

  private let contextTapArea: UIView = {
    let view = UIView()
    view.backgroundColor = .clear
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private let notificationButton: UIButton = {
    let btn = UIButton(type: .system)
    btn.setImage(UIImage(named: "bell"), for: .normal)
    btn.tintColor = Colors.gray500
    btn.translatesAutoresizingMaskIntoConstraints = false
    return btn
  }()

  private let notificationBadge: UIView = {
    let badge = UIView()
    badge.backgroundColor = Colors.accentFill
    badge.dynamicBorderColor = Colors.gray100
    badge.layer.borderWidth = 2
    badge.translatesAutoresizingMaskIntoConstraints = false
    badge.isHidden = true
    return badge
  }()

  private let notificationBadgeLabel: UILabel = {
    let label = UILabel()
    label.font = UIFont.systemFont(ofSize: 10, weight: .bold)
    label.textColor = .white
    label.textAlignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  lazy var monthSelectorView: MonthSelectorView = {
    let sel = MonthSelectorView()
    sel.alpha = 0
    sel.heightAnchor.constraint(equalToConstant: Metrics.spacing8).isActive = true
    sel.translatesAutoresizingMaskIntoConstraints = false
    return sel
  }()

  lazy var monthCarousel: UICollectionView = {
    let layout = UICollectionViewFlowLayout()
    layout.scrollDirection = .horizontal
    layout.minimumLineSpacing = 0

    let collectionView = MonthCarouselView(frame: .zero, collectionViewLayout: layout)
    collectionView.alpha = 0
    collectionView.isPagingEnabled = true
    collectionView.backgroundColor = .clear
    collectionView.showsHorizontalScrollIndicator = false
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.isDirectionalLockEnabled = true
    return collectionView
  }()

  private let addTransactionButton: UIButton = {
    let btn = UIButton(type: .system)

    if let originalImage = UIImage(named: "plus") {
      let newSize = CGSize(width: 24, height: 24)
      UIGraphicsBeginImageContextWithOptions(newSize, false, 0.0)
      originalImage.draw(in: CGRect(origin: .zero, size: newSize))
      let resizedImage = UIGraphicsGetImageFromCurrentImageContext()
      UIGraphicsEndImageContext()

      btn.setImage(resizedImage, for: .normal)
    }

    btn.imageView?.contentMode = .center
    btn.translatesAutoresizingMaskIntoConstraints = false

    // Apply Liquid Glass style for iOS 26+, fallback for older versions
    if #available(iOS 26.0, *) {
      btn.tintColor = Colors.mainMagenta
      btn.backgroundColor = .clear
    } else {
      btn.tintColor = Colors.textOnColor
      btn.backgroundColor = Colors.inverseSurface
      btn.layer.shadowColor = UIColor.black.cgColor
      btn.layer.shadowOffset = CGSize(width: 0, height: 4)
      btn.layer.shadowOpacity = 0.25
      btn.layer.shadowRadius = 4
      btn.layer.shouldRasterize = true
      btn.layer.rasterizationScale = UIScreen.main.scale
    }

    return btn
  }()

  /// Main balance ↔ wallet currencies ("R$ | US$"), left of the bell. Hidden with no wallet.
  let accountSwitcher = AccountSwitcher(compact: true)
  private var walletObserver: NSObjectProtocol?

  /// The bottom menu. Same place and look as the one `AppNavigationController` shows on the other
  /// tab screens, so switching tabs does not move it.
  private let tabBar = FinovaTabBar.makeMain()

  private lazy var addButtonGlassContainer: UIView = {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    return container
  }()

  let monthSelectorShimmerView: ShimmerView = {
    let style = ShimmerViewStyle(
      baseColor: Colors.gray100, highlightColor: .white, duration: 1.2, interval: 0.4,
      effectSpan: .points(120), effectAngle: 0 * CGFloat.pi)

    let view = ShimmerView()
    view.style = style
    view.layer.cornerRadius = CornerRadius.extraLarge
    view.clipsToBounds = true
    view.startAnimating()
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  let monthCardShimmerView: ShimmerView = {
    let style = ShimmerViewStyle(
      baseColor: Colors.gray700, highlightColor: Colors.gray400, duration: 1.2, interval: 0.4,
      effectSpan: .points(120), effectAngle: 0 * CGFloat.pi)

    let view = ShimmerView()
    view.style = style
    view.layer.cornerRadius = CornerRadius.extraLarge
    view.clipsToBounds = true
    view.startAnimating()
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  let transactionsTableShimmerView: ShimmerView = {
    let style = ShimmerViewStyle(
      baseColor: Colors.gray100, highlightColor: .white, duration: 1.2, interval: 0.4,
      effectSpan: .points(120), effectAngle: 0 * CGFloat.pi)

    let view = ShimmerView()
    view.style = style
    view.dynamicBorderColor = Colors.gray300
    view.layer.borderWidth = 1
    view.layer.cornerRadius = CornerRadius.extraLarge
    view.clipsToBounds = true
    view.startAnimating()
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupView()
    setupLayout()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func configure(userName: String, profileImage: UIImage?) {
    welcomeTitleLabel.text = "dashboard.welcomeTitle".localized + "\(userName)!"
    welcomeTitleLabel.applyStyle()

    avatar.userImage = profileImage
  }

  private func setupView() {
    backgroundColor = Colors.gray200

    addSubview(headerContainerView)
    headerContainerView.addSubview(headerItemsView)
    headerItemsView.addSubview(profileTapArea)
    profileTapArea.addSubview(avatar)
    profileTapArea.addSubview(welcomeTitleLabel)
    headerItemsView.addSubview(contextTapArea)
    contextTapArea.addSubview(accountContextLabel)
    contextTapArea.addSubview(accountContextChevron)
    headerItemsView.addSubview(notificationButton)
    headerItemsView.addSubview(accountSwitcher)
    accountSwitcher.onSelect = { [weak self] id in self?.delegate?.didSelectAccount(id) }
    accountSwitcher.onManage = { [weak self] in self?.delegate?.didSelectTab(2) }
    walletObserver = NotificationCenter.default.addObserver(
      forName: .walletDataChanged, object: nil, queue: .main) { [weak self] _ in
      self?.refreshAccountSwitcher(selected: self?.selectedAccount)
    }
    headerItemsView.addSubview(notificationBadge)
    notificationBadge.addSubview(notificationBadgeLabel)
    headerItemsView.addSubview(profileTapButton)

    addSubview(monthSelectorShimmerView)
    addSubview(monthCardShimmerView)
    addSubview(transactionsTableShimmerView)

    addSubview(monthSelectorView)
    addSubview(monthCarousel)

    addSubview(tabBar)
    addSubview(addButtonGlassContainer)
    addButtonGlassContainer.addSubview(addTransactionButton)
    setupAddButtonGlassEffect()

    bringSubviewToFront(addButtonGlassContainer)

    notificationButton.addTarget(
      self,
      action: #selector(notificationsTapped),
      for: .touchUpInside)

    addTransactionButton.addTarget(
      self,
      action: #selector(handleTapAddButton),
      for: .touchUpInside)

    // PROTOTYPE: the tab bar draws its own + (merged into the menu's glass); the old one hides.
    addButtonGlassContainer.isHidden = true
    tabBar.onPlus = { [weak self] in self?.handleTapAddButton() }
    tabBar.onSelect = { [weak self] index in
      self?.tabBar.select(0)
      if index != 0 { self?.delegate?.didSelectTab(index) }
    }
    tabBar.plusButton.accessibilityIdentifier = CoachMarkTarget.dashboardAdd.rawValue
    // The month card has no history button any more: the history lives in the Budgets tab.
    tabBar.button(at: 1)?.accessibilityIdentifier = CoachMarkTarget.dashboardHistory.rawValue
    tabBar.button(at: 2)?.accessibilityIdentifier = CoachMarkTarget.dashboardWallets.rawValue
    contextTapArea.accessibilityIdentifier = CoachMarkTarget.dashboardSpace.rawValue
    accountSwitcher.accessibilityIdentifier = CoachMarkTarget.dashboardAccounts.rawValue
    avatar.accessibilityIdentifier = CoachMarkTarget.dashboardAvatar.rawValue
    notificationButton.accessibilityIdentifier = CoachMarkTarget.dashboardNotifications.rawValue
    monthSelectorView.accessibilityIdentifier = CoachMarkTarget.dashboardMonthSelector.rawValue

    setupProfileTapGesture()
    setupContextTapGesture()
    setupRefreshControl()
  }

  private func setupAddButtonGlassEffect() {
    if #available(iOS 26.0, *) {
      let glassEffect = UIGlassEffect(style: .clear)
      glassEffect.isInteractive = true
      let glassView = UIVisualEffectView(effect: glassEffect)
      glassView.translatesAutoresizingMaskIntoConstraints = false

      addButtonGlassContainer.insertSubview(glassView, at: 0)

      NSLayoutConstraint.activate([
        glassView.topAnchor.constraint(equalTo: addButtonGlassContainer.topAnchor),
        glassView.leadingAnchor.constraint(equalTo: addButtonGlassContainer.leadingAnchor),
        glassView.trailingAnchor.constraint(equalTo: addButtonGlassContainer.trailingAnchor),
        glassView.bottomAnchor.constraint(equalTo: addButtonGlassContainer.bottomAnchor),
      ])
    }
  }

  private lazy var pullToRefreshControl: UIRefreshControl = {
    let refreshControl = UIRefreshControl()
    refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    // Its own spinner would show under the month bar, over the card: it is hidden, and
    // `refreshSpinner` shows above the month bar instead (Arthur, P4b).
    refreshControl.tintColor = .clear
    return refreshControl
  }()

  /// The pull-to-refresh spinner, above the month bar. The month bar moves down with the pull, so
  /// the spinner shows in the gap it opens under the header.
  private lazy var refreshSpinner: UIActivityIndicatorView = {
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.color = Colors.mainMagenta
    spinner.hidesWhenStopped = false
    spinner.alpha = 0
    spinner.translatesAutoresizingMaskIntoConstraints = false
    return spinner
  }()

  /// How far the month pages are pulled down past their top (0 when not pulled).
  private var monthPull: CGFloat {
    max(0, -(monthCarousel.contentOffset.y + monthCarousel.adjustedContentInset.top))
  }

  private func followPullToRefresh() {
    let pull = monthPull
    monthSelectorView.transform = pull > 0 ? CGAffineTransform(translationX: 0, y: pull) : .identity
    let shown = pullToRefreshControl.isRefreshing || pull > 4
    refreshSpinner.alpha = pullToRefreshControl.isRefreshing ? 1 : min(1, pull / 60)
    if shown, !refreshSpinner.isAnimating { refreshSpinner.startAnimating() }
    if !shown, refreshSpinner.isAnimating { refreshSpinner.stopAnimating() }
  }
  private var monthPageObservation: NSKeyValueObservation?

  private let pageFoldGestureDelegate = SimultaneousGestureDelegate()

  /// Arthur: on the closed Duo, a drag up anywhere on the dashboard folds the card, also on the
  /// header and the month bar, which sit outside the month page and its own fold drag.
  private func setupPageFoldDrag() {
    // The bell and the header height follow the open Duo's portrait capsule.
    NotificationCenter.default.addObserver(
      self, selector: #selector(cornerCapsuleChanged), name: .cornerCapsuleDidChange, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(railChanged), name: .tabRailDidChange, object: nil)
    let pan = UIPanGestureRecognizer(target: self, action: #selector(dashboardDragged(_:)))
    pan.delegate = pageFoldGestureDelegate
    pan.cancelsTouchesInView = false
    addGestureRecognizer(pan)
  }

  @objc private func dashboardDragged(_ pan: UIPanGestureRecognizer) {
    guard pan.state == .changed || pan.state == .ended else { return }
    let move = pan.translation(in: self)
    // The header is short: a finger that starts on it can travel only about 40 pt, so a smaller
    // move, or a quick flick up, is enough here.
    let flick = pan.state == .ended && pan.velocity(in: self).y < -300
    guard move.y < -24 || flick, abs(move.y) > abs(move.x) * 1.5 else { return }
    // The page in the middle of the carousel (its bounds are in content space).
    let middleX = monthCarousel.bounds.midX
    guard let cell = monthCarousel.visibleCells
      .compactMap({ $0 as? MonthCarouselCell })
      .first(where: { $0.frame.minX <= middleX && middleX < $0.frame.maxX }),
      cell.canFoldCard, !cell.isCardCollapsed
    else { return }
    cell.setCardCollapsed(true, animated: true)
  }

  private func setupRefreshControl() {
    setupPageFoldDrag()
    monthCarousel.refreshControl = pullToRefreshControl
    insertSubview(refreshSpinner, belowSubview: monthSelectorView)
    NSLayoutConstraint.activate([
      refreshSpinner.centerXAnchor.constraint(equalTo: monthSelectorView.centerXAnchor),
      refreshSpinner.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor, constant: Metrics.spacing3),
    ])
    // A new month page can show a folded or an open card, so look again when the page moves.
    monthPageObservation = monthCarousel.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
      self?.followPullToRefresh()
      DispatchQueue.main.async { self?.updatePullToRefreshAvailability() }
    }
  }

  /// The closed iPhone Duo folds the card on a drag. While the card is folded, or a drag is opening
  /// it, the pull-to-refresh is taken off, so that drag does not refresh too. Other screens never
  /// fold, so they always keep it.
  func updatePullToRefreshAvailability() {
    let blocked = monthCarousel.visibleCells.contains { ($0 as? MonthCarouselCell)?.blocksPullToRefresh == true }
    if blocked {
      guard monthCarousel.refreshControl != nil, !pullToRefreshControl.isRefreshing else { return }
      monthCarousel.refreshControl = nil
    } else if monthCarousel.refreshControl == nil {
      // Never mid-drag: a drag that opened the card, through the list or the bar, must not go on
      // to pull the refresh it just got back. Look again once the finger is up.
      guard !monthCarousel.isTracking, !monthCarousel.isDragging else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
          self?.updatePullToRefreshAvailability()
        }
        return
      }
      monthCarousel.refreshControl = pullToRefreshControl
    }
  }

  @objc private func handleRefresh() {
    delegate?.dashboardViewDidRequestRefresh(self)
  }

  func endRefreshing() {
    pullToRefreshControl.endRefreshing()
    followPullToRefresh()
  }

  private func setupLayout() {
    NSLayoutConstraint.activate([
      headerHeightConstraint,
      headerContainerView.topAnchor.constraint(equalTo: topAnchor),
      headerContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
      headerContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),

      headerItemsView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      headerItemsView.leadingAnchor.constraint(equalTo: headerContainerView.leadingAnchor),
      headerItemsView.trailingAnchor.constraint(equalTo: headerContainerView.trailingAnchor),
      headerItemsView.bottomAnchor.constraint(equalTo: headerContainerView.bottomAnchor),

      profileTapArea.leadingAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.leadingAnchor),
      profileTapArea.topAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.topAnchor),
      profileTapArea.trailingAnchor.constraint(lessThanOrEqualTo: notificationButton.leadingAnchor, constant: -Metrics.spacing3),
      profileTapArea.trailingAnchor.constraint(lessThanOrEqualTo: accountSwitcher.leadingAnchor, constant: -Metrics.spacing3),
      accountSwitcher.centerYAnchor.constraint(equalTo: notificationButton.centerYAnchor),
      accountSwitcher.trailingAnchor.constraint(equalTo: notificationButton.leadingAnchor, constant: -Metrics.spacing3),

      avatar.leadingAnchor.constraint(equalTo: profileTapArea.leadingAnchor),
      avatar.topAnchor.constraint(equalTo: profileTapArea.topAnchor),
      avatar.bottomAnchor.constraint(equalTo: profileTapArea.bottomAnchor),

      // Clear button overlay on welcome area — topmost in z-order, guaranteed to receive taps
      profileTapButton.topAnchor.constraint(equalTo: profileTapArea.topAnchor),
      profileTapButton.leadingAnchor.constraint(equalTo: profileTapArea.leadingAnchor),
      profileTapButton.trailingAnchor.constraint(equalTo: profileTapArea.trailingAnchor),
      profileTapButton.bottomAnchor.constraint(equalTo: profileTapArea.bottomAnchor),

      welcomeTitleLabel.topAnchor.constraint(equalTo: avatar.topAnchor),
      welcomeTitleLabel.leadingAnchor.constraint(
        equalTo: avatar.trailingAnchor, constant: Metrics.spacing3),

      contextTapArea.topAnchor.constraint(
        equalTo: welcomeTitleLabel.bottomAnchor, constant: Metrics.spacing1),
      contextTapArea.leadingAnchor.constraint(equalTo: welcomeTitleLabel.leadingAnchor),

      accountContextLabel.topAnchor.constraint(equalTo: contextTapArea.topAnchor),
      accountContextLabel.leadingAnchor.constraint(equalTo: contextTapArea.leadingAnchor),
      accountContextLabel.bottomAnchor.constraint(equalTo: contextTapArea.bottomAnchor),

      accountContextChevron.centerYAnchor.constraint(equalTo: accountContextLabel.centerYAnchor),
      accountContextChevron.leadingAnchor.constraint(equalTo: accountContextLabel.trailingAnchor, constant: Metrics.spacing1),
      accountContextChevron.widthAnchor.constraint(equalToConstant: 10),
      accountContextChevron.heightAnchor.constraint(equalToConstant: 10),
      accountContextChevron.trailingAnchor.constraint(equalTo: contextTapArea.trailingAnchor),

      notificationButton.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
      notificationButton.trailingAnchor.constraint(
        equalTo: headerItemsView.layoutMarginsGuide.trailingAnchor),
      notificationButton.heightAnchor.constraint(equalToConstant: Metrics.logoutButtonSize),
      notificationButton.widthAnchor.constraint(equalToConstant: Metrics.logoutButtonSize),

      notificationBadge.topAnchor.constraint(equalTo: notificationButton.topAnchor, constant: -2),
      notificationBadge.trailingAnchor.constraint(equalTo: notificationButton.trailingAnchor, constant: 4),
      notificationBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
      notificationBadge.heightAnchor.constraint(equalToConstant: 18),

      notificationBadgeLabel.centerXAnchor.constraint(equalTo: notificationBadge.centerXAnchor),
      notificationBadgeLabel.centerYAnchor.constraint(equalTo: notificationBadge.centerYAnchor),
      notificationBadgeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: notificationBadge.leadingAnchor, constant: 4),
      notificationBadgeLabel.trailingAnchor.constraint(lessThanOrEqualTo: notificationBadge.trailingAnchor, constant: -4),

      monthSelectorView.topAnchor.constraint(
        equalTo: headerContainerView.bottomAnchor, constant: Metrics.spacing5),
      monthSelectorView.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: Metrics.spacing4),
      // The safe area, not the edge: an iPhone Duo's outer screen reports its top-right camera as
      // a right safe-area inset. Everywhere else the side insets are zero in portrait.
      monthSelectorView.trailingAnchor.constraint(
        equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),

      monthCarouselTopConstraint,
      monthCarousel.leadingAnchor.constraint(equalTo: leadingAnchor),
      monthCarouselTrailingConstraint,
      monthCarousel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.spacing4),

      monthSelectorShimmerView.topAnchor.constraint(
        equalTo: headerContainerView.bottomAnchor, constant: Metrics.spacing5),
      monthSelectorShimmerView.leadingAnchor.constraint(
        equalTo: monthSelectorView.leadingAnchor),
      monthSelectorShimmerView.trailingAnchor.constraint(
        equalTo: monthSelectorView.trailingAnchor),
      monthSelectorShimmerView.heightAnchor.constraint(equalToConstant: Metrics.spacing8),

      monthCardShimmerView.topAnchor.constraint(
        equalTo: monthSelectorView.bottomAnchor, constant: Metrics.spacing5),
      monthCardShimmerView.leadingAnchor.constraint(
        equalTo: monthSelectorView.leadingAnchor),
      monthCardShimmerView.trailingAnchor.constraint(
        equalTo: monthSelectorView.trailingAnchor),
      monthCardShimmerView.heightAnchor.constraint(equalToConstant: Metrics.monthCardShimmerHeight),

      transactionsTableShimmerView.topAnchor.constraint(
        equalTo: monthCardShimmerView.bottomAnchor, constant: Metrics.spacing4),
      transactionsTableShimmerView.leadingAnchor.constraint(
        equalTo: monthSelectorView.leadingAnchor),
      transactionsTableShimmerView.trailingAnchor.constraint(
        equalTo: monthSelectorView.trailingAnchor),
      transactionsTableShimmerView.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -Metrics.spacing4),

      addButtonCentered,
      // PROTOTYPE: the + sits in the tab bar's middle slot, bigger, same look.
      tabBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
      tabBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      tabBar.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
      addButtonGlassContainer.centerYAnchor.constraint(equalTo: tabBar.plusButton.centerYAnchor),
      addButtonGlassContainer.heightAnchor.constraint(equalToConstant: FinovaTabBar.plusSize),
      addButtonGlassContainer.widthAnchor.constraint(equalToConstant: FinovaTabBar.plusSize),

      addTransactionButton.topAnchor.constraint(equalTo: addButtonGlassContainer.topAnchor),
      addTransactionButton.leadingAnchor.constraint(equalTo: addButtonGlassContainer.leadingAnchor),
      addTransactionButton.trailingAnchor.constraint(equalTo: addButtonGlassContainer.trailingAnchor),
      addTransactionButton.bottomAnchor.constraint(equalTo: addButtonGlassContainer.bottomAnchor),
    ])
    // An iPad window's corner buttons sit where the avatar starts.
    profileTapArea.keepClearOfWindowControls()

    // Set up the month carousel height constraint with lower priority
    // since we also have top and bottom constraints
    monthCarouselHeightConstraint = monthCarousel.heightAnchor.constraint(equalToConstant: 500)
    monthCarouselHeightConstraint?.priority = .defaultHigh
    monthCarouselHeightConstraint?.isActive = true
  }

  func hideShimmerViewsAndShowOriginals() {
    UIView.animate(
      withDuration: 0.3,
      animations: {
        self.monthSelectorShimmerView.alpha = 0
        self.monthCardShimmerView.alpha = 0
        self.transactionsTableShimmerView.alpha = 0

        self.monthSelectorView.alpha = 1
        self.monthCarousel.alpha = 1
      },
      completion: { _ in
        self.monthSelectorShimmerView.removeFromSuperview()
        self.monthCardShimmerView.removeFromSuperview()
        self.transactionsTableShimmerView.removeFromSuperview()

        self.bringSubviewToFront(self.addButtonGlassContainer)

        self.setNeedsLayout()
        self.layoutIfNeeded()
      })
  }

  @objc private func notificationsTapped() {
    delegate?.didTapNotifications()
  }

  /// Updates the notification badge visibility and count
  func updateNotificationBadge(count: Int) {
    notificationBadge.isHidden = count == 0
    notificationBadgeLabel.text = count > 99 ? "99+" : "\(count)"
  }

  private func setupProfileTapGesture() {
    profileTapButton.addTarget(self, action: #selector(handleProfileTap), for: .touchUpInside)
  }

  private func setupContextTapGesture() {
    let tapGesture = UITapGestureRecognizer(
      target: self, action: #selector(handleSpaceTap))
    contextTapArea.addGestureRecognizer(tapGesture)
    contextTapArea.isAccessibilityElement = true
    contextTapArea.accessibilityTraits = .button
  }

  @objc
  private func handleSpaceTap() {
    delegate?.didTapSpaceSwitcher()
  }

  /// Family groups: a lock on the + when this member may not add transactions in the group.
  func setAddLocked(_ locked: Bool) {
    // The tab bar's + is the one on screen. It is round, so the lock stands further in.
    GroupLockedAction.setLockBadge(on: tabBar.plusButton, locked: locked, inset: Metrics.spacing3)
  }

  /// The active space's name under the greeting, with the switcher's chevron.
  func setSpaceTitle(_ title: String) {
    accountContextLabel.text = title
    contextTapArea.accessibilityLabel = title
    contextTapArea.accessibilityHint = "groups.switcher.title".localized
  }

  @objc
  private func handleProfileTap() {
    delegate?.didTapProfile()
  }

  /// P10: the cards and lists end before the side rail; the header and the month row above them
  /// run to the right edge (Arthur).
  private lazy var monthCarouselTrailingConstraint = monthCarousel.trailingAnchor.constraint(
    equalTo: trailingAnchor)

  /// The room the app's side rail takes on the right, from the navigation stack; 0 with the
  /// bottom bar.
  private var railRoom: CGFloat {
    var responder: UIResponder? = self
    while let current = responder {
      if let navigation = current as? AppNavigationController { return navigation.railRoom }
      responder = current.next
    }
    return 0
  }

  private lazy var monthCarouselTopConstraint = monthCarousel.topAnchor.constraint(
    equalTo: monthSelectorView.bottomAnchor)

  /// While a search is open on the closed Duo the greeting and the month row step aside and the
  /// pages start at the top of the screen (guide section 6: "the header folds up"). With them on
  /// screen only about one result row fitted above the keyboard.
  private lazy var monthCarouselTopToSafeArea = monthCarousel.topAnchor.constraint(
    equalTo: safeAreaLayoutGuide.topAnchor)
  private(set) var isPageHeaderHiddenForSearch = false

  func setPageHeaderHiddenForSearch(_ hidden: Bool, animated: Bool) {
    guard hidden != isPageHeaderHiddenForSearch else { return }
    isPageHeaderHiddenForSearch = hidden
    if hidden {
      monthCarouselTopConstraint.isActive = false
      monthCarouselTopToSafeArea.isActive = true
    } else {
      monthCarouselTopToSafeArea.isActive = false
      monthCarouselTopConstraint.isActive = true
    }
    // No paging to another month while its header is away: the month row is what says which
    // month is on screen.
    monthCarousel.isScrollEnabled = !hidden
    for view in [headerContainerView, monthSelectorView] as [UIView] {
      view.isUserInteractionEnabled = !hidden
      view.accessibilityElementsHidden = hidden
    }
    let changes = {
      self.headerContainerView.alpha = hidden ? 0 : 1
      self.monthSelectorView.alpha = hidden ? 0 : 1
      self.layoutIfNeeded()
    }
    guard animated, window != nil else { return UIView.performWithoutAnimation(changes) }
    UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                   animations: changes)
  }

  /// The month carousel's size at the last layout. Zero until the first one.
  private var lastCarouselSize: CGSize = .zero

  /// Each month page is as large as the carousel. When that size changes after the first layout (an
  /// iPhone Duo opening or closing, an iPad turning or its window being resized), the pages keep
  /// their old size until the layout is redone, so the page would sit off-centre with the next one
  /// peeking in. Redo the layout and snap back to the same month at the new size. The month comes
  /// from the page on screen, not from the scroll offset: on a turn iOS has already rescaled the
  /// offset, and dividing it by the old width again landed on the wrong month. A phone's carousel
  /// never changes size, so this never acts there.
  private func keepCarouselOnPage() {
    let size = monthCarousel.bounds.size
    guard size.width > 0, size != lastCarouselSize else { return }
    let oldSize = lastCarouselSize
    lastCarouselSize = size
    guard oldSize.width > 0 else { return }
    let visible = monthCarousel.indexPathsForVisibleItems.map(\.item).sorted()
    let page: CGFloat
    if visible.count == 1, let only = visible.first {
      page = CGFloat(only)
    } else {
      page = (monthCarousel.contentOffset.x / oldSize.width).rounded()
    }
    snapCarousel(toPage: page)
    // During an iPad turn the pages keep their old frames through the rotation animation, even
    // after the layout above. Do it once more when the turn has been applied.
    DispatchQueue.main.async { [weak self] in self?.snapCarousel(toPage: page) }
  }

  private func snapCarousel(toPage page: CGFloat) {
    monthCarousel.collectionViewLayout.invalidateLayout()
    monthCarousel.layoutIfNeeded()
    monthCarousel.contentOffset.x = page * monthCarousel.bounds.width
    // A page decides phone or wide layout in its own layout pass. After the Duo opens on a page
    // that was flipped to its budget card, that pass did not come, and the phone layout was left
    // stretched across the wide screen. Ask each page on screen for it. Phones only (the Duo): an
    // iPad never shows the one-card flip, and its turns and resizes already lay out correctly.
    guard traitCollection.userInterfaceIdiom == .phone else { return }
    for cell in monthCarousel.visibleCells {
      cell.setNeedsLayout()
      cell.layoutIfNeeded()
    }
  }

  @objc private func cornerCapsuleChanged() { safeAreaInsetsDidChange() }
  @objc private func railChanged() { setNeedsLayout() }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    guard window != nil else { return }
    // The month cards move their buttons clear of a side inset (the Duo's corner camera).
    for case let cell as MonthCarouselCell in monthCarousel.visibleCells {
      cell.keepCardButtonsInSafeArea()
    }
    applyHeaderMargins()
    var height = Metrics.headerHeight(forTopInset: safeAreaInsets.top)
    if let window, window.cornerCapsuleWidth > 0 {
      // Never shorter than the open Duo's portrait capsule, the same rule as every other header.
      height = max(height, window.safeAreaInsets.top)
    }
    if headerHeightConstraint.constant != height {
      headerHeightConstraint.constant = height
    }
  }

  /// The header's side margins: the page margin plus this view's side insets (the Duo's corner
  /// camera), and on the trailing side the open Duo's portrait status capsule too, so the bell moves
  /// left of it (see `AppNavigationController`). On an iPhone the insets are 0: the margins stay 20.
  private func applyHeaderMargins() {
    let leading = Metrics.spacing5 + safeAreaInsets.left
    let trailing = Metrics.spacing5 + safeAreaInsets.right + cornerCapsuleOverlap
    let margins = headerItemsView.directionalLayoutMargins
    if margins.leading != leading || margins.trailing != trailing {
      headerItemsView.directionalLayoutMargins = NSDirectionalEdgeInsets(
        top: margins.top, leading: leading, bottom: margins.bottom, trailing: trailing)
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // P10: on a wide window the app's side rail is the menu, so this bottom copy hides.
    let onRail = FinovaTabBar.usesRail(windowWidth: window?.bounds.width ?? bounds.width)
    if tabBar.isHidden != onRail { tabBar.isHidden = onRail }
    let room = railRoom
    if monthCarouselTrailingConstraint.constant != -room { monthCarouselTrailingConstraint.constant = -room }
    applyHeaderMargins()
    keepCarouselOnPage()
    placeAddButton()

    // On the iPhone Duo the + floats over a list (closed: in the middle of the screen; open: in the
    // middle of the transactions column). Its clear glass let the row text under it show through, so it read as a blurred,
    // half-drawn circle; there it gets a solid page-coloured backing. An iPhone's + sits below its
    // list, so it keeps the clear glass.
    let floatsOverList = traitCollection.userInterfaceIdiom == .phone
      && (LayoutMetrics.isWide(bounds.width) || (bounds.height < 700 && bounds.width >= 420)
          || (window?.cornerCapsuleWidth ?? 0) > 0)
    let backing = floatsOverList ? Colors.gray100 : UIColor.clear
    if addButtonGlassContainer.backgroundColor != backing { addButtonGlassContainer.backgroundColor = backing }

    let cornerRadius = addButtonGlassContainer.bounds.height / 2
    addButtonGlassContainer.layer.cornerRadius = cornerRadius
    addButtonGlassContainer.clipsToBounds = true
    notificationBadge.layer.cornerRadius = notificationBadge.bounds.height / 2

    // Only apply shadow for pre-iOS 26
    if #unavailable(iOS 26.0) {
      addTransactionButton.layer.cornerRadius = cornerRadius
      addTransactionButton.layer.shadowPath =
        UIBezierPath(
          roundedRect: addTransactionButton.bounds,
          cornerRadius: cornerRadius
        ).cgPath
    }
  }

  /// The + button sits in the middle on a phone (and on the closed Duo). On an iPad it moves to the
  /// bottom trailing corner (Arthur: "bottom right instead of the bottom mid"), with the same margin
  /// as the page, so it stays off the left card column. On the open Duo it sits at the bottom,
  /// centred on the transactions column: in the corner it covered the amounts.
  private lazy var addButtonCentered = addButtonGlassContainer.centerXAnchor.constraint(
    equalTo: centerXAnchor)
  private lazy var addButtonTrailing = addButtonGlassContainer.trailingAnchor.constraint(
    equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4)

  private func placeAddButton() {
    var trailing = LayoutMetrics.isWide(bounds.width)
    var centreShift: CGFloat = 0
    if LayoutMetrics.showsOneCard(width: bounds.width, idiom: traitCollection.userInterfaceIdiom) {
      // The cells lay out after this view; make the list column's frame current first.
      monthCarousel.layoutIfNeeded()
      // Every page has the same columns and fills the carousel, which spans this view, so a cell's
      // own x is this view's x.
      if let column = monthCarousel.visibleCells.lazy
        .compactMap({ ($0 as? MonthCarouselCell)?.oneCardListColumnFrame }).first {
        trailing = false
        centreShift = column.midX - bounds.midX
      }
    }
    if addButtonCentered.constant != centreShift { addButtonCentered.constant = centreShift }
    guard addButtonTrailing.isActive != trailing else { return }
    if trailing {
      addButtonCentered.isActive = false
      addButtonTrailing.isActive = true
    } else {
      addButtonTrailing.isActive = false
      addButtonCentered.isActive = true
    }
  }

  /// False for a family member's dashboard, which shows the group only.
  var showsWallets = true {
    didSet { if !showsWallets { accountSwitcher.isHidden = true } }
  }

  /// The account shown: nil = the main balance, or a wallet's uuid.
  private(set) var selectedAccount: String?
  private weak var accountView: UIView?

  /// Shows the switcher only when a wallet exists, with fresh balances.
  func refreshAccountSwitcher(selected: String? = nil) {
    guard showsWallets else { return }
    selectedAccount = selected
    accountSwitcher.refresh(selected: selected)
    // Wallets are personal only: no wallet switcher inside a family group.
    accountSwitcher.isHidden = accountSwitcher.accountCount < 2
  }

  /// A wallet account's card and list, laid exactly over the month carousel (the header, month
  /// selector and tab bar stay). nil removes it.
  func showAccountView(_ view: UIView?, animated: Bool) {
    // The wallet view is see-through (so its card flip turns over the page colour, like the main
    // card's). The main pages under it hide while it shows, and come back before it fades out.
    if view == nil { monthCarousel.isHidden = false }
    if let old = accountView, old !== view {
      if animated {
        UIView.animate(withDuration: 0.2, animations: { old.alpha = 0 }) { _ in old.removeFromSuperview() }
      } else {
        old.removeFromSuperview()
      }
    }
    guard let view, view.superview == nil else { return }
    insertSubview(view, aboveSubview: monthCarousel)
    NSLayoutConstraint.activate([
      view.topAnchor.constraint(equalTo: monthCarousel.topAnchor),
      view.leadingAnchor.constraint(equalTo: monthCarousel.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: monthCarousel.trailingAnchor),
      view.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    accountView = view
    if animated {
      view.alpha = 0
      UIView.animate(withDuration: 0.2, animations: { view.alpha = 1 }) { [weak self, weak view] _ in
        guard let self, let view, self.accountView === view else { return }
        self.monthCarousel.isHidden = true
      }
    } else {
      monthCarousel.isHidden = true
    }
  }

  @objc
  private func handleTapAddButton() {
    delegate?.didTapAddTransaction()
  }
}

// MARK: - Setup reminder

extension DashboardView {
  func showSetupReminder(title: String, onOpen: @escaping () -> Void, onDismiss: @escaping () -> Void) {
    hideSetupReminder()
    let banner = CoachMarkReminderBanner(title: title)
    banner.tag = Self.reminderBannerTag
    banner.onOpen = onOpen
    banner.onDismiss = onDismiss
    addSubview(banner)
    NSLayoutConstraint.activate([
      banner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
      banner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
      banner.bottomAnchor.constraint(equalTo: addButtonGlassContainer.topAnchor, constant: -Metrics.spacing3),
    ])
  }

  func hideSetupReminder() {
    viewWithTag(Self.reminderBannerTag)?.removeFromSuperview()
  }

  private static let reminderBannerTag = 7_301
}

/// The month carousel. Arthur (2026-12-12): with the card folded, a sideways swipe on the slim bar
/// pages to the next month too. The bar is a control (a tap opens the card), and a scroll view never
/// takes a touch from a control by default, so the swipe died on it.
final class MonthCarouselView: UICollectionView {
  override func touchesShouldCancel(in view: UIView) -> Bool {
    if view is CollapsedCardBar || view.superview is CollapsedCardBar { return true }
    return super.touchesShouldCancel(in: view)
  }
}
