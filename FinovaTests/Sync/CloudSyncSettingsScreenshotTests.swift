//
//  CloudSyncSettingsScreenshotTests.swift
//  FinovaTests
//
//  Draws Settings → Sync with made-up cloud states, light and dark, so the screen can be reviewed
//  without a sign-in. Not an assertion suite: it writes one PNG per state into
//  TEST_RUNNER_FINOVA_SNAPSHOT_DIR (see BudgetCardSnapshotTests). Run with -testLanguage pt-BR
//  for the Portuguese text.
//

#if DEBUG
import UIKit
import XCTest

@testable import Finova

final class CloudSyncSettingsScreenshotTests: XCTestCase {

    private final class FakeService: CloudSyncService {
        var connectedPlaces: [SyncPlace]
        var cloudHealth: [SyncPlace: SyncCloudHealth]
        var driveAccountEmail: String?
        init(connected: [SyncPlace], health: [SyncPlace: SyncCloudHealth], driveEmail: String? = nil) {
            connectedPlaces = connected
            cloudHealth = health
            driveAccountEmail = driveEmail
        }
        func connect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {}
        func disconnect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {}
        func syncNow(done: @escaping (Bool, String) -> Void) {}
    }

    private final class NoFlow: CloudSyncSettingsFlowDelegate {
        func dismissCloudSyncSettings() {}
    }

    private let now = Date()

    func testICloudConnectedDriveNot() {
        var icloud = SyncCloudHealth()
        icloud.lastSync = now.addingTimeInterval(-12 * 60)
        let service = FakeService(connected: [.icloud], health: [.icloud: icloud, .drive: SyncCloudHealth()])
        draw("connected", service: service, toast: nil)
    }

    func testICloudSlowDownWithToast() {
        var icloud = SyncCloudHealth()
        icloud.lastSync = now.addingTimeInterval(-40 * 60)
        icloud.problem = .rateLimited(retryAfter: 300)
        icloud.retryAt = now.addingTimeInterval(300)
        icloud.failuresInARow = 1
        let service = FakeService(connected: [.icloud], health: [.icloud: icloud, .drive: SyncCloudHealth()])
        draw("problem-toast", service: service,
             toast: SyncCloudProblem.rateLimited(retryAfter: 300).message(place: .icloud))
    }

    private func draw(_ name: String, service: FakeService, toast: String?) {
        // A window on the app's own scene, at the simulator's real screen size and safe area: a
        // window with no scene is never drawn, and a made-up phone size on the iPad simulator
        // mixes the iPad header rules with phone insets.
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return XCTFail("no window scene in the test host")
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1   // above the host app's own screens
            window.overrideUserInterfaceStyle = style
            let screen = CloudSyncSettingsViewController(
                contentView: CloudSyncSettingsView(),
                viewModel: CloudSyncSettingsViewModel(service: service, now: { self.now }),
                flowDelegate: NoFlow())
            window.rootViewController = screen
            window.makeKeyAndVisible()

            if let toast {
                let pill = SyncToastPill()
                pill.apply(.problem(toast))
                screen.view.addSubview(pill)
                NSLayoutConstraint.activate([
                    pill.centerXAnchor.constraint(equalTo: screen.view.centerXAnchor),
                    pill.topAnchor.constraint(equalTo: screen.view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing2),
                ])
            }
            window.setNeedsLayout()
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))

            let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            let file = "sync-settings-\(name)-\(style == .dark ? "dark" : "light").png"
            guard let data = image.pngData() else { XCTFail("could not encode \(file)"); continue }
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = file
            attachment.lifetime = .keepAlways
            add(attachment)
            let directory = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] ?? NSTemporaryDirectory()
            let url = URL(fileURLWithPath: directory).appendingPathComponent(file)
            do {
                try data.write(to: url)
                print("SNAPSHOT_WRITTEN \(file) -> \(url.path) \(Int(window.bounds.width))x\(Int(window.bounds.height))")
            } catch {
                XCTFail("could not write \(file): \(error)")
            }
        }
    }
}
#endif
