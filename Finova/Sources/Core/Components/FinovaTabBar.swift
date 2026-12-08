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

    var onPlus: (() -> Void)?
    /// A tab was tapped (0 Início, 1 Orçamentos, 2 Carteiras, 3 Perfil).
    var onSelect: ((Int) -> Void)?
    let plusButton = UIButton(type: .system)
    private var buttons: [UIButton] = []
    private(set) var selectedIndex = 0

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

        let leftStack = makeStack(items: Array(items[0..<2]), offset: 0)
        let rightStack = makeStack(items: Array(items[2..<4]), offset: 2)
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
        addSubview(plusButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            barShape.leadingAnchor.constraint(equalTo: leadingAnchor),
            barShape.trailingAnchor.constraint(equalTo: trailingAnchor),
            barShape.centerYAnchor.constraint(equalTo: centerYAnchor),
            barShape.heightAnchor.constraint(equalToConstant: Self.barHeight),

            plusShape.centerXAnchor.constraint(equalTo: centerXAnchor),
            // The + is centred on the bar, level with the side buttons, and swells evenly above
            // and below it.
            plusShape.centerYAnchor.constraint(equalTo: barShape.centerYAnchor),
            plusShape.widthAnchor.constraint(equalToConstant: Self.plusSize),
            plusShape.heightAnchor.constraint(equalToConstant: Self.plusSize),

            plusButton.topAnchor.constraint(equalTo: plusShape.topAnchor),
            plusButton.leadingAnchor.constraint(equalTo: plusShape.leadingAnchor),
            plusButton.trailingAnchor.constraint(equalTo: plusShape.trailingAnchor),
            plusButton.bottomAnchor.constraint(equalTo: plusShape.bottomAnchor),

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
        ])
        select(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Liquid Glass tinted to the dashboard +'s gray100 on iOS 26; a gray100 blur before it.
    private static func glassView(cornerRadius: CGFloat) -> UIVisualEffectView {
        let view: UIVisualEffectView
        if #available(iOS 26.0, *) {
            // Not interactive: an interactive glass claims the touches of the buttons on top of it.
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = Colors.gray100.withAlphaComponent(0.92)
            view = UIVisualEffectView(effect: glass)
            view.cornerConfiguration = .capsule()
        } else {
            view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialLight))
            view.contentView.backgroundColor = Colors.gray100.withAlphaComponent(0.6)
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
        select(sender.tag)
        onSelect?(sender.tag)
    }
    @objc private func plusTapped() { onPlus?() }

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
