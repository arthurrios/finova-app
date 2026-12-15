//
//  GroupJoinViewController.swift
//  Finova
//
//  "Join Casa? Ana invited you" (family groups step 6b). Shown when an invite is opened, before
//  anything is accepted: the three privacy lines, Join / Not now, then a progress bar while the
//  group's first full pull runs (personal data is not touched), then the app switches to the group.
//

import UIKit

final class GroupJoinViewController: UIViewController {

    private let viewModel: GroupJoinViewModel
    var onFinish: (() -> Void)?

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let privacyStack = UIStackView()
    private let joinButton = Button(label: "groups.join.button".localized)
    private let laterButton = Button(variant: .outlined, label: "groups.join.later".localized)
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let progressLabel = UILabel()
    private let progressStack = UIStackView()
    private var progressStart: Date?
    private var progressTimer: Timer?

    init(viewModel: GroupJoinViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.sheetSurface
        setupView()
        viewModel.onChange = { [weak self] state in self?.render(state) }
        render(viewModel.state)
    }

    private func setupView() {
        let icon = UIImageView(image: UIImage(systemName: "person.3.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .semibold)))
        icon.tintColor = Colors.iconAccent
        icon.contentMode = .center
        icon.backgroundColor = Colors.lowMagenta
        icon.layer.cornerRadius = 40
        icon.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = viewModel.title
        titleLabel.font = Fonts.titleLG.font
        titleLabel.textColor = Colors.gray700
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        subtitleLabel.text = viewModel.subtitle
        subtitleLabel.font = Fonts.textSM.font
        subtitleLabel.textColor = Colors.gray500
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        privacyStack.axis = .vertical
        privacyStack.spacing = Metrics.spacing4
        let icons = ["lock.fill", "eye.slash", "icloud", "bell.badge"]
        for (index, line) in viewModel.privacyLines.enumerated() {
            privacyStack.addArrangedSubview(privacyRow(icon: icons[index % icons.count], text: line))
        }
        let card = UIView()
        card.backgroundColor = GroupsUI.cardRow
        card.layer.cornerRadius = CornerRadius.extraLarge
        card.layer.borderWidth = 1
        card.dynamicBorderColor = Colors.cardEdge
        privacyStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(privacyStack)
        NSLayoutConstraint.activate([
            privacyStack.topAnchor.constraint(equalTo: card.topAnchor, constant: Metrics.spacing4),
            privacyStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Metrics.spacing4),
            privacyStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Metrics.spacing4),
            privacyStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Metrics.spacing4),
        ])

        progressView.progressTintColor = Colors.mainMagenta
        progressView.trackTintColor = Colors.gray300
        progressView.layer.cornerRadius = 3
        progressView.clipsToBounds = true
        progressLabel.font = Fonts.textXS.font
        progressLabel.textColor = Colors.gray500
        progressLabel.textAlignment = .center
        progressLabel.numberOfLines = 0
        progressStack.axis = .vertical
        progressStack.spacing = Metrics.spacing2
        progressStack.addArrangedSubview(progressView)
        progressStack.addArrangedSubview(progressLabel)

        joinButton.addAction(UIAction { [weak self] _ in self?.viewModel.accept() }, for: .touchUpInside)
        laterButton.addAction(UIAction { [weak self] _ in self?.viewModel.decline() }, for: .touchUpInside)

        let iconRow = UIView()
        iconRow.addSubview(icon)
        let stack = UIStackView(arrangedSubviews: [iconRow, titleLabel, subtitleLabel, card, progressStack, joinButton, laterButton])
        stack.axis = .vertical
        stack.spacing = Metrics.spacing3
        stack.setCustomSpacing(Metrics.spacing5, after: iconRow)
        stack.setCustomSpacing(Metrics.spacing2, after: titleLabel)
        stack.setCustomSpacing(Metrics.spacing6, after: subtitleLabel)
        stack.setCustomSpacing(Metrics.spacing6, after: card)
        stack.setCustomSpacing(Metrics.spacing5, after: progressStack)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Metrics.spacing8),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing5),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Metrics.spacing5),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Metrics.spacing5),
            icon.widthAnchor.constraint(equalToConstant: 80),
            icon.heightAnchor.constraint(equalToConstant: 80),
            icon.topAnchor.constraint(equalTo: iconRow.topAnchor),
            icon.bottomAnchor.constraint(equalTo: iconRow.bottomAnchor),
            icon.centerXAnchor.constraint(equalTo: iconRow.centerXAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 6),
        ])
    }

    private func privacyRow(icon: String, text: String) -> UIView {
        let image = UIImageView(image: UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)))
        image.tintColor = Colors.iconAccent
        image.contentMode = .center
        image.setContentHuggingPriority(.required, for: .horizontal)
        image.translatesAutoresizingMaskIntoConstraints = false
        image.widthAnchor.constraint(equalToConstant: 24).isActive = true
        let label = UILabel()
        label.text = text
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [image, label])
        row.spacing = Metrics.spacing3
        row.alignment = .top
        return row
    }

    private func render(_ state: GroupJoinViewModel.State) {
        switch state {
        case .invited:
            // Also the state after Cancel on Google's sheet: stop what .joining started.
            stopProgress()
            joinButton.stopLoading()
            progressStack.isHidden = true
            joinButton.isHidden = false
            laterButton.isHidden = false
        case .joining(let downloaded):
            progressStack.isHidden = false
            joinButton.startLoading()
            laterButton.isHidden = true
            startProgress()
            progressLabel.text = downloaded == 0
                ? "groups.join.progress.start".localized
                : "groups.join.progress.count".localized(downloaded)
        case .joined:
            stopProgress()
            progressView.setProgress(1, animated: true)
            progressLabel.text = "groups.join.done".localized
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.finish() }
        case .failed(let message):
            stopProgress()
            joinButton.stopLoading()
            laterButton.isHidden = false
            progressStack.isHidden = true
            let alert = UIAlertController(title: "groups.error.title".localized, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        case .declined:
            finish()
        }
    }

    /// The pull has no known total: the bar eases towards 90% and the label counts real rows.
    private func startProgress() {
        guard progressTimer == nil else { return }
        progressStart = Date()
        progressView.setProgress(0.02, animated: false)
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let start = self.progressStart else { return }
            let t = Date().timeIntervalSince(start)
            self.progressView.setProgress(Float(0.9 * (1 - exp(-t / 2.5))), animated: true)
        }
    }

    private func stopProgress() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func finish() {
        let done = onFinish
        dismiss(animated: true) { done?() }
    }
}
