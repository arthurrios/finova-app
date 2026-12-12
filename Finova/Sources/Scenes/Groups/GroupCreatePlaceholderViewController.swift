//
//  GroupCreatePlaceholderViewController.swift
//  Finova
//
//  Placeholder for "Create group" (family groups step 6a). Step 6b replaces it with the real
//  create screen; `AppFlowController.navigateToCreateGroup` is the one place that opens it.
//

import UIKit

final class GroupCreatePlaceholderViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "groups.switcher.create".localized
        view.backgroundColor = Colors.sheetSurface
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })

        let label = UILabel()
        label.text = "groups.create.comingSoon".localized
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing5),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing5),
        ])
    }
}
