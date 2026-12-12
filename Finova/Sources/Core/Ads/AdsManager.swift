//
//  AdsManager.swift
//  Finova
//
//  Ads (1.7.0): Remote Config switch → Google UMP consent → App Tracking Transparency → Mobile Ads
//  SDK → one native ad per placement. When anything says no (switch off, grace period, no consent,
//  no fill, an error) no ad is ever handed out, and the screens draw exactly what they drew before
//  ads existed. See docs/ads-plan.md.
//

import AppTrackingTransparency
import FirebaseAuth
import FirebaseCore
import FirebaseRemoteConfig
import GoogleMobileAds
import UIKit
import UserMessagingPlatform

final class AdsManager: NSObject {
    static let shared = AdsManager()

    /// Posted on the main queue whenever an ad loads or the privacy-options row changes.
    static let didChange = Notification.Name("AdsManager.didChange")

    // MARK: Ad unit ids

    // The ids live in ONE place: the FINOVA_ADMOB_APP_ID / FINOVA_AD_UNIT_* build settings of the
    // Finova target (Release = real ids, Debug and Demo = Google's test ids), copied into Info.plist.
    // ci_scripts/ci_post_xcodebuild.sh fails an App Store archive that still has test ids.
    private static let testNativeUnit = "ca-app-pub-3940256099942544/3986624511"

    private static func adUnitID(for placement: AdPlacement) -> String {
        let key = placement == .dashboard ? "FinovaAdUnitDashboard" : "FinovaAdUnitSettings"
        let value = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        // An unset build setting would leave the key empty; never send that to Google.
        return value.hasPrefix("ca-app-pub-") ? value : testNativeUnit
    }

    // MARK: State

    private var started = false
    private var sdkStarting = false
    private var remote = AdsRemoteValues.defaults
    private(set) var isReady = false
    private(set) var privacyOptionsRequired = false

    private var ads: [AdPlacement: NativeAd] = [:]
    private var loadedAt: [AdPlacement: Date] = [:]
    private var loaders: [AdPlacement: AdLoader] = [:]

    /// Debug builds only: launch with `-FinovaForceAds YES` to show test ads, skipping Remote Config
    /// and the 3-day grace period (consent still applies).
    var forced: Bool {
        #if DEBUG
            return UserDefaults.standard.bool(forKey: "FinovaForceAds")
        #else
            return false
        #endif
    }

    /// The signed-in user is on the Remote Config ad-free list (`ads_disabled_uids`), or has Nituva
    /// Plus / Family / Founder, or the tier is not known yet (never an ad for someone who paid).
    /// Read each time, so signing in to another account or buying Plus counts at once.
    var isAdFree: Bool {
        if Entitlements.shared.hidesAds { return true }
        let uid = FirebaseApp.app() != nil ? Auth.auth().currentUser?.uid : nil
        return AdsPolicy.isAdFree(uid: uid, disabledUids: remote.disabledUids)
    }

    private override init() {
        super.init()
        // Buying Plus mid-session takes the ads off the screen at once (screens redraw on didChange).
        NotificationCenter.default.addObserver(
            forName: Entitlements.didChange, object: nil, queue: .main
        ) { [weak self] _ in self?.notifyChange() }
    }

    func ad(for placement: AdPlacement) -> NativeAd? {
        guard isReady, !isAdFree, AdsPolicy.placementAllowed(placement, remote: remote, forced: forced) else { return nil }
        return ads[placement]
    }

    // MARK: Start

    /// Called when the dashboard first appears (never on the launch or sign-in screens). Only the
    /// first call does anything.
    func start(from viewController: UIViewController) {
        guard !started else { return }
        started = true
        #if DEMO
            // The screenshot build never shows ads unless forced (DEBUG only, so never here).
            guard forced else { return }
        #endif
        fetchRemote { [weak self, weak viewController] in
            guard let self else { return }
            guard !self.isAdFree else {
                logInfo("Ads off: this account is on the ad-free list")
                // Not "started": if another account signs in later, its first dashboard visit
                // starts ads without a cold start.
                self.started = false
                return
            }
            guard AdsPolicy.adsAllowed(
                remote: self.remote, forced: self.forced, firstLaunch: Self.firstLaunchDate(), now: Date())
            else {
                logInfo("Ads off (remote=\(self.remote.enabled), forced=\(self.forced))")
                return
            }
            guard let viewController else { return }
            self.gatherConsent(from: viewController)
        }
    }

    // MARK: Requests

    /// Asks for a native ad for `placement` if none is loaded or the loaded one is old.
    func request(_ placement: AdPlacement, rootViewController: UIViewController?) {
        guard isReady, !isAdFree, loaders[placement] == nil,
              AdsPolicy.placementAllowed(placement, remote: remote, forced: forced),
              AdsPolicy.needsReload(loadedAt: loadedAt[placement], now: Date(), refreshSeconds: remote.refreshSeconds)
        else { return }

        let choices = NativeAdViewAdOptions()
        choices.preferredAdChoicesPosition = .topRightCorner
        let loader = AdLoader(
            adUnitID: Self.adUnitID(for: placement),
            rootViewController: rootViewController,
            adTypes: [.native],
            options: [choices])
        loader.delegate = self
        loaders[placement] = loader
        logInfo("Requesting ad for \(placement)")
        loader.load(makeRequest())
    }

    /// Opens the UMP privacy options form (the Settings "Privacy choices" row).
    func presentPrivacyOptions(from viewController: UIViewController) {
        ConsentForm.presentPrivacyOptionsForm(from: viewController) { error in
            if let error { logWarning("Privacy options form: \(error.localizedDescription)") }
        }
    }

    private func makeRequest() -> Request {
        let request = Request()
        // Tracking declined (or not allowed): ask Google for non-personalized ads.
        if ATTrackingManager.trackingAuthorizationStatus != .authorized {
            let extras = Extras()
            extras.additionalParameters = ["npa": "1"]
            request.register(extras)
        }
        return request
    }

    // MARK: Steps

    private func fetchRemote(then: @escaping () -> Void) {
        // A build without GoogleService-Info.plist has no Firebase: the in-app defaults decide.
        guard FirebaseApp.app() != nil else {
            DispatchQueue.main.async(execute: then)
            return
        }
        let config = RemoteConfig.remoteConfig()
        let settings = RemoteConfigSettings()
        settings.minimumFetchInterval = 3600
        config.configSettings = settings
        config.setDefaults(AdsRemoteValues.defaultsDictionary)
        config.fetchAndActivate { [weak self] _, error in
            if let error { logWarning("Remote Config: \(error.localizedDescription)") }
            let values = AdsRemoteValues(
                enabled: config.configValue(forKey: AdsRemoteValues.keyEnabled).boolValue,
                dashboardEnabled: config.configValue(forKey: AdsRemoteValues.keyDashboard).boolValue,
                settingsEnabled: config.configValue(forKey: AdsRemoteValues.keySettings).boolValue,
                graceDays: config.configValue(forKey: AdsRemoteValues.keyGraceDays).numberValue.intValue,
                refreshSeconds: config.configValue(forKey: AdsRemoteValues.keyRefreshSeconds).numberValue.intValue,
                disabledUids: config.configValue(forKey: AdsRemoteValues.keyDisabledUids).stringValue)
            DispatchQueue.main.async {
                self?.remote = values
                then()
            }
        }
    }

    /// Order: consent info → Finova's own note + the iOS tracking prompt → Google's consent form
    /// (only where the law needs it) → SDK. The tracking prompt comes before Google's form on
    /// purpose: once tracking is decided, Google never shows its own white "IDFA explainer" card,
    /// so users only see Finova's design (Arthur, 2026-11-27).
    private func gatherConsent(from viewController: UIViewController) {
        let info = ConsentInformation.shared
        info.requestConsentInfoUpdate(with: Self.consentParameters()) { [weak self, weak viewController] error in
            if let error { logWarning("Consent info update: \(error.localizedDescription)") }
            guard let self else { return }
            guard error == nil, let viewController else {
                if info.canRequestAds { self.askTracking(from: viewController) { self.startSDK() } }
                return
            }
            self.askTracking(from: viewController) { [weak viewController] in
                guard let viewController else { return }
                ConsentForm.loadAndPresentIfRequired(from: viewController) { formError in
                    if let formError { logWarning("Consent form: \(formError.localizedDescription)") }
                    self.privacyOptionsRequired = info.privacyOptionsRequirementStatus == .required
                    self.notifyChange()
                    if info.canRequestAds { self.startSDK() }
                }
            }
        }
        // Consent from an earlier launch: start now, without waiting for the update — but only
        // when tracking is already decided, so no ad is ever asked for before the tracking prompt.
        if info.canRequestAds, ATTrackingManager.trackingAuthorizationStatus != .notDetermined { startSDK() }
    }

    /// Debug builds only: `-FinovaConsentEEA YES` makes Google treat this device as being in the
    /// EEA and forgets earlier consent, to test the GDPR form. Simulators are test devices already.
    private static func consentParameters() -> RequestParameters {
        let parameters = RequestParameters()
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "FinovaConsentEEA") {
                ConsentInformation.shared.reset()
                let debug = DebugSettings()
                debug.geography = .EEA
                parameters.debugSettings = debug
            }
        #endif
        return parameters
    }

    /// Finova's note, then the system tracking prompt — only while tracking is undecided. A "no"
    /// (or never asked) gives non-personalized ads; see `makeRequest`.
    private func askTracking(from viewController: UIViewController?, then: @escaping () -> Void) {
        guard ATTrackingManager.trackingAuthorizationStatus == .notDetermined,
              UIApplication.shared.applicationState == .active,
              let presenter = viewController.map(Self.topPresenter(from:))
        else {
            then()
            return
        }
        let note = TrackingExplainerViewController {
            ATTrackingManager.requestTrackingAuthorization { _ in
                DispatchQueue.main.async(execute: then)
            }
        }
        presenter.present(note, animated: true)
    }

    private static func topPresenter(from viewController: UIViewController) -> UIViewController {
        var top = viewController
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    private func startSDK() {
        guard !sdkStarting else { return }
        sdkStarting = true
        MobileAds.shared.start { [weak self] _ in
            DispatchQueue.main.async {
                logInfo("Ads SDK ready")
                self?.isReady = true
                self?.notifyChange()
            }
        }
    }

    private func notifyChange() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    /// The grace period counts from the install: the Documents folder is made then.
    private static func firstLaunchDate() -> Date {
        let key = "ads.firstLaunchDate"
        if let stored = UserDefaults.standard.object(forKey: key) as? Date { return stored }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let created = documents.flatMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.creationDate] as? Date
        } ?? Date()
        UserDefaults.standard.set(created, forKey: key)
        return created
    }
}

// MARK: - NativeAdLoaderDelegate

extension AdsManager: NativeAdLoaderDelegate {
    func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
        guard let placement = loaders.first(where: { $0.value === adLoader })?.key else { return }
        loaders[placement] = nil
        ads[placement] = nativeAd
        loadedAt[placement] = Date()
        logInfo("Ad loaded for \(placement)")
        notifyChange()
    }

    func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: Error) {
        // No fill or an error: the slot simply stays out of the screen.
        guard let placement = loaders.first(where: { $0.value === adLoader })?.key else { return }
        loaders[placement] = nil
        logInfo("No ad for \(placement): \(error.localizedDescription)")
    }
}
