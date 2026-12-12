//
//  SyncToastWindow.swift
//  Finova
//
//  The small "Syncing…" pill at the top of the screen, back from the old sync toast but on clear
//  glass like the header buttons (Arthur, 2026-12-10). Only the pill itself takes a touch: a tap
//  opens Settings → Sync, which shows each cloud's progress (Arthur, 2026-12-11). Every other touch
//  goes through to the app below. `SyncToastTracker` decides when it shows.
//

import UIKit

final class SyncToastWindow {
    static let shared = SyncToastWindow()

    private var window: PassThroughWindow?
    private var pill: SyncToastPill?
    private var hideTimer: Timer?
    /// Opens Settings → Sync. Set by the app once a session is open; nil means the pill takes no touch.
    var onTap: (() -> Void)?

    private init() {}

    @objc private func pillTapped() {
        onTap?()
    }

    /// Main thread only.
    func show(_ state: SyncToastState) {
        hideTimer?.invalidate()
        hideTimer = nil
        let pill = self.pill ?? makePill()
        guard let pill else { return }
        pill.apply(state)
        switch state {
        case .syncing: break
        case .synced: hide(after: 2)
        case .failed: hide(after: 4)
        case .problem: hide(after: 6)
        }
    }

    /// Hides the toast now, with no message. Main thread only.
    func dismiss() {
        hideTimer?.invalidate()
        hide(after: 0)
    }

    private func hide(after seconds: TimeInterval) {
        hideTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, let window = self.window, let pill = self.pill else { return }
            self.window = nil
            self.pill = nil
            UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseInOut) {
                pill.alpha = 0
                pill.transform = CGAffineTransform(translationX: 0, y: -15)
            } completion: { _ in
                window.isHidden = true
            }
        }
    }

    private func makePill() -> SyncToastPill? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return nil }
        let window = PassThroughWindow(windowScene: scene)
        // Above the app, below the full progress screen (.alert).
        window.windowLevel = .statusBar
        let root = UIViewController()
        root.view.backgroundColor = .clear
        window.rootViewController = root
        window.isHidden = false

        let pill = SyncToastPill()
        root.view.addSubview(pill)
        pill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(pillTapped)))
        window.tappable = { [weak self, weak pill] in self?.onTap == nil ? nil : pill }
        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: root.view.leadingAnchor, constant: Metrics.spacing4),
            pill.topAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing2),
        ])
        pill.alpha = 0
        pill.transform = CGAffineTransform(translationX: 0, y: -15)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.5) {
            pill.alpha = 1
            pill.transform = .identity
        }
        self.window = window
        self.pill = pill
        return pill
    }
}

/// A window that lets every touch through to the app below, except a touch on the pill when
/// tapping it does something.
private final class PassThroughWindow: UIWindow {
    var tappable: () -> UIView? = { nil }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let view = tappable(), !view.isHidden, view.alpha > 0.01 else { return nil }
        return view.bounds.contains(view.convert(point, from: self)) ? view : nil
    }
}

/// Internal (not private) so the screenshot test can draw it on the Sync screen.
final class SyncToastPill: UIView {
    private let background: UIVisualEffectView
    private let icon = UIImageView()
    private let label = UILabel()

    init() {
        if #available(iOS 26.0, *) {
            // Not interactive: the toast takes no touches (an interactive glass would).
            // Regular glass with a tint: clear glass let busy rows show through the text.
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = SyncToastPill.glassTint
            background = UIVisualEffectView(effect: glass)
        } else {
            background = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
            background.contentView.backgroundColor = SyncToastPill.fallbackTint
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        // Takes a tap only through its window (see PassThroughWindow): the glass is not interactive.
        isUserInteractionEnabled = true
        background.isUserInteractionEnabled = false

        background.translatesAutoresizingMaskIntoConstraints = false
        background.clipsToBounds = true
        // Dark mode: the 1pt light edge of the sheets, so the toast does not melt into a dark page.
        background.applyDarkCardEdge()
        addSubview(background)
        background.pinToSuperview()

        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        label.font = Fonts.textSM.font
        label.adjustsFontForContentSizeCategory = true
        // A problem toast is a sentence: it wraps instead of running off the screen.
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.spacing = Metrics.spacing2
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.contentView.topAnchor, constant: Metrics.spacing2),
            stack.bottomAnchor.constraint(equalTo: background.contentView.bottomAnchor, constant: -Metrics.spacing2),
            stack.leadingAnchor.constraint(equalTo: background.contentView.leadingAnchor, constant: Metrics.spacing3),
            stack.trailingAnchor.constraint(equalTo: background.contentView.trailingAnchor, constant: -Metrics.spacing3),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])
        isAccessibilityElement = true
        accessibilityTraits = [.updatesFrequently, .button]
        accessibilityHint = "sync.toast.openHint".localized
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Light: white at 60%, as before. Dark: the sheet colour at 90%. Behind the toast in dark mode
    /// are light text and magenta amounts, and a 60% dark tint let them show through the toast text.
    static let glassTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? Colors.sheetSurface.resolvedColor(with: traits).withAlphaComponent(0.9)
            : UIColor.systemBackground.resolvedColor(with: traits).withAlphaComponent(0.6)
    }
    /// The same fix before iOS 26 (blur only): no extra tint in light, the sheet colour in dark.
    static let fallbackTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? Colors.sheetSurface.resolvedColor(with: traits).withAlphaComponent(0.7)
            : .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.layer.cornerRadius = min(bounds.height / 2, 22)
    }

    func apply(_ state: SyncToastState) {
        icon.layer.removeAnimation(forKey: "spin")
        let color: UIColor
        switch state {
        case .syncing:
            icon.image = UIImage(systemName: "arrow.triangle.2.circlepath")
            label.text = "sync.toast.syncing".localized
            color = Colors.mainMagenta
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.toValue = Double.pi * 2
            spin.duration = 1.5
            spin.repeatCount = .infinity
            icon.layer.add(spin, forKey: "spin")
        case .synced:
            icon.image = UIImage(systemName: "checkmark.icloud")
            label.text = "sync.toast.synced".localized
            color = Colors.mainGreen
        case .failed:
            icon.image = UIImage(systemName: "exclamationmark.icloud")
            label.text = "sync.toast.error".localized
            color = Colors.mainRed
        case .problem(let text):
            icon.image = UIImage(systemName: "exclamationmark.icloud")
            label.text = text
            color = Colors.mainRed
        }
        icon.tintColor = color
        // A problem is a sentence to read: red text on the dark glass of dark mode was hard to
        // read, so it uses the system text color (adapts to light and dark); the red icon marks it.
        switch state {
        case .problem, .failed: label.textColor = .label
        default: label.textColor = color
        }
        accessibilityLabel = label.text
        UIAccessibility.post(notification: .announcement, argument: label.text)
    }
}
