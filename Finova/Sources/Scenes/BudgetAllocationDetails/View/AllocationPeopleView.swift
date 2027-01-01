//
//  AllocationPeopleView.swift
//  Finova
//
//  Family groups: how an allocation is divided, one row per person with a limit and one for the rest.
//  The same card and row sizes as the rest of the details screen and the allocations list.
//

import UIKit

final class AllocationPeopleView: UIView {
    var onManageTap: (() -> Void)?

    private let header = CardHeader(headerTitle: "family.split.title".localized)
    private let rows: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.backgroundColor = Colors.gray100
        stack.layer.borderWidth = 1
        stack.dynamicBorderColor = Colors.gray300
        stack.layer.cornerRadius = CornerRadius.extraLarge
        stack.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        stack.clipsToBounds = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()
    private lazy var shownConstraints = [
        header.topAnchor.constraint(equalTo: topAnchor),
        header.leadingAnchor.constraint(equalTo: leadingAnchor),
        header.trailingAnchor.constraint(equalTo: trailingAnchor),
        rows.topAnchor.constraint(equalTo: header.bottomAnchor),
        rows.leadingAnchor.constraint(equalTo: leadingAnchor),
        rows.trailingAnchor.constraint(equalTo: trailingAnchor),
        rows.bottomAnchor.constraint(equalTo: bottomAnchor),
    ]
    private lazy var noHeight = heightAnchor.constraint(equalToConstant: 0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(rows)
        isHidden = true
        noHeight.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(parts: [AllocationDetailsFace.Part], managesAccess: Bool) {
        isHidden = parts.isEmpty && !managesAccess
        // Off before on: a shown card with no height would conflict.
        NSLayoutConstraint.deactivate(isHidden ? shownConstraints : [noHeight])
        NSLayoutConstraint.activate(isHidden ? [noHeight] : shownConstraints)

        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        header.configure(headerTitle: (parts.isEmpty ? "family.split.none" : "family.split.title").localized)
        var views = parts.map(row)
        if managesAccess { views.append(manageRow()) }
        for (index, view) in views.enumerated() {
            if index > 0 { rows.addArrangedSubview(WalletViews.divider()) }
            rows.addArrangedSubview(view)
        }
    }

    private func label(_ text: String, _ font: Fonts, _ color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font.font
        label.textColor = color
        return label
    }

    /// Like a row of the allocations list, with the person's photo in place of the category icon.
    private func row(_ part: AllocationDetailsFace.Part) -> UIView {
        let picture: UIView
        if let face = part.face {
            let avatar = GroupAvatarView(size: Metrics.spacing8)
            avatar.configure(initials: face.initials, muted: face.isFormer)
            avatar.setImage(face.photo)
            picture = avatar
        } else {
            let icon = UIImageView(image: UIImage(systemName: "person.2.fill"))
            icon.tintColor = Colors.gray500
            icon.contentMode = .center
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
                icon.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
            ])
            picture = icon
        }
        let usage = ValueMask.isActive
            ? ValueMask.placeholder
            : "\(part.used.maskedCompactCurrencyString()) / \(part.limit.maskedCompactCurrencyString())"
        let texts = UIStackView(axis: .vertical, spacing: 2, arrangedSubviews: [
            label(part.name, Fonts.textSMBold, Colors.gray700), label(usage, Fonts.textXS, Colors.gray500)])
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let arrow = UIImageView(image: UIImage(named: part.left < 0 ? "arrowDown" : "arrowUp")?.withRenderingMode(.alwaysTemplate))
        arrow.tintColor = part.left < 0 ? Colors.mainRed : Colors.mainGreen
        arrow.contentMode = .scaleAspectFit
        arrow.widthAnchor.constraint(equalToConstant: 16).isActive = true
        arrow.heightAnchor.constraint(equalToConstant: 16).isActive = true
        let left = label(abs(part.left).maskedCompactCurrencyString(), Fonts.textSMBold, Colors.gray700)
        left.setContentCompressionResistancePriority(.required, for: .horizontal)
        left.setContentHuggingPriority(.required, for: .horizontal)

        let row = padded([picture, texts, arrow, left])
        row.setCustomSpacing(Metrics.spacing1, after: arrow)
        row.isAccessibilityElement = true
        row.accessibilityLabel = "\(part.name), \(usage)"
        return row
    }

    private func manageRow() -> UIView {
        let text = label("family.who.title".localized, Fonts.textSMBold, Colors.accentText)
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = Colors.gray400
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        let row = padded([text, chevron])
        row.isAccessibilityElement = true
        row.accessibilityLabel = text.text
        row.accessibilityTraits = .button
        row.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(manageTapped)))
        return row
    }

    private func padded(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, alignment: .center, arrangedSubviews: views)
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing5,
                                         bottom: Metrics.spacing4, right: Metrics.spacing5)
        return row
    }

    @objc private func manageTapped() { onManageTap?() }
}
