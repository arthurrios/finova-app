//
//  CopyableAccountRow.swift
//  Finova
//
//  Profile > Account: "Sign-in email" and "Account ID" (Firebase uid). These are the exact keys a
//  person sends Arthur for the gift list (docs/gift-list.md). Tap copies the value.
//

import FirebaseAuth
import FirebaseCore
import UIKit

final class CopyableAccountRow: UIControl {
    private let iconView: UIImageView
    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let copyIcon = UIImageView(image: UIImage(systemName: "doc.on.doc"))
    private let value: String

    init(symbol: String, title: String, value: String, identifier: String) {
        iconView = UIImageView(image: UIImage(systemName: symbol))
        self.value = value
        super.init(frame: .zero)
        backgroundColor = Colors.gray100
        layer.cornerRadius = CornerRadius.large
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 56).isActive = true
        accessibilityIdentifier = identifier
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "\(title), \(value)"

        iconView.tintColor = Colors.gray600
        iconView.contentMode = .scaleAspectFit
        titleLabel.text = title
        titleLabel.font = Fonts.titleSM.font
        titleLabel.textColor = Colors.gray700
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.text = value
        valueLabel.font = Fonts.textSM.font
        valueLabel.textColor = Colors.gray500
        valueLabel.textAlignment = .right
        valueLabel.lineBreakMode = .byTruncatingMiddle
        copyIcon.tintColor = Colors.gray400
        copyIcon.contentMode = .scaleAspectFit

        for view in [iconView, titleLabel, valueLabel, copyIcon] {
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
            copyIcon.widthAnchor.constraint(equalToConstant: 14),
            copyIcon.heightAnchor.constraint(equalToConstant: 14),
            copyIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
            copyIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: copyIcon.leadingAnchor, constant: -Metrics.spacing2),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: Metrics.spacing2),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addTarget(self, action: #selector(copyValue), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func copyValue() {
        UIPasteboard.general.string = value
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let copied = "profile.account.copied".localized
        UIAccessibility.post(notification: .announcement, argument: copied)
        valueLabel.text = copied
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.valueLabel.text = self?.value }
    }

    /// The rows for the signed-in Firebase user (email only when the account has one).
    static func rowsForCurrentUser() -> [CopyableAccountRow] {
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser else { return [] }
        var rows: [CopyableAccountRow] = []
        if let email = user.email, !email.isEmpty {
            rows.append(CopyableAccountRow(symbol: "at", title: "profile.account.signinEmail".localized,
                                           value: email, identifier: "profileSigninEmailRow"))
        }
        rows.append(CopyableAccountRow(symbol: "person.text.rectangle", title: "profile.account.id".localized,
                                       value: user.uid, identifier: "profileAccountIDRow"))
        return rows
    }
}
