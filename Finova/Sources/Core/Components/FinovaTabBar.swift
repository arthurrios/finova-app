//
//  FinovaTabBar.swift
//  Finova
//
//  PROTOTYPE (prototype/tab-bar): a bottom tab bar with the + button in the middle.
//
//  Arthur's idea: two tabs on each side of the +. The glass behind each side fades out toward the
//  +, so nothing connects the + to the sides - no edge, no bridge. The + keeps the exact look of
//  the current dashboard + button (clear Liquid Glass, magenta plus), only bigger.
//

import UIKit

final class FinovaTabBar: UIView {

    struct Item {
        let title: String
        let symbol: String
    }

    static let barHeight: CGFloat = 64
    static let plusSize: CGFloat = 64

    /// The middle slot. The dashboard puts its existing + container here.
    let centerSlot: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let leftGlass = FadingGlassView(fadesTowardTrailing: true)
    private let rightGlass = FadingGlassView(fadesTowardTrailing: false)
    private var buttons: [UIButton] = []
    private(set) var selectedIndex = 0

    init(items: [Item]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        precondition(items.count == 4, "two tabs on each side of the +")

        addSubview(leftGlass)
        addSubview(rightGlass)
        addSubview(centerSlot)

        let leftStack = makeStack(items: Array(items[0..<2]), offset: 0)
        let rightStack = makeStack(items: Array(items[2..<4]), offset: 2)
        addSubview(leftStack)
        addSubview(rightStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.barHeight),

            centerSlot.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerSlot.centerYAnchor.constraint(equalTo: centerYAnchor),
            centerSlot.widthAnchor.constraint(equalToConstant: Self.plusSize),
            centerSlot.heightAnchor.constraint(equalToConstant: Self.plusSize),

            // Each side's glass runs from the bar's edge to just past the +'s edge, then fades.
            leftGlass.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftGlass.trailingAnchor.constraint(
                equalTo: centerSlot.leadingAnchor, constant: -Metrics.spacing1),
            leftGlass.topAnchor.constraint(equalTo: topAnchor),
            leftGlass.bottomAnchor.constraint(equalTo: bottomAnchor),

            rightGlass.leadingAnchor.constraint(
                equalTo: centerSlot.trailingAnchor, constant: Metrics.spacing1),
            rightGlass.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightGlass.topAnchor.constraint(equalTo: topAnchor),
            rightGlass.bottomAnchor.constraint(equalTo: bottomAnchor),

            leftStack.leadingAnchor.constraint(equalTo: leftGlass.leadingAnchor, constant: Metrics.spacing2),
            leftStack.trailingAnchor.constraint(equalTo: leftGlass.trailingAnchor, constant: -Metrics.spacing4),
            leftStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            rightStack.leadingAnchor.constraint(equalTo: rightGlass.leadingAnchor, constant: Metrics.spacing4),
            rightStack.trailingAnchor.constraint(equalTo: rightGlass.trailingAnchor, constant: -Metrics.spacing2),
            rightStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        select(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func makeStack(items: [Item], offset: Int) -> UIStackView {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (i, item) in items.enumerated() {
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.plain()
            config.image = UIImage(
                systemName: item.symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
            config.imagePlacement = .top
            config.imagePadding = Metrics.spacing1
            var title = AttributedString(item.title)
            title.font = Fonts.title2XS.font
            config.attributedTitle = title
            config.contentInsets = .zero
            button.configuration = config
            button.tag = offset + i
            button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        return stack
    }

    @objc private func tapped(_ sender: UIButton) { select(sender.tag) }

    func select(_ index: Int) {
        selectedIndex = index
        for button in buttons {
            button.tintColor = button.tag == index ? Colors.mainMagenta : Colors.gray500
        }
    }
}

/// Clear Liquid Glass (iOS 26+) or a gray100 blur before it, masked so it fades out on one side.
private final class FadingGlassView: UIView {
    private let effectView: UIVisualEffectView
    private let fadeMask = CAGradientLayer()
    private let fadesTowardTrailing: Bool

    init(fadesTowardTrailing: Bool) {
        self.fadesTowardTrailing = fadesTowardTrailing
        // A frosted material, not Liquid Glass: the system draws Liquid Glass in its own layer and
        // ignores a layer mask, so it cannot fade out. The blur does fade, and a gray100 wash on top
        // keeps the labels readable over the list.
        effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialLight))
        let wash = UIView()
        wash.backgroundColor = Colors.gray100.withAlphaComponent(0.55)
        wash.translatesAutoresizingMaskIntoConstraints = false
        effectView.contentView.addSubview(wash)
        wash.pinToSuperview()
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        addSubview(effectView)
        effectView.pinToSuperview()
        effectView.layer.cornerRadius = FinovaTabBar.barHeight / 2
        effectView.layer.cornerCurve = .continuous
        effectView.clipsToBounds = true
        // The rounded outer end stays; the end near the + has square corners, and the mask fades
        // it to nothing before it gets there.
        effectView.layer.maskedCorners = fadesTowardTrailing
            ? [.layerMinXMinYCorner, .layerMinXMaxYCorner]
            : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]

        let solid = UIColor.black.cgColor
        let clear = UIColor.clear.cgColor
        fadeMask.colors = fadesTowardTrailing ? [solid, solid, clear] : [clear, solid, solid]
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        layer.mask = fadeMask
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        fadeMask.frame = bounds
        // The last ~28 pt toward the + fade out.
        let fade = min(0.5, 28 / max(bounds.width, 1))
        fadeMask.locations = fadesTowardTrailing
            ? [0, NSNumber(value: Double(1 - fade)), 1]
            : [0, NSNumber(value: Double(fade)), 1]
    }
}
