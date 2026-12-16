//
//  SyncTestPanel.swift
//  Finova
//
//  On-screen test panel for the Nituva Sync app only (build configuration SyncTest, compile flag
//  SYNCTEST). A small orange SYNC button floats over the app; tapping it opens a panel that runs
//  the same commands as the file channel (`SyncController`), so sync can be tested on a device whose
//  app folder a script cannot reach (for example this app running on a Mac).
//
//  The panel shows a row fingerprint: two devices with the same fingerprint hold the same rows.
//

#if SYNCTEST
import FirebaseAppCheck
import FirebaseCore
import UIKit

final class SyncTestPanel {
    static let shared = SyncTestPanel()
    private var window: PassThroughWindow?

    private init() {}

    func install(in scene: UIWindowScene) {
        guard window == nil else { return }
        let window = PassThroughWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        let root = SyncTestButtonViewController()
        window.rootViewController = root
        window.isHidden = false
        self.window = window
    }
}

/// Lets touches through everywhere except on its own controls.
private final class PassThroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        if view === rootViewController?.view { return nil }
        return view
    }
}

private final class SyncTestButtonViewController: UIViewController {
    private let button = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        button.setTitle("SYNC", for: .normal)
        button.titleLabel?.font = .boldSystemFont(ofSize: 13)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = UIColor(red: 1, green: 0.55, blue: 0, alpha: 1)
        button.layer.cornerRadius = 22
        button.accessibilityIdentifier = "syncTestButton"
        button.accessibilityLabel = "Sync test panel"
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(openPanel), for: .touchUpInside)
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 56),
            button.heightAnchor.constraint(equalToConstant: 44),
            button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            button.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ])
    }

    @objc private func openPanel() {
        let panel = UINavigationController(rootViewController: SyncTestPanelViewController())
        panel.modalPresentationStyle = .formSheet
        present(panel, animated: true)
    }
}

private final class SyncTestPanelViewController: UIViewController, UITextFieldDelegate {
    private let summaryLabel = UILabel()
    private let resultLabel = UILabel()
    private let commandField = UITextField()
    private let scroll = UIScrollView()

    private let quickCommands = ["enable", "sync-now", "report", "dump", "cloud-dump", "confirm-deletes",
                                 "pause", "resume", "disable", "seed-demo", "wipe-local",
                                 // Both clouds at once (2026-12-11)
                                 "places", "connect?place=drive", "connect?place=icloud",
                                 "cloud-dump?place=drive", "fail?place=icloud&kind=rateLimited",
                                 "fail?place=icloud&kind=none"]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Sync test"
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self,
                                                            action: #selector(close))

        for label in [summaryLabel, resultLabel] {
            label.numberOfLines = 0
            label.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        }
        summaryLabel.accessibilityIdentifier = "syncTestSummary"
        resultLabel.accessibilityIdentifier = "syncTestResult"
        resultLabel.textColor = .secondaryLabel

        commandField.placeholder = "command, e.g. edit?table=…&uuid=…&field=…&value=…"
        commandField.borderStyle = .roundedRect
        commandField.autocapitalizationType = .none
        commandField.autocorrectionType = .no
        commandField.returnKeyType = .go
        commandField.delegate = self
        commandField.accessibilityIdentifier = "syncTestCommand"
        // A bar above the keyboard with a button that closes the keyboard.
        let bar = UIToolbar()
        bar.items = [UIBarButtonItem(systemItem: .flexibleSpace),
                     UIBarButtonItem(title: "Hide keyboard", primaryAction: UIAction { [weak self] _ in
                         self?.view.endEditing(true)
                     })]
        bar.sizeToFit()
        commandField.inputAccessoryView = bar

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 8
        for pair in stride(from: 0, to: quickCommands.count, by: 2) {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 8
            for command in quickCommands[pair..<min(pair + 2, quickCommands.count)] {
                var config = UIButton.Configuration.tinted()
                config.title = command
                let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                    self?.run(command)
                })
                button.accessibilityIdentifier = "syncTest-\(command)"
                row.addArrangedSubview(button)
            }
            grid.addArrangedSubview(row)
        }

        var runConfig = UIButton.Configuration.filled()
        runConfig.title = "Run command"
        let runButton = UIButton(configuration: runConfig, primaryAction: UIAction { [weak self] _ in
            self?.runTyped()
        })
        runButton.accessibilityIdentifier = "syncTestRun"

        // App Check: this test app uses the debug provider; its token goes in the Firebase console
        // (App Check → apps → Manage debug tokens) once per install.
        var tokenConfig = UIButton.Configuration.tinted()
        tokenConfig.title = "Copy App Check debug token"
        let tokenButton = UIButton(configuration: tokenConfig, primaryAction: UIAction { [weak self] _ in
            guard let app = FirebaseApp.app(), let token = AppCheckDebugProvider(app: app)?.localDebugToken() else {
                self?.resultLabel.text = "App Check: no Firebase app"
                return
            }
            UIPasteboard.general.string = token
            self?.resultLabel.text = "App Check debug token copied:\n\(token)"
            self?.showResult()
        })
        tokenButton.accessibilityIdentifier = "syncTestAppCheckToken"

        let stack = UIStackView(arrangedSubviews: [summaryLabel, grid, tokenButton, commandField, runButton, resultLabel])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        // A tap on the panel outside the field also closes the keyboard.
        let tap = UITapGestureRecognizer(target: self, action: #selector(hideKeyboard))
        tap.cancelsTouchesInView = false
        scroll.addGestureRecognizer(tap)
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
        ])
        refresh()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        runTyped()
        return true
    }

    private func runTyped() {
        let text = (commandField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        run(text)
    }

    private func run(_ command: String) {
        resultLabel.text = "\(command): running…"
        SyncController.shared.perform(command: command) { [weak self] ok, message in
            self?.resultLabel.text = "\(command): \(ok ? "OK" : "FAILED") — \(message)"
            self?.refresh()
            self?.showResult()
        }
    }

    private func refresh() {
        SyncController.shared.summary { [weak self] text in self?.summaryLabel.text = text }
    }

    /// Scrolls so the result is in view (above the keyboard when it is open).
    private func showResult() {
        view.layoutIfNeeded()
        scroll.scrollRectToVisible(resultLabel.convert(resultLabel.bounds, to: scroll), animated: true)
    }

    @objc private func hideKeyboard() {
        view.endEditing(true)
    }

    @objc private func close() {
        dismiss(animated: true)
    }
}
#endif
