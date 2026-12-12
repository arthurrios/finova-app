//
//  SyncToastScreenshotTests.swift
//  FinovaTests
//
//  Draws the sync toast in all four states over the Sync screen, light and dark, so its glass can
//  be reviewed without a sign-in. Not an assertion suite: it writes one PNG per mode into
//  TEST_RUNNER_FINOVA_SNAPSHOT_DIR, like CloudSyncSettingsScreenshotTests.
//

#if DEBUG
import UIKit
import XCTest

@testable import Finova

final class SyncToastScreenshotTests: XCTestCase {

    private final class FakeService: CloudSyncService {
        var connectedPlaces: [SyncPlace] = [.icloud]
        var cloudHealth: [SyncPlace: SyncCloudHealth] = [.icloud: SyncCloudHealth(), .drive: SyncCloudHealth()]
        var driveAccountEmail: String?
        var activityBoard = SyncActivityBoard()
        func connect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {}
        func disconnect(_ place: SyncPlace, done: @escaping (Bool, String) -> Void) {}
        func syncNow(done: @escaping (Bool, String) -> Void) {}
    }

    private final class NoFlow: CloudSyncSettingsFlowDelegate {
        func dismissCloudSyncSettings() {}
    }

    func testAllToastStates() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return XCTFail("no window scene in the test host")
        }
        let states: [SyncToastState] = [
            .syncing, .synced, .failed,
            .problem("O iCloud pediu uma pausa. A Nituva tenta de novo em alguns minutos."),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.overrideUserInterfaceStyle = style
            let screen = CloudSyncSettingsViewController(
                contentView: CloudSyncSettingsView(),
                viewModel: CloudSyncSettingsViewModel(service: FakeService(), now: { Date() }),
                flowDelegate: NoFlow())
            window.rootViewController = screen
            window.makeKeyAndVisible()

            // Busy rows under the toasts, like a scrolled list of transactions: glass shows what is
            // behind it, so a plain screen would hide a contrast problem.
            let rows = UIStackView()
            rows.axis = .vertical
            rows.spacing = 6
            rows.translatesAutoresizingMaskIntoConstraints = false
            for index in 0..<14 {
                let row = UILabel()
                row.font = Fonts.titleSM.font
                row.textColor = index % 3 == 0 ? Colors.mainMagenta : Colors.gray700
                row.backgroundColor = index % 2 == 0 ? Colors.gray100 : Colors.surface
                row.text = "Mercado Pão de Açúcar   R$ 1.284,90   Netflix   R$ 55,90"
                rows.addArrangedSubview(row)
            }
            screen.view.addSubview(rows)
            NSLayoutConstraint.activate([
                rows.topAnchor.constraint(equalTo: screen.view.safeAreaLayoutGuide.topAnchor),
                rows.leadingAnchor.constraint(equalTo: screen.view.leadingAnchor),
                rows.trailingAnchor.constraint(equalTo: screen.view.trailingAnchor),
            ])

            var previous = screen.view.safeAreaLayoutGuide.topAnchor
            for state in states {
                let pill = SyncToastPill()
                pill.apply(state)
                screen.view.addSubview(pill)
                NSLayoutConstraint.activate([
                    pill.centerXAnchor.constraint(equalTo: screen.view.centerXAnchor),
                    pill.topAnchor.constraint(equalTo: previous, constant: Metrics.spacing3),
                ])
                previous = pill.bottomAnchor
            }
            window.setNeedsLayout()
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))

            let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            let file = "sync-toast-\(style == .dark ? "dark" : "light").png"
            guard let data = image.pngData() else { XCTFail("could not encode \(file)"); continue }
            let directory = ProcessInfo.processInfo.environment["FINOVA_SNAPSHOT_DIR"] ?? NSTemporaryDirectory()
            let url = URL(fileURLWithPath: directory).appendingPathComponent(file)
            XCTAssertNoThrow(try data.write(to: url))
            print("SNAPSHOT_WRITTEN \(file) -> \(url.path)")
        }
    }
}
#endif
