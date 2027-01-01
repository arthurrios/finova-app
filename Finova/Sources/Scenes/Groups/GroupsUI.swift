//
//  GroupsUI.swift
//  Finova
//
//  Small pieces the family group screens share (step 6b): the member row with an initials
//  avatar (the old 1.6.0 GroupMemberCell look: magenta circle, bold name, grey role), a switch
//  row, sheet presentation and the "no access" alert for a group that may not be the active one.
//

import UIKit

enum GroupsUI {
    /// A nav controller in the app's sheet style (magenta tint, large and medium detents).
    static func sheet(_ root: UIViewController, medium: Bool = false) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        nav.view.tintColor = Colors.mainMagenta
        nav.navigationBar.titleTextAttributes = [.font: Fonts.titleMD.font, .foregroundColor: Colors.gray700]
        if let sheet = nav.sheetPresentationController {
            sheet.detents = medium ? [.medium(), .large()] : [.large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = CornerRadius.bottomSheet
        }
        return nav
    }

    /// Cards and rows on a group sheet: white in light mode; in dark mode one step above the sheet,
    /// so grouped sections stay visible (the shared `sheetRow` matches the sheet there).
    static let cardRow = UIColor {
        $0.userInterfaceStyle == .dark
            ? Colors.inverseSurface.resolvedColor(with: $0)
            : Colors.surface.resolvedColor(with: $0)
    }

    static func styleTable(_ tableView: UITableView) {
        tableView.backgroundColor = Colors.sheetSurface
        tableView.separatorColor = Colors.gray300
        tableView.sectionHeaderTopPadding = Metrics.spacing2
    }

    /// "Ana did not give you access to invite people." for `group` (not necessarily the active one).
    static func showDenied(_ denial: GroupDenial, action: GroupAction, group: FamilyGroup?, from presenter: UIViewController) {
        let text = GroupLockedAction.message(for: denial, action: action, group: group)
        let alert = UIAlertController(title: "groups.denied.title".localized, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presenter.present(alert, animated: true)
    }

    /// Shown for a Google Drive group invite while Drive groups are off: a plain note, no join.
    static func driveGroupsUnavailableAlert() -> UIAlertController {
        let alert = UIAlertController(title: "groups.invite.drive.unavailable.title".localized,
                                      message: "groups.invite.drive.unavailable.message".localized,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        return alert
    }

    /// Google's sign-in sheet closed with Cancel (kGIDSignInErrorCodeCanceled).
    static func isGoogleSignInCancel(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "com.google.GIDSignIn" && nsError.code == -5
    }

    /// A readable sentence for a failed group action.
    static func message(for error: Error) -> String {
        if let denied = error as? GroupWriteDenied { return denied.localizedDescription }
        // Any other Google sign-in failure is about Google Drive, never iCloud.
        if (error as NSError).domain == "com.google.GIDSignIn" { return "groups.error.driveAccess".localized }
        if let drive = error as? DriveSyncError {
            if DriveRESTClient.needsReconnect(drive) { return "groups.error.driveAccess".localized }
            return "groups.error.drive".localized
        }
        if let slot = error as? DriveSlotError {
            switch slot {
            case .notAllPicked: return "groups.error.files".localized
            case .full: return "groups.error.full".localized
            case .needsNewerApp: return "groups.error.newerApp".localized
            case .oldGroup: return "groups.error.oldGroup".localized
            case .noSlot, .busy: return "groups.error.drive".localized
            }
        }
        if error is DriveFilePickError { return "groups.error.files".localized }
        if let group = error as? DriveGroupError {
            switch group {
            case .peopleOnDrive: return "groups.error.peopleOnDrive".localized
            case .alreadyOnICloud: return "groups.error.alreadyOnICloud".localized
            case .alsoInDrive: return "groups.error.alsoInDrive".localized
            case .stillMoving: return "groups.error.stillMoving".localized
            case .noKey: return "groups.error.noKey".localized
            case .folderNotReachable, .wrongOwner: return "groups.join.error.drive".localized
            }
        }
        guard let error = error as? GroupServiceError else { return "groups.error.generic".localized }
        switch error {
        case .notAllowed(let denial): return GroupLockedAction.message(for: denial, action: .rename, group: nil)
        case .cannotOwnGroups: return "groups.create.gate".localized
        case .hasLimitedPeople: return "family.error.driveLimits".localized
        case .backupFailed: return "groups.error.backup".localized
        case .notSignedIn: return "groups.join.error.signIn".localized
        case .unknownGroup, .noShare, .notAGroupShare, .otherICloudAccount: return "groups.error.generic".localized
        }
    }

    static func showError(_ error: Error, from presenter: UIViewController) {
        // The user closed Google's sheet: their choice, not a failure (it said "check iCloud").
        if isGoogleSignInCancel(error) { return }
        logError("[Groups] Screen action failed: \(error)")
        Logger.errorCode("[Groups] Screen action failed:", error)
        #if DEBUG || SYNCTEST
        // Test builds keep the last screen error where a test can copy it off the phone.
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("sync-debug") {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? "\(Date()) \(String(reflecting: error))\n".write(
                to: dir.appendingPathComponent("groups-error.txt"), atomically: true, encoding: .utf8)
        }
        #endif
        let alert = UIAlertController(title: "groups.error.title".localized, message: message(for: error),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presenter.present(alert, animated: true)
    }

    static func lockImage() -> UIImageView {
        let view = UIImageView(image: UIImage(systemName: GroupLockedAction.lockSymbol,
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        view.tintColor = Colors.gray500
        return view
    }

    static func headerLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text.uppercased()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        return label
    }
}

/// Initials in a magenta circle (greyed for a former member).
final class GroupAvatarView: UIView {
    private let label = UILabel()
    /// The member's profile photo, when they have one (`GroupFaces`).
    private let imageView = UIImageView()
    private let size: CGFloat

    init(size: CGFloat = 36) {
        self.size = size
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = size / 2
        clipsToBounds = true
        label.font = Fonts(size: size * 0.4, weight: .bold).font
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        imageView.contentMode = .scaleAspectFill
        imageView.isHidden = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// A picture instead of initials. Nil goes back to the initials.
    func setImage(_ image: UIImage?) {
        imageView.image = image
        imageView.isHidden = image == nil
        label.isHidden = image != nil
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(initials: String, muted: Bool) {
        label.text = initials
        label.textColor = muted ? Colors.gray400 : Colors.accentText
        backgroundColor = muted ? Colors.gray300 : Colors.lowMagenta
        layer.borderWidth = muted ? 0 : 1
        dynamicBorderColor = muted ? nil : Colors.mainMagenta.withAlphaComponent(0.35)
    }
}

final class GroupMemberCell: UITableViewCell {
    static let reuseId = "GroupMemberCell"
    private let avatar = GroupAvatarView()
    private let nameLabel = UILabel()
    private let roleLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = GroupsUI.cardRow
        nameLabel.font = Fonts.textSMBold.font
        nameLabel.adjustsFontForContentSizeCategory = true
        roleLabel.font = Fonts.textXS.font
        roleLabel.textColor = Colors.gray500
        let text = UIStackView(arrangedSubviews: [nameLabel, roleLabel])
        text.axis = .vertical
        text.spacing = 2
        let row = UIStackView(arrangedSubviews: [avatar, text])
        row.alignment = .center
        row.spacing = Metrics.spacing3
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Metrics.spacing2),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Metrics.spacing2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ row: GroupDetailsViewModel.MemberRow, photo: UIImage?, locked: Bool) {
        avatar.configure(initials: row.initials, muted: row.isFormer)
        avatar.setImage(row.isFormer ? nil : photo)
        nameLabel.text = row.title
        nameLabel.textColor = row.isFormer ? Colors.gray400 : Colors.gray700
        roleLabel.text = row.subtitle
        roleLabel.textColor = row.isOwner ? Colors.accentText : (row.isFormer ? Colors.gray400 : Colors.gray500)
        accessoryView = nil
        accessoryType = .none
        selectionStyle = .default
        if row.opensPermissions {
            accessoryType = .disclosureIndicator
        } else if locked {
            accessoryView = GroupsUI.lockImage()
        } else {
            selectionStyle = .none
        }
        accessibilityLabel = "\(row.title), \(row.subtitle)"
    }
}

/// A row with a title, an optional detail line and a switch.
final class GroupSwitchCell: UITableViewCell {
    let toggle = UISwitch()
    var onChange: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = GroupsUI.cardRow
        selectionStyle = .none
        toggle.onTintColor = Colors.mainMagenta
        toggle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onChange?(self.toggle.isOn)
        }, for: .valueChanged)
        accessoryView = toggle
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, detail: String?, isOn: Bool, enabled: Bool = true, image: String? = nil) {
        var content = defaultContentConfiguration()
        content.text = title
        content.textProperties.font = Fonts.textSMBold.font
        content.textProperties.color = enabled ? Colors.gray700 : Colors.gray400
        content.secondaryText = detail
        content.secondaryTextProperties.font = Fonts.textXS.font
        content.secondaryTextProperties.color = Colors.gray500
        if let image {
            content.image = UIImage(systemName: image)
            content.imageProperties.tintColor = enabled ? Colors.iconAccent : Colors.gray400
        }
        content.textToSecondaryTextVerticalPadding = 2
        contentConfiguration = content
        toggle.isOn = isOn
        toggle.isEnabled = enabled
    }
}

/// How far the copy of a group to Google Drive is: what it does, the count, and the sync screen's bar.
final class GroupCopyProgressCell: UITableViewCell {
    static let reuseId = "GroupCopyProgressCell"
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let percentLabel = UILabel()
    private let bar = SyncProgressBar()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = GroupsUI.cardRow
        selectionStyle = .none
        titleLabel.font = Fonts.textSMBold.font
        titleLabel.textColor = Colors.gray700
        titleLabel.numberOfLines = 0
        percentLabel.font = Fonts.textSMBold.font
        percentLabel.textColor = Colors.accentText
        percentLabel.setContentHuggingPriority(.required, for: .horizontal)
        percentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailLabel.font = Fonts.textXS.font
        detailLabel.textColor = Colors.gray500
        detailLabel.numberOfLines = 0

        let top = UIStackView(arrangedSubviews: [titleLabel, percentLabel])
        top.spacing = Metrics.spacing3
        top.alignment = .firstBaseline
        let stack = UIStackView(arrangedSubviews: [top, bar, detailLabel])
        stack.axis = .vertical
        stack.spacing = Metrics.spacing2
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 8),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Metrics.spacing3),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Metrics.spacing3),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The bar's loops start with a width, and iOS drops them when the row leaves the screen.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        layoutIfNeeded()
        bar.startAnimating()
    }

    func show(_ text: (title: String, detail: String, fraction: Double?)) {
        titleLabel.text = text.title
        detailLabel.text = text.detail
        percentLabel.text = text.fraction.map { "\(Int($0 * 100))%" }
        percentLabel.isHidden = text.fraction == nil
        bar.setFraction(text.fraction)
    }
}
