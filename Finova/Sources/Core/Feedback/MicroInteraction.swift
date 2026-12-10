//
//  MicroInteraction.swift
//  Finova
//
//  The small motions that answer a touch. Every one is short (300 ms or less) and has a calm form
//  for Reduce Motion: no movement, only a fade or a colour change.
//

import UIKit

enum MotionStyle: Equatable {
    /// Springs, shakes and bounces.
    case full
    /// Reduce Motion is on: nothing moves, a short fade carries the same meaning.
    case reduced

    static func current(reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) -> MotionStyle {
        reduceMotion ? .reduced : .full
    }
}

enum MicroInteraction {
    /// How far a pressed control shrinks.
    static let pressedScale: CGFloat = 0.96
    /// Peak of a "pop" (a chip that was just chosen, a saved check).
    static let popScale: CGFloat = 1.08
    /// Horizontal offsets of the error shake, in points.
    static let shakeOffsets: [CGFloat] = [-8, 8, -6, 6, -3, 3, 0]
    static let shakeDuration: CFTimeInterval = 0.3
}

extension UIView {
    /// Finger down on a control: it sinks a little. Reduce Motion: nothing moves (the control's own
    /// highlight stays the only answer; alpha is left alone because some callers use it for state).
    func microPressDown(style: MotionStyle = .current()) {
        guard style == .full else { return }
        UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.transform = CGAffineTransform(scaleX: MicroInteraction.pressedScale, y: MicroInteraction.pressedScale)
        }
    }

    /// Finger up: the control springs back.
    func microPressUp() {
        guard transform != .identity else { return }
        UIView.animate(
            withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 3,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.transform = .identity
        }
    }

    /// A short swell and settle, for "this one is chosen" or "done". Reduce Motion: a quick fade.
    func microPop(style: MotionStyle = .current()) {
        switch style {
        case .full:
            UIView.animate(withDuration: 0.1, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = CGAffineTransform(scaleX: MicroInteraction.popScale, y: MicroInteraction.popScale)
            } completion: { _ in
                UIView.animate(
                    withDuration: 0.2, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 2,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) { self.transform = .identity }
            }
        case .reduced:
            microFade()
        }
    }

    /// A side-to-side "no", for input the app cannot accept. Reduce Motion: a quick fade.
    func microShake(style: MotionStyle = .current()) {
        switch style {
        case .full:
            let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation.duration = MicroInteraction.shakeDuration
            animation.values = MicroInteraction.shakeOffsets
            layer.add(animation, forKey: "micro.shake")
        case .reduced:
            microFade()
        }
    }

    /// Dips to half its opacity and back in 0.24 s: the Reduce Motion form of pop and shake.
    /// Animates a layer copy of the opacity, so the view's own `alpha` is never changed.
    func microFade() {
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        let base = layer.opacity
        animation.values = [base, base * 0.5, base]
        animation.duration = 0.24
        layer.add(animation, forKey: "micro.fade")
    }
}

extension UIImageView {
    /// SF Symbol bounce. Skipped with Reduce Motion (the colour change that comes with it is enough).
    func microBounceSymbol(style: MotionStyle = .current()) {
        guard style == .full else { return }
        addSymbolEffect(.bounce.down, options: .nonRepeating)
    }
}

/// Hooks the press motion onto any control. One line at the call site:
/// `MicroPress.attach(to: button)`.
enum MicroPress {
    static func attach(to control: UIControl, animating target: UIView? = nil) {
        control.addAction(UIAction { [weak control, weak target] _ in
            (target ?? control)?.microPressDown()
        }, for: [.touchDown, .touchDragEnter])
        control.addAction(UIAction { [weak control, weak target] _ in
            (target ?? control)?.microPressUp()
        }, for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
    }
}
