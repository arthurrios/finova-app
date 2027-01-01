//
//  CreateGroupViewController.swift
//  Finova
//
//  "Create group" (family groups step 6b): a name and a currency. Owning a group is gated by
//  `GroupOwnershipGate`; the group is made through `GroupCloudKitService.createGroup` (its iCloud
//  zone and share), then becomes the active space.
//

import UIKit

final class CreateGroupViewController: UIViewController {

    private let viewModel: CreateGroupViewModel
    /// Called after the group was made and switched to.
    var onCreated: ((FamilyGroup) -> Void)?

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let nameField = UITextField()
    private let copySwitch = UISwitch()
    private let currencyButton = UIButton(type: .system)
    private let placeButton = UIButton(type: .system)
    private let footnote = UILabel()
    private let gateLabel = UILabel()
    private let createButton = Button(label: "budgetGroups.create.button".localized)

    init(viewModel: CreateGroupViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "budgetGroups.create.title".localized
        view.backgroundColor = Colors.sheetSurface
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        }
        setupView()
        update()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if viewModel.canOwnGroups { nameField.becomeFirstResponder() }
    }

    private func setupView() {
        iconView.image = UIImage(systemName: "person.3.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold))
        iconView.tintColor = Colors.iconAccent
        iconView.contentMode = .center
        iconView.backgroundColor = Colors.lowMagenta
        iconView.layer.cornerRadius = 32
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = "groups.create.heading".localized
        titleLabel.font = Fonts.titleMD.font
        titleLabel.textColor = Colors.gray700
        titleLabel.numberOfLines = 0

        messageLabel.text = "groups.create.message".localized
        messageLabel.font = Fonts.textSM.font
        messageLabel.textColor = Colors.gray500
        messageLabel.numberOfLines = 0

        nameField.placeholder = "budgetGroups.create.namePlaceholder".localized
        nameField.font = Fonts.input.font
        nameField.textColor = Colors.gray700
        nameField.backgroundColor = GroupsUI.cardRow
        nameField.layer.cornerRadius = CornerRadius.large
        nameField.layer.borderWidth = 1
        nameField.dynamicBorderColor = Colors.gray300
        nameField.autocapitalizationType = .words
        nameField.returnKeyType = .done
        nameField.clearButtonMode = .whileEditing
        nameField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: Metrics.spacing4, height: 1))
        nameField.leftViewMode = .always
        nameField.accessibilityLabel = "groupDetails.name.label".localized
        nameField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.viewModel.name = String((self.nameField.text ?? "").prefix(CreateGroupViewModel.maxNameLength))
            self.update()
        }, for: .editingChanged)
        // "Done" only closes the keyboard: the group is made by the Create button alone, after the
        // person has seen the choices under the keyboard (currency, copy my personal data).
        nameField.addAction(UIAction { [weak self] _ in self?.nameField.resignFirstResponder() }, for: .editingDidEndOnExit)

        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Metrics.spacing4, bottom: 0, trailing: Metrics.spacing4)
        currencyButton.configuration = config
        currencyButton.contentHorizontalAlignment = .fill
        currencyButton.backgroundColor = GroupsUI.cardRow
        currencyButton.layer.cornerRadius = CornerRadius.large
        currencyButton.layer.borderWidth = 1
        currencyButton.dynamicBorderColor = Colors.gray300
        currencyButton.showsMenuAsPrimaryAction = true
        currencyButton.menu = currencyMenu()

        placeButton.configuration = config
        placeButton.contentHorizontalAlignment = .fill
        placeButton.backgroundColor = GroupsUI.cardRow
        placeButton.layer.cornerRadius = CornerRadius.large
        placeButton.layer.borderWidth = 1
        placeButton.dynamicBorderColor = Colors.gray300
        placeButton.showsMenuAsPrimaryAction = true
        placeButton.menu = placeMenu()

        gateLabel.text = "groups.create.gate".localized
        gateLabel.font = Fonts.textSM.font
        gateLabel.textColor = Colors.warningAmber
        gateLabel.numberOfLines = 0

        createButton.addAction(UIAction { [weak self] _ in self?.create() }, for: .touchUpInside)

        let nameCaption = GroupsUI.headerLabel("groupDetails.name.label".localized)
        let currencyCaption = GroupsUI.headerLabel("groupDetails.currency.title".localized)
        let placeCaption = GroupsUI.headerLabel("groups.create.place.title".localized)
        footnote.text = "groups.create.footnote".localized
        footnote.font = Fonts.textXS.font
        footnote.textColor = Colors.gray500
        footnote.numberOfLines = 0

        copySwitch.onTintColor = Colors.mainMagenta
        let copyLabel = UILabel()
        copyLabel.text = "groups.copy.switch".localized
        copyLabel.font = Fonts.textSM.font
        copyLabel.textColor = Colors.gray700
        copyLabel.numberOfLines = 0
        copySwitch.accessibilityLabel = copyLabel.text
        let copyRow = UIStackView(arrangedSubviews: [copyLabel, copySwitch])
        copyRow.alignment = .center
        copyRow.spacing = Metrics.spacing4
        let copyNote = UILabel()
        copyNote.text = "groups.copy.confirmMessage".localized
        copyNote.font = Fonts.textXS.font
        copyNote.textColor = Colors.gray500
        copyNote.numberOfLines = 0

        // Lawyer-approved line (2026-12-15): how group data and alerts travel. Word for word.
        let privacyNote = UILabel()
        privacyNote.text = "groups.privacy.syncAndAlerts".localized
        privacyNote.font = Fonts.textXS.font
        privacyNote.textColor = Colors.gray500
        privacyNote.numberOfLines = 0

        let iconRow = UIView()
        iconRow.addSubview(iconView)
        let stack = UIStackView(arrangedSubviews: [iconRow, titleLabel, messageLabel, nameCaption, nameField,
                                                   currencyCaption, currencyButton, placeCaption, placeButton,
                                                   copyRow, copyNote, privacyNote,
                                                   footnote, gateLabel, createButton])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = Metrics.spacing2
        // Drive groups wait for Google's app verification: only test builds offer them.
        placeCaption.isHidden = !SyncPlace.driveGroupsAvailable
        placeButton.isHidden = !SyncPlace.driveGroupsAvailable
        stack.setCustomSpacing(Metrics.spacing4, after: iconRow)
        stack.setCustomSpacing(Metrics.spacing5, after: messageLabel)
        stack.setCustomSpacing(Metrics.spacing4, after: nameField)
        stack.setCustomSpacing(Metrics.spacing5, after: currencyButton)
        stack.setCustomSpacing(Metrics.spacing5, after: placeButton)
        stack.setCustomSpacing(Metrics.spacing4, after: copyNote)
        stack.setCustomSpacing(Metrics.spacing4, after: privacyNote)
        stack.setCustomSpacing(Metrics.spacing5, after: footnote)
        stack.setCustomSpacing(Metrics.spacing4, after: gateLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        setupCoachMarkTargets(copyRow: copyRow)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Metrics.spacing5),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing5),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),
            iconView.heightAnchor.constraint(equalToConstant: 64),
            iconView.widthAnchor.constraint(equalToConstant: 64),
            iconView.topAnchor.constraint(equalTo: iconRow.topAnchor),
            iconView.bottomAnchor.constraint(equalTo: iconRow.bottomAnchor),
            iconView.leadingAnchor.constraint(equalTo: iconRow.leadingAnchor),
            nameField.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),
            currencyButton.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),
            placeButton.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),
        ])
    }

    private func setupCoachMarkTargets(copyRow: UIView) {
        view.accessibilityIdentifier = CoachMarkTarget.groupCreateForm.rawValue
        nameField.accessibilityIdentifier = CoachMarkTarget.groupCreateName.rawValue
        nameField.addAction(UIAction { [weak self] _ in
            guard self?.nameField.text?.isEmpty == false else { return }
            CoachMarkCenter.shared.post(.fieldFilled(.groupCreateName))
        }, for: .editingDidEnd)
        placeButton.accessibilityIdentifier = CoachMarkTarget.groupCreatePlace.rawValue
        copyRow.accessibilityIdentifier = CoachMarkTarget.groupCreateCopy.rawValue
        createButton.accessibilityIdentifier = CoachMarkTarget.groupCreateSave.rawValue
    }

    private static func placeTitle(_ place: SyncPlace) -> String {
        place == .drive ? "groups.create.place.drive".localized : "groups.create.place.icloud".localized
    }

    private func placeMenu() -> UIMenu {
        UIMenu(children: [SyncPlace.icloud, .drive].map { place in
            UIAction(title: Self.placeTitle(place), state: place == viewModel.place ? .on : .off) { [weak self] _ in
                self?.viewModel.place = place
                self?.placeButton.menu = self?.placeMenu()
                self?.update()
            }
        })
    }

    private func currencyMenu() -> UIMenu {
        let options = SettingsViewModel.availableCurrencies
        return UIMenu(children: options.map { option in
            UIAction(title: "\(option.code) - \(option.name)", state: option.code == viewModel.currency ? .on : .off) { [weak self] _ in
                self?.viewModel.currency = option.code
                self?.currencyButton.menu = self?.currencyMenu()
                self?.update()
            }
        })
    }

    private func update() {
        var config = currencyButton.configuration ?? .plain()
        let name = SettingsViewModel.availableCurrencies.first { $0.code == viewModel.currency }?.name ?? ""
        var title = AttributedString("\(viewModel.currency)  \(name)")
        title.font = Fonts.input.font
        title.foregroundColor = Colors.gray700
        config.attributedTitle = title
        config.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        config.imagePlacement = .trailing
        config.baseForegroundColor = Colors.gray500
        currencyButton.configuration = config

        var placeConfig = placeButton.configuration ?? .plain()
        var placeText = AttributedString(Self.placeTitle(viewModel.place))
        placeText.font = Fonts.input.font
        placeText.foregroundColor = Colors.gray700
        placeConfig.attributedTitle = placeText
        placeConfig.image = config.image
        placeConfig.imagePlacement = .trailing
        placeConfig.baseForegroundColor = Colors.gray500
        placeButton.configuration = placeConfig
        footnote.text = viewModel.place == .drive ? "groups.create.footnote.drive".localized : "groups.create.footnote".localized

        gateLabel.isHidden = viewModel.canOwnGroups
        nameField.isEnabled = viewModel.canOwnGroups
        createButton.variant = viewModel.isValid ? .base : .outlinedDisabled
    }

    private func create(afterReconnect: Bool = false) {
        guard viewModel.isValid else { return }
        // A Drive group needs the Google Drive permission (`drive.file`) first.
        if viewModel.place == .drive, !DriveRESTClient.groupsConnected {
            DriveRESTClient.connectGroups(presenting: self) { [weak self] result in
                switch result {
                case .success: self?.create()
                case .failure(let error): if let self { GroupsUI.showError(error, from: self) }
                }
            }
            return
        }
        createButton.startLoading()
        nameField.resignFirstResponder()
        Task { @MainActor in
            do {
                let group = try await viewModel.submit()
                if copySwitch.isOn, let account = ActiveSpace.shared.currentAccount {
                    // The group exists either way: a failed copy can be run again from its screen.
                    do { try GroupPersonalCopy.run(groupId: group.id, account: account) } catch {
                        logError("[Groups] Starting copy failed: \(error)")
                    }
                }
                createButton.stopLoading()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                CoachMarkCenter.shared.post(.groupCreated)
                if let onCreated { onCreated(group) } else { dismiss(animated: true) }
            } catch {
                createButton.stopLoading()
                // Google refused the saved login (access taken back): Google's sheet, then once more.
                if viewModel.place == .drive, !afterReconnect, DriveRESTClient.needsReconnect(error) {
                    DriveRESTClient.reconnectGroups(presenting: self) { [weak self] result in
                        switch result {
                        case .success: self?.create(afterReconnect: true)
                        case .failure(let error): if let self { GroupsUI.showError(error, from: self) }
                        }
                    }
                    return
                }
                GroupsUI.showError(error, from: self)
            }
        }
    }
}
