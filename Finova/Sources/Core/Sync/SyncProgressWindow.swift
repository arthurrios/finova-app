//
//  SyncProgressWindow.swift
//  Finova
//
//  The full first-sync progress screen: "Bringing your data from iCloud… 1,200 of 2,347".
//  It covers the whole app and takes every touch, so nothing is edited while the data comes in.
//

import UIKit

final class SyncProgressWindow {
    static let shared = SyncProgressWindow()

    /// A very short run (an empty iCloud) never flashes the screen.
    private let showDelay: TimeInterval = 0.6
    private var window: UIWindow?
    private var content: SyncProgressViewController?
    private var latest: SyncProgressDisplay?
    private var pendingShow: DispatchWorkItem?

    private init() {}

    /// Main thread only. nil hides the screen.
    func update(_ display: SyncProgressDisplay?) {
        latest = display
        guard let display else {
            pendingShow?.cancel()
            pendingShow = nil
            hide()
            return
        }
        if let content {
            content.apply(display)
            return
        }
        guard pendingShow == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingShow = nil
            if let latest = self.latest { self.show(latest) }
        }
        pendingShow = item
        DispatchQueue.main.asyncAfter(deadline: .now() + showDelay, execute: item)
    }

    private func show(_ display: SyncProgressDisplay) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let controller = SyncProgressViewController()
        let window = UIWindow(windowScene: scene)
        // Above the app; below the sync test panel (.alert + 1), so a test can still drive it.
        window.windowLevel = .alert
        window.rootViewController = controller
        window.alpha = 0
        window.isHidden = false
        controller.apply(display)
        UIView.animate(withDuration: 0.25) { window.alpha = 1 }
        self.window = window
        self.content = controller
    }

    private func hide() {
        guard let window else { return }
        self.window = nil
        self.content = nil
        UIView.animate(withDuration: 0.25, animations: { window.alpha = 0 }) { _ in
            window.isHidden = true
        }
    }
}

private final class SyncProgressViewController: UIViewController {
    private let icon = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let noteLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.gray100
        view.accessibilityViewIsModal = true

        icon.image = UIImage(systemName: "icloud.and.arrow.down")
        icon.tintColor = Colors.mainMagenta
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44, weight: .regular)

        titleLabel.font = Fonts.titleMD.font
        titleLabel.textColor = Colors.gray700
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        detailLabel.font = Fonts.textSM.font
        detailLabel.textColor = Colors.gray500
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        progressBar.progressTintColor = Colors.mainMagenta
        progressBar.trackTintColor = Colors.gray300

        spinner.color = Colors.mainMagenta
        spinner.hidesWhenStopped = true

        noteLabel.font = Fonts.textXS.font
        noteLabel.textColor = Colors.gray400
        noteLabel.textAlignment = .center
        noteLabel.numberOfLines = 0
        noteLabel.text = "sync.progress.note".localized

        let stack = UIStackView(arrangedSubviews: [icon, titleLabel, detailLabel, progressBar, spinner, noteLabel])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = Metrics.spacing3
        stack.setCustomSpacing(Metrics.spacing5, after: icon)
        stack.setCustomSpacing(Metrics.spacing5, after: detailLabel)
        stack.setCustomSpacing(Metrics.spacing5, after: spinner)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.widthAnchor.constraint(equalToConstant: 280),
            progressBar.heightAnchor.constraint(equalToConstant: 6),
        ])
        progressBar.layer.cornerRadius = 3
        progressBar.clipsToBounds = true
    }

    func apply(_ display: SyncProgressDisplay) {
        loadViewIfNeeded()
        titleLabel.text = display.title
        detailLabel.text = display.detail
        if let fraction = display.fraction {
            spinner.stopAnimating()
            progressBar.isHidden = false
            progressBar.setProgress(Float(fraction), animated: true)
        } else {
            progressBar.isHidden = true
            spinner.startAnimating()
        }
        UIAccessibility.post(notification: .layoutChanged, argument: detailLabel)
    }
}
