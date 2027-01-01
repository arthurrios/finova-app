//
//  AllocationsListHeaderView.swift
//  Finova
//

import UIKit

/// The "ALLOCATIONS  n" row above an allocations list, with the explain (?) and Tags buttons.
///
/// One view for the main account's budget face and a wallet's budget face, so the two can not drift.
/// Callers add their own targets to `explainButton` and `tagsButton`, and draw their own border.
final class AllocationsListHeaderView: UIStackView {
    let titleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.title2XS
        label.textColor = Colors.gray500
        label.text = "budget.allocations.title".localized
        label.applyStyle()
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    let countPill: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.distribution = .fillEqually
        stackView.heightAnchor.constraint(equalToConstant: 18).isActive = true
        stackView.layoutMargins = UIEdgeInsets(
            top: 0, left: Metrics.spacing2, bottom: 0, right: Metrics.spacing2)
        stackView.isLayoutMarginsRelativeArrangement = true
        stackView.backgroundColor = Colors.gray300
        stackView.layer.cornerRadius = 9
        stackView.clipsToBounds = true
        stackView.alignment = .center
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()

    let countLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.titleXS.font
        label.textColor = Colors.gray600
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    /// Reaches tag management without going through the gear and the Budgets screen.
    let tagsButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("budgets.tags.manage".localized, for: .normal)
        button.titleLabel?.font = Fonts.titleXS.font
        button.setTitleColor(Colors.accentText, for: .normal)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    /// Opens the explanation of the projected balance.
    let explainButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(
            UIImage(systemName: "questionmark.circle")?.withRenderingMode(.alwaysTemplate),
            for: .normal)
        button.tintColor = Colors.gray500
        button.accessibilityLabel = "projection.explainer.a11y.open".localized
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Metrics.spacing5),
            button.heightAnchor.constraint(equalToConstant: Metrics.spacing5)
        ])
        return button
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        alignment = .center
        heightAnchor.constraint(equalToConstant: Metrics.spacing11).isActive = true
        layer.cornerRadius = CornerRadius.extraLarge
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        backgroundColor = Colors.gray100
        layoutMargins = UIEdgeInsets(top: 0, left: Metrics.spacing5, bottom: 0, right: Metrics.spacing4)
        isLayoutMarginsRelativeArrangement = true
        // Two groups at the two edges: three loose arranged views would spread out evenly.
        distribution = .equalSpacing
        translatesAutoresizingMaskIntoConstraints = false

        countPill.addArrangedSubview(countLabel)
        let leading = UIStackView(arrangedSubviews: [titleLabel, countPill])
        leading.axis = .horizontal
        leading.alignment = .center
        leading.spacing = Metrics.spacing2
        tagsButton.accessibilityIdentifier = CoachMarkTarget.dashboardTags.rawValue
        let trailing = UIStackView(arrangedSubviews: [explainButton, tagsButton])
        trailing.axis = .horizontal
        trailing.alignment = .center
        trailing.spacing = Metrics.spacing2
        addArrangedSubview(leading)
        addArrangedSubview(trailing)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
