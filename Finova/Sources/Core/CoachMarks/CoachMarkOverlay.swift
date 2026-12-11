//
//  CoachMarkOverlay.swift
//  Finova
//

import UIKit

/// Where the bubble goes. Pure, so small screens and the keyboard can be tested with numbers.
enum CoachMarkLayout {
    static let gap = Metrics.spacing3
    static let margin = Metrics.spacing4
    static let maxBubbleWidth: CGFloat = 400

    /// `nil` means the bubble should hide: the keyboard is up and no spot leaves the form usable. It
    /// reappears when the keyboard goes down.
    static func bubbleFrame(
        size: CGSize, hole: CGRect?, bounds: CGRect, safeArea: UIEdgeInsets, keyboardTop: CGFloat?,
        mayCoverHole: Bool = true
    ) -> CGRect? {
        let x = (bounds.width - size.width) / 2
        let top = bounds.minY + safeArea.top + margin
        let bottom = (keyboardTop ?? (bounds.maxY - safeArea.bottom)) - margin

        guard let hole else {
            let centeredY = top + max(0, (bottom - top - size.height) / 2)
            return CGRect(x: x, y: centeredY, width: size.width, height: size.height)
        }

        let roomBelow = bottom - (hole.maxY + gap)
        let roomAbove = (hole.minY - gap) - top

        if roomBelow >= size.height {
            return CGRect(x: x, y: hole.maxY + gap, width: size.width, height: size.height)
        }
        if roomAbove >= size.height {
            return CGRect(x: x, y: hole.minY - gap - size.height, width: size.width, height: size.height)
        }
        // A hole taller than the free space, such as a full sheet. Over the sheet's header is the
        // least harmful place, but not while the user is typing into it.
        return keyboardTop == nil && mayCoverHole
            ? CGRect(x: x, y: top, width: size.width, height: size.height)
            : nil
    }

    /// The card lies on the hole, so the part of the target under it cannot be touched.
    static func covers(_ card: CGRect?, hole: CGRect?) -> Bool {
        guard let card, let hole else { return false }
        return card.intersects(hole)
    }
}

/// The card with the message and the way out.
final class CoachMarkBubbleView: UIView {
    var onNext: (() -> Void)?
    var onStop: (() -> Void)?

    /// Tells the user the next move is theirs, on a step that waits for a real tap.
    private let yourTurnLabel: InsetLabel = {
        let label = InsetLabel()
        label.font = Fonts.textXS.font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = Colors.accentText
        label.backgroundColor = Colors.mainMagenta.withAlphaComponent(0.12)
        label.layer.cornerRadius = CornerRadius.medium
        label.layer.masksToBounds = true
        label.numberOfLines = 1
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()

    private lazy var yourTurnRow: UIStackView = {
        let row = UIStackView(arrangedSubviews: [yourTurnLabel, UIView()])
        row.axis = .horizontal
        return row
    }()

    private let captionLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = Colors.accentText
        label.numberOfLines = 0
        return label
    }()

    private let messageLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        return label
    }()

    private static let buttonSpacing = Metrics.spacing2

    private lazy var stopButton = makeButton(
        background: Colors.gray200, foreground: Colors.gray600, action: #selector(stopTapped))
    private lazy var nextButton = makeButton(
        background: Colors.accentFill, foreground: Colors.textOnColor, action: #selector(nextTapped))

    private let buttonSpacer: UIView = {
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return spacer
    }()

    private lazy var buttonStack: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [stopButton, buttonSpacer, nextButton])
        stack.axis = .horizontal
        stack.spacing = Self.buttonSpacing
        stack.alignment = .center
        return stack
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Colors.gray100
        layer.cornerRadius = CornerRadius.extraLarge
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)

        let stack = UIStackView(arrangedSubviews: [yourTurnRow, captionLabel, messageLabel, buttonStack])
        stack.axis = .vertical
        stack.spacing = Metrics.spacing2
        stack.setCustomSpacing(Metrics.spacing3, after: messageLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.spacing4),
        ])

        // Past this the card would not fit next to the thing it points at. The words wrap freely up
        // to here, and the buttons drop onto their own lines when one row cannot hold them.
        maximumContentSizeCategory = .accessibilityMedium
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Not the shared `Button`: its height is fixed at 48, which clips a title that wraps at large
    /// text, and this card needs a smaller one. The tokens are the same.
    private func makeButton(
        background: UIColor, foreground: UIColor, action: Selector
    ) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = background
        configuration.baseForegroundColor = foreground
        configuration.background.cornerRadius = CornerRadius.large
        configuration.cornerStyle = .fixed
        configuration.titleLineBreakMode = .byClipping
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: Metrics.spacing2, leading: Metrics.spacing3, bottom: Metrics.spacing2,
            trailing: Metrics.spacing3)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = Fonts.buttonSM.font
            return attributes
        }

        let button = UIButton(configuration: configuration)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 1
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    struct Content: Equatable {
        var caption: String
        var message: String
        var nextTitle: String?
        /// The one way out. nil on a guide's last note, where Done is already the way out.
        var stopTitle: String?
        /// The badge text on a step that waits for the user's own tap. nil on a note.
        var yourTurn: String? = nil
    }

    func configure(_ content: Content) {
        captionLabel.text = content.caption
        messageLabel.text = content.message
        yourTurnLabel.text = content.yourTurn
        yourTurnRow.isHidden = content.yourTurn == nil
        setTitle(content.nextTitle, of: nextButton)
        setTitle(content.stopTitle, of: stopButton)
    }

    var isYourTurnVisible: Bool { !yourTurnRow.isHidden }
    var nextButtonTitle: String? { nextButton.isHidden ? nil : nextButton.configuration?.title }
    /// What the card says, so the overlay knows when it has to measure the card again.
    var contentKey: String {
        [captionLabel.text, messageLabel.text, yourTurnLabel.text].map { $0 ?? "" }.joined(separator: "|")
    }

    private func setTitle(_ title: String?, of button: UIButton) {
        // Shown first, and applied now: a button that was hidden when its title changed keeps the
        // old empty size until something lays it out again, and the card reads as a blank pill.
        // No change, no layout: the overlay calls this from its own layout pass.
        guard button.isHidden != (title == nil) || button.configuration?.title != title else { return }
        button.isHidden = title == nil
        button.configuration?.title = title
        button.updateConfiguration()
        button.invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// Takes each button's single-line width: a button already squeezed into a row reports the
    /// squeezed width, and the row then looks as if it fits. The margin keeps a near fit from clipping.
    static func fitsOneRow(buttonWidths: [CGFloat], width: CGFloat) -> Bool {
        let spacing = buttonSpacing * CGFloat(max(0, buttonWidths.count - 1))
        return buttonWidths.reduce(0, +) + spacing + Metrics.spacing4 <= width
    }

    /// One row when the titles fit it. pt-BR on a narrow phone, or large text, stacks them instead.
    private func updateButtonLayout(textWidth: CGFloat) {
        let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let widths = [stopButton, nextButton]
            .filter { !$0.isHidden }
            .map { ceil($0.sizeThatFits(unlimited).width) }
        let fitsOneRow = Self.fitsOneRow(buttonWidths: widths, width: textWidth)

        buttonStack.axis = fitsOneRow ? .horizontal : .vertical
        buttonStack.alignment = fitsOneRow ? .center : .fill
        buttonSpacer.isHidden = !fitsOneRow
    }

    /// The Next slot on an action step, where it is empty unless the card has to be put away by hand.
    func setNextTitle(_ title: String?) {
        setTitle(title, of: nextButton)
    }

    func fittingSize(width: CGFloat) -> CGSize {
        // Without this the labels wrap for their old width, and the card is measured too tall.
        let textWidth = width - 2 * Metrics.spacing4
        captionLabel.preferredMaxLayoutWidth = textWidth
        messageLabel.preferredMaxLayoutWidth = textWidth
        updateButtonLayout(textWidth: textWidth)
        // The frame often stays the same between two steps, so nothing else would lay the row out.
        layoutIfNeeded()
        let size = systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        return CGSize(width: width, height: ceil(size.height))
    }

    @objc private func nextTapped() { onNext?() }
    @objc private func stopTapped() { onStop?() }
}

/// A label with room around its text, for the badge.
private final class InsetLabel: UILabel {
    private let insets = UIEdgeInsets(
        top: Metrics.spacing1, left: Metrics.spacing2, bottom: Metrics.spacing1, right: Metrics.spacing2)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(
            width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitted = super.sizeThatFits(size)
        return CGSize(
            width: fitted.width + insets.left + insets.right,
            height: fitted.height + insets.top + insets.bottom)
    }
}

/// The dim layer, the hole, and the rule for who gets a touch.
final class CoachMarkOverlayView: UIView {
    let bubble = CoachMarkBubbleView()
    /// Called on a tap on the dim layer. It never does anything but put a keyboard away.
    var onDimTapped: (() -> Void)?

    private let dimLayer = CAShapeLayer()
    private let ringLayer = CAShapeLayer()

    /// In window coordinates, padded. nil is a centred card.
    private(set) var hole: CGRect?
    private(set) var isHoleTouchable = false
    /// The whole form around the hole, in window coordinates. Its touches reach the app as well.
    private(set) var touchArea: CGRect?
    /// The step waits for the user's own tap on the target, so the card must never stay on it.
    private(set) var waitsForTap = false
    /// The old step has ended and the next has not landed. Every touch goes through meanwhile: the
    /// user's first tap on the next control can come before its mark does, and must not be lost.
    private(set) var isBetweenSteps = false
    /// A sheet step: no ring and no dim, only the card. The touch rule does not change.
    private(set) var isPlain = false
    var isDimVisible: Bool { !isPlain }
    /// A plain step's card with no free space is centred over the sheet. "Got it" clears it for the
    /// rest of the step, so the card never stays on top of the controls.
    private(set) var isCardDismissed = false
    /// What the last measure found for an action step: does the card cover its target? Kept so a
    /// layout pass does not take Got it off and put it back. Each change asks for one more layout pass,
    /// and the loop never ends.
    private var coverMeasure: (key: CoverKey, covers: Bool)?
    private struct CoverKey: Equatable {
        var hole: CGRect?, bounds: CGRect, keyboardTop: CGFloat?, safeArea: UIEdgeInsets, content: String
    }
    var isRingVisible: Bool { !ringLayer.isHidden }
    /// The ring beats on a step that waits for the user's tap, so the eye finds what to press.
    var isRingPulsing: Bool { ringLayer.animation(forKey: Self.pulseKey) != nil }
    private static let pulseKey = "pulse"
    private static let ringWidth: CGFloat = 2
    private var keyboardTop: CGFloat?
    private var cornerRadius: CGFloat = 0

    /// False while hidden, so a mark on its way out can never eat a touch.
    var isActive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        dimLayer.fillColor = UIColor.black.withAlphaComponent(0.62).cgColor
        dimLayer.fillRule = .evenOdd
        layer.addSublayer(dimLayer)

        ringLayer.fillColor = UIColor.clear.cgColor
        ringLayer.strokeColor = Colors.mainMagenta.cgColor
        ringLayer.lineWidth = Self.ringWidth
        layer.addSublayer(ringLayer)

        addSubview(bubble)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dimTapped)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The whole touch rule. Returning nil here lets the touch fall through to the app's own window,
    /// where normal hit testing runs, so the target behaves exactly as it does with no overlay. That
    /// includes the interactive glass controls, which only work through a real hit test.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isActive, !isBetweenSteps else { return nil }
        if !bubble.isHidden, bubble.frame.contains(point) {
            return bubble.hitTest(convert(point, to: bubble), with: event) ?? bubble
        }
        if isHoleTouchable, let hole, hole.contains(point) { return nil }
        if isHoleTouchable, let touchArea, touchArea.contains(point) { return nil }
        return self
    }

    /// Updates the hole. `animated` is for moving between targets; following a target that moves by
    /// itself is not animated, because it is already moving.
    func show(
        hole newHole: CGRect?, touchable: Bool, keyboardTop: CGFloat?, animated: Bool,
        plain: Bool = false, pulsing: Bool = false, area: CGRect? = nil, waitsForTap: Bool = false
    ) {
        let padded = newHole?.insetBy(dx: -Metrics.spacing1 - 2, dy: -Metrics.spacing1 - 2)
        let isRound = padded.map { abs($0.width - $0.height) < 8 } ?? false

        hole = padded
        isHoleTouchable = touchable
        touchArea = area
        self.waitsForTap = waitsForTap
        isBetweenSteps = false
        isPlain = plain
        self.keyboardTop = keyboardTop
        cornerRadius = isRound ? (padded?.height ?? 0) / 2 : CornerRadius.extraLarge

        let dimPath = path(hole: padded)
        let ringPath = padded.map {
            UIBezierPath(roundedRect: $0, cornerRadius: cornerRadius).cgPath
        }
        let shouldAnimate = animated && !UIAccessibility.isReduceMotionEnabled

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shouldAnimate {
            animatePath(of: dimLayer, to: dimPath)
            if let ringPath { animatePath(of: ringLayer, to: ringPath) }
            if dimLayer.opacity != (plain ? 0 : 1) { animateDimOpacity(to: plain ? 0 : 1) }
        }
        dimLayer.path = dimPath
        dimLayer.opacity = plain ? 0 : 1
        ringLayer.path = ringPath
        ringLayer.isHidden = padded == nil || plain
        CATransaction.commit()
        updatePulse(pulsing && !ringLayer.isHidden)

        layoutBubble(animated: shouldAnimate)
    }

    /// With Reduce Motion the ring does not move. It is drawn thicker instead, so it still stands out.
    private func updatePulse(_ pulsing: Bool) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.lineWidth = pulsing && reduceMotion ? Self.ringWidth * 2 : Self.ringWidth
        CATransaction.commit()

        guard pulsing, !reduceMotion else {
            ringLayer.removeAnimation(forKey: Self.pulseKey)
            return
        }
        guard ringLayer.animation(forKey: Self.pulseKey) == nil else { return }
        let width = CABasicAnimation(keyPath: "lineWidth")
        width.fromValue = Self.ringWidth
        width.toValue = Self.ringWidth * 3
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0.45
        let pulse = CAAnimationGroup()
        pulse.animations = [width, fade]
        pulse.duration = 0.75
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Kept while the app is in the background, so the beat is still there on return.
        pulse.isRemovedOnCompletion = false
        ringLayer.add(pulse, forKey: Self.pulseKey)
    }

    func dismissCard() {
        isCardDismissed = true
        layoutBubble(animated: false)
    }

    func resetCard() {
        isCardDismissed = false
    }

    /// Between two steps: the old message goes at once, and touches go through until the next lands.
    func prepareForNextStep() {
        isBetweenSteps = true
        ringLayer.isHidden = true
        ringLayer.removeAnimation(forKey: Self.pulseKey)
        UIView.animate(withDuration: 0.15) { self.bubble.alpha = 0 }
    }

    private func path(hole: CGRect?) -> CGPath {
        let path = UIBezierPath(rect: bounds)
        // A zero-size hole rather than none: the two paths must have the same shape to animate.
        let rect = hole ?? CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
        path.append(UIBezierPath(roundedRect: rect, cornerRadius: hole == nil ? 0 : cornerRadius))
        return path.cgPath
    }

    private func animatePath(of layer: CAShapeLayer, to path: CGPath) {
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = layer.presentation()?.path ?? layer.path
        animation.toValue = path
        animation.duration = 0.35
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "path")
    }

    private func animateDimOpacity(to value: Float) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = dimLayer.presentation()?.opacity ?? dimLayer.opacity
        animation.toValue = value
        animation.duration = 0.35
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dimLayer.add(animation, forKey: "opacity")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dimLayer.frame = bounds
        ringLayer.frame = bounds
        dimLayer.path = path(hole: hole)
        layoutBubble(animated: false)
    }

    func layoutBubble(animated: Bool) {
        let width = min(
            bounds.width - 2 * CoachMarkLayout.margin - safeAreaInsets.left - safeAreaInsets.right,
            CoachMarkLayout.maxBubbleWidth)
        guard width > 0 else { return }

        let coverKey = CoverKey(
            hole: hole, bounds: bounds, keyboardTop: keyboardTop, safeArea: safeAreaInsets,
            content: bubble.contentKey)
        let knownCover = coverMeasure?.key == coverKey ? coverMeasure?.covers : nil
        // Measured without Got it first: it is only added below when the card has to sit on the target.
        if waitsForTap, !isPlain, knownCover == nil { bubble.setNextTitle(nil) }
        let size = bubble.fittingSize(width: width)
        var frame = CoachMarkLayout.bubbleFrame(
            size: size, hole: hole, bounds: bounds, safeArea: safeAreaInsets, keyboardTop: keyboardTop,
            mayCoverHole: !isPlain)

        if isPlain {
            let hasNoRoom = frame == nil && keyboardTop == nil
            bubble.setNextTitle(hasNoRoom ? "coachMarks.button.gotIt".localized : nil)
            if hasNoRoom {
                frame = CoachMarkLayout.bubbleFrame(
                    size: bubble.fittingSize(width: width), hole: nil, bounds: bounds,
                    safeArea: safeAreaInsets, keyboardTop: nil)
            }
            if isCardDismissed { frame = nil }
        } else if waitsForTap {
            // A target too tall to leave the card room beside it, such as the budget form: the card
            // sits on it and would win the touches meant for it. Got it clears the card for the rest
            // of the step; the step itself still waits for the user's own tap.
            let covers = knownCover ?? CoachMarkLayout.covers(frame, hole: hole)
            coverMeasure = (coverKey, covers)
            if covers {
                bubble.setNextTitle("coachMarks.button.gotIt".localized)
                frame = CoachMarkLayout.bubbleFrame(
                    size: bubble.fittingSize(width: width), hole: hole, bounds: bounds,
                    safeArea: safeAreaInsets, keyboardTop: keyboardTop)
            }
            if isCardDismissed { frame = nil }
        }

        bubble.isHidden = frame == nil
        guard let frame, frame != bubble.frame else { return }
        let apply = { self.bubble.frame = frame }
        if animated, bubble.frame != .zero {
            UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut], animations: apply)
        } else {
            apply()
        }
    }

    @objc private func dimTapped() {
        onDimTapped?()
    }
}

/// Holds the overlay above the app. Its own window, because a view inside the app's window would sit
/// under a presented sheet, and each sheet is a step that has to be reachable. It is never made key,
/// so the text field the user is typing in keeps the keyboard.
final class CoachMarkOverlayWindow: UIWindow {
    let overlay = CoachMarkOverlayView()

    private final class RootViewController: UIViewController {
        var overlay: CoachMarkOverlayView?
        override func loadView() { view = overlay }
        override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
    }

    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        // Under the keyboard's window, which holds the pickers and their check button. At the same
        // level the last one shown wins, so a mark that came back covered them and ate the tap.
        windowLevel = UIWindow.Level(UIWindow.Level.normal.rawValue + 0.5)
        backgroundColor = .clear
        let root = RootViewController()
        root.overlay = overlay
        rootViewController = root
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `UIWindow` answers with itself when its content declines, which would keep the touch here.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === self ? nil : view
    }

    /// A tap on the bubble must not take key status, and with it the keyboard, from the app's window.
    override var canBecomeKey: Bool { false }
}
