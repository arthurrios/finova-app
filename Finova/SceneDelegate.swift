//
//  SceneDelegate.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import CloudKit
import GoogleSignIn
import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

  var window: UIWindow?
  private var pastedInviteObserver: NSObjectProtocol?
  var flowController: AppFlowController?
  /// The app's one flow controller, kept across scenes of this process.
  private static var processFlowController: AppFlowController?

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = (scene as? UIWindowScene) else { return }

    let window = UIWindow(windowScene: windowScene)
    // One flow controller per process: iOS may drop the scene of a paused app and connect a new
    // one later, in the same process. A second controller added its observers again.
    let flow = Self.processFlowController ?? AppFlowController()
    Self.processFlowController = flow
    flowController = flow
    let resumesHome = LaunchRoute.resumesHomeOnNewScene(
      homeShownInProcess: AppFlowController.homeShownInProcess,
      firebaseUID: AuthenticationManager.shared.currentUser?.uid,
      savedUID: UIDUserDefaultsManager.shared.currentUserUID,
      biometricEnabled: UserDefaultsManager.getBiometricEnabled())
    // Release keeps warnings in the phone's log (Console.app): a few seconds up = iOS started the app
    // again; minutes = a new scene in the same process.
    logWarning("[Scene] connect: \(ProcessAge.summary), home shown before: \(AppFlowController.homeShownInProcess), opens \(resumesHome ? "home" : "splash")")
    let rootViewController = resumesHome ? flow.resumeHomeFlow() : flow.startFlow()

    window.rootViewController = rootViewController
    window.overrideUserInterfaceStyle = AppearanceMode.current.interfaceStyle
    self.window = window
    self.window?.makeKeyAndVisible()

    CategoryNameTranslation.install()
    AllocationTagTranslationCoordinator.shared.start()
    // Cloud sync step 5: off unless the hidden switch is on and a test login is signed in.
    SyncController.shared.start()
    SyncUpdatedPill.shared.install(in: window)
#if SYNCTEST
    // Nituva Sync app only: floating SYNC button with the sync test panel.
    SyncTestPanel.shared.install(in: windowScene)
#endif
    // A family group invite that launched the app.
    if let metadata = connectionOptions.cloudKitShareMetadata {
      acceptGroupInvite(metadata)
    }
    // A Drive invite link pasted into the Nituva Sync test panel. One observer per scene, removed
    // when the scene goes, so one link opens one Join screen.
    if let pastedInviteObserver { NotificationCenter.default.removeObserver(pastedInviteObserver) }
    pastedInviteObserver = NotificationCenter.default.addObserver(
      forName: .driveGroupInviteOpened, object: nil, queue: .main
    ) { [weak self] note in
      guard let self, self.window?.windowScene?.activationState == .foregroundActive,
            let url = note.object as? URL, let invite = DriveGroupInvite(url: url) else { return }
      self.acceptDriveGroupInvite(invite)
    }
    // A Google Drive group invite link that launched the app.
    if let url = connectionOptions.urlContexts.first?.url ?? connectionOptions.userActivities.first?.webpageURL,
       let invite = DriveGroupInvite(url: url) {
      acceptDriveGroupInvite(invite)
    }
  }

  /// A Drive group invite (https://nituva.com/join#d1… or nituva://join#d1…). Signed in: the same
  /// "Join Casa?" screen as iCloud; Join connects Google Drive for groups if needed, then joins
  /// (full pull first). Signed out: nothing happens; the link works again after sign-in.
  private func acceptDriveGroupInvite(_ invite: DriveGroupInvite) {
    guard SyncPlace.driveGroupsAvailable else {
      logInfo("[Groups] Drive invite not opened: Drive groups are off")
      // A cold start lands here before the first screen is up: wait for it.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
        self?.topViewController()?.present(GroupsUI.driveGroupsUnavailableAlert(), animated: true)
      }
      return
    }
    guard let account = UIDUserDefaultsManager.shared.currentUserUID, let flowController else {
      logInfo("[Groups] Drive invite ignored: no login signed in")
      return
    }
    let memberName = UserDefaultsManager.getUser()?.name ?? ""
    let shown = GroupInvite(groupName: invite.groupName, ownerName: invite.ownerName,
                            target: .drive(groupId: invite.groupId, folderId: invite.folderId, ownerCloudId: invite.ownerCloudId),
                            accept: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
      let present = {
        flowController.presentGroupJoin(invite: shown) { [weak self] in
          // The saved Google login can be refused (access taken back in the Google Account):
          // then Google's sheet comes up over the Join screen and the join runs again.
          try DriveRESTClient.retryingAfterReconnect({
            try GroupDriveService.shared.join(invite, account: account, memberName: memberName)
          }, reconnect: {
            try DriveRESTClient.reconnectGroupsAndWait { self?.topViewController() }
          })
        }
      }
      guard !DriveRESTClient.groupsConnected, let top = self?.window?.rootViewController else { present(); return }
      var presenter = top
      while let next = presenter.presentedViewController { presenter = next }
      DriveRESTClient.connectGroups(presenting: presenter) { result in
        if case .failure(let error) = result {
          logWarning("[Groups] Google Drive for groups not connected: \(error)")
          var top: UIViewController = presenter
          while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
          GroupsUI.showError(error, from: top)
          return
        }
        present()
      }
    }
  }

  /// The screen on top (the Join screen while a join runs), not one that is closing.
  private func topViewController() -> UIViewController? {
    var top = window?.rootViewController
    while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
    return top
  }

  /// A universal link (https://nituva.com/join#…) while the app runs.
  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if let url = userActivity.webpageURL, let invite = DriveGroupInvite(url: url) {
      acceptDriveGroupInvite(invite)
    }
  }

  /// A family group invite (iCloud share link) was tapped while the app runs.
  func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
    acceptGroupInvite(cloudKitShareMetadata)
  }

  /// Signed in: "Join Casa? Ana invited you" first, and only Join accepts the share (then the
  /// group's first full pull, then the switch). Signed out: kept until a login is signed in.
  private func acceptGroupInvite(_ metadata: CKShare.Metadata) {
    let memberName = UserDefaultsManager.getUser()?.name ?? ""
    guard let account = UIDUserDefaultsManager.shared.currentUserUID,
          let invite = GroupInvite(metadata: metadata), let flowController else {
      GroupCloudKitService.shared.handleIncomingShare(
        metadata, account: UIDUserDefaultsManager.shared.currentUserUID, memberName: memberName)
      return
    }
    // A cold start lands here before the first screen is up: wait for it.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
      flowController.presentGroupJoin(invite: invite) {
        try GroupCloudKitService.shared.acceptShare(metadata, account: account, memberName: memberName)
      }
    }
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    guard let url = URLContexts.first?.url else { return }
    if let invite = DriveGroupInvite(url: url) {
      acceptDriveGroupInvite(invite)
      return
    }
    GIDSignIn.sharedInstance.handle(url)
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    logWarning("[Scene] disconnect: \(ProcessAge.summary); the process stays, a new scene may connect later")
    if let pastedInviteObserver { NotificationCenter.default.removeObserver(pastedInviteObserver) }
    pastedInviteObserver = nil
    // Called as the scene is being released by the system.
    // This occurs shortly after the scene enters the background, or when its session is discarded.
    // Release any resources associated with this scene that can be re-created the next time the scene connects.
    // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    // Called when the scene has moved from an inactive state to an active state.
    // Use this method to restart any tasks that were paused (or not yet started) when the scene was inactive.

    // Sync delivered notifications from notification center to history
    // This captures notifications that arrived while app was in background
    NotificationHistoryManager.shared.syncDeliveredNotifications()
    SyncController.shared.requestSync(reason: "foreground", delay: 0)
    // Drop reminders of transactions that are gone or changed (`ReminderSweep`).
    ReminderSweep.run()
  }

  func sceneWillResignActive(_ scene: UIScene) {
    // Called when the scene will move from an active state to an inactive state.
    // This may occur due to temporary interruptions (ex. an incoming phone call).
  }

  func sceneWillEnterForeground(_ scene: UIScene) {
    // Called as the scene transitions from the background to the foreground.
    // Use this method to undo the changes made on entering the background.
    logInfo("Scene will enter foreground - triggering app refresh")
    triggerAppRefresh()
    // Foreign-currency income: lock what reached payday (with that day's rate, even after days
    // closed) and move live rows to the newest rate. Also runs on a cold launch. Sync goes first, so
    // a final value typed on another device is here before a row locks.
    let opened = Date()
    Task {
      await SyncController.shared.waitForRun(since: opened)
      await ForeignCurrencyService.shared.refresh()
    }
  }

  func sceneDidEnterBackground(_ scene: UIScene) {
    // Called as the scene transitions from the foreground to the background.
    // Use this method to save data, release shared resources, and store enough scene-specific state information
    // to restore the scene back to its current state.

    // Check the reminders against what changed while the app was open (`ReminderSweep`).
    let app = UIApplication.shared
    var task = UIBackgroundTaskIdentifier.invalid
    task = app.beginBackgroundTask(withName: "ReminderSweep") {
      app.endBackgroundTask(task)
      task = .invalid
    }
    ReminderSweep.run {
      guard task != .invalid else { return }
      app.endBackgroundTask(task)
      task = .invalid
    }
  }

  // MARK: - App Refresh on Foreground

  /// Triggers a comprehensive app refresh when the app comes into the foreground
  private func triggerAppRefresh() {
    logInfo("Starting comprehensive app refresh...")

    // Add a small delay to ensure the app is fully loaded and ready
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      // First post the notification for app-wide refresh
      self.performAppWideRefresh()

      // Then refresh the dashboard if it's currently visible
      self.refreshDashboardIfVisible()
    }
  }

  /// Refreshes the dashboard if it's currently the top view controller
  private func refreshDashboardIfVisible() {
    guard let navigationController = window?.rootViewController as? UINavigationController else {
      logWarning("No navigation controller found for refresh")
      return
    }

    // Check if the top view controller is the dashboard
    if let dashboardViewController = navigationController.topViewController
      as? DashboardViewController
    {
      logDebug("Dashboard is visible - triggering refresh with animation")
      dashboardViewController.refreshOnForegroundWithAnimation()
    } else {
      logDebug("Dashboard not visible - skipping dashboard refresh")
    }
  }

  /// Performs app-wide refresh operations
  private func performAppWideRefresh() {
    logDebug("Performing app-wide refresh operations...")

    // Post a notification that the app has entered foreground
    // This can be used by other parts of the app that need to refresh
    NotificationCenter.default.post(name: .appDidEnterForeground, object: nil)

    // Check for app updates from App Store (works on any screen)
    checkForAppUpdates()
  }

  /// Check for app updates and show toast if newer version available
  private func checkForAppUpdates() {
    logDebug("Checking for app updates on foreground...")

    UpdateToastManager.shared.checkForUpdatesFromAppStore { [weak self] hasNewerVersion in
      guard hasNewerVersion else {
        logDebug("No newer version available")
        return
      }

      // Check if we should show the toast (respects cooldowns)
      guard UpdateToastManager.shared.shouldShowUpdateToast() else {
        logDebug("Update available but toast cooldown active")
        return
      }

      // Show the update toast on the current window
      DispatchQueue.main.async {
        self?.showUpdateToastOnCurrentWindow()
      }
    }
  }

  /// Shows the update toast on the current window regardless of which screen is visible
  private func showUpdateToastOnCurrentWindow() {
    guard let window = window else {
      logWarning("No window available to show update toast")
      return
    }

    // Check if toast is already being shown
    if window.viewWithTag(UpdateToastWindowTag) != nil {
      logDebug("Update toast already visible")
      return
    }

    let toastContainer = UpdateToastContainer()
    toastContainer.tag = UpdateToastWindowTag
    toastContainer.translatesAutoresizingMaskIntoConstraints = false

    window.addSubview(toastContainer)
    NSLayoutConstraint.activate([
      toastContainer.topAnchor.constraint(equalTo: window.topAnchor),
      toastContainer.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      toastContainer.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      toastContainer.bottomAnchor.constraint(equalTo: window.bottomAnchor),
    ])

    // Create a delegate handler for the toast
    let handler = UpdateToastWindowHandler(container: toastContainer)
    toastContainer.showUpdateToast(delegate: handler)
    UpdateToastManager.shared.markToastAsShown()

    // Store handler to prevent deallocation
    objc_setAssociatedObject(
      toastContainer, &AssociatedKeys.handlerKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    logInfo("Update toast shown on window")
  }

}

// MARK: - Constants

private let UpdateToastWindowTag = 99999

// MARK: - Associated Keys for objc_setAssociatedObject

private struct AssociatedKeys {
  static var handlerKey = "updateToastHandlerKey"
}

// MARK: - Update Toast Window Handler

/// Handles update toast actions when shown from SceneDelegate (window-level)
private class UpdateToastWindowHandler: NSObject, UpdateToastViewDelegate {
  weak var container: UpdateToastContainer?

  init(container: UpdateToastContainer) {
    self.container = container
    super.init()
  }

  func updateToastViewDidTapUpdate(_ view: UpdateToastView) {
    UpdateToastManager.shared.openAppStore()
    hideToast()
  }

  func updateToastViewDidTapDismiss(_ view: UpdateToastView) {
    UpdateToastManager.shared.markToastAsDismissed()
    hideToast()
  }

  private func hideToast() {
    container?.hideUpdateToast(animated: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      self?.container?.removeFromSuperview()
    }
  }

}
