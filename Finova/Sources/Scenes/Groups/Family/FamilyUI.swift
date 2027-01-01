//
//  FamilyUI.swift
//  Finova
//
//  Pieces the "what each person sees" screens share: the carousel of people, a row of choice chips, a
//  card of rows and the allocation row. Built from the app's own parts (`GroupAvatarView`,
//  `RoundedProgressBar`, `Input`, `GroupsUI`).
//

import UIKit

/// People as photos side by side. Tap one to select them.
final class FamilyPeopleCarousel: UIView {
    struct Item: Equatable {
        let id: String
        let name: String
        let caption: String
        let photo: UIImage?
        /// A small green check: this person is set up.
        var isDone = false
    }

    var onSelect: ((String) -> Void)?
    /// Set to show the "Add" circle at the end.
    var onAdd: (() -> Void)?

    private let scroll = UIScrollView()
    private let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, alignment: .top)
    private var controls: [String: UIControl] = [:]

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.addSubview(row)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Metrics.spacing1),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing1),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -Metrics.spacing2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ items: [Item], selected: String?) {
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        controls = [:]
        for item in items {
            let control = person(item, selected: item.id == selected)
            controls[item.id] = control
            row.addArrangedSubview(control)
        }
        if onAdd != nil { row.addArrangedSubview(addControl()) }
        guard let selected, let control = controls[selected] else { return }
        layoutIfNeeded()
        scroll.scrollRectToVisible(control.convert(control.bounds, to: scroll).insetBy(dx: -Metrics.spacing5, dy: 0),
                                   animated: window != nil && !UIAccessibility.isReduceMotionEnabled)
    }

    private static let photoSize: CGFloat = 60

    private func person(_ item: Item, selected: Bool) -> UIControl {
        let avatar = GroupAvatarView(size: Self.photoSize)
        avatar.configure(initials: GroupText.initials(item.name), muted: false)
        avatar.setImage(item.photo)
        let control = column(circle: avatar, title: item.name, caption: item.caption, selected: selected)
        if item.isDone {
            let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
            check.tintColor = Colors.mainGreen
            check.backgroundColor = Colors.sheetSurface
            check.layer.cornerRadius = 10
            check.clipsToBounds = true
            check.translatesAutoresizingMaskIntoConstraints = false
            control.addSubview(check)
            NSLayoutConstraint.activate([
                check.widthAnchor.constraint(equalToConstant: 20),
                check.heightAnchor.constraint(equalToConstant: 20),
                check.trailingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 2),
                check.bottomAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 2),
            ])
        }
        control.addAction(UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.onSelect?(item.id)
        }, for: .touchUpInside)
        control.accessibilityLabel = [item.name, item.caption].filter { !$0.isEmpty }.joined(separator: ", ")
        control.accessibilityTraits = selected ? [.button, .selected] : [.button]
        return control
    }

    private func addControl() -> UIControl {
        let circle = UIView()
        circle.translatesAutoresizingMaskIntoConstraints = false
        circle.backgroundColor = Colors.lowMagenta
        circle.layer.cornerRadius = Self.photoSize / 2
        circle.layer.borderWidth = 1
        circle.dynamicBorderColor = Colors.mainMagenta.withAlphaComponent(0.5)
        let plus = UIImageView(image: UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)))
        plus.tintColor = Colors.iconAccent
        plus.translatesAutoresizingMaskIntoConstraints = false
        circle.addSubview(plus)
        NSLayoutConstraint.activate([
            circle.widthAnchor.constraint(equalToConstant: Self.photoSize),
            circle.heightAnchor.constraint(equalToConstant: Self.photoSize),
            plus.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            plus.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
        ])
        let control = column(circle: circle, title: "family.people.add".localized, caption: "", selected: false)
        control.addAction(UIAction { [weak self] _ in self?.onAdd?() }, for: .touchUpInside)
        control.accessibilityLabel = "family.people.add.a11y".localized
        control.accessibilityTraits = [.button]
        return control
    }

    /// The circle in a ring (magenta when selected), the name and one small line under it.
    private func column(circle: UIView, title: String, caption: String, selected: Bool) -> UIControl {
        let ring = UIView()
        ring.translatesAutoresizingMaskIntoConstraints = false
        ring.layer.cornerRadius = (Self.photoSize + 8) / 2
        ring.layer.borderWidth = selected ? 3 : 0
        ring.dynamicBorderColor = Colors.mainMagenta
        ring.addSubview(circle)

        let name = UILabel()
        name.text = title
        name.font = selected ? Fonts.textSMBold.font : Fonts.textSM.font
        name.textColor = selected ? Colors.accentText : Colors.gray700
        name.textAlignment = .center
        let detail = UILabel()
        detail.text = caption.isEmpty ? " " : caption
        detail.font = Fonts.textXS.font
        detail.textColor = Colors.gray500
        detail.textAlignment = .center

        let stack = UIStackView(axis: .vertical, spacing: 2, alignment: .center, arrangedSubviews: [ring, name, detail])
        stack.isUserInteractionEnabled = false
        let control = UIControl()
        control.translatesAutoresizingMaskIntoConstraints = false
        control.isAccessibilityElement = true
        control.addSubview(stack)
        NSLayoutConstraint.activate([
            ring.widthAnchor.constraint(equalToConstant: Self.photoSize + 8),
            ring.heightAnchor.constraint(equalToConstant: Self.photoSize + 8),
            circle.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
            circle.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 88),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 88),
            stack.topAnchor.constraint(equalTo: control.topAnchor),
            stack.bottomAnchor.constraint(equalTo: control.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: control.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: control.trailingAnchor),
            control.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
        ])
        return control
    }
}

/// One choice out of a few, in the look of the permission chips. In rows of `perRow` when one is too narrow.
final class FamilyChips: UIStackView {
    var onSelect: ((Int) -> Void)?
    private var buttons: [UIButton] = []

    init(titles: [String], perRow: Int? = nil) {
        super.init(frame: .zero)
        let perRow = perRow ?? max(1, titles.count)
        axis = .vertical
        spacing = Metrics.spacing2
        var line = UIStackView()
        translatesAutoresizingMaskIntoConstraints = false
        for (index, title) in titles.enumerated() {
            var config = UIButton.Configuration.plain()
            config.title = title
            config.titleLineBreakMode = .byTruncatingTail
            config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var attrs = attrs
                attrs.font = Fonts.buttonSM.font
                return attrs
            }
            let button = UIButton(configuration: config)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.layer.cornerRadius = CornerRadius.large
            button.layer.borderWidth = 1
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.choose(index)
                self?.onSelect?(index)
            }, for: .touchUpInside)
            buttons.append(button)
            if index % perRow == 0 {
                line = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, distribution: .fillEqually)
                addArrangedSubview(line)
            }
            line.addArrangedSubview(button)
        }
        choose(nil)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Not `select`: UIKit has one that takes anything, and the compiler can pick it.
    func choose(_ selected: Int?) {
        for (index, button) in buttons.enumerated() {
            let on = index == selected
            button.configuration?.baseForegroundColor = on ? Colors.textOnColor : Colors.accentText
            button.backgroundColor = on ? Colors.accentFill : Colors.lowMagenta
            button.dynamicBorderColor = on ? Colors.accentFill : Colors.mainMagenta.withAlphaComponent(0.5)
            button.accessibilityTraits = on ? [.button, .selected] : [.button]
        }
    }
}

enum FamilyUI {
    static func label(_ text: String, _ font: Fonts, _ color: UIColor = Colors.gray700) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font.font
        label.textColor = color
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    /// Rows in a rounded card, with a line between them.
    static func card(_ rows: [UIView]) -> UIView {
        let stack = UIStackView(axis: .vertical)
        stack.backgroundColor = GroupsUI.cardRow
        stack.layer.cornerRadius = CornerRadius.extraLarge
        stack.layer.borderWidth = 1
        stack.dynamicBorderColor = Colors.gray300
        stack.clipsToBounds = true
        for (index, row) in rows.enumerated() {
            if index > 0 { stack.addArrangedSubview(WalletViews.divider()) }
            stack.addArrangedSubview(row)
        }
        return stack
    }

    /// Row padding for anything inside `card`.
    static func padded(_ views: [UIView], spacing: CGFloat = Metrics.spacing3) -> UIStackView {
        let stack = UIStackView(axis: .vertical, spacing: spacing, arrangedSubviews: views)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing4,
                                           bottom: Metrics.spacing4, right: Metrics.spacing4)
        return stack
    }

    static func switchRow(_ title: String, detail: String? = nil, isOn: Bool, enabled: Bool = true,
                          onChange: @escaping (Bool) -> Void) -> UIView {
        let texts = UIStackView(axis: .vertical, spacing: 2,
                                arrangedSubviews: [label(title, Fonts.textSMBold, enabled ? Colors.gray700 : Colors.gray400)])
        if let detail { texts.addArrangedSubview(label(detail, Fonts.textXS, Colors.gray500)) }
        let toggle = UISwitch()
        toggle.onTintColor = Colors.mainMagenta
        toggle.isOn = isOn
        toggle.isEnabled = enabled
        toggle.accessibilityLabel = title
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.addAction(UIAction { [weak toggle] _ in onChange(toggle?.isOn ?? false) }, for: .valueChanged)
        let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, alignment: .center, arrangedSubviews: [texts, toggle])
        return padded([row])
    }

    /// The category icon in its tile, the name, and a line of detail.
    static func allocationTitle(key: String, name: String, detail: String?) -> UIView {
        let category = TransactionCategory(key: key)
        let tile = UIView()
        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.backgroundColor = Colors.gray200
        tile.layer.cornerRadius = CornerRadius.medium
        tile.layer.borderWidth = 1
        tile.dynamicBorderColor = Colors.gray300
        let icon = UIImageView(image: CategoryIconImage.image(category.iconName(for: .expense))?.withRenderingMode(.alwaysTemplate))
        icon.tintColor = category.color
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
            tile.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Metrics.spacing5),
            icon.heightAnchor.constraint(equalToConstant: Metrics.spacing5),
        ])
        let texts = UIStackView(axis: .vertical, spacing: 2, arrangedSubviews: [label(name, Fonts.textSMBold)])
        if let detail { texts.addArrangedSubview(label(detail, Fonts.textXS, Colors.gray500)) }
        return UIStackView(axis: .horizontal, spacing: Metrics.spacing3, alignment: .center, arrangedSubviews: [tile, texts])
    }

    static func note(_ text: String, symbol: String, color: UIColor, background: UIColor) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = color
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing2, alignment: .top,
                              arrangedSubviews: [icon, label(text, Fonts.textSM, color)])
        let box = padded([row])
        box.backgroundColor = background
        box.layer.cornerRadius = CornerRadius.large
        return box
    }

    static func items(_ people: [FamilyPerson], store: FamilyStore, caption: (FamilyPerson) -> String,
                      done: (FamilyPerson) -> Bool = { _ in false }) -> [FamilyPeopleCarousel.Item] {
        people.map {
            FamilyPeopleCarousel.Item(id: $0.id, name: $0.firstName, caption: caption($0),
                                      photo: store.photo(of: $0), isDone: done($0))
        }
    }

    static func presetName(_ access: FamilyAccess?) -> String {
        guard let access else { return "family.preset.none".localized }
        return access.isCustom ? "family.preset.custom".localized : access.preset.title
    }
}

extension FamilyPreset {
    var title: String { "family.preset.\(rawValue)".localized }
    var detail: String { "family.preset.\(rawValue).detail".localized }
    var symbol: String {
        switch self {
        case .partner: return "person.2.fill"
        case .independent: return "wallet.bifold.fill"
        case .teen: return "chart.pie.fill"
        case .child: return "dollarsign.circle.fill"
        case .helper: return "cart.fill"
        }
    }
}

/// A screen of stacked sections that scrolls, with an optional carousel that stays at the top and a
/// button bar that stays at the bottom.
class FamilyStackViewController: UIViewController {
    let carousel = FamilyPeopleCarousel()
    let stack = UIStackView(axis: .vertical, spacing: Metrics.spacing3)
    let bottom = UIStackView(axis: .vertical, spacing: Metrics.spacing2)
    let scroll = UIScrollView()
    /// A screen with nobody to pick.
    var hidesCarousel = false { didSet { updateCarousel() } }
    private var isTyping = false { didSet { updateCarousel() } }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.sheetSurface
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification, object: nil)
        center.addObserver(self, selector: #selector(showActiveField), name: UIResponder.keyboardDidShowNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide), name: UIResponder.keyboardWillHideNotification, object: nil)
        // From one amount to the next, with the keyboard already up.
        center.addObserver(self, selector: #selector(fieldBegan), name: UITextField.textDidBeginEditingNotification, object: nil)
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let page = UIStackView(axis: .vertical, arrangedSubviews: [carousel, scroll, bottom])
        bottom.isLayoutMarginsRelativeArrangement = true
        bottom.layoutMargins = UIEdgeInsets(top: Metrics.spacing3, left: Metrics.spacing5,
                                            bottom: Metrics.spacing3, right: Metrics.spacing5)
        view.addSubview(page)
        scroll.addSubview(stack)
        // Gives way when a screen hides the carousel.
        let carouselHeight = carousel.heightAnchor.constraint(equalToConstant: 122)
        carouselHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            carouselHeight,
            page.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing2),
            page.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Metrics.spacing3),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing5),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),
            // Without a width the content is 0 wide, and `scrollRectToVisible` never moves.
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
    }

    // MARK: - The keyboard

    private func updateCarousel() { carousel.isHidden = hidesCarousel || isTyping }

    @objc private func keyboardWillShow() {
        // The keyboard of another screen (a sheet over this one, an alert).
        guard activeField(in: stack) != nil else { return }
        isTyping = true
        fieldBegan()
    }

    @objc private func keyboardWillHide() { isTyping = false }

    /// After this turn: a field that was just added has no place yet.
    @objc private func fieldBegan() {
        DispatchQueue.main.async { [weak self] in self?.showActiveField() }
    }

    /// The field being typed in, with its title when both fit between the top and the button.
    @objc func showActiveField() {
        guard viewIfLoaded?.window != nil, let field = activeField(in: stack) else { return }
        view.layoutIfNeeded()
        var target: UIView = field
        while let parent = target.superview, parent !== stack, parent.bounds.height + 2 * Metrics.spacing3 <= scroll.bounds.height {
            target = parent
        }
        let space = max(0, min(Metrics.spacing3, (scroll.bounds.height - target.bounds.height) / 2))
        scroll.scrollRectToVisible(target.convert(target.bounds, to: scroll).insetBy(dx: 0, dy: -space), animated: true)
    }

    private func activeField(in view: UIView) -> UIView? {
        view.isFirstResponder ? view : view.subviews.lazy.compactMap { self.activeField(in: $0) }.first
    }

    func show(_ sections: [UIView], scrollToTop: Bool = false) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        sections.forEach(stack.addArrangedSubview)
        if scrollToTop { scroll.setContentOffset(.zero, animated: false) }
    }
}
