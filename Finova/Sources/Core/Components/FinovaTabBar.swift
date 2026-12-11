//
//  FinovaTabBar.swift
//  Finova
//
//  The app's bottom menu: four tabs with the + in the middle.
//
//  Arthur's idea (v2): the side buttons and the + are ONE menu. The side buttons are smaller and have
//  no labels. The + is the biggest, and it joins the bar organically - no hard edge where they meet.
//  On iOS 26 a `UIGlassContainerEffect` merges the bar's glass and the +'s glass into one liquid
//  shape, the same way the system merges nearby Liquid Glass. The glass is tinted gray100, the
//  colour the current dashboard + shows on a phone, and the plus stays magenta.
//

import UIKit

final class FinovaTabBar: UIView {

    /// The four tabs, the same everywhere.
    static func makeMain() -> FinovaTabBar {
        FinovaTabBar(items: [
            .init(symbol: "house", accessibilityLabel: "tab.home".localized),
            .init(symbol: "chart.bar", accessibilityLabel: "tab.budgets".localized),
            .init(symbol: "wallet.bifold", accessibilityLabel: "tab.wallets".localized),
            .init(symbol: "person", accessibilityLabel: "tab.profile".localized),
        ])
    }

    struct Item {
        let symbol: String
        let accessibilityLabel: String
    }

    static let barHeight: CGFloat = 48
    static let plusSize: CGFloat = 66
    /// The whole menu's height: the + rises above the bar.
    static let height: CGFloat = plusSize

    // MARK: Side rail (P10, option B)
    // On a wide window (iPad, open iPhone Duo) the same menu stands on the right edge: the four tabs
    // run top to bottom with the + in the middle, one glass shape as on the phone.

    /// One tab's height in the rail.
    static let railButtonLength: CGFloat = 52
    /// The rail's height: four tabs, the +, and the gaps.
    static let railLength: CGFloat = railButtonLength * 4 + plusSize + Metrics.spacing2 * 4
    /// The room the rail takes from the page's trailing edge: margin, rail, gap.
    static let railInset: CGFloat = Metrics.spacing4 + plusSize + Metrics.spacing2

    /// True when the window is wide enough for the rail AND, with the rail, its page still gets the
    /// wide (two-column) layout. Phones and narrow iPad windows keep the bottom menu.
    static func usesRail(windowWidth: CGFloat) -> Bool {
        LayoutMetrics.isWide(windowWidth - railInset)
    }

    var onPlus: (() -> Void)?
    /// A tab was tapped (0 Início, 1 Orçamentos, 2 Carteiras, 3 Perfil).
    var onSelect: ((Int) -> Void)?
    let plusButton = UIButton(type: .system)
    private var buttons: [UIButton] = []
    private(set) var selectedIndex = 0
    private var leftStack = UIStackView()
    private var rightStack = UIStackView()
    private var barConstraints: [NSLayoutConstraint] = []
    private var railConstraints: [NSLayoutConstraint] = []
    /// The rail with the + at its bottom end (iPad: thumb reach).
    private var railPlusLastConstraints: [NSLayoutConstraint] = []
    /// The + sits in the middle of the bar (phone bar, Duo rail).
    private var plusCentred: NSLayoutConstraint!
    /// True while the menu stands as a side rail.
    private(set) var isRail = false
    /// True while the rail has the + at its bottom end.
    private(set) var isPlusLast = false

    init(items: [Item]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        precondition(items.count == 4, "two buttons on each side of the +")

        let barShape = Self.glassView(cornerRadius: Self.barHeight / 2)
        let plusShape = Self.glassView(cornerRadius: Self.plusSize / 2)

        if #available(iOS 26.0, *) {
            let container = UIGlassContainerEffect()
            container.spacing = Metrics.spacing5
            let merge = UIVisualEffectView(effect: container)
            merge.translatesAutoresizingMaskIntoConstraints = false
            addSubview(merge)
            merge.pinToSuperview()
            merge.contentView.addSubview(barShape)
            merge.contentView.addSubview(plusShape)
        } else {
            addSubview(barShape)
            addSubview(plusShape)
        }

        leftStack = makeStack(items: Array(items[0..<2]), offset: 0)
        rightStack = makeStack(items: Array(items[2..<4]), offset: 2)
        addSubview(leftStack)
        addSubview(rightStack)

        if let plus = UIImage(named: "plus") {
            plusButton.setImage(
                plus.resized(to: CGSize(width: 26, height: 26)).withRenderingMode(.alwaysTemplate),
                for: .normal)
        }
        plusButton.tintColor = Colors.mainMagenta
        plusButton.translatesAutoresizingMaskIntoConstraints = false
        plusButton.addTarget(self, action: #selector(plusTapped), for: .touchUpInside)
        MicroPress.attach(to: plusButton)
        addSubview(plusButton)

        NSLayoutConstraint.activate([
            plusShape.centerXAnchor.constraint(equalTo: centerXAnchor),
            // The + is centred on the bar, level with the side buttons, and swells evenly above
            // and below it.
            plusShape.widthAnchor.constraint(equalToConstant: Self.plusSize),
            plusShape.heightAnchor.constraint(equalToConstant: Self.plusSize),

            plusButton.topAnchor.constraint(equalTo: plusShape.topAnchor),
            plusButton.leadingAnchor.constraint(equalTo: plusShape.leadingAnchor),
            plusButton.trailingAnchor.constraint(equalTo: plusShape.trailingAnchor),
            plusButton.bottomAnchor.constraint(equalTo: plusShape.bottomAnchor),
        ])
        plusCentred = plusShape.centerYAnchor.constraint(equalTo: barShape.centerYAnchor)
        plusCentred.isActive = true
        barConstraints = [
            heightAnchor.constraint(equalToConstant: Self.height),

            barShape.leadingAnchor.constraint(equalTo: leadingAnchor),
            barShape.trailingAnchor.constraint(equalTo: trailingAnchor),
            barShape.centerYAnchor.constraint(equalTo: centerYAnchor),
            barShape.heightAnchor.constraint(equalToConstant: Self.barHeight),

            leftStack.leadingAnchor.constraint(equalTo: barShape.leadingAnchor, constant: Metrics.spacing2),
            leftStack.trailingAnchor.constraint(
                equalTo: plusShape.leadingAnchor, constant: -Metrics.spacing2),
            leftStack.centerYAnchor.constraint(equalTo: barShape.centerYAnchor),
            leftStack.heightAnchor.constraint(equalToConstant: Self.barHeight),

            rightStack.leadingAnchor.constraint(
                equalTo: plusShape.trailingAnchor, constant: Metrics.spacing2),
            rightStack.trailingAnchor.constraint(equalTo: barShape.trailingAnchor, constant: -Metrics.spacing2),
            rightStack.centerYAnchor.constraint(equalTo: barShape.centerYAnchor),
            rightStack.heightAnchor.constraint(equalToConstant: Self.barHeight),
        ]
        railConstraints = [
            widthAnchor.constraint(equalToConstant: Self.plusSize),
            heightAnchor.constraint(equalToConstant: Self.railLength),

            barShape.topAnchor.constraint(equalTo: topAnchor),
            barShape.bottomAnchor.constraint(equalTo: bottomAnchor),
            barShape.centerXAnchor.constraint(equalTo: centerXAnchor),
            barShape.widthAnchor.constraint(equalToConstant: Self.barHeight),

            leftStack.topAnchor.constraint(equalTo: barShape.topAnchor, constant: Metrics.spacing2),
            leftStack.bottomAnchor.constraint(equalTo: plusShape.topAnchor, constant: -Metrics.spacing2),
            leftStack.centerXAnchor.constraint(equalTo: barShape.centerXAnchor),
            leftStack.widthAnchor.constraint(equalToConstant: Self.barHeight),

            rightStack.topAnchor.constraint(equalTo: plusShape.bottomAnchor, constant: Metrics.spacing2),
            rightStack.bottomAnchor.constraint(equalTo: barShape.bottomAnchor, constant: -Metrics.spacing2),
            rightStack.centerXAnchor.constraint(equalTo: barShape.centerXAnchor),
            rightStack.widthAnchor.constraint(equalToConstant: Self.barHeight),
        ]
        // iPad (Arthur): the four tabs run top to bottom and the + closes the bar at its bottom end.
        // The glass bar runs into the middle of the +, so the two shapes merge as one.
        railPlusLastConstraints = [
            widthAnchor.constraint(equalToConstant: Self.plusSize),
            heightAnchor.constraint(equalToConstant: Self.railLength),

            plusShape.bottomAnchor.constraint(equalTo: bottomAnchor),

            barShape.topAnchor.constraint(equalTo: topAnchor),
            barShape.bottomAnchor.constraint(equalTo: plusShape.centerYAnchor),
            barShape.centerXAnchor.constraint(equalTo: centerXAnchor),
            barShape.widthAnchor.constraint(equalToConstant: Self.barHeight),

            leftStack.topAnchor.constraint(equalTo: barShape.topAnchor, constant: Metrics.spacing2),
            leftStack.centerXAnchor.constraint(equalTo: barShape.centerXAnchor),
            leftStack.widthAnchor.constraint(equalToConstant: Self.barHeight),

            rightStack.topAnchor.constraint(equalTo: leftStack.bottomAnchor),
            rightStack.bottomAnchor.constraint(equalTo: plusShape.topAnchor, constant: -Metrics.spacing2),
            rightStack.heightAnchor.constraint(equalTo: leftStack.heightAnchor),
            rightStack.centerXAnchor.constraint(equalTo: barShape.centerXAnchor),
            rightStack.widthAnchor.constraint(equalToConstant: Self.barHeight),
        ]
        NSLayoutConstraint.activate(barConstraints)
        select(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Stands the menu on its side (rail) or lays it flat (bottom bar). `plusLast` puts the + at the
    /// rail's bottom end instead of its middle (iPad). The caller places it.
    func setRail(_ rail: Bool, plusLast: Bool = false) {
        let last = rail && plusLast
        guard rail != isRail || last != isPlusLast else { return }
        isRail = rail
        isPlusLast = last
        let axis: NSLayoutConstraint.Axis = rail ? .vertical : .horizontal
        leftStack.axis = axis
        rightStack.axis = axis
        NSLayoutConstraint.deactivate(barConstraints + railConstraints + railPlusLastConstraints + [plusCentred])
        if last {
            NSLayoutConstraint.activate(railPlusLastConstraints)
        } else {
            NSLayoutConstraint.activate((rail ? railConstraints : barConstraints) + [plusCentred])
        }
    }

    /// Liquid Glass tinted to the dashboard +'s gray100 on iOS 26 (lighter tint in dark mode); a blur before it.
    private static func glassView(cornerRadius: CGFloat) -> UIVisualEffectView {
        let view: UIVisualEffectView
        if #available(iOS 26.0, *) {
            // Not interactive: an interactive glass claims the touches of the buttons on top of it.
            let glass = UIGlassEffect(style: .regular)
            // Dark mode: a light tint so the page shows through. A near-solid dark tint reads as a slab.
            glass.tintColor = Colors.glassBarTint
            view = UIVisualEffectView(effect: glass)
            view.cornerConfiguration = .capsule()
        } else {
            view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
            view.contentView.backgroundColor = Colors.glassBarFallbackTint
            view.layer.cornerRadius = cornerRadius
            view.clipsToBounds = true
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isUserInteractionEnabled = false
        return view
    }

    private func makeStack(items: [Item], offset: Int) -> UIStackView {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (i, item) in items.enumerated() {
            let button = UIButton(type: .system)
            button.setImage(
                UIImage(
                    systemName: item.symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)),
                for: .normal)
            button.accessibilityLabel = item.accessibilityLabel
            button.tag = offset + i
            button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        return stack
    }

    @objc private func tapped(_ sender: UIButton) {
        // Only a real change answers: tapping the tab already open stays quiet.
        if sender.tag != selectedIndex {
            Haptics.play(.selection)
            sender.imageView?.microBounceSymbol()
        }
        select(sender.tag)
        onSelect?(sender.tag)
    }
    @objc private func plusTapped() {
        Haptics.play(.tap)
        onPlus?()
    }

    /// One tab's button, so a scene can name it for a coach mark.
    func button(at index: Int) -> UIButton? {
        buttons.first { $0.tag == index }
    }

    func select(_ index: Int) {
        selectedIndex = index
        for button in buttons {
            button.tintColor = button.tag == index ? Colors.mainMagenta : Colors.gray500
        }
    }
}

private extension UIImage {
    func resized(to size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}
