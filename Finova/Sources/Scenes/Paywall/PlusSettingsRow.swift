//
//  PlusSettingsRow.swift
//  Finova
//
//  Subscriptions (2.0): the "Nituva Plus" row on the Profile screen, under the user's name.
//  It was in Settings; Arthur moved it to Profile (2026-12-12) because the plan belongs with
//  the account. Says the user's plan and opens the paywall (which is also the status page:
//  restore, manage). Self-contained, so ProfileView only adds it to its stack.
//

import UIKit

final class PlusSettingsRow: UIControl {
    private let iconView = UIImageView(image: UIImage(systemName: "sparkles"))
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
    private var observer: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func setup() {
        // Same look as the other Profile and Settings rows (56pt, gray100, large corner radius).
        backgroundColor = Colors.gray100
        layer.cornerRadius = CornerRadius.large
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 56).isActive = true
        accessibilityIdentifier = "settingsPlusRow"
        isAccessibilityElement = true
        accessibilityTraits = .button

        iconView.tintColor = Colors.iconAccent
        iconView.contentMode = .scaleAspectFit
        titleLabel.text = "settings.plus.title".localized
        titleLabel.font = Fonts.titleSM.font
        titleLabel.textColor = Colors.gray700
        detailLabel.font = Fonts.textSM.font
        detailLabel.textColor = Colors.gray500
        detailLabel.textAlignment = .right
        chevron.tintColor = Colors.gray400
        chevron.contentMode = .scaleAspectFit

        for view in [iconView, titleLabel, detailLabel, chevron] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: Metrics.spacing3),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            chevron.heightAnchor.constraint(equalToConstant: 12),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -Metrics.spacing2),
            detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: Metrics.spacing2),
            detailLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        observer = NotificationCenter.default.addObserver(
            forName: Entitlements.didChange, object: nil, queue: .main
        ) { [weak self] _ in self?.render() }
        render()
    }

    private func render() {
        detailLabel.text = Self.statusText()
        accessibilityLabel = [titleLabel.text, detailLabel.text].compactMap { $0 }.joined(separator: ", ")
    }

    static func statusText(_ entitlements: Entitlements = .shared) -> String {
        if entitlements.planFromGift { return "settings.plus.status.gift".localized }
        switch entitlements.tier {
        case .familyOwner?, .familyMember?: return "settings.plus.status.family".localized
        case .plus?: return "settings.plus.status.plus".localized
        default:
            if entitlements.isFounder { return "settings.plus.status.founder".localized }
            return entitlements.tier == nil ? "" : "settings.plus.status.free".localized
        }
    }

    @objc private func tapped() {
        guard let presenter = nearestViewController() else { return }
        PaywallViewController.present(for: .settings, from: presenter)
    }

    private func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let controller = next as? UIViewController { return controller }
            responder = next
        }
        return nil
    }
}
