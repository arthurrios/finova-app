//
//  SettingsView.swift
//  Finova
//
//  Created by Arthur Rios on 17/07/25.
//

import GoogleMobileAds
import UIKit

final class SettingsView: UIView {
    weak var delegate: SettingsViewDelegate?
    
    private let scrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.showsVerticalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()
    
    private let contentStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing4
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()
    
    private let headerContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setHeaderHeight(reduction: 12)
        return view
    }()
    
    private let headerItemsView: UIView = {
        let view = UIView()
        view.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing4, leading: Metrics.spacing5, bottom: Metrics.spacing5,
            trailing: Metrics.spacing5)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private let backButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(named: "chevronLeft")?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.imageView?.contentMode = .scaleAspectFit
        button.translatesAutoresizingMaskIntoConstraints = false

        if #available(iOS 26.0, *) {
            button.tintColor = Colors.gray700
        } else {
            button.tintColor = Colors.gray500
        }

        return button
    }()

    private lazy var backButtonGlassContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }()
    
    private let headerTitleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.text = "settings.header.title".localized
        label.applyStyle()
        label.textColor = Colors.gray700
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    // Security Section
    private let securityHeaderView = createSectionHeader(title: "settings.section.security".localized)

    let biometricContainer = createSettingContainer()
    private let biometricIconView = createIconView(imageName: "faceid")
    let biometricLabel = createSettingLabel(text: "Face ID / Touch ID")
    let biometricSwitch: UISwitch = {
        let toggle = UISwitch()
        toggle.onTintColor = Colors.mainMagenta
        toggle.translatesAutoresizingMaskIntoConstraints = false
        return toggle
    }()

    // Preferences Section
    private let preferencesHeaderView = createSectionHeader(title: "settings.section.preferences".localized)

    private let currencyContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let currencyIconView = createIconView(imageName: "dollarsign.circle")
    private let currencyLabel = createSettingLabel(text: "settings.currency.title".localized)
    let currencyValueLabel = createDetailLabel(text: "")
    private let currencyChevron = createChevronView()

    /// Theme: System (follows the phone, the default), Light or Dark.
    private let appearanceContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let appearanceIconView = createIconView(imageName: "circle.lefthalf.filled")
    private let appearanceLabel = createSettingLabel(text: "settings.appearance.title".localized)
    let appearanceValueLabel = createDetailLabel(text: AppearanceMode.current.localizedTitle)
    private let appearanceChevron = createChevronView()

    let translateTagsContainer = createSettingContainer(growsWithText: true)
    private let translateTagsIconView = createIconView(imageName: "character.book.closed")
    private let translateTagsLabel = createSettingLabel(text: "settings.translateTags.title".localized)
    let translateTagsSwitch: UISwitch = {
        let toggle = UISwitch()
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.onTintColor = Colors.mainMagenta
        return toggle
    }()

    /// Hidden until a pass reports a pair the device has not downloaded. Offered here rather than
    /// prompted automatically: the system download sheet belongs to a screen the user chose to be on.
    let downloadLanguagesContainer: UIView = {
        let container = createSettingContainer(growsWithText: true)
        container.isUserInteractionEnabled = true
        container.isHidden = true
        return container
    }()
    private let downloadLanguagesIconView = createIconView(imageName: "arrow.down.circle")
    private let downloadLanguagesLabel = createSettingLabel(
        text: "settings.translateTags.download.title".localized)
    private let downloadLanguagesChevron = createChevronView()

    /// **No value label on this row.** "Download translation languages" is long enough that pairing it
    /// with any right-hand value wraps the title onto two lines at the *default* text size, in a
    /// column where every other row is a single 56pt line. The state lives in the footer instead,
    /// where there is room for a sentence, and the icon carries it at a glance: a grey arrow to
    /// offer, a spinning magenta one in progress, a green check when done, an amber triangle when it
    /// stalled.
    private let translateTagsFooterLabel = createSectionFooter()

    // Data Section
    /// Statement import (CSV, Excel and PDF). This row is its only way in. On for every build
    /// since 2.0 (Arthur, 2026-12-10).
    private static let isStatementImportEnabled = true

    private let dataHeaderView = createSectionHeader(title: "settings.section.data".localized)

    private let importDataContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let importDataIconView = createIconView(imageName: "square.and.arrow.down")
    private let importDataLabel = createSettingLabel(text: "settings.import.title".localized)
    private let importDataChevron = createChevronView()

    // Backups row (Data): make, restore, share and import local backups
    private let backupsContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let backupsIconView = createIconView(imageName: "externaldrive")
    private let backupsLabel = createSettingLabel(text: "settings.backups.title".localized)
    private let backupsChevron = createChevronView()

    // Sync row (Data): Settings → Sync, iCloud and Google Drive. Debug builds only, like the sync.
    private let cloudSyncContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let cloudSyncIconView = createIconView(imageName: "arrow.triangle.2.circlepath.icloud")
    private let cloudSyncLabel = createSettingLabel(text: "settings.cloudSync.title".localized)
    private let cloudSyncChevron = createChevronView()

    // Categories row (Preferences): create, rename, hide and reorder categories
    private let categoriesContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let categoriesIconView = createIconView(imageName: "square.grid.2x2")
    private let categoriesLabel = createSettingLabel(text: "settings.categories.title".localized)
    private let categoriesChevron = createChevronView()

    // Wallets Section (separate balances in other currencies)
    private let walletsHeaderView = createSectionHeader(title: "settings.section.wallets".localized)

    private let walletsContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let walletsIconView = createIconView(imageName: "dollarsign.arrow.circlepath")
    private let walletsLabel = createSettingLabel(text: "settings.wallets.title".localized)
    private let walletsChevron = createChevronView()

    // Family groups Section (shared spaces)
    private let groupsHeaderView = createSectionHeader(title: "groups.settings.title".localized)

    private let groupsContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let groupsIconView = createIconView(imageName: "person.3")
    private let groupsLabel = createSettingLabel(text: "groups.settings.row".localized)
    private let groupsChevron = createChevronView()

    // Guides Section
    private let guidesHeaderView = createSectionHeader(title: "settings.section.guides".localized)

    private let guidesContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let guidesIconView = createIconView(imageName: "lightbulb")
    private let guidesLabel = createSettingLabel(text: "settings.guides.title".localized)
    private let guidesChevron = createChevronView()

    /// Internal builds only (Xcode, Nituva Demo, TestFlight): the micro-interactions tour.
    /// `InternalBuild` keeps it out of the App Store build.
    private let microTourContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let microTourIconView = createIconView(imageName: "hand.tap")
    private let microTourLabel = createSettingLabel(text: "settings.microTour.title".localized)
    private let microTourChevron = createChevronView()
    private let microTourFooterLabel = createSectionFooter(text: "settings.microTour.footer".localized)

    // Notifications Section
    private let notificationsHeaderView = createSectionHeader(title: "settings.section.notifications".localized)

    private let notificationsContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let notificationsIconView = createIconView(imageName: "bell")
    private let notificationsLabel = createSettingLabel(text: "settings.notifications.title".localized)
    private let notificationsChevron = createChevronView()

    // About Section
    private let aboutHeaderView = createSectionHeader(title: "settings.section.about".localized)
    
    private let versionContainer = createSettingContainer()
    private let versionIconView = createIconView(imageName: "info.circle")
    private let versionTitleLabel = createSettingLabel(text: "settings.version.title".localized)
    let versionLabel = createDetailLabel(text: "")

    // Ads (1.7.0): "Privacy choices" (only where Google UMP requires it) and one ad card at the end.
    private let privacyChoicesContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        container.isHidden = true
        return container
    }()
    private let privacyChoicesIconView = createIconView(imageName: "hand.raised")
    private let privacyChoicesLabel = createSettingLabel(text: "settings.privacyChoices.title".localized)
    private let privacyChoicesChevron = createChevronView()
    private let adCardView: NativeAdRowView = {
        let view = NativeAdRowView()
        view.backgroundColor = Colors.gray100
        view.layer.cornerRadius = CornerRadius.large
        view.clipsToBounds = true
        view.isHidden = true
        return view
    }()
    var onPrivacyChoicesTap: (() -> Void)?
    
    #if DEMO
    // Demo account section (Nituva Demo only): sample data or an empty account for trying PDF import.
    // Never compiled into DEBUG or Release: these rows lead to wiping the ledger.
    private let demoAccountHeaderView = createSectionHeader(title: "settings.section.demoAccount".localized)
    private let demoSampleContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let demoSampleIconView = createIconView(imageName: "square.stack.3d.up")
    private let demoSampleLabel = createSettingLabel(text: "settings.demoAccount.sample".localized)
    private let demoSampleCheck = createCheckView()
    private let demoEmptyContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let demoEmptyIconView = createIconView(imageName: "tray")
    private let demoEmptyLabel = createSettingLabel(text: "settings.demoAccount.empty".localized)
    private let demoEmptyCheck = createCheckView()
    private let demoClearContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    private let demoClearIconView = createIconView(imageName: "arrow.counterclockwise", tintColor: Colors.mainRed)
    private let demoClearLabel: UILabel = {
        let label = createSettingLabel(text: "settings.demoAccount.clear".localized)
        label.textColor = Colors.mainRed
        return label
    }()
    private let demoAccountFooterLabel = createSectionFooter()
    /// The row tapped: `.sample` or `.empty`. Fires only for the mode not already active.
    var onDemoAccountModeTap: ((DemoSeedGenerator.AccountMode) -> Void)?
    var onDemoClearEmptyTap: (() -> Void)?
    #endif

    override init(frame: CGRect) {
        super.init(frame: .zero)
        setupView()
        setupActions()
    }
    
    // Account Section
    private let accountHeaderView = createSectionHeader(title: "settings.section.account".localized)
    
    private let deleteAccountContainer: UIView = {
        let container = createSettingContainer()
        container.isUserInteractionEnabled = true
        return container
    }()
    
    private let deleteAccountIconView = createIconView(imageName: "trash", tintColor: Colors.mainRed)
    private let deleteAccountLabel: UILabel = {
        let label = createSettingLabel(text: "settings.delete.account.title".localized)
        label.textColor = Colors.mainRed
        return label
    }()

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupView() {
        backgroundColor = Colors.gray200
        
        backButton.addTarget(self, action: #selector(handleDidTapBackButton), for: .touchUpInside)
        
        addSubview(headerContainerView)
        headerContainerView.addSubview(headerItemsView)
        addSubview(scrollView)
        scrollView.addSubview(contentStackView)
        headerItemsView.addSubview(backButtonGlassContainer)
        backButtonGlassContainer.addSubview(backButton)
        setupBackButtonGlassEffect()
        headerItemsView.addSubview(headerTitleLabel)

        setupSections()
        setupConstraints()
        #if DEMO
        let sectionStarts: [UIView] = [preferencesHeaderView, walletsHeaderView, demoAccountHeaderView,
                                       dataHeaderView, notificationsHeaderView, guidesHeaderView,
                                       aboutHeaderView, accountHeaderView]
        #else
        let sectionStarts: [UIView] = [preferencesHeaderView, walletsHeaderView, dataHeaderView,
                                       notificationsHeaderView, guidesHeaderView, aboutHeaderView,
                                       accountHeaderView]
        #endif
        columnSplitter = StackColumnSplitter(stack: contentStackView, sectionStarts: sectionStarts)
    }

    /// Open iPhone Duo: the sections split into two balanced columns.
    private var columnSplitter: StackColumnSplitter?

    override func layoutSubviews() {
        columnSplitter?.update(for: self)
        super.layoutSubviews()
    }
    
    private func setupSections() {
        // Security section
        contentStackView.addArrangedSubview(securityHeaderView)
        setupBiometricContainer()
        contentStackView.addArrangedSubview(biometricContainer)

        // Preferences section
        contentStackView.addArrangedSubview(preferencesHeaderView)
        setupCurrencyContainer()
        contentStackView.addArrangedSubview(currencyContainer)
        setupAppearanceContainer()
        contentStackView.addArrangedSubview(appearanceContainer)
        setupCategoriesContainer()
        contentStackView.addArrangedSubview(categoriesContainer)
        setupTranslateTagsContainer()
        contentStackView.addArrangedSubview(translateTagsContainer)
        setupDownloadLanguagesContainer()
        contentStackView.addArrangedSubview(downloadLanguagesContainer)
        contentStackView.addArrangedSubview(translateTagsFooterLabel)

        // Wallets section
        contentStackView.addArrangedSubview(walletsHeaderView)
        setupWalletsContainer()
        contentStackView.addArrangedSubview(walletsContainer)

        // Family groups section
        contentStackView.addArrangedSubview(groupsHeaderView)
        setupGroupsContainer()
        contentStackView.addArrangedSubview(groupsContainer)

        #if DEMO
        setupDemoAccountSection()
        #endif

        // Data section
        contentStackView.addArrangedSubview(dataHeaderView)
        setupCloudSyncContainer()
        cloudSyncContainer.accessibilityIdentifier = CoachMarkTarget.settingsSync.rawValue
        contentStackView.addArrangedSubview(cloudSyncContainer)
        setupBackupsContainer()
        backupsContainer.accessibilityIdentifier = CoachMarkTarget.settingsBackups.rawValue
        contentStackView.addArrangedSubview(backupsContainer)
        if Self.isStatementImportEnabled {
            setupImportDataContainer()
            importDataContainer.accessibilityIdentifier = CoachMarkTarget.settingsImport.rawValue
            contentStackView.addArrangedSubview(importDataContainer)
        }

        // Notifications section
        contentStackView.addArrangedSubview(notificationsHeaderView)
        setupNotificationsContainer()
        contentStackView.addArrangedSubview(notificationsContainer)

        // Guides section
        contentStackView.addArrangedSubview(guidesHeaderView)
        setupGuidesContainer()
        contentStackView.addArrangedSubview(guidesContainer)
        if InternalBuild.isInternal {
            setupMicroTourContainer()
            contentStackView.addArrangedSubview(microTourContainer)
            contentStackView.addArrangedSubview(microTourFooterLabel)
        }

        // About section
        contentStackView.addArrangedSubview(aboutHeaderView)
        setupVersionContainer()
        contentStackView.addArrangedSubview(versionContainer)
        setupPrivacyChoicesContainer()
        contentStackView.addArrangedSubview(privacyChoicesContainer)

        // Account Section
        contentStackView.addArrangedSubview(accountHeaderView)
        setupDeleteAccountContainer()
        contentStackView.addArrangedSubview(deleteAccountContainer)

        // Ads: below the last section, never between rows. Hidden (no gap) until an ad loads.
        contentStackView.addArrangedSubview(adCardView)
    }

    /// Ads (1.7.0): shows the ad card, or hides it with no gap left behind.
    func showAd(_ ad: NativeAd?) {
        if let ad { adCardView.bind(ad) }
        adCardView.isHidden = ad == nil
    }

    func setPrivacyChoicesVisible(_ visible: Bool) {
        privacyChoicesContainer.isHidden = !visible
    }

    private func setupPrivacyChoicesContainer() {
        privacyChoicesContainer.addSubview(privacyChoicesIconView)
        privacyChoicesContainer.addSubview(privacyChoicesLabel)
        privacyChoicesContainer.addSubview(privacyChoicesChevron)

        privacyChoicesContainer.isAccessibilityElement = true
        privacyChoicesContainer.accessibilityTraits = .button
        privacyChoicesContainer.accessibilityLabel = privacyChoicesLabel.text

        NSLayoutConstraint.activate([
            privacyChoicesIconView.leadingAnchor.constraint(equalTo: privacyChoicesContainer.leadingAnchor, constant: Metrics.spacing4),
            privacyChoicesIconView.centerYAnchor.constraint(equalTo: privacyChoicesContainer.centerYAnchor),

            privacyChoicesLabel.leadingAnchor.constraint(equalTo: privacyChoicesIconView.trailingAnchor, constant: Metrics.spacing3),
            privacyChoicesLabel.centerYAnchor.constraint(equalTo: privacyChoicesContainer.centerYAnchor),

            privacyChoicesChevron.trailingAnchor.constraint(equalTo: privacyChoicesContainer.trailingAnchor, constant: -Metrics.spacing4),
            privacyChoicesChevron.centerYAnchor.constraint(equalTo: privacyChoicesContainer.centerYAnchor)
        ])
    }

    @objc
    private func privacyChoicesTapped() {
        onPrivacyChoicesTap?()
    }
    
    private func setupBiometricContainer() {
        biometricContainer.addSubview(biometricIconView)
        biometricContainer.addSubview(biometricLabel)
        biometricContainer.addSubview(biometricSwitch)

        NSLayoutConstraint.activate([
            biometricIconView.leadingAnchor.constraint(equalTo: biometricContainer.leadingAnchor, constant: Metrics.spacing4),
            biometricIconView.centerYAnchor.constraint(equalTo: biometricContainer.centerYAnchor),

            biometricLabel.leadingAnchor.constraint(equalTo: biometricIconView.trailingAnchor, constant: Metrics.spacing3),
            biometricLabel.centerYAnchor.constraint(equalTo: biometricContainer.centerYAnchor),

            biometricSwitch.trailingAnchor.constraint(equalTo: biometricContainer.trailingAnchor, constant: -Metrics.spacing4),
            biometricSwitch.centerYAnchor.constraint(equalTo: biometricContainer.centerYAnchor)
        ])
    }

    private func setupCurrencyContainer() {
        currencyContainer.addSubview(currencyIconView)
        currencyContainer.addSubview(currencyLabel)
        currencyContainer.addSubview(currencyValueLabel)
        currencyContainer.addSubview(currencyChevron)

        NSLayoutConstraint.activate([
            currencyIconView.leadingAnchor.constraint(equalTo: currencyContainer.leadingAnchor, constant: Metrics.spacing4),
            currencyIconView.centerYAnchor.constraint(equalTo: currencyContainer.centerYAnchor),

            currencyLabel.leadingAnchor.constraint(equalTo: currencyIconView.trailingAnchor, constant: Metrics.spacing3),
            currencyLabel.centerYAnchor.constraint(equalTo: currencyContainer.centerYAnchor),

            currencyChevron.trailingAnchor.constraint(equalTo: currencyContainer.trailingAnchor, constant: -Metrics.spacing4),
            currencyChevron.centerYAnchor.constraint(equalTo: currencyContainer.centerYAnchor),

            currencyValueLabel.trailingAnchor.constraint(equalTo: currencyChevron.leadingAnchor, constant: -Metrics.spacing2),
            currencyValueLabel.centerYAnchor.constraint(equalTo: currencyContainer.centerYAnchor)
        ])
    }

    private func setupAppearanceContainer() {
        appearanceContainer.addSubview(appearanceIconView)
        appearanceContainer.addSubview(appearanceLabel)
        appearanceContainer.addSubview(appearanceValueLabel)
        appearanceContainer.addSubview(appearanceChevron)

        NSLayoutConstraint.activate([
            appearanceIconView.leadingAnchor.constraint(equalTo: appearanceContainer.leadingAnchor, constant: Metrics.spacing4),
            appearanceIconView.centerYAnchor.constraint(equalTo: appearanceContainer.centerYAnchor),

            appearanceLabel.leadingAnchor.constraint(equalTo: appearanceIconView.trailingAnchor, constant: Metrics.spacing3),
            appearanceLabel.centerYAnchor.constraint(equalTo: appearanceContainer.centerYAnchor),

            appearanceChevron.trailingAnchor.constraint(equalTo: appearanceContainer.trailingAnchor, constant: -Metrics.spacing4),
            appearanceChevron.centerYAnchor.constraint(equalTo: appearanceContainer.centerYAnchor),

            appearanceValueLabel.trailingAnchor.constraint(equalTo: appearanceChevron.leadingAnchor, constant: -Metrics.spacing2),
            appearanceValueLabel.centerYAnchor.constraint(equalTo: appearanceContainer.centerYAnchor)
        ])
    }

    private func setupTranslateTagsContainer() {
        translateTagsLabel.numberOfLines = 0
        translateTagsContainer.addSubview(translateTagsIconView)
        translateTagsContainer.addSubview(translateTagsLabel)
        translateTagsContainer.addSubview(translateTagsSwitch)

        NSLayoutConstraint.activate([
            translateTagsIconView.leadingAnchor.constraint(equalTo: translateTagsContainer.leadingAnchor, constant: Metrics.spacing4),
            translateTagsIconView.centerYAnchor.constraint(equalTo: translateTagsContainer.centerYAnchor),

            translateTagsLabel.leadingAnchor.constraint(equalTo: translateTagsIconView.trailingAnchor, constant: Metrics.spacing3),
            translateTagsLabel.centerYAnchor.constraint(equalTo: translateTagsContainer.centerYAnchor),
            translateTagsLabel.topAnchor.constraint(greaterThanOrEqualTo: translateTagsContainer.topAnchor, constant: Metrics.spacing2),
            translateTagsLabel.trailingAnchor.constraint(lessThanOrEqualTo: translateTagsSwitch.leadingAnchor, constant: -Metrics.spacing2),

            translateTagsSwitch.trailingAnchor.constraint(equalTo: translateTagsContainer.trailingAnchor, constant: -Metrics.spacing4),
            translateTagsSwitch.centerYAnchor.constraint(equalTo: translateTagsContainer.centerYAnchor)
        ])
    }

    private func setupDownloadLanguagesContainer() {
        downloadLanguagesLabel.numberOfLines = 0
        downloadLanguagesContainer.addSubview(downloadLanguagesIconView)
        downloadLanguagesContainer.addSubview(downloadLanguagesLabel)
        downloadLanguagesContainer.addSubview(downloadLanguagesChevron)

        // The whole row reads as one element. Left as three, VoiceOver announces the chevron as an
        // unlabelled image and separates the title from the state it is in.
        downloadLanguagesContainer.isAccessibilityElement = true
        downloadLanguagesContainer.accessibilityTraits = .button

        NSLayoutConstraint.activate([
            downloadLanguagesIconView.leadingAnchor.constraint(equalTo: downloadLanguagesContainer.leadingAnchor, constant: Metrics.spacing4),
            downloadLanguagesIconView.centerYAnchor.constraint(equalTo: downloadLanguagesContainer.centerYAnchor),

            downloadLanguagesLabel.leadingAnchor.constraint(equalTo: downloadLanguagesIconView.trailingAnchor, constant: Metrics.spacing3),
            downloadLanguagesLabel.centerYAnchor.constraint(equalTo: downloadLanguagesContainer.centerYAnchor),
            downloadLanguagesLabel.topAnchor.constraint(greaterThanOrEqualTo: downloadLanguagesContainer.topAnchor, constant: Metrics.spacing2),
            downloadLanguagesLabel.trailingAnchor.constraint(equalTo: downloadLanguagesChevron.leadingAnchor, constant: -Metrics.spacing2),

            downloadLanguagesChevron.trailingAnchor.constraint(equalTo: downloadLanguagesContainer.trailingAnchor, constant: -Metrics.spacing4),
            downloadLanguagesChevron.centerYAnchor.constraint(equalTo: downloadLanguagesContainer.centerYAnchor)
        ])
    }

    // MARK: - Tag translation state

    /// Everything the download row can be. The coordinator decides which one; this view only draws
    /// it. Inferring the state here is how the row previously managed to disappear on a declined
    /// download and never come back.
    enum TranslationDownloadState: Equatable {
        case hidden
        case available(languageName: String)
        case downloading
        case downloaded
        case stalled
    }

    /// The visible translation rows as one rect in this view's coordinate space, so a snapshot test
    /// can crop to them. Nothing in the app uses this.
    var translationGroupFrame: CGRect? {
        let visible = [translateTagsContainer, downloadLanguagesContainer, translateTagsFooterLabel]
            .filter { !$0.isHidden && $0.superview != nil }
        guard let first = visible.first else { return nil }
        return visible.dropFirst().reduce(convert(first.bounds, from: first)) { rect, view in
            rect.union(convert(view.bounds, from: view))
        }
    }

    func setTranslationFooter(_ text: String) {
        translateTagsFooterLabel.text = text
        translateTagsFooterLabel.isHidden = text.isEmpty
    }

    func setTranslationGroupHidden(_ hidden: Bool) {
        translateTagsContainer.isHidden = hidden
        if hidden {
            downloadLanguagesContainer.isHidden = true
            translateTagsFooterLabel.isHidden = true
        }
    }

    func applyDownloadState(_ state: TranslationDownloadState) {
        let wasHidden = downloadLanguagesContainer.isHidden
        downloadLanguagesContainer.isHidden = state == .hidden
        downloadLanguagesIconView.layer.removeAnimation(forKey: "rotationAnimation")

        // Nothing visual says what the state IS except the icon; the words are in the footer. So the
        // accessibility label has to carry it, because an icon's tint is not announced.
        var spokenState: String?

        switch state {
        case .hidden:
            break

        case .available(let languageName):
            downloadLanguagesIconView.image = UIImage(systemName: "arrow.down.circle")
            downloadLanguagesIconView.tintColor = Colors.gray600
            downloadLanguagesChevron.isHidden = false
            downloadLanguagesContainer.isUserInteractionEnabled = true
            downloadLanguagesContainer.accessibilityTraits = .button
            downloadLanguagesContainer.accessibilityHint =
                "settings.translateTags.download.a11y.hint".localized
            spokenState = languageName

        case .downloading:
            downloadLanguagesIconView.image = UIImage(systemName: "arrow.triangle.2.circlepath")
            downloadLanguagesIconView.tintColor = Colors.mainMagenta
            downloadLanguagesChevron.isHidden = true
            // Still tappable. Re-tapping is harmless, and it is the only way back if the user
            // dismissed the system sheet before confirming.
            downloadLanguagesContainer.isUserInteractionEnabled = true
            downloadLanguagesContainer.accessibilityTraits = .button
            downloadLanguagesContainer.accessibilityHint = nil
            spokenState = "settings.translateTags.downloading".localized
            startDownloadIconSpinning()

        case .downloaded:
            downloadLanguagesIconView.image = UIImage(systemName: "checkmark.circle.fill")
            downloadLanguagesIconView.tintColor = Colors.mainGreen
            downloadLanguagesChevron.isHidden = true
            downloadLanguagesContainer.isUserInteractionEnabled = false
            downloadLanguagesContainer.accessibilityTraits = [.button, .notEnabled]
            downloadLanguagesContainer.accessibilityHint = nil
            spokenState = "settings.translateTags.downloaded".localized

        case .stalled:
            downloadLanguagesIconView.image = UIImage(systemName: "exclamationmark.triangle")
            downloadLanguagesIconView.tintColor = Colors.warningAmber
            downloadLanguagesChevron.isHidden = false
            downloadLanguagesContainer.isUserInteractionEnabled = true
            downloadLanguagesContainer.accessibilityTraits = .button
            downloadLanguagesContainer.accessibilityHint =
                "settings.translateTags.download.a11y.hint".localized
            spokenState = "settings.translateTags.retry".localized
        }

        downloadLanguagesContainer.accessibilityLabel = [downloadLanguagesLabel.text, spokenState]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: ", ")

        // The row appearing changes the element count, which VoiceOver has to be told about.
        if wasHidden != downloadLanguagesContainer.isHidden {
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
    }

    private func startDownloadIconSpinning() {
        // The same animation SyncStatusIndicator uses for "in progress", rather than dropping a
        // UIActivityIndicatorView into a Settings row and inventing a second vocabulary for it.
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.toValue = NSNumber(value: Double.pi * 2)
        rotation.duration = 1.5
        rotation.repeatCount = .infinity
        rotation.isCumulative = true
        downloadLanguagesIconView.layer.add(rotation, forKey: "rotationAnimation")
    }

    private func setupImportDataContainer() {
        importDataContainer.addSubview(importDataIconView)
        importDataContainer.addSubview(importDataLabel)
        importDataContainer.addSubview(importDataChevron)

        NSLayoutConstraint.activate([
            importDataIconView.leadingAnchor.constraint(equalTo: importDataContainer.leadingAnchor, constant: Metrics.spacing4),
            importDataIconView.centerYAnchor.constraint(equalTo: importDataContainer.centerYAnchor),

            importDataLabel.leadingAnchor.constraint(equalTo: importDataIconView.trailingAnchor, constant: Metrics.spacing3),
            importDataLabel.centerYAnchor.constraint(equalTo: importDataContainer.centerYAnchor),

            importDataChevron.trailingAnchor.constraint(equalTo: importDataContainer.trailingAnchor, constant: -Metrics.spacing4),
            importDataChevron.centerYAnchor.constraint(equalTo: importDataContainer.centerYAnchor)
        ])
    }

    private func setupCloudSyncContainer() {
        cloudSyncContainer.addSubview(cloudSyncIconView)
        cloudSyncContainer.addSubview(cloudSyncLabel)
        cloudSyncContainer.addSubview(cloudSyncChevron)
        cloudSyncContainer.isAccessibilityElement = true
        cloudSyncContainer.accessibilityTraits = .button
        cloudSyncContainer.accessibilityLabel = cloudSyncLabel.text
        cloudSyncContainer.accessibilityIdentifier = "settingsCloudSyncRow"
        NSLayoutConstraint.activate([
            cloudSyncIconView.leadingAnchor.constraint(equalTo: cloudSyncContainer.leadingAnchor, constant: Metrics.spacing4),
            cloudSyncIconView.centerYAnchor.constraint(equalTo: cloudSyncContainer.centerYAnchor),
            cloudSyncLabel.leadingAnchor.constraint(equalTo: cloudSyncIconView.trailingAnchor, constant: Metrics.spacing3),
            cloudSyncLabel.centerYAnchor.constraint(equalTo: cloudSyncContainer.centerYAnchor),
            cloudSyncChevron.trailingAnchor.constraint(equalTo: cloudSyncContainer.trailingAnchor, constant: -Metrics.spacing4),
            cloudSyncChevron.centerYAnchor.constraint(equalTo: cloudSyncContainer.centerYAnchor)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(cloudSyncTapped))
        cloudSyncContainer.addGestureRecognizer(tap)
    }

    @objc
    private func cloudSyncTapped() {
        delegate?.didTapCloudSync()
    }

    private func setupBackupsContainer() {
        backupsContainer.addSubview(backupsIconView)
        backupsContainer.addSubview(backupsLabel)
        backupsContainer.addSubview(backupsChevron)
        backupsContainer.isAccessibilityElement = true
        backupsContainer.accessibilityTraits = .button
        backupsContainer.accessibilityLabel = backupsLabel.text
        NSLayoutConstraint.activate([
            backupsIconView.leadingAnchor.constraint(equalTo: backupsContainer.leadingAnchor, constant: Metrics.spacing4),
            backupsIconView.centerYAnchor.constraint(equalTo: backupsContainer.centerYAnchor),
            backupsLabel.leadingAnchor.constraint(equalTo: backupsIconView.trailingAnchor, constant: Metrics.spacing3),
            backupsLabel.centerYAnchor.constraint(equalTo: backupsContainer.centerYAnchor),
            backupsChevron.trailingAnchor.constraint(equalTo: backupsContainer.trailingAnchor, constant: -Metrics.spacing4),
            backupsChevron.centerYAnchor.constraint(equalTo: backupsContainer.centerYAnchor)
        ])
    }

    private func setupNotificationsContainer() {
        notificationsContainer.addSubview(notificationsIconView)
        notificationsContainer.addSubview(notificationsLabel)
        notificationsContainer.addSubview(notificationsChevron)

        NSLayoutConstraint.activate([
            notificationsIconView.leadingAnchor.constraint(equalTo: notificationsContainer.leadingAnchor, constant: Metrics.spacing4),
            notificationsIconView.centerYAnchor.constraint(equalTo: notificationsContainer.centerYAnchor),

            notificationsLabel.leadingAnchor.constraint(equalTo: notificationsIconView.trailingAnchor, constant: Metrics.spacing3),
            notificationsLabel.centerYAnchor.constraint(equalTo: notificationsContainer.centerYAnchor),

            notificationsChevron.trailingAnchor.constraint(equalTo: notificationsContainer.trailingAnchor, constant: -Metrics.spacing4),
            notificationsChevron.centerYAnchor.constraint(equalTo: notificationsContainer.centerYAnchor)
        ])
    }
    
    private func setupCategoriesContainer() {
        categoriesContainer.addSubview(categoriesIconView)
        categoriesContainer.addSubview(categoriesLabel)
        categoriesContainer.addSubview(categoriesChevron)
        categoriesContainer.isAccessibilityElement = true
        categoriesContainer.accessibilityTraits = .button
        categoriesContainer.accessibilityLabel = categoriesLabel.text
        NSLayoutConstraint.activate([
            categoriesIconView.leadingAnchor.constraint(equalTo: categoriesContainer.leadingAnchor, constant: Metrics.spacing4),
            categoriesIconView.centerYAnchor.constraint(equalTo: categoriesContainer.centerYAnchor),
            categoriesLabel.leadingAnchor.constraint(equalTo: categoriesIconView.trailingAnchor, constant: Metrics.spacing3),
            categoriesLabel.centerYAnchor.constraint(equalTo: categoriesContainer.centerYAnchor),
            categoriesChevron.trailingAnchor.constraint(equalTo: categoriesContainer.trailingAnchor, constant: -Metrics.spacing4),
            categoriesChevron.centerYAnchor.constraint(equalTo: categoriesContainer.centerYAnchor)
        ])
    }

    private func setupWalletsContainer() {
        walletsContainer.addSubview(walletsIconView)
        walletsContainer.addSubview(walletsLabel)
        walletsContainer.addSubview(walletsChevron)
        walletsContainer.isAccessibilityElement = true
        walletsContainer.accessibilityTraits = .button
        walletsContainer.accessibilityLabel = walletsLabel.text
        NSLayoutConstraint.activate([
            walletsIconView.leadingAnchor.constraint(equalTo: walletsContainer.leadingAnchor, constant: Metrics.spacing4),
            walletsIconView.centerYAnchor.constraint(equalTo: walletsContainer.centerYAnchor),
            walletsLabel.leadingAnchor.constraint(equalTo: walletsIconView.trailingAnchor, constant: Metrics.spacing3),
            walletsLabel.centerYAnchor.constraint(equalTo: walletsContainer.centerYAnchor),
            walletsChevron.trailingAnchor.constraint(equalTo: walletsContainer.trailingAnchor, constant: -Metrics.spacing4),
            walletsChevron.centerYAnchor.constraint(equalTo: walletsContainer.centerYAnchor)
        ])
    }

    private func setupGroupsContainer() {
        groupsContainer.addSubview(groupsIconView)
        groupsContainer.addSubview(groupsLabel)
        groupsContainer.addSubview(groupsChevron)
        groupsContainer.isAccessibilityElement = true
        groupsContainer.accessibilityTraits = .button
        groupsContainer.accessibilityLabel = groupsLabel.text
        NSLayoutConstraint.activate([
            groupsIconView.leadingAnchor.constraint(equalTo: groupsContainer.leadingAnchor, constant: Metrics.spacing4),
            groupsIconView.centerYAnchor.constraint(equalTo: groupsContainer.centerYAnchor),
            groupsLabel.leadingAnchor.constraint(equalTo: groupsIconView.trailingAnchor, constant: Metrics.spacing3),
            groupsLabel.centerYAnchor.constraint(equalTo: groupsContainer.centerYAnchor),
            groupsChevron.trailingAnchor.constraint(equalTo: groupsContainer.trailingAnchor, constant: -Metrics.spacing4),
            groupsChevron.centerYAnchor.constraint(equalTo: groupsContainer.centerYAnchor)
        ])
    }

    private func setupGuidesContainer() {
        guidesContainer.addSubview(guidesIconView)
        guidesContainer.addSubview(guidesLabel)
        guidesContainer.addSubview(guidesChevron)

        guidesContainer.isAccessibilityElement = true
        guidesContainer.accessibilityTraits = .button
        guidesContainer.accessibilityLabel = guidesLabel.text

        NSLayoutConstraint.activate([
            guidesIconView.leadingAnchor.constraint(equalTo: guidesContainer.leadingAnchor, constant: Metrics.spacing4),
            guidesIconView.centerYAnchor.constraint(equalTo: guidesContainer.centerYAnchor),

            guidesLabel.leadingAnchor.constraint(equalTo: guidesIconView.trailingAnchor, constant: Metrics.spacing3),
            guidesLabel.centerYAnchor.constraint(equalTo: guidesContainer.centerYAnchor),

            guidesChevron.trailingAnchor.constraint(equalTo: guidesContainer.trailingAnchor, constant: -Metrics.spacing4),
            guidesChevron.centerYAnchor.constraint(equalTo: guidesContainer.centerYAnchor)
        ])
    }

    private func setupMicroTourContainer() {
        microTourContainer.addSubview(microTourIconView)
        microTourContainer.addSubview(microTourLabel)
        microTourContainer.addSubview(microTourChevron)

        microTourContainer.isAccessibilityElement = true
        microTourContainer.accessibilityTraits = .button
        microTourContainer.accessibilityLabel = microTourLabel.text

        NSLayoutConstraint.activate([
            microTourIconView.leadingAnchor.constraint(equalTo: microTourContainer.leadingAnchor, constant: Metrics.spacing4),
            microTourIconView.centerYAnchor.constraint(equalTo: microTourContainer.centerYAnchor),

            microTourLabel.leadingAnchor.constraint(equalTo: microTourIconView.trailingAnchor, constant: Metrics.spacing3),
            microTourLabel.centerYAnchor.constraint(equalTo: microTourContainer.centerYAnchor),

            microTourChevron.trailingAnchor.constraint(equalTo: microTourContainer.trailingAnchor, constant: -Metrics.spacing4),
            microTourChevron.centerYAnchor.constraint(equalTo: microTourContainer.centerYAnchor)
        ])

        microTourContainer.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(microTourTapped)))
    }

    @objc private func microTourTapped() {
        delegate?.didTapMicroInteractionsTour()
    }

    /// The version row was held for 3 seconds. Opens the family preview in internal builds; the row
    /// says nothing about it, so the testers don't meet an unfinished feature.
    var onVersionHold: (() -> Void)?

    @objc private func versionHeld(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { onVersionHold?() }
    }

    private func setupVersionContainer() {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(versionHeld(_:)))
        hold.minimumPressDuration = 3
        versionContainer.addGestureRecognizer(hold)
        versionContainer.addSubview(versionIconView)
        versionContainer.addSubview(versionTitleLabel)
        versionContainer.addSubview(versionLabel)
        
        NSLayoutConstraint.activate([
            versionIconView.leadingAnchor.constraint(equalTo: versionContainer.leadingAnchor, constant: Metrics.spacing4),
            versionIconView.centerYAnchor.constraint(equalTo: versionContainer.centerYAnchor),
            
            versionTitleLabel.leadingAnchor.constraint(equalTo: versionIconView.trailingAnchor, constant: Metrics.spacing3),
            versionTitleLabel.centerYAnchor.constraint(equalTo: versionContainer.centerYAnchor),
            
            versionLabel.trailingAnchor.constraint(equalTo: versionContainer.trailingAnchor, constant: -Metrics.spacing4),
            versionLabel.centerYAnchor.constraint(equalTo: versionContainer.centerYAnchor)
        ])
    }
    
    private func setupDeleteAccountContainer() {
        deleteAccountContainer.addSubview(deleteAccountIconView)
        deleteAccountContainer.addSubview(deleteAccountLabel)

        NSLayoutConstraint.activate([
            deleteAccountIconView.leadingAnchor.constraint(equalTo: deleteAccountContainer.leadingAnchor, constant: Metrics.spacing4),
            deleteAccountIconView.centerYAnchor.constraint(equalTo: deleteAccountContainer.centerYAnchor),

            deleteAccountLabel.leadingAnchor.constraint(equalTo: deleteAccountIconView.trailingAnchor, constant: Metrics.spacing3),
            deleteAccountLabel.centerYAnchor.constraint(equalTo: deleteAccountContainer.centerYAnchor)
        ])
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            // Header fixed at top
            headerContainerView.topAnchor.constraint(equalTo: topAnchor),
            headerContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerItemsView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            headerItemsView.leadingAnchor.constraint(equalTo: headerContainerView.leadingAnchor),
            headerItemsView.trailingAnchor.constraint(equalTo: headerContainerView.trailingAnchor),
            headerItemsView.bottomAnchor.constraint(equalTo: headerContainerView.bottomAnchor),

            backButtonGlassContainer.topAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.topAnchor),
            backButtonGlassContainer.leadingAnchor.constraint(
                equalTo: headerItemsView.layoutMarginsGuide.leadingAnchor),
            backButtonGlassContainer.widthAnchor.constraint(equalToConstant: 36),
            backButtonGlassContainer.heightAnchor.constraint(equalToConstant: 36),

            backButton.topAnchor.constraint(equalTo: backButtonGlassContainer.topAnchor),
            backButton.leadingAnchor.constraint(equalTo: backButtonGlassContainer.leadingAnchor),
            backButton.trailingAnchor.constraint(equalTo: backButtonGlassContainer.trailingAnchor),
            backButton.bottomAnchor.constraint(equalTo: backButtonGlassContainer.bottomAnchor),

            headerTitleLabel.leadingAnchor.constraint(
                equalTo: backButtonGlassContainer.trailingAnchor, constant: Metrics.spacing4),
            headerTitleLabel.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),

            // Scroll view fills area below header
            scrollView.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            // Content stack defines scroll content size
            contentStackView.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: Metrics.spacing4),
            contentStackView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: Metrics.spacing4),
            contentStackView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -Metrics.spacing4),
            contentStackView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -Metrics.spacing4),
            contentStackView.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -2 * Metrics.spacing4)
        ])
        backButtonGlassContainer.keepClearOfWindowControls()
    }

    private func setupBackButtonGlassEffect() {
        if #available(iOS 26.0, *) {
            let glassEffect = UIGlassEffect(style: .clear)
            glassEffect.isInteractive = true
            let glassView = UIVisualEffectView(effect: glassEffect)
            glassView.translatesAutoresizingMaskIntoConstraints = false

            backButtonGlassContainer.insertSubview(glassView, at: 0)
            backButtonGlassContainer.layer.cornerRadius = 18
            backButtonGlassContainer.clipsToBounds = true

            NSLayoutConstraint.activate([
                glassView.topAnchor.constraint(equalTo: backButtonGlassContainer.topAnchor),
                glassView.leadingAnchor.constraint(equalTo: backButtonGlassContainer.leadingAnchor),
                glassView.trailingAnchor.constraint(equalTo: backButtonGlassContainer.trailingAnchor),
                glassView.bottomAnchor.constraint(equalTo: backButtonGlassContainer.bottomAnchor),
            ])
        }
    }

    private func setupActions() {
        biometricSwitch.addTarget(self, action: #selector(biometricToggled), for: .valueChanged)
        translateTagsSwitch.addTarget(self, action: #selector(translateTagsToggled), for: .valueChanged)

        let downloadTap = UITapGestureRecognizer(target: self, action: #selector(downloadLanguagesTapped))
        downloadLanguagesContainer.addGestureRecognizer(downloadTap)

        let currencyTap = UITapGestureRecognizer(target: self, action: #selector(currencyTapped))
        currencyContainer.addGestureRecognizer(currencyTap)

        let appearanceTap = UITapGestureRecognizer(target: self, action: #selector(appearanceTapped))
        appearanceContainer.addGestureRecognizer(appearanceTap)

        let deleteAccountTap = UITapGestureRecognizer(target: self, action: #selector(deleteAccountTapped))
        deleteAccountContainer.addGestureRecognizer(deleteAccountTap)

        let notificationsTap = UITapGestureRecognizer(target: self, action: #selector(notificationsTapped))
        notificationsContainer.addGestureRecognizer(notificationsTap)

        let importDataTap = UITapGestureRecognizer(target: self, action: #selector(importDataTapped))
        importDataContainer.addGestureRecognizer(importDataTap)

        let backupsTap = UITapGestureRecognizer(target: self, action: #selector(backupsTapped))
        backupsContainer.addGestureRecognizer(backupsTap)

        let categoriesTap = UITapGestureRecognizer(target: self, action: #selector(categoriesTapped))
        categoriesContainer.addGestureRecognizer(categoriesTap)

        let walletsTap = UITapGestureRecognizer(target: self, action: #selector(walletsTapped))
        walletsContainer.addGestureRecognizer(walletsTap)

        let groupsTap = UITapGestureRecognizer(target: self, action: #selector(groupsTapped))
        groupsContainer.addGestureRecognizer(groupsTap)

        let guidesTap = UITapGestureRecognizer(target: self, action: #selector(guidesTapped))
        guidesContainer.addGestureRecognizer(guidesTap)

        let privacyTap = UITapGestureRecognizer(target: self, action: #selector(privacyChoicesTapped))
        privacyChoicesContainer.addGestureRecognizer(privacyTap)
    }

    #if DEMO
    private func setupDemoAccountSection() {
        contentStackView.addArrangedSubview(demoAccountHeaderView)
        let rows: [(UIView, UIImageView, UILabel, UIView?)] = [
            (demoSampleContainer, demoSampleIconView, demoSampleLabel, demoSampleCheck),
            (demoEmptyContainer, demoEmptyIconView, demoEmptyLabel, demoEmptyCheck),
            (demoClearContainer, demoClearIconView, demoClearLabel, nil),
        ]
        for (container, icon, label, trailing) in rows {
            container.addSubview(icon)
            container.addSubview(label)
            container.isAccessibilityElement = true
            container.accessibilityTraits = .button
            container.accessibilityLabel = label.text
            var constraints = [
                icon.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Metrics.spacing4),
                icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.spacing3),
                label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            ]
            if let trailing {
                container.addSubview(trailing)
                constraints += [
                    trailing.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Metrics.spacing4),
                    trailing.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                ]
            }
            NSLayoutConstraint.activate(constraints)
            contentStackView.addArrangedSubview(container)
        }
        contentStackView.addArrangedSubview(demoAccountFooterLabel)

        demoSampleContainer.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(demoSampleTapped)))
        demoEmptyContainer.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(demoEmptyTapped)))
        demoClearContainer.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(demoClearTapped)))
        updateDemoAccountMode(DemoSeedGenerator.accountMode)
    }

    /// Ticks the active mode, shows "Clear empty account" only in empty mode, and says what it means.
    func updateDemoAccountMode(_ mode: DemoSeedGenerator.AccountMode) {
        demoSampleCheck.isHidden = mode != .sample
        demoEmptyCheck.isHidden = mode != .empty
        demoSampleContainer.accessibilityTraits = mode == .sample ? [.button, .selected] : .button
        demoEmptyContainer.accessibilityTraits = mode == .empty ? [.button, .selected] : .button
        demoClearContainer.isHidden = mode != .empty
        demoAccountFooterLabel.text = mode == .empty
            ? "settings.demoAccount.footer.empty".localized
            : "settings.demoAccount.footer.sample".localized
    }

    @objc
    private func demoSampleTapped() {
        guard DemoSeedGenerator.accountMode != .sample else { return }
        onDemoAccountModeTap?(.sample)
    }

    @objc
    private func demoEmptyTapped() {
        guard DemoSeedGenerator.accountMode != .empty else { return }
        onDemoAccountModeTap?(.empty)
    }

    @objc
    private func demoClearTapped() {
        onDemoClearEmptyTap?()
    }

    private static func createCheckView() -> UIImageView {
        let imageView = UIImageView(image: UIImage(systemName: "checkmark"))
        imageView.tintColor = Colors.mainMagenta
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            imageView.heightAnchor.constraint(equalToConstant: 16),
            imageView.widthAnchor.constraint(equalToConstant: 16),
        ])
        return imageView
    }
    #endif

    @objc
    private func importDataTapped() {
        delegate?.didTapImportData()
    }

    @objc
    private func backupsTapped() {
        delegate?.didTapBackups()
    }

    @objc
    private func biometricToggled() {
        delegate?.didToggleBiometric(biometricSwitch.isOn)
    }

    @objc
    private func currencyTapped() {
        delegate?.didTapCurrency()
    }

    @objc
    private func appearanceTapped() {
        delegate?.didTapAppearance()
    }

    @objc
    private func downloadLanguagesTapped() {
        delegate?.didTapDownloadTranslationLanguages()
    }

    @objc
    private func translateTagsToggled() {
        delegate?.didToggleTagTranslation(translateTagsSwitch.isOn)
    }

    @objc
    private func deleteAccountTapped() {
        delegate?.didTapDeleteAccount()
    }

    @objc
    private func notificationsTapped() {
        delegate?.didTapNotifications()
    }

    @objc
    private func categoriesTapped() {
        delegate?.didTapCategories()
    }

    @objc
    private func walletsTapped() {
        delegate?.didTapWallets()
    }

    @objc
    private func groupsTapped() {
        delegate?.didTapFamilyGroups()
    }

    @objc
    private func guidesTapped() {
        delegate?.didTapGuides()
    }

    @objc
    private func handleDidTapBackButton() {
        delegate?.handleDidTapBackButton()
    }
}


// MARK: - Factory Methods
extension SettingsView {
    
    private static func createSectionHeader(title: String) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        
        let label = UILabel()
        label.text = title.uppercased()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.translatesAutoresizingMaskIntoConstraints = false
        
        container.addSubview(label)
        
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Metrics.spacing2),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: Metrics.spacing3),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.heightAnchor.constraint(equalToConstant: 24)
        ])
        
        return container
    }
    
    /// - Parameter growsWithText: pins the height at 56 when false, which is what every existing row
    ///   does. True makes it a minimum instead, so a row whose labels wrap at accessibility text
    ///   sizes can grow rather than clip.
    private static func createSettingContainer(growsWithText: Bool = false) -> UIView {
        let container = UIView()
        container.backgroundColor = Colors.gray100
        container.layer.cornerRadius = CornerRadius.large
        container.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            growsWithText
                ? container.heightAnchor.constraint(greaterThanOrEqualToConstant: 56)
                : container.heightAnchor.constraint(equalToConstant: 56)
        ])

        return container
    }

    /// Explanatory text under a group of rows, the way iOS Settings does it.
    ///
    /// Deliberately not a subtitle inside the row: the copy has to be a sentence or two to set any
    /// real expectation, and a `Fonts.textXS` fragment competing with a 51pt `UISwitch` for the same
    /// edge truncates the moment it says anything useful. A footer has the full width, wraps, and can
    /// speak for more than one row.
    private static func createSectionFooter(text: String = "") -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }
    
    private static func createIconView(imageName: String, tintColor: UIColor = Colors.gray600) -> UIImageView {
        let imageView = UIImageView()
        imageView.image = UIImage(systemName: imageName)
        imageView.tintColor = tintColor
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        
        NSLayoutConstraint.activate([
            imageView.heightAnchor.constraint(equalToConstant: 20),
            imageView.widthAnchor.constraint(equalToConstant: 20)
        ])
        
        return imageView
    }
    
    private static func createSettingLabel(text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = Fonts.titleSM.font
        label.textColor = Colors.gray700
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }
    
    private static func createDetailLabel(text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.textAlignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }
    
    private static func createChevronView() -> UIImageView {
        let imageView = UIImageView()
        imageView.image = UIImage(systemName: "chevron.right")
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.gray400
        imageView.translatesAutoresizingMaskIntoConstraints = false
        
        NSLayoutConstraint.activate([
            imageView.heightAnchor.constraint(equalToConstant: 12),
            imageView.widthAnchor.constraint(equalToConstant: 12)
        ])
        
        return imageView
    }
}
