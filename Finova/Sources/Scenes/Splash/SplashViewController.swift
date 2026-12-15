//
//  SplashViewController.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Firebase
import Foundation
import LocalAuthentication
import UIKit

final class SplashViewController: UIViewController {
  let viewModel = SplashViewModel()
  let contentView: SplashView
  public weak var flowDelegate: SplashFlowDelegate?

  // The splash matches the launch screen: the same dark picture in both modes.
  private let gradientLayer: CAGradientLayer = {
    let gradient = Colors.gradientBlack
    Colors.applyGradientBlack(to: gradient, traits: UITraitCollection(userInterfaceStyle: .light))
    return gradient
  }()

  #if DEBUG || DEMO
  /// Set to `true` to skip login and go straight to Dashboard with test credentials.
  /// Disable this (or set to `false`) when you want to test the normal auth flow.
  private let autoLoginEnabled = false
  /// Set to `true` to clear and repopulate demo data on every auto-login.
  /// Set to `false` to keep existing data untouched.
  private let seedDemoData = false
  private let debugEmail = "jack@email.com"
  private let debugPassword = "Test@123"
  #endif

  #if DEMO
  /// Finova Demo always signs in as the demo account and seeds it, whatever the two switches above
  /// say. Safe only because that build has its own bundle ID (its own sandbox) and no iCloud.
  /// Seeds on first launch, when the month turns and when the currency changes (`DemoSeedGenerator`).
  private var shouldAutoLogin: Bool { true }
  private var shouldSeedDemoData: Bool {
    DemoSeedGenerator.applyDemoDefaultsIfNeeded()
    return DemoSeedGenerator.needsSeed
  }
  #elseif DEBUG
  private var shouldAutoLogin: Bool { autoLoginEnabled }
  private var shouldSeedDemoData: Bool { seedDemoData }
  #endif

  /// A saved uid with no Firebase user: wait this long for Firebase to restore the session (a
  /// prewarmed launch or a keychain not yet readable can show nil for a moment) before login.
  private let authRestoreTimeout: TimeInterval = 2.5
  private var authRestoreWaitDone = false
  private var authRestoreHandle: AuthStateDidChangeListenerHandle?
  #if DEBUG
  /// `SPLASH_LATE_AUTH=1`: the first check sees no Firebase user, to test the wait by hand.
  private var simulateLateAuth = ProcessInfo.processInfo.environment["SPLASH_LATE_AUTH"] == "1"
  #endif

  init(contentView: SplashView, flowDelegate: SplashFlowDelegate) {
    self.contentView = contentView
    self.flowDelegate = flowDelegate
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    setup()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    gradientLayer.frame = view.bounds
    view.layer.insertSublayer(gradientLayer, at: 0)
  }

  private func decideNavigationFlow() {
    #if DEBUG
    // `SPLASH_FORCE_LOGIN=1`: always play the move to Login (to check where the logo lands),
    // without signing anyone out.
    if ProcessInfo.processInfo.environment["SPLASH_FORCE_LOGIN"] == "1" {
      animateLogoUp()
      return
    }
    #endif
    #if DEBUG || DEMO
    if shouldAutoLogin {
      performDebugAutoLogin()
      return
    }
    #endif

    var restoredUser = AuthenticationManager.shared.currentUser
    #if DEBUG
    if simulateLateAuth {
      simulateLateAuth = false
      restoredUser = nil
    }
    #endif

    if restoredUser == nil, UIDUserDefaultsManager.shared.currentUserUID != nil, !authRestoreWaitDone {
      waitForAuthRestore()
      return
    }

    if let firebaseUser = restoredUser {
      // The uid this install saved before this start (Logout clears it). `LaunchRoute`.
      let savedUID = UIDUserDefaultsManager.shared.currentUserUID
      UIDUserDefaultsManager.shared.currentUserUID = firebaseUser.uid
      DBHelper.shared.backfillUserIds(uid: firebaseUser.uid)

      BudgetAllocationRepository.migrateFromUserDefaultsIfNeeded()

      // The one-time passes below were written for the personal ledger: run them there even when
      // the last space this login used is a family group.
      ActiveSpace.shared.performInPersonalSpace {
        // One-time: migrate existing CC installment dates to statement due dates
        let ccTransactionRepo = TransactionRepository()
        let ccService = CreditCardService()
        ccService.migrateInstallmentDatesToStatementDueDates(transactionRepo: ccTransactionRepo)

        // One-time: undo the statement-due month that the remap above (and the manual
        // move-to-statement action) used to stamp onto `budget_month_date`, putting each card
        // expense back in the month it was actually spent. Runs after the date migration so it sees
        // the final ledger dates. Ordered, deterministic, and skipped on an unhydrated device.
        ccService.repairBudgetMonthToSpendingMonthIfNeeded(transactionRepo: ccTransactionRepo)

        // One-time: re-link installments whose parent id points at a row this device does not hold.
        // Before the card passes below, so they see whole series.
        InstallmentParentRepair.runIfNeeded(transactionRepo: ccTransactionRepo, userId: firebaseUser.uid)

        // One-time: collapse the ghost statements a closing/due-day change left behind, and move the
        // installments still showing the old due date onto their statement's new one.
        ccService.repairCardCycleChangeIfNeeded(userId: firebaseUser.uid, transactionRepo: ccTransactionRepo)

        // One-time: put installments back on their invoice's due month. The repair above used to
        // cover them too, which left the first installment in the purchase month while its own date
        // and its statement both said the month after. Runs last so it sees the final statement links.
        ccService.repairInstallmentBudgetMonthToDueMonthIfNeeded(transactionRepo: ccTransactionRepo)
      }

      // Check if this user has existing settings
      let existingSettings = UIDUserDefaultsManager.shared.getUserSettings(for: firebaseUser.uid)
      var localUser: User?

      if let settings = existingSettings {
        // Returning user - use their saved settings
        // Smart name preservation: if Firebase has a better name, use it
        var bestName = settings.name
        let firebaseName = firebaseUser.displayName ?? ""
        if !firebaseName.isEmpty && firebaseName != "User"
          && (settings.name.isEmpty || settings.name == "User")
        {
          bestName = firebaseName
        } else if settings.name.isEmpty || settings.name == "User" {
          bestName = firebaseName.isEmpty ? "User" : firebaseName
        }

        var updatedSettings = settings
        updatedSettings.name = bestName  // Update with best available name
        updatedSettings.lastSignIn = Date()
        UIDUserDefaultsManager.shared.saveUserSettings(
          for: firebaseUser.uid, settings: updatedSettings)

        localUser = User(
          firebaseUID: firebaseUser.uid,
          name: bestName,  // Use best available name
          email: settings.email,
          isUserSaved: settings.isUserSaved,
          hasFaceIdEnabled: settings.hasFaceIdEnabled  // Use saved Face ID setting
        )
      } else {
        // Smart name preservation logic for new users
        var finalName = firebaseUser.displayName ?? ""
        if finalName.isEmpty {
          finalName = "User"
        }

        localUser = User(
          firebaseUID: firebaseUser.uid,
          name: finalName,
          email: firebaseUser.email ?? "",
          isUserSaved: true,  // Mark as saved since they're authenticated with Firebase
          hasFaceIdEnabled: false  // New users start with Face ID disabled
        )
      }

      if let user = localUser {
        UserDefaultsManager.saveUserWithUID(user: user)

        // Ensure user settings are properly created
        UserDefaultsManager.updateCurrentUserSavedStatus(saved: user.isUserSaved)
        if user.hasFaceIdEnabled {
          UserDefaultsManager.updateCurrentUserFaceID(enabled: true)
        }
      }

      // Face ID on: Face ID. Face ID off: home for a login this install already knew (iOS may end
      // the paused app at any time; a start is not a logout). A new login: the login screen.
      if let user = localUser {
        let route = LaunchRoute.coldStart(
          savedUID: savedUID, firebaseUID: firebaseUser.uid, hasSettingsOnThisInstall: existingSettings != nil,
          isUserSaved: user.isUserSaved, biometricEnabled: UserDefaultsManager.getBiometricEnabled(),
          faceIDAvailable: FaceIDManager.shared.isFaceIDAvailable)
        switch route {
        case .faceID: authenticateWithFaceID()
        case .home: flowDelegate?.navigateDirectlyToDashboard()
        case .login: animateLogoUp()
        }
      } else {
        animateLogoUp()
      }
    } else if UIDUserDefaultsManager.shared.currentUserUID != nil {
      // This device had a Firebase login and lost it (Logout clears the saved uid, so this is not a
      // logout). Do not open home from the old local profile: sync and Plus need the Firebase user and
      // would fail with no message. The data stays; signing in with the same login shows it again.
      // Reached only after `waitForAuthRestore` gave Firebase its chance to restore the session.
      logWarning("Firebase session lost; sending to login")
      animateLogoUp()
    } else {
      // Check for legacy local users (pre-Firebase). They never had a saved Firebase uid.
      if let localUser = UserDefaultsManager.getUser(), localUser.isUserSaved {
        if UserDefaultsManager.getBiometricEnabled() {
          authenticateWithFaceID()
        } else {
          askToEnableFaceID(for: localUser)
        }
      } else {
        // No user found - show login
        animateLogoUp()
      }
    }
  }

  /// Waits for the first Firebase auth callback that has a user, or the timeout, then decides again.
  private func waitForAuthRestore() {
    var finished = false
    let finish: () -> Void = { [weak self] in
      guard let self, !finished else { return }
      finished = true
      if let handle = self.authRestoreHandle {
        Auth.auth().removeStateDidChangeListener(handle)
        self.authRestoreHandle = nil
      }
      self.authRestoreWaitDone = true
      self.decideNavigationFlow()
    }
    // The listener fires at once with the current state; only a callback with a user ends the wait.
    authRestoreHandle = Auth.auth().addStateDidChangeListener { _, user in
      guard user != nil else { return }
      DispatchQueue.main.async(execute: finish)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + authRestoreTimeout, execute: finish)
  }

  /// False under a home that a new scene opened at once (`AppFlowController.resumeHomeFlow`): the
  /// launch was decided already, so this splash stays still if it ever shows.
  var decidesLaunch = true

  private func setup() {
    self.view.backgroundColor = Colors.gray100
    self.view.addSubview(contentView)
    self.navigationController?.isNavigationBarHidden = true

    buildHierarchy()

    guard decidesLaunch else {
      contentView.logoImageView.alpha = 1
      return
    }
    startAnimation()
  }

  private func buildHierarchy() {
    setupContentViewToBounds(contentView: contentView)
  }

  @objc
  private func navigateToLogin() {
    self.flowDelegate?.navigateToLogin()
  }
}

// MARK: - Animations
extension SplashViewController {
  private func startAnimation() {

    viewModel.saveInitialDate()

    viewModel.performInitialAnimation { [weak self] in
      guard let self else { return }

      UIView.animate(
        withDuration: 1,
        animations: {
          self.contentView.logoImageView.alpha = 1
        },
        completion: { _ in
          self.decideNavigationFlow()
        })
    }
  }

  /// The logo moves up and lands on the logo mark of the Login screen: the same place and size on
  /// every device. The target comes from a real `LoginView`, laid out in the window exactly as Login
  /// will be, so Login's layout is the one source of truth (no numbers per device here).
  private func animateLogoUp() {
    guard let window = view.window else {
      gradientLayer.removeFromSuperlayer()
      navigateToLogin()
      return
    }
    let ghost = makeLoginGhost(in: window)
    let logo = contentView.logoImageView
    logo.transform = .identity
    contentView.layoutIfNeeded()

    var landing = CGAffineTransform.identity
    if let target = ghost.login.logoMarkFrame(in: window),
       let markInLogo = logo.imageContentFrame(markFraction: LogoMark.inAppLogo),
       let logoParent = logo.superview,
       case let start = logo.convert(markInLogo, to: window),
       target.width > 0, target.height > 0, start.width > 0 {
      let center = logoParent.convert(logo.center, to: window)
      // Same size: the two pictures draw the mark in the same shape, so one scale fits both sides.
      let scale = (target.width / start.width + target.height / start.height) / 2
      // A transform works around the view's center: move the mark's center onto the target's.
      landing = CGAffineTransform(
        translationX: target.midX - center.x - scale * (start.midX - center.x),
        y: target.midY - center.y - scale * (start.midY - center.y)
      ).scaledBy(x: scale, y: scale)
    }

    UIView.animate(
      withDuration: 1, delay: 0, options: [.curveEaseOut],
      animations: {
        logo.transform = landing
      },
      completion: { _ in
        #if DEBUG
        if self.holdsLandingForCheck(logo: logo, window: window) { return }
        #endif
        // Login's own picture fades in around the logo, at the place Login shows it.
        UIView.animate(withDuration: 1) { ghost.host.alpha = 1 }
        // Then the moving logo goes: Login's picture now shows the mark in the same place. Where
        // Login crops its picture (iPad on its side), the parts of the mark outside it fade away too.
        UIView.animate(withDuration: 0.5, delay: 0.5, options: []) { logo.alpha = 0 }

        let fadeAnimation = CABasicAnimation(keyPath: "opacity")
        fadeAnimation.fromValue = 1
        fadeAnimation.toValue = 0
        fadeAnimation.duration = 1
        fadeAnimation.fillMode = .forwards
        fadeAnimation.isRemovedOnCompletion = false
        self.gradientLayer.add(fadeAnimation, forKey: "fade")

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
          self.gradientLayer.removeFromSuperlayer()
          // Login is presented without animation, so it goes on screen in this same update: the
          // ghost leaves in that update too, and nothing sits on top of the real Login.
          self.navigateToLogin()
          ghost.host.removeFromSuperview()
          // Splash stays under Login; its logo must not show through above Login's safe area.
          logo.isHidden = true
          #if DEBUG
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.logLandingCheck(logo: logo, window: window)
          }
          #endif
        }
      })
  }

  /// A `LoginView` with no background and its form hidden (as Login starts), laid out in the window
  /// the way Login is when it is shown on top of Splash: the full window, the content inside the safe
  /// area (see `setupContentViewToBounds`). Hidden (alpha 0) until the logo lands.
  private func makeLoginGhost(in window: UIWindow) -> (host: UIView, login: LoginView) {
    let host = UIView(frame: window.bounds)
    host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.isUserInteractionEnabled = false
    host.alpha = 0
    let login = LoginView()
    login.backgroundColor = .clear
    login.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(login)
    NSLayoutConstraint.activate([
      login.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor),
      login.bottomAnchor.constraint(equalTo: host.bottomAnchor),
      login.leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor),
      login.trailingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.trailingAnchor),
    ])
    window.addSubview(host)
    // Twice: the first pass picks the phone or wide layout, the second places the picture in it.
    host.layoutIfNeeded()
    login.setNeedsLayout()
    host.layoutIfNeeded()
    return (host, login)
  }
}

#if DEBUG
// MARK: - Landing check (debug only)
extension SplashViewController {
  /// The logo mark where it landed, in window coordinates.
  private func landedMarkFrame(logo: UIImageView, window: UIWindow) -> CGRect? {
    guard let mark = logo.imageContentFrame(markFraction: LogoMark.inAppLogo) else { return nil }
    return logo.convert(mark, to: window)
  }

  /// `SPLASH_HOLD_LANDING=1` stops on the last animation frame, so a screenshot can show it.
  private func holdsLandingForCheck(logo: UIImageView, window: UIWindow) -> Bool {
    guard ProcessInfo.processInfo.environment["SPLASH_HOLD_LANDING"] == "1" else { return false }
    NSLog("[SplashLanding] landed=%@", NSCoder.string(for: landedMarkFrame(logo: logo, window: window) ?? .null))
    return true
  }

  /// Logs the landed mark next to the mark of the Login screen now on top.
  private func logLandingCheck(logo: UIImageView, window: UIWindow) {
    var presented = presentedViewController ?? navigationController?.presentedViewController
    while let next = presented?.presentedViewController { presented = next }
    guard let login = presented as? LoginViewController else { return }
    let landed = landedMarkFrame(logo: logo, window: window) ?? .null
    let target = login.contentView.logoMarkFrame(in: window) ?? .null
    NSLog("[SplashLanding] landed=%@ login=%@", NSCoder.string(for: landed), NSCoder.string(for: target))
  }
}
#endif

// MARK: - FaceID
extension SplashViewController {
  private func authenticateWithFaceID() {
    // Check if Face ID is available
    guard FaceIDManager.shared.isFaceIDAvailable else {
      logError("Face ID not available on this device")
      handleFaceIDFailure()
      return
    }

    let reason = "faceid.reason".localized

    FaceIDManager.shared.authenticateWithBiometrics(reason: reason) { [weak self] success, error in
      guard let self = self else { return }

      if success {
        // Since Face ID authentication was successful, ensure global biometric setting is enabled
        UserDefaultsManager.setBiometricEnabled(true)

        // Ensure Firebase user is still available before navigating
        if let firebaseUser = AuthenticationManager.shared.currentUser {
          // Final safety check before navigation
          DispatchQueue.main.async {
            self.flowDelegate?.navigateDirectlyToDashboard()
          }
        } else {
          logError("Firebase user lost after Face ID authentication")
          self.handleFaceIDFailure()
        }
      } else {
        if let errorDescription = error?.localizedDescription {
          logError("Face ID authentication failed: \(errorDescription)")
        }

        // Check if it's a failed authentication (not user cancellation)
        if let laError = error as? LAError {
          switch laError.code {
          case .authenticationFailed:
            // Face ID doesn't match - logout immediately
            self.logoutUser()
            return
          case .userCancel, .systemCancel:
            // User cancelled - just go to login
            break
          case .biometryLockout:
            // Too many failed attempts - logout for security
            self.logoutUser()
            return
          default:
            break
          }
        }

        self.handleFaceIDFailure()
      }
    }
  }

  private func handleFaceIDFailure() {
    // Show login screen without logging out (for cancellations)
    gradientLayer.removeFromSuperlayer()

    // Ensure navigation happens on main thread
    DispatchQueue.main.async {
      self.navigateToLogin()
    }
  }

  private func logoutUser() {
    // Sign out from Firebase and clear local data
    AuthenticationManager.shared.signOut()
    UserDefaultsManager.removeUser()

    // Navigate to login
    gradientLayer.removeFromSuperlayer()

    // Ensure navigation happens on main thread
    DispatchQueue.main.async {
      self.navigateToLogin()
    }
  }

  private func askToEnableFaceID(for user: User) {
    // Check if Face ID is available on this device
    guard FaceIDManager.shared.isFaceIDAvailable else {
      flowDelegate?.navigateDirectlyToDashboard()
      return
    }

    let biometricType = FaceIDManager.shared.biometricTypeString
    let alertController = UIAlertController(
      title: String(format: "faceid.enable.title".localized, biometricType),
      message: String(format: "faceid.enable.message".localized, biometricType),
      preferredStyle: .alert
    )

    let enableAction = UIAlertAction(
      title: String(format: "faceid.enable.button".localized, biometricType), style: .default
    ) { _ in
      // Ensure user settings are created before updating Face ID
      UserDefaultsManager.updateCurrentUserSavedStatus(saved: true)
      UserDefaultsManager.updateCurrentUserFaceID(enabled: true)

      // Enable biometric globally for the app
      UserDefaultsManager.setBiometricEnabled(true)

      // Ensure Firebase user is still available
      if let firebaseUser = AuthenticationManager.shared.currentUser {
        // Now authenticate with the newly enabled Face ID
        self.authenticateWithFaceID()
      } else {
        logError("Firebase user lost during Face ID setup")
        self.handleFaceIDFailure()
      }
    }

    let skipAction = UIAlertAction(title: "skip".localized, style: .cancel) { _ in
      // User chose to skip Face ID setup
      UserDefaultsManager.updateCurrentUserSavedStatus(saved: true)
      // Don't change global biometric setting when user skips

      // Ensure Firebase user is still available before navigating
      if let firebaseUser = AuthenticationManager.shared.currentUser {
        // Final safety check before navigation
        DispatchQueue.main.async {
          self.flowDelegate?.navigateDirectlyToDashboard()
        }
      } else {
        logError("Firebase user lost during Face ID skip")
        self.handleFaceIDFailure()
      }
    }

    alertController.addAction(enableAction)
    alertController.addAction(skipAction)
    present(alertController, animated: true)
  }

  private func showReAuthenticationPrompt() {
    // Legacy user detected - encourage Firebase upgrade
    let alertController = UIAlertController(
      title: "Account Upgrade Required",
      message: "Please sign in again to upgrade your account security.",
      preferredStyle: .alert
    )

    let okAction = UIAlertAction(title: "Sign In", style: .default) { _ in
      self.gradientLayer.removeFromSuperlayer()
      self.navigateToLogin()
    }

    alertController.addAction(okAction)
    present(alertController, animated: true)
  }
}

// MARK: - DEBUG Auto-Login
#if DEBUG || DEMO
extension SplashViewController {
  /// Signs in with test credentials and navigates directly to Dashboard,
  /// skipping splash animations, Face ID prompts, and the login screen entirely.
  private func performDebugAutoLogin() {
    #if DEMO
    DemoSeedGenerator.startWatchingCurrencyChanges()
    // Reuse the saved demo session: no network round-trip, and the demo still opens offline.
    if let firebaseUser = Auth.auth().currentUser, firebaseUser.email == debugEmail {
      finishDebugAutoLogin(
        uid: firebaseUser.uid, email: firebaseUser.email, displayName: firebaseUser.displayName)
      return
    }
    #endif
    logInfo("[DEBUG] Auto-login: signing in with \(debugEmail)")

    Auth.auth().signIn(withEmail: debugEmail, password: debugPassword) { [weak self] result, error in
      guard let self = self else { return }

      if let error = error {
        logError("[DEBUG] Auto-login failed: \(error.localizedDescription). Falling back to normal flow.")
        DispatchQueue.main.async {
          self.animateLogoUp()
        }
        return
      }

      guard let firebaseUser = result?.user else {
        logError("[DEBUG] Auto-login: no user returned. Falling back to normal flow.")
        DispatchQueue.main.async {
          self.animateLogoUp()
        }
        return
      }

      logInfo("[DEBUG] Auto-login succeeded for UID: \(firebaseUser.uid)")
      self.finishDebugAutoLogin(
        uid: firebaseUser.uid, email: firebaseUser.email, displayName: firebaseUser.displayName)
    }
  }

  private func finishDebugAutoLogin(uid: String, email: String?, displayName: String?) {
    // Replicate the same setup that LoginViewModel.authenticationDidComplete performs
    UIDUserDefaultsManager.shared.currentUserUID = uid
    DBHelper.shared.backfillUserIds(uid: uid)

    let existingSettings = UIDUserDefaultsManager.shared.getUserSettings(for: uid)

    let user: User
    if let settings = existingSettings {
      var updatedSettings = settings
      updatedSettings.lastSignIn = Date()
      UIDUserDefaultsManager.shared.saveUserSettings(for: uid, settings: updatedSettings)

      user = User(
        firebaseUID: uid,
        name: settings.name,
        email: settings.email,
        isUserSaved: settings.isUserSaved,
        hasFaceIdEnabled: settings.hasFaceIdEnabled
      )
    } else {
      user = User(
        firebaseUID: uid,
        name: displayName ?? "User",
        email: email ?? "",
        isUserSaved: true,
        hasFaceIdEnabled: false
      )
    }

    UserDefaultsManager.saveUserWithUID(user: user)
    UserDefaultsManager.updateCurrentUserSavedStatus(saved: true)

    let navigate: () -> Void = {
      #if DEMO
      // Finova Demo gets handed to other people: straight in, no Face ID offer.
      self.flowDelegate?.navigateDirectlyToDashboard()
      #else
      if FaceIDManager.shared.deviceSupportsBiometrics && !UserDefaultsManager.getBiometricEnabled() {
        self.askToEnableFaceIDAfterAutoLogin(for: user)
      } else {
        self.flowDelegate?.navigateDirectlyToDashboard()
      }
      #endif
    }

    // Family groups demo for screenshots (`-GroupsDemo`, DEBUG/DEMO only): its groups are seeded
    // after the personal demo data, with the in-memory iCloud fake.
    var proceed: () -> Void = navigate
    #if DEBUG || DEMO
    if GroupsDemo.isOn {
      proceed = { GroupsDemo.prepare(account: uid, ownerName: user.name, completion: navigate) }
    }
    #endif

    if self.shouldSeedDemoData {
      // Seeds off the main queue and answers on it.
      DemoSeedGenerator.seed(for: uid, completion: proceed)
    } else {
      DispatchQueue.main.async(execute: proceed)
    }
  }

  private func askToEnableFaceIDAfterAutoLogin(for user: User) {
    guard FaceIDManager.shared.deviceSupportsBiometrics else {
      flowDelegate?.navigateDirectlyToDashboard()
      return
    }

    let biometricType = FaceIDManager.shared.biometricTypeString
    let alertController = UIAlertController(
      title: String(format: "faceid.enable.title".localized, biometricType),
      message: String(format: "faceid.enable.message".localized, biometricType),
      preferredStyle: .alert
    )

    let yesAction = UIAlertAction(
      title: String(format: "faceid.enable.button".localized, biometricType), style: .default
    ) { _ in
      if FaceIDManager.shared.isFaceIDAvailable {
        UserDefaultsManager.setBiometricEnabled(true)
        logInfo("[DEBUG] \(biometricType) enabled globally for app")
        self.flowDelegate?.navigateDirectlyToDashboard()
      } else {
        let settingsAlert = UIAlertController(
          title: biometricType,
          message: String(
            format: "settings.biometric.notEnrolled.message".localized,
            biometricType
          ),
          preferredStyle: .alert
        )
        let openAction = UIAlertAction(
          title: "settings.biometric.openSettings".localized,
          style: .default
        ) { _ in
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
          }
          self.flowDelegate?.navigateDirectlyToDashboard()
        }
        let cancelAction = UIAlertAction(title: "skip".localized, style: .cancel) { _ in
          self.flowDelegate?.navigateDirectlyToDashboard()
        }
        settingsAlert.addAction(openAction)
        settingsAlert.addAction(cancelAction)
        self.present(settingsAlert, animated: true)
      }
    }

    let noAction = UIAlertAction(title: "skip".localized, style: .cancel) { _ in
      self.flowDelegate?.navigateDirectlyToDashboard()
    }

    alertController.addAction(yesAction)
    alertController.addAction(noAction)
    present(alertController, animated: true)
  }
}
#endif
