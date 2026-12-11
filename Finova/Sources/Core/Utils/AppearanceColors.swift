//
//  AppearanceColors.swift
//  Finova
//
//  CALayer colours (borders, shape layers, gradients) are plain CGColors: they do not follow light
//  and dark mode the way `UIView.backgroundColor` does. These helpers keep the dynamic `UIColor`,
//  resolve it against the view's own traits, and resolve it again when the phone changes mode.
//

import ObjectiveC
import UIKit

extension UIView {
    /// The 1pt dark-mode edge of a dark card (`Colors.cardEdge`). Invisible in light mode.
    func applyDarkCardEdge() {
        layer.borderWidth = 1
        dynamicBorderColor = Colors.cardEdge
    }

    private enum AppearanceKeys {
        static var border = 0
        static var layerBackground = 0
        static var handlers = 0
        static var registered = 0
    }

    /// `layer.borderColor` that follows light and dark mode.
    var dynamicBorderColor: UIColor? {
        get { objc_getAssociatedObject(self, &AppearanceKeys.border) as? UIColor }
        set {
            objc_setAssociatedObject(self, &AppearanceKeys.border, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            layer.borderColor = newValue?.resolvedColor(with: traitCollection).cgColor
            registerAppearanceRefresh()
        }
    }

    /// `layer.backgroundColor` that follows light and dark mode.
    var dynamicLayerBackgroundColor: UIColor? {
        get { objc_getAssociatedObject(self, &AppearanceKeys.layerBackground) as? UIColor }
        set {
            objc_setAssociatedObject(self, &AppearanceKeys.layerBackground, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            layer.backgroundColor = newValue?.resolvedColor(with: traitCollection).cgColor
            registerAppearanceRefresh()
        }
    }

    /// Runs `apply` now and again each time the view's light/dark mode changes.
    /// Use it for shape layers, gradients and shadows. `apply` gets the view's current traits.
    func onAppearanceChange(_ apply: @escaping (UITraitCollection) -> Void) {
        var handlers = objc_getAssociatedObject(self, &AppearanceKeys.handlers) as? [(UITraitCollection) -> Void] ?? []
        handlers.append(apply)
        objc_setAssociatedObject(self, &AppearanceKeys.handlers, handlers, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        apply(traitCollection)
        registerAppearanceRefresh()
    }

    private func registerAppearanceRefresh() {
        guard objc_getAssociatedObject(self, &AppearanceKeys.registered) == nil else { return }
        objc_setAssociatedObject(self, &AppearanceKeys.registered, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: UIView, _: UITraitCollection) in
            view.reapplyAppearanceColors()
        }
    }

    private func reapplyAppearanceColors() {
        let traits = traitCollection
        if let border = dynamicBorderColor { layer.borderColor = border.resolvedColor(with: traits).cgColor }
        if let background = dynamicLayerBackgroundColor {
            layer.backgroundColor = background.resolvedColor(with: traits).cgColor
        }
        let handlers = objc_getAssociatedObject(self, &AppearanceKeys.handlers) as? [(UITraitCollection) -> Void] ?? []
        handlers.forEach { $0(traits) }
    }
}

extension UIColor {
    /// This colour as a CGColor for the given traits (light or dark).
    func cgColor(for traits: UITraitCollection) -> CGColor { resolvedColor(with: traits).cgColor }
}
