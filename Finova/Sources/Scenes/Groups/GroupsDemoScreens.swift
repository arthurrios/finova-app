//
//  GroupsDemoScreens.swift
//  Finova
//
//  DEBUG / DEMO builds with `-GroupsDemo` only, never Release (see `GroupsDemo`): the invite sheet
//  that stands in for Apple's `UICloudSharingController` on a simulator with no iCloud, and the
//  "simulate an invite to you" action that opens the real join screen.
//

#if DEBUG || DEMO
import UIKit

enum GroupsDemoActions {
    /// Pedro invites this login to "Família Souza": opens the real join screen on a demo invite.
    static func simulateInvite(from presenter: UIViewController) {
        guard let account = ActiveSpace.shared.currentAccount else { return }
        let memberName = UserDefaultsManager.getUser()?.name ?? ""
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try GroupsDemo.prepareInvite() }
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    GroupsUI.showError(error, from: presenter)
                case .success(let invite):
                    let viewModel = GroupJoinViewModel(invite: invite, join: {
                        try GroupsDemo.acceptInvite(invite, account: account, memberName: memberName)
                    })
                    let join = GroupJoinViewController(viewModel: viewModel)
                    join.onFinish = { [weak presenter] in
                        if case .joined = viewModel.state {
                            presenter?.view.window?.rootViewController?.dismiss(animated: true)
                        }
                    }
                    presenter.present(join, animated: true)
                }
            }
        }
    }
}

/// Stands in for Apple's share sheet in the demo, clearly labelled as such.
final class GroupsDemoInviteViewController: UIViewController {
    private let groupId: String
    private let groupName: String
    private let account: String
    private let acceptButton = Button(label: "groups.demo.inviteAccept".localized(GroupsDemo.bruno.name))

    init(groupId: String, groupName: String, account: String) {
        self.groupId = groupId
        self.groupName = groupName
        self.account = account
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "groups.demo.inviteTitle".localized(groupName)
        view.backgroundColor = Colors.sheetSurface
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })

        let banner = UILabel()
        banner.text = "groups.demo.inviteBanner".localized
        banner.font = Fonts.textXS.font
        banner.textColor = Colors.warningAmber
        banner.numberOfLines = 0
        let bannerBox = UIView()
        bannerBox.backgroundColor = Colors.lowAmber
        bannerBox.layer.cornerRadius = CornerRadius.large
        banner.translatesAutoresizingMaskIntoConstraints = false
        bannerBox.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: bannerBox.topAnchor, constant: Metrics.spacing3),
            banner.bottomAnchor.constraint(equalTo: bannerBox.bottomAnchor, constant: -Metrics.spacing3),
            banner.leadingAnchor.constraint(equalTo: bannerBox.leadingAnchor, constant: Metrics.spacing3),
            banner.trailingAnchor.constraint(equalTo: bannerBox.trailingAnchor, constant: -Metrics.spacing3),
        ])

        let text = UILabel()
        text.text = "groups.demo.inviteText".localized
        text.font = Fonts.textSM.font
        text.textColor = Colors.gray700
        text.numberOfLines = 0

        let link = UILabel()
        link.text = "https://www.icloud.com/share/0Demo-\(groupId.suffix(6))#\(groupName)"
        link.font = Fonts.textXS.font
        link.textColor = Colors.accentText
        link.lineBreakMode = .byTruncatingMiddle
        let linkBox = UIView()
        linkBox.backgroundColor = GroupsUI.cardRow
        linkBox.layer.cornerRadius = CornerRadius.large
        linkBox.layer.borderWidth = 1
        linkBox.dynamicBorderColor = Colors.gray300
        link.translatesAutoresizingMaskIntoConstraints = false
        linkBox.addSubview(link)
        NSLayoutConstraint.activate([
            link.topAnchor.constraint(equalTo: linkBox.topAnchor, constant: Metrics.spacing3),
            link.bottomAnchor.constraint(equalTo: linkBox.bottomAnchor, constant: -Metrics.spacing3),
            link.leadingAnchor.constraint(equalTo: linkBox.leadingAnchor, constant: Metrics.spacing3),
            link.trailingAnchor.constraint(equalTo: linkBox.trailingAnchor, constant: -Metrics.spacing3),
        ])

        let channels = UIStackView()
        channels.distribution = .fillEqually
        channels.spacing = Metrics.spacing2
        for (symbol, name) in [("message.fill", "Messages"), ("phone.bubble.fill", "WhatsApp"), ("envelope.fill", "Mail"), ("link", "groups.demo.copyLink".localized)] {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol)
            config.imagePlacement = .top
            config.imagePadding = 6
            var title = AttributedString(name)
            title.font = Fonts.textXS.font
            config.attributedTitle = title
            config.baseForegroundColor = Colors.iconAccent
            let button = UIButton(configuration: config)
            button.isEnabled = false
            channels.addArrangedSubview(button)
        }

        acceptButton.addAction(UIAction { [weak self] _ in self?.simulateAccept() }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [bannerBox, text, linkBox, channels, acceptButton])
        stack.axis = .vertical
        stack.spacing = Metrics.spacing4
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing4),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing5),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing5),
        ])
    }

    private func simulateAccept() {
        acceptButton.startLoading()
        let groupId = groupId, account = account
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try GroupsDemo.simulateInviteAccepted(groupId: groupId, account: account) }
            DispatchQueue.main.async {
                self.acceptButton.stopLoading()
                switch result {
                case .success: self.dismiss(animated: true)
                case .failure(let error): GroupsUI.showError(error, from: self)
                }
            }
        }
    }
}
#endif
