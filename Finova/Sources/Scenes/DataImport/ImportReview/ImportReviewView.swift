//
//  ImportReviewView.swift
//  Finova
//

import UIKit

/// How the PDF rows compare with the statement's printed totals: the banner's colour.
enum ImportReconciliationTone: Equatable {
    case match
    case mismatch
    case neutral
}

protocol ImportReviewViewDelegate: AnyObject {
    func didTapApply()
    func didTapCancel()
    /// "Continue" on every step but the last.
    func didTapNext()
    /// "Back" on every step but the first.
    func didTapBack()
    func didTapResolveSigns(asWritten: Bool)
}

final class ImportReviewView: UIView {

    weak var delegate: ImportReviewViewDelegate?

    /// Same shape as `CloudCleanupView`: one enum, one entry point, no half-states possible.
    enum State {
        case reviewing(summary: String, net: Int?, canApply: Bool, warning: String?, needsSignDecision: Bool)
        case applying(done: Int, total: Int)
        case failed(String)
    }

    let tableView: UITableView = {
        let table = UITableView(frame: .zero, style: .grouped)
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.translatesAutoresizingMaskIntoConstraints = false
        return table
    }()

    // MARK: Step bar

    /// "Step 2 of 4 · Transactions". Fixed above the list, so the user always sees where they are.
    private let stepLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSMBold.font
        label.textColor = Colors.gray700
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    /// One short bar per step: magenta up to the current step, grey after it.
    private let stepBars: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = Metrics.spacing1
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    /// What to do on this step, in one line.
    private let stepHintLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    /// A soft fade at the bottom of the list: tells the user there is more to scroll.
    private let fadeView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    private let fadeLayer = CAGradientLayer()

    private let warningLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.mainRed
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let signPromptContainer: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.layer.cornerRadius = CornerRadius.large
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let signPromptLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray700
        label.numberOfLines = 0
        label.text = "import.review.signPrompt".localized
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private lazy var signAsWrittenButton = makeSmallButton("import.review.signPrompt.asWritten")
    private lazy var signInvertedButton = makeSmallButton("import.review.signPrompt.inverted")

    /// PDF only: green when the rows match the printed total, amber when they do not, grey when
    /// the statement prints no total. Hidden for CSV and Excel.
    private let reconcileContainer: UIView = {
        let view = UIView()
        view.layer.cornerRadius = CornerRadius.large
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let reconcileLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    /// The summary sits under the sign question only while it shows; else under the warning.
    private var summaryTopToSign: NSLayoutConstraint?
    private var summaryTopToWarning: NSLayoutConstraint?
    private var warningTopToFooter: NSLayoutConstraint?
    private var warningTopToReconcile: NSLayoutConstraint?

    private let summaryLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray600
        label.numberOfLines = 2
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let netLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSMBold.font
        label.textColor = Colors.gray700
        label.textAlignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let progressBar: RoundedProgressBar = {
        let bar = RoundedProgressBar()
        bar.trackTintColor = Colors.gray200
        bar.progressTintColor = Colors.mainMagenta
        bar.cornerRadius = 3
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        return bar
    }()

    private let applyButton = Button(variant: .base, label: "import.review.apply".localized)
    private let cancelButton = Button(variant: .outlined, label: "import.review.cancel".localized)
    /// Last step: apply. Other steps: go to the next step.
    private var primaryIsApply = false
    /// First step: discard. Other steps: go back.
    private var secondaryIsCancel = true

    private let footerContainer: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray200
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Colors.gray200
        setupLayout()
        setupActions()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func makeSmallButton(_ key: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(key.localized, for: .normal)
        button.titleLabel?.font = Fonts.textSMBold.font
        button.setTitleColor(Colors.mainMagenta, for: .normal)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fadeLayer.frame = fadeView.bounds
        fadeLayer.colors = [Colors.gray200.withAlphaComponent(0).cgColor, Colors.gray200.cgColor]
    }

    /// Updates the step bar. `hint` is one line on what to do here.
    func setStep(number: Int, of total: Int, title: String, hint: String) {
        stepLabel.text = String(format: "import.step.counter".localized, number, total) + " · " + title
        stepHintLabel.text = hint
        if stepBars.arrangedSubviews.count != total {
            stepBars.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for _ in 0..<total {
                let bar = UIView()
                bar.layer.cornerRadius = 2
                stepBars.addArrangedSubview(bar)
            }
        }
        for (index, bar) in stepBars.arrangedSubviews.enumerated() {
            bar.backgroundColor = index < number ? Colors.mainMagenta : Colors.gray300
        }
        stepBars.accessibilityLabel = stepLabel.text
    }

    /// The two footer buttons follow the step.
    func setButtons(primary: String, isApply: Bool, secondary: String, isCancel: Bool) {
        primaryIsApply = isApply
        secondaryIsCancel = isCancel
        applyButton.label = primary
        applyButton.setTitle(primary, for: .normal)
        cancelButton.label = secondary
        cancelButton.setTitle(secondary, for: .normal)
    }

    private func setupLayout() {
        addSubview(tableView)
        addSubview(fadeView)
        fadeView.layer.addSublayer(fadeLayer)
        [stepLabel, stepBars, stepHintLabel].forEach(addSubview)
        addSubview(footerContainer)
        [reconcileContainer, warningLabel, signPromptContainer, summaryLabel, netLabel, progressBar,
         applyButton, cancelButton].forEach(footerContainer.addSubview)
        reconcileContainer.addSubview(reconcileLabel)
        [signPromptLabel, signAsWrittenButton, signInvertedButton]
            .forEach(signPromptContainer.addSubview)

        [applyButton, cancelButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }

        let toFooter = warningLabel.topAnchor.constraint(
            equalTo: footerContainer.topAnchor, constant: Metrics.spacing3)
        let toReconcile = warningLabel.topAnchor.constraint(
            equalTo: reconcileContainer.bottomAnchor, constant: Metrics.spacing2)
        toFooter.isActive = true
        warningTopToFooter = toFooter
        summaryTopToSign = summaryLabel.topAnchor.constraint(
            equalTo: signPromptContainer.bottomAnchor, constant: Metrics.spacing3)
        summaryTopToWarning = summaryLabel.topAnchor.constraint(
            equalTo: warningLabel.bottomAnchor, constant: Metrics.spacing2)
        summaryTopToWarning?.isActive = true
        warningTopToReconcile = toReconcile

        NSLayoutConstraint.activate([
            stepBars.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing2),
            stepBars.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.spacing4),
            stepBars.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),
            stepBars.heightAnchor.constraint(equalToConstant: 4),
            stepLabel.topAnchor.constraint(equalTo: stepBars.bottomAnchor, constant: Metrics.spacing2),
            stepLabel.leadingAnchor.constraint(equalTo: stepBars.leadingAnchor),
            stepLabel.trailingAnchor.constraint(equalTo: stepBars.trailingAnchor),
            stepHintLabel.topAnchor.constraint(equalTo: stepLabel.bottomAnchor, constant: 2),
            stepHintLabel.leadingAnchor.constraint(equalTo: stepBars.leadingAnchor),
            stepHintLabel.trailingAnchor.constraint(equalTo: stepBars.trailingAnchor),

            tableView.topAnchor.constraint(equalTo: stepHintLabel.bottomAnchor, constant: Metrics.spacing1),
            fadeView.leadingAnchor.constraint(equalTo: leadingAnchor),
            fadeView.trailingAnchor.constraint(equalTo: trailingAnchor),
            fadeView.bottomAnchor.constraint(equalTo: footerContainer.topAnchor),
            fadeView.heightAnchor.constraint(equalToConstant: 28),
            // The side safe area, not the edges: on the closed iPhone Duo the status column on the
            // right covered the end of the card chip strip and of the picked rows' highlight.
            // No side inset elsewhere, so nothing moves on iPhone or iPad.
            tableView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: footerContainer.topAnchor),

            footerContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            reconcileContainer.topAnchor.constraint(
                equalTo: footerContainer.topAnchor, constant: Metrics.spacing3),
            reconcileContainer.leadingAnchor.constraint(equalTo: warningLabel.leadingAnchor),
            reconcileContainer.trailingAnchor.constraint(equalTo: warningLabel.trailingAnchor),
            reconcileLabel.topAnchor.constraint(
                equalTo: reconcileContainer.topAnchor, constant: Metrics.spacing2),
            reconcileLabel.leadingAnchor.constraint(
                equalTo: reconcileContainer.leadingAnchor, constant: Metrics.spacing3),
            reconcileLabel.trailingAnchor.constraint(
                equalTo: reconcileContainer.trailingAnchor, constant: -Metrics.spacing3),
            reconcileLabel.bottomAnchor.constraint(
                equalTo: reconcileContainer.bottomAnchor, constant: -Metrics.spacing2),

            // The footer's colour runs to the edge; its content keeps to the side safe area.
            warningLabel.leadingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.spacing4),
            warningLabel.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),

            signPromptContainer.topAnchor.constraint(
                equalTo: warningLabel.bottomAnchor, constant: Metrics.spacing2),
            signPromptContainer.leadingAnchor.constraint(equalTo: warningLabel.leadingAnchor),
            signPromptContainer.trailingAnchor.constraint(equalTo: warningLabel.trailingAnchor),

            signPromptLabel.topAnchor.constraint(
                equalTo: signPromptContainer.topAnchor, constant: Metrics.spacing3),
            signPromptLabel.leadingAnchor.constraint(
                equalTo: signPromptContainer.leadingAnchor, constant: Metrics.spacing3),
            signPromptLabel.trailingAnchor.constraint(
                equalTo: signPromptContainer.trailingAnchor, constant: -Metrics.spacing3),

            signAsWrittenButton.topAnchor.constraint(
                equalTo: signPromptLabel.bottomAnchor, constant: Metrics.spacing2),
            signAsWrittenButton.leadingAnchor.constraint(equalTo: signPromptLabel.leadingAnchor),
            signAsWrittenButton.bottomAnchor.constraint(
                equalTo: signPromptContainer.bottomAnchor, constant: -Metrics.spacing3),

            signInvertedButton.centerYAnchor.constraint(equalTo: signAsWrittenButton.centerYAnchor),
            signInvertedButton.leadingAnchor.constraint(
                equalTo: signAsWrittenButton.trailingAnchor, constant: Metrics.spacing5),

            summaryLabel.leadingAnchor.constraint(equalTo: warningLabel.leadingAnchor),

            netLabel.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            netLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: summaryLabel.trailingAnchor, constant: Metrics.spacing2),
            netLabel.trailingAnchor.constraint(equalTo: warningLabel.trailingAnchor),

            progressBar.topAnchor.constraint(
                equalTo: summaryLabel.bottomAnchor, constant: Metrics.spacing2),
            progressBar.leadingAnchor.constraint(equalTo: warningLabel.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: warningLabel.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 6),

            applyButton.topAnchor.constraint(
                equalTo: progressBar.bottomAnchor, constant: Metrics.spacing3),
            applyButton.leadingAnchor.constraint(equalTo: warningLabel.leadingAnchor),
            applyButton.trailingAnchor.constraint(equalTo: warningLabel.trailingAnchor),
            applyButton.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),

            cancelButton.topAnchor.constraint(
                equalTo: applyButton.bottomAnchor, constant: Metrics.spacing2),
            cancelButton.leadingAnchor.constraint(equalTo: warningLabel.leadingAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: warningLabel.trailingAnchor),
            cancelButton.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
            cancelButton.bottomAnchor.constraint(
                equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -Metrics.spacing3),
        ])
    }

    private func setupActions() {
        applyButton.addTarget(self, action: #selector(applyTapped), for: .touchUpInside)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        signAsWrittenButton.addTarget(self, action: #selector(signAsWritten), for: .touchUpInside)
        signInvertedButton.addTarget(self, action: #selector(signInverted), for: .touchUpInside)
    }

    @objc private func applyTapped() { primaryIsApply ? delegate?.didTapApply() : delegate?.didTapNext() }
    @objc private func cancelTapped() { secondaryIsCancel ? delegate?.didTapCancel() : delegate?.didTapBack() }
    @objc private func signAsWritten() { delegate?.didTapResolveSigns(asWritten: true) }
    @objc private func signInverted() { delegate?.didTapResolveSigns(asWritten: false) }

    // MARK: - State

    /// Shows or hides the PDF totals banner. `nil` for CSV and Excel.
    func setReconciliation(_ value: (text: String, tone: ImportReconciliationTone)?) {
        reconcileContainer.isHidden = value == nil
        reconcileLabel.text = value?.text
        let tone = value?.tone ?? .neutral
        switch tone {
        case .match:
            reconcileContainer.backgroundColor = Colors.lightGreen
            reconcileLabel.textColor = Colors.mainGreen
        case .mismatch:
            reconcileContainer.backgroundColor = Colors.warningAmber.withAlphaComponent(0.12)
            reconcileLabel.textColor = Colors.gray700
        case .neutral:
            reconcileContainer.backgroundColor = Colors.gray100
            reconcileLabel.textColor = Colors.gray500
        }
        // Swap the warning's top anchor so a hidden banner leaves no gap.
        if value == nil {
            warningTopToReconcile?.isActive = false
            warningTopToFooter?.isActive = true
        } else {
            warningTopToFooter?.isActive = false
            warningTopToReconcile?.isActive = true
        }
    }

    func setState(_ state: State) {
        switch state {
        case .reviewing(let summary, let net, let canApply, let warning, let needsSignDecision):
            summaryLabel.text = summary
            netLabel.text = net.map { ($0 >= 0 ? "+" : "-") + abs($0).currencyString }
            // Green when the import adds money, red when it takes money out, neutral at zero.
            netLabel.textColor = Colors.signedAmount(net ?? 0)

            warningLabel.text = warning
            warningLabel.isHidden = warning == nil
            signPromptContainer.isHidden = !needsSignDecision
            summaryTopToWarning?.isActive = false
            summaryTopToSign?.isActive = false
            (needsSignDecision ? summaryTopToSign : summaryTopToWarning)?.isActive = true
            // The sign question blocks the next step; the banner says why.

            progressBar.isHidden = true
            applyButton.stopLoading()
            applyButton.isEnabled = canApply
            applyButton.alpha = canApply ? 1.0 : 0.5
            cancelButton.isEnabled = true
            tableView.isUserInteractionEnabled = true

        case .applying(let done, let total):
            progressBar.isHidden = false
            progressBar.progress = total == 0 ? 0 : Float(done) / Float(total)
            summaryLabel.text = String(format: "import.review.applying".localized, done, total)
            applyButton.startLoading()
            applyButton.isEnabled = false
            cancelButton.isEnabled = false
            // An apply is a single unit of work; letting the list change under it would desync the
            // plan from what is actually being written.
            tableView.isUserInteractionEnabled = false

        case .failed(let message):
            progressBar.isHidden = true
            applyButton.stopLoading()
            applyButton.isEnabled = true
            applyButton.alpha = 1.0
            cancelButton.isEnabled = true
            tableView.isUserInteractionEnabled = true
            warningLabel.text = message
            warningLabel.isHidden = false
        }
    }
}
