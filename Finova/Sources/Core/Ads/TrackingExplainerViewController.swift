//
//  TrackingExplainerViewController.swift
//  Finova
//
//  Ads (1.7.0): Finova's own short note before the iOS tracking prompt, in the app's design
//  instead of Google's white UMP card. Apple's rules for a pre-prompt are kept: one button
//  ("Continue"), no "tap Allow" instruction, no reward, and nothing that looks like the system
//  alert. It is shown only when the tracking status is not determined and ads are about to load.
//

import UIKit

final class TrackingExplainerViewController: UIViewController {
    private let onContinue: () -> Void
    private var didContinue = false

    private let iconContainer: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.mainMagenta.withAlphaComponent(0.1)
        view.layer.cornerRadius = CornerRadius.extraLarge
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let iconView: UIImageView = {
        let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        let view = UIImageView(image: UIImage(systemName: "megaphone", withConfiguration: config))
        view.tintColor = Colors.mainMagenta
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.text = "ads.tracking.explainer.title".localized
        label.font = Fonts.titleMD.font
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        return label
    }()

    private let bodyLabel: UILabel = {
        let label = UILabel()
        label.text = "ads.tracking.explainer.body".localized
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        return label
    }()

    private lazy var continueButton: Button = {
        let button = Button(label: "ads.tracking.explainer.continue".localized)
        button.delegate = self
        return button
    }()

    init(onContinue: @escaping () -> Void) {
        self.onContinue = onContinue
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        // The only way on is the button: Apple's prompt must follow this note every time.
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.sheetSurface

        iconContainer.addSubview(iconView)
        let stack = UIStackView(arrangedSubviews: [iconContainer, titleLabel, bodyLabel, continueButton])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = Metrics.spacing4
        stack.setCustomSpacing(Metrics.spacing5, after: iconContainer)
        stack.setCustomSpacing(Metrics.spacing2, after: titleLabel)
        stack.setCustomSpacing(Metrics.spacing7, after: bodyLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 48),
            iconContainer.heightAnchor.constraint(equalToConstant: 48),
            iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),

            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.spacing8),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing6),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing6),
        ])
        // The icon keeps its size; text and button take the full width.
        for view in [titleLabel, bodyLabel, continueButton] as [UIView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        configureSheet(contentStack: stack)
    }

    /// As tall as the content, with the app's sheet corner radius.
    private func configureSheet(contentStack: UIStackView) {
        guard let sheet = sheetPresentationController else { return }
        sheet.preferredCornerRadius = CornerRadius.bottomSheet
        sheet.prefersGrabberVisible = false
        let fitted = UISheetPresentationController.Detent.custom(identifier: .init("fitted")) { [weak self] context in
            guard let self else { return context.maximumDetentValue * 0.45 }
            let width = self.view.bounds.width > 0 ? self.view.bounds.width : UIScreen.main.bounds.width
            let size = contentStack.systemLayoutSizeFitting(
                CGSize(width: width - 2 * Metrics.spacing6, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel)
            return min(size.height + Metrics.spacing8, context.maximumDetentValue)
        }
        sheet.detents = [fitted]
    }
}

extension TrackingExplainerViewController: ButtonDelegate {
    func buttonAction() {
        guard !didContinue else { return }
        didContinue = true
        dismiss(animated: true) { [onContinue] in onContinue() }
    }
}
