//
//  FounderWelcomeViewController.swift
//  Finova
//
//  Subscriptions (2.0): the one-time sheet for existing users (plan 4a: no silent change). Says
//  that nothing was taken away and that they have Nituva Plus for free, for good. Shown once per
//  login, on the dashboard, only when nothing else is on screen.
//

import UIKit

final class FounderWelcomeViewController: UIViewController {
    static func showIfNeeded(from presenter: UIViewController) {
        guard Entitlements.shared.isFounder, let uid = UIDUserDefaultsManager.shared.currentUserUID else { return }
        let key = "plus.founderWelcomeShown.\(uid)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak presenter] in
            guard let presenter, presenter.view.window != nil, presenter.presentedViewController == nil,
                  !UserDefaults.standard.bool(forKey: key) else { return }
            UserDefaults.standard.set(true, forKey: key)
            let sheet = FounderWelcomeViewController()
            sheet.modalPresentationStyle = .pageSheet
            if let controller = sheet.sheetPresentationController {
                controller.detents = [.medium(), .large()]
                controller.prefersGrabberVisible = true
            }
            presenter.present(sheet, animated: true)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.sheetSurface

        let icon = UIImageView(image: UIImage(systemName: "sparkles"))
        icon.tintColor = Colors.iconAccent
        icon.contentMode = .scaleAspectFit
        icon.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let title = UILabel()
        title.text = "founder.title".localized
        title.font = Fonts.titleLG.font
        title.textColor = Colors.gray700
        title.numberOfLines = 0
        title.textAlignment = .center
        title.accessibilityTraits = .header

        let body = UILabel()
        body.text = "founder.body".localized
        body.font = Fonts.textSM.font
        body.textColor = Colors.gray600
        body.numberOfLines = 0
        body.textAlignment = .center

        let button = Button(label: "founder.ok".localized)
        button.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [icon, title, body, button])
        stack.axis = .vertical
        stack.spacing = Metrics.spacing4
        stack.setCustomSpacing(Metrics.spacing6, after: body)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing8),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing6),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing6),
        ])
    }
}
