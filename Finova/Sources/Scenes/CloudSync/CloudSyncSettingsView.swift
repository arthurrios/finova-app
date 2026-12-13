//
//  CloudSyncSettingsView.swift
//  Finova
//
//  Settings → Sync: a card per cloud (iCloud, Google Drive) with its state and a Connect /
//  Disconnect button, then "Sync now". Same header, cards and section style as the other settings
//  screens. Debug builds only, like the sync.
//

import UIKit

protocol CloudSyncSettingsViewDelegate: AnyObject {
    func handleDidTapBackButton()
    func didTapCloudAction(_ place: SyncPlace)
    func didTapSyncNow()
    func didTapStartFresh()
    /// The "Sync needs Nituva Plus" note: open the paywall.
    func didTapGetPlus()
    /// The note's free one-time download of the cloud copy (restore is never paywalled).
    func didTapRestoreCopy()
}

final class CloudSyncSettingsView: UIView, KeepsScrollAreaFullWidth {
    weak var delegate: CloudSyncSettingsViewDelegate?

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
            top: Metrics.spacing4, leading: Metrics.spacing5, bottom: Metrics.spacing5, trailing: Metrics.spacing5)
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

    private let backButtonGlassContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }()

    private let headerTitleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.text = "cloudSync.header.title".localized
        label.applyStyle()
        label.textColor = Colors.gray700
        label.translatesAutoresizingMaskIntoConstraints = false
        label.accessibilityTraits = .header
        return label
    }()

    private let introLabel = makeFootnote("cloudSync.intro".localized)
    private lazy var plusNoticeCard: PlusNoticeCard = {
        let card = PlusNoticeCard()
        card.isHidden = true
        card.onGetPlus = { [weak self] in self?.delegate?.didTapGetPlus() }
        card.onRestore = { [weak self] in self?.delegate?.didTapRestoreCopy() }
        return card
    }()
    private let cloudsHeaderView = makeSectionHeader("cloudSync.section.clouds".localized)
    private var cards: [SyncPlace: CloudCard] = [:]
    private let footerLabel = makeFootnote("cloudSync.footer".localized)
    private lazy var syncNowButton: Button = {
        let button = Button(label: "cloudSync.syncNow".localized)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(syncNowTapped), for: .touchUpInside)
        button.accessibilityIdentifier = "cloudSyncSyncNow"
        return button
    }()

    /// "Start the cloud fresh from this device" (2026-12-12). Asks first; see the controller.
    private lazy var startFreshButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("cloudSync.startFresh".localized, for: .normal)
        button.setTitleColor(Colors.mainRed, for: .normal)
        button.titleLabel?.font = Fonts.buttonSM.font
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.addTarget(self, action: #selector(startFreshTapped), for: .touchUpInside)
        button.accessibilityIdentifier = "cloudSyncStartFresh"
        return button
    }()

    init() {
        super.init(frame: .zero)
        setupView()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupView() {
        backgroundColor = Colors.gray200
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)

        addSubview(scrollView)
        addSubview(headerContainerView)
        scrollView.addSubview(contentStackView)
        headerContainerView.addSubview(headerItemsView)
        headerItemsView.addSubview(backButtonGlassContainer)
        backButtonGlassContainer.addSubview(backButton)
        setupBackButtonGlassEffect()
        headerItemsView.addSubview(headerTitleLabel)

        contentStackView.addArrangedSubview(introLabel)
        contentStackView.addArrangedSubview(plusNoticeCard)
        contentStackView.addArrangedSubview(cloudsHeaderView)
        for place in SyncPlace.allCases {
            let card = CloudCard(place: place)
            card.onAction = { [weak self] in self?.delegate?.didTapCloudAction(place) }
            cards[place] = card
            contentStackView.addArrangedSubview(card)
        }
        contentStackView.addArrangedSubview(footerLabel)
        contentStackView.setCustomSpacing(Metrics.spacing6, after: footerLabel)
        contentStackView.addArrangedSubview(syncNowButton)
        contentStackView.addArrangedSubview(startFreshButton)
        setupConstraints()
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerContainerView.topAnchor.constraint(equalTo: topAnchor),
            headerContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerItemsView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            headerItemsView.leadingAnchor.constraint(equalTo: headerContainerView.leadingAnchor),
            headerItemsView.trailingAnchor.constraint(equalTo: headerContainerView.trailingAnchor),
            headerItemsView.bottomAnchor.constraint(equalTo: headerContainerView.bottomAnchor),

            backButtonGlassContainer.topAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.topAnchor),
            backButtonGlassContainer.leadingAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.leadingAnchor),
            backButtonGlassContainer.widthAnchor.constraint(equalToConstant: 36),
            backButtonGlassContainer.heightAnchor.constraint(equalToConstant: 36),

            backButton.topAnchor.constraint(equalTo: backButtonGlassContainer.topAnchor),
            backButton.leadingAnchor.constraint(equalTo: backButtonGlassContainer.leadingAnchor),
            backButton.trailingAnchor.constraint(equalTo: backButtonGlassContainer.trailingAnchor),
            backButton.bottomAnchor.constraint(equalTo: backButtonGlassContainer.bottomAnchor),

            headerTitleLabel.leadingAnchor.constraint(equalTo: backButtonGlassContainer.trailingAnchor, constant: Metrics.spacing4),
            headerTitleLabel.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),

            contentStackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.spacing4),
            contentStackView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: Metrics.spacing4),
            contentStackView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -Metrics.spacing4),
            contentStackView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -Metrics.spacing4),
            contentStackView.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -2 * Metrics.spacing4)
                .withPriority(UILayoutPriority(999)),
            contentStackView.leadingAnchor.constraint(
                greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.spacing4),
            contentStackView.trailingAnchor.constraint(
                lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),

            syncNowButton.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
        ])
        backButtonGlassContainer.keepClearOfWindowControls()
    }

    private func setupBackButtonGlassEffect() {
        guard #available(iOS 26.0, *) else { return }
        let glassEffect = UIGlassEffect(style: .clear)
        glassEffect.isInteractive = true
        let glassView = UIVisualEffectView(effect: glassEffect)
        glassView.translatesAutoresizingMaskIntoConstraints = false
        backButtonGlassContainer.insertSubview(glassView, at: 0)
        backButtonGlassContainer.layer.cornerRadius = 18
        backButtonGlassContainer.clipsToBounds = true
        glassView.pinToSuperview()
    }

    // MARK: - State

    func update(rows: [CloudSyncRow], canSyncNow: Bool, isSyncing: Bool) {
        for row in rows { cards[row.place]?.apply(row, actionsEnabled: !isSyncing) }
        syncNowButton.isEnabled = canSyncNow
        syncNowButton.alpha = canSyncNow || isSyncing ? 1 : 0.5
        if isSyncing { syncNowButton.startLoading() } else { syncNowButton.stopLoading() }
        startFreshButton.isEnabled = !isSyncing
    }

    /// nil hides the "Sync needs Nituva Plus" note.
    func updatePlusNotice(_ notice: CloudSyncPlusNotice?) {
        if let notice { plusNoticeCard.apply(notice) }
        plusNoticeCard.isHidden = notice == nil
    }

    // MARK: - Actions

    @objc private func backTapped() { delegate?.handleDidTapBackButton() }
    @objc private func syncNowTapped() { delegate?.didTapSyncNow() }
    @objc private func startFreshTapped() { delegate?.didTapStartFresh() }

    // MARK: - Factory

    private static func makeSectionHeader(_ title: String) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = title.uppercased()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.translatesAutoresizingMaskIntoConstraints = false
        label.accessibilityTraits = .header
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Metrics.spacing2),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: Metrics.spacing3),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.heightAnchor.constraint(equalToConstant: 24),
        ])
        return container
    }

    private static func makeFootnote(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }
}

/// One cloud: icon, name, state line, and Connect / Disconnect.
private final class CloudCard: UIView {
    var onAction: (() -> Void)?
    private let place: SyncPlace
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    /// Thin bar under the state line while this cloud runs a step with a known total.
    private let progressView: UIProgressView = {
        let bar = UIProgressView(progressViewStyle: .bar)
        bar.progressTintColor = Colors.mainMagenta
        bar.trackTintColor = Colors.gray300
        bar.layer.cornerRadius = 1.5
        bar.clipsToBounds = true
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        return bar
    }()
    private let actionButton = UIButton(type: .system)

    init(place: SyncPlace) {
        self.place = place
        super.init(frame: .zero)
        backgroundColor = Colors.gray100
        layer.cornerRadius = CornerRadius.large
        translatesAutoresizingMaskIntoConstraints = false

        iconView.image = UIImage(systemName: place == .icloud ? "icloud" : "externaldrive.connected.to.line.below")
        iconView.tintColor = Colors.gray600
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = place.displayName
        titleLabel.font = Fonts.titleSM.font
        titleLabel.textColor = Colors.gray700
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = Fonts.textXS.font
        statusLabel.textColor = Colors.gray500
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.titleLabel?.font = Fonts.buttonSM.font
        actionButton.tintColor = Colors.mainMagenta
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.accessibilityIdentifier = "cloudSyncAction.\(place.rawValue)"

        let texts = UIStackView(arrangedSubviews: [titleLabel, statusLabel, progressView])
        texts.axis = .vertical
        texts.spacing = Metrics.spacing1
        texts.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(texts)
        addSubview(actionButton)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
            progressView.heightAnchor.constraint(equalToConstant: 3),
            // The same length on every card, not the length of its text.
            progressView.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
            texts.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: Metrics.spacing3),
            texts.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing3),
            texts.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.spacing3),
            actionButton.leadingAnchor.constraint(greaterThanOrEqualTo: texts.trailingAnchor, constant: Metrics.spacing3),
            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        isAccessibilityElement = false
        accessibilityElements = [texts, actionButton]
        texts.isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(_ row: CloudSyncRow, actionsEnabled: Bool) {
        statusLabel.text = row.status
        if let progress = row.progress {
            let wasShown = !progressView.isHidden
            progressView.isHidden = false
            progressView.setProgress(Float(progress), animated: wasShown && window != nil)
        } else {
            progressView.isHidden = true
            progressView.progress = 0
        }
        statusLabel.textColor = row.isProblem ? Colors.mainRed : Colors.gray500
        iconView.tintColor = row.connected ? (row.isProblem ? Colors.mainRed : Colors.mainGreen) : Colors.gray600
        actionButton.setTitle(row.actionTitle, for: .normal)
        actionButton.tintColor = row.connected ? Colors.mainRed : Colors.mainMagenta
        actionButton.isEnabled = actionsEnabled
        actionButton.accessibilityLabel = "\(row.actionTitle) \(place.displayName)"
        if let texts = titleLabel.superview {
            texts.accessibilityLabel = "\(place.displayName). \(row.status)"
        }
    }

    @objc private func actionTapped() { onAction?() }
}

/// "Sync is part of Nituva Plus" / "Sync is paused": plain words, a button to the paywall, and the
/// free one-time download of the cloud copy (plan 5f).
private final class PlusNoticeCard: UIView {
    var onGetPlus: (() -> Void)?
    var onRestore: (() -> Void)?
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private lazy var plusButton: Button = {
        let button = Button(label: "cloudSync.plus.button".localized)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(plusTapped), for: .touchUpInside)
        button.accessibilityIdentifier = "cloudSyncGetPlus"
        return button
    }()
    private let restoreButton = UIButton(type: .system)

    init() {
        super.init(frame: .zero)
        backgroundColor = Colors.gray100
        layer.cornerRadius = CornerRadius.large
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = Fonts.titleSM.font
        titleLabel.textColor = Colors.gray700
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        bodyLabel.font = Fonts.textXS.font
        bodyLabel.textColor = Colors.gray600
        bodyLabel.numberOfLines = 0

        restoreButton.setTitle("cloudSync.plus.restore".localized, for: .normal)
        restoreButton.titleLabel?.font = Fonts.buttonSM.font
        restoreButton.titleLabel?.numberOfLines = 0
        restoreButton.tintColor = Colors.mainMagenta
        restoreButton.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        restoreButton.accessibilityIdentifier = "cloudSyncRestoreCopy"

        let stack = UIStackView(arrangedSubviews: [titleLabel, bodyLabel, plusButton, restoreButton])
        stack.axis = .vertical
        stack.spacing = Metrics.spacing2
        stack.setCustomSpacing(Metrics.spacing4, after: bodyLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.spacing3),
            plusButton.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
            restoreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(_ notice: CloudSyncPlusNotice) {
        titleLabel.text = notice.title
        bodyLabel.text = notice.body
        restoreButton.isHidden = !notice.offersRestore
    }

    @objc private func plusTapped() { onGetPlus?() }
    @objc private func restoreTapped() { onRestore?() }
}
