//
//  SyncProgressWindow.swift
//  Finova
//
//  The full first-sync progress screen: "Bringing your data from iCloud… 1,200 of 2,347".
//  It covers the whole app and takes every touch, so nothing is edited while the data comes in.
//

import SwiftUI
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
    private let hero = SyncCloudHero()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let countModel = SyncCountModel()
    private lazy var countHost = UIHostingController(rootView: SyncCountText(model: countModel))
    private let progressBar = SyncProgressBar()
    private let noteLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.gray100
        view.accessibilityViewIsModal = true

        titleLabel.font = Fonts.titleMD.font
        titleLabel.textColor = Colors.gray700
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        detailLabel.font = Fonts.textSM.font
        detailLabel.textColor = Colors.gray500
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        noteLabel.font = Fonts.textXS.font
        noteLabel.textColor = Colors.gray400
        noteLabel.textAlignment = .center
        noteLabel.numberOfLines = 0
        noteLabel.text = "sync.progress.note".localized

        addChild(countHost)
        countHost.view.backgroundColor = .clear
        countHost.sizingOptions = .intrinsicContentSize
        countHost.view.isAccessibilityElement = true
        countHost.view.accessibilityTraits = .updatesFrequently
        countHost.view.isHidden = true

        let stack = UIStackView(arrangedSubviews: [hero, titleLabel, detailLabel, countHost.view, progressBar, noteLabel])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = Metrics.spacing3
        stack.setCustomSpacing(Metrics.spacing6, after: hero)
        stack.setCustomSpacing(Metrics.spacing5, after: detailLabel)
        stack.setCustomSpacing(Metrics.spacing5, after: countHost.view)
        stack.setCustomSpacing(Metrics.spacing5, after: progressBar)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.widthAnchor.constraint(equalToConstant: 280),
            hero.heightAnchor.constraint(equalToConstant: 132),
            progressBar.heightAnchor.constraint(equalToConstant: 8),
        ])
        countHost.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hero.startAnimating()
        progressBar.startAnimating()
    }

    func apply(_ display: SyncProgressDisplay) {
        loadViewIfNeeded()
        let titleChanged = titleLabel.text != display.title
        if titleChanged {
            titleLabel.fade(to: display.title)
        }
        if let count = display.count {
            // Only the count's digits roll (like the balance on the day slider); the words and the
            // total stay still.
            detailLabel.isHidden = true
            countHost.view.isHidden = false
            let wordsChanged = countModel.prefix != display.countPrefix || countModel.suffix != display.countSuffix
            countModel.prefix = display.countPrefix
            countModel.suffix = display.countSuffix
            if wordsChanged || UIAccessibility.isReduceMotionEnabled {
                countModel.count = count
            } else {
                withAnimation(.snappy(duration: 0.3)) { countModel.count = count }
            }
            countHost.view.accessibilityLabel = display.detail
        } else {
            countHost.view.isHidden = true
            detailLabel.isHidden = false
            if detailLabel.text != display.detail { detailLabel.fade(to: display.detail) }
        }
        progressBar.setFraction(display.fraction)
        if titleChanged {
            UIAccessibility.post(notification: .layoutChanged, argument: titleLabel)
        }
    }
}

/// The changing count inside "1,234 of 5,381" / "1,234 items received".
private final class SyncCountModel: ObservableObject {
    @Published var prefix = ""
    @Published var count = 0
    @Published var suffix = ""
}

private struct SyncCountText: View {
    @ObservedObject var model: SyncCountModel

    var body: some View {
        HStack(spacing: 0) {
            Text(model.prefix)
            Text(SyncProgressPresenter.number(model.count))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(model.count)))
            Text(model.suffix)
        }
        .font(Font(Fonts.textSM.font))
        .foregroundColor(Color(Colors.gray500))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity)
    }
}

private extension UILabel {
    func fade(to text: String) {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = 0.25
        layer.add(transition, forKey: "text")
        self.text = text
    }
}

/// The cloud at the top: a breathing magenta glow, a comet ring that orbits the cloud, and the
/// cloud's arrow bouncing down. Everything stays still with Reduce Motion on.
private final class SyncCloudHero: UIView {
    private let glow = CAGradientLayer()
    private let track = CAShapeLayer()
    private let comet = CAShapeLayer()
    private let cometHead = CAShapeLayer()
    private let orbit = CALayer()
    private let icon = UIImageView()
    private let ringSize: CGFloat = 112

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false

        glow.type = .radial
        glow.colors = [Colors.mainMagenta.withAlphaComponent(0.28).cgColor,
                       Colors.mainMagenta.withAlphaComponent(0.08).cgColor,
                       Colors.mainMagenta.withAlphaComponent(0).cgColor]
        glow.locations = [0, 0.55, 1]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glow)

        track.fillColor = UIColor.clear.cgColor
        track.strokeColor = Colors.mainMagenta.withAlphaComponent(0.12).cgColor
        track.lineWidth = 2
        layer.addSublayer(track)

        comet.fillColor = UIColor.clear.cgColor
        comet.strokeColor = Colors.mainMagenta.cgColor
        comet.lineWidth = 2.5
        comet.lineCap = .round
        comet.strokeStart = 0
        comet.strokeEnd = 0.22
        cometHead.fillColor = Colors.mainMagenta.cgColor
        cometHead.shadowColor = Colors.mainMagenta.cgColor
        cometHead.shadowOpacity = 0.9
        cometHead.shadowRadius = 4
        cometHead.shadowOffset = .zero
        orbit.addSublayer(comet)
        orbit.addSublayer(cometHead)
        layer.addSublayer(orbit)

        icon.image = UIImage(systemName: "icloud.and.arrow.down")
        icon.tintColor = Colors.mainMagenta
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44, weight: .regular)
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let glowSize = ringSize * 1.7
        glow.frame = CGRect(x: center.x - glowSize / 2, y: center.y - glowSize / 2, width: glowSize, height: glowSize)

        let ringRect = CGRect(x: center.x - ringSize / 2, y: center.y - ringSize / 2, width: ringSize, height: ringSize)
        orbit.frame = ringRect
        let local = CGRect(origin: .zero, size: ringRect.size)
        track.frame = ringRect
        track.path = UIBezierPath(ovalIn: local).cgPath
        let circle = UIBezierPath(arcCenter: CGPoint(x: local.midX, y: local.midY), radius: ringSize / 2,
                                  startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true)
        comet.frame = local
        comet.path = circle.cgPath
        // The head sits where the comet's stroke ends (22 % of the way round).
        let headAngle = -CGFloat.pi / 2 + 0.22 * 2 * .pi
        let head = CGPoint(x: local.midX + cos(headAngle) * ringSize / 2, y: local.midY + sin(headAngle) * ringSize / 2)
        cometHead.path = UIBezierPath(ovalIn: CGRect(x: head.x - 3, y: head.y - 3, width: 6, height: 6)).cgPath
    }

    func startAnimating() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.toValue = Double.pi * 2
        spin.duration = 1.8
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        orbit.add(spin, forKey: "spin")

        // The comet's tail stretches and shrinks as it goes round.
        let tail = CABasicAnimation(keyPath: "strokeStart")
        tail.fromValue = 0.16
        tail.toValue = 0
        tail.duration = 0.9
        tail.autoreverses = true
        tail.repeatCount = .infinity
        tail.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        tail.isRemovedOnCompletion = false
        comet.add(tail, forKey: "tail")

        let breathe = CAAnimationGroup()
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.86
        scale.toValue = 1.08
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55
        fade.toValue = 1
        breathe.animations = [scale, fade]
        breathe.duration = 1.6
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breathe.isRemovedOnCompletion = false
        glow.add(breathe, forKey: "breathe")

        if #available(iOS 18.0, *) {
            icon.addSymbolEffect(.bounce.down.byLayer, options: .repeat(.periodic(delay: 0.7)))
        } else {
            icon.addSymbolEffect(.pulse.byLayer, options: .repeating)
        }
    }
}

/// A rounded bar with a magenta gradient fill that springs to each new value and a light sheen
/// that sweeps across it. With no total yet it shows a gliding segment instead.
private final class SyncProgressBar: UIView {
    private let fill = CAGradientLayer()
    private let sheen = CAGradientLayer()
    private var fraction: Double?
    private var animating = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Colors.gray300
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently

        fill.colors = [Colors.mainMagenta.withAlphaComponent(0.75).cgColor, Colors.mainMagenta.cgColor]
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.masksToBounds = true
        layer.addSublayer(fill)

        sheen.colors = [UIColor.white.withAlphaComponent(0).cgColor,
                        UIColor.white.withAlphaComponent(0.55).cgColor,
                        UIColor.white.withAlphaComponent(0).cgColor]
        sheen.startPoint = CGPoint(x: 0, y: 0.5)
        sheen.endPoint = CGPoint(x: 1, y: 0.5)
        sheen.locations = [-0.6, -0.3, 0]
        fill.addSublayer(sheen)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        fill.cornerRadius = bounds.height / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutFill()
        CATransaction.commit()
    }

    func startAnimating() {
        animating = true
        restartLoops()
    }

    func setFraction(_ value: Double?) {
        let wasIndeterminate = fraction == nil
        fraction = value.map { min(1, max(0, $0)) }
        accessibilityValue = fraction.map { "\(Int($0 * 100))%" }
        if wasIndeterminate != (fraction == nil) { restartLoops() }
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.45)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1))
        layoutFill()
        CATransaction.commit()
    }

    private func layoutFill() {
        let width = bounds.width
        if let fraction {
            fill.frame = CGRect(x: 0, y: 0, width: max(bounds.height, width * fraction), height: bounds.height)
        } else {
            fill.frame = CGRect(x: 0, y: 0, width: width * 0.32, height: bounds.height)
        }
        sheen.frame = fill.bounds
    }

    private func restartLoops() {
        fill.removeAnimation(forKey: "glide")
        sheen.removeAnimation(forKey: "sweep")
        guard animating, !UIAccessibility.isReduceMotionEnabled else { return }

        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.6, -0.3, 0]
        sweep.toValue = [1, 1.3, 1.6]
        sweep.duration = 1.4
        sweep.repeatCount = .infinity
        sweep.isRemovedOnCompletion = false
        sheen.add(sweep, forKey: "sweep")

        if fraction == nil {
            // No total yet: the segment glides from edge to edge.
            let glide = CABasicAnimation(keyPath: "transform.translation.x")
            glide.fromValue = -bounds.width * 0.32
            glide.toValue = bounds.width
            glide.duration = 1.3
            glide.repeatCount = .infinity
            glide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glide.isRemovedOnCompletion = false
            fill.add(glide, forKey: "glide")
        }
    }
}
