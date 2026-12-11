//
//  ImportRowCell.swift
//  Finova
//
//  One proposed transaction in the review list.
//
//  The screen can be as narrow as 320 pt (an iPad window in Slide Over or a narrow Split View; the
//  iPhone is portrait-only), so this is a vertical row, never a side-by-side before/after table.
//  The import entry is hidden in Settings (`isStatementImportEnabled`); check this screen at
//  320 pt before turning it back on.
//

import UIKit

final class ImportRowCell: UITableViewCell {

    static let identifier = "ImportRowCell"

    var onToggleInclusion: (() -> Void)?
    var onTapCategory: (() -> Void)?

    private let includeButton: UIButton = {
        let button = UIButton(type: .system)
        button.tintColor = Colors.mainMagenta
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }()

    private let categoryIconView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.textColor = Colors.gray700
        label.applyStyle()
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let subtitleLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let amountLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSMBold.font
        label.textAlignment = .right
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let badgeLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 2
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        setupLayout()
        includeButton.addTarget(self, action: #selector(toggleTapped), for: .touchUpInside)

        let categoryTap = UITapGestureRecognizer(target: self, action: #selector(categoryTapped))
        categoryIconView.isUserInteractionEnabled = true
        categoryIconView.addGestureRecognizer(categoryTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupLayout() {
        let textStack = UIStackView(
            axis: .vertical, spacing: 2, arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false

        [includeButton, categoryIconView, textStack, amountLabel, badgeLabel]
            .forEach(contentView.addSubview)

        NSLayoutConstraint.activate([
            // 44 pt: Apple's smallest tap target. The whole row also toggles (see the controller).
            includeButton.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: Metrics.spacing2),
            includeButton.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),
            includeButton.widthAnchor.constraint(equalToConstant: 44),
            includeButton.heightAnchor.constraint(equalToConstant: 44),

            categoryIconView.leadingAnchor.constraint(
                equalTo: includeButton.trailingAnchor, constant: Metrics.spacing1),
            categoryIconView.centerYAnchor.constraint(equalTo: includeButton.centerYAnchor),
            categoryIconView.widthAnchor.constraint(equalToConstant: 20),
            categoryIconView.heightAnchor.constraint(equalToConstant: 20),

            textStack.leadingAnchor.constraint(
                equalTo: categoryIconView.trailingAnchor, constant: Metrics.spacing3),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Metrics.spacing4),

            amountLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: textStack.trailingAnchor, constant: Metrics.spacing2),
            amountLabel.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
            amountLabel.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),

            badgeLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            badgeLabel.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
            badgeLabel.topAnchor.constraint(equalTo: textStack.bottomAnchor, constant: 2),
            badgeLabel.bottomAnchor.constraint(
                equalTo: contentView.bottomAnchor, constant: -Metrics.spacing4),
        ])
    }

    @objc private func toggleTapped() { onToggleInclusion?() }
    @objc private func categoryTapped() { onTapCategory?() }

    // MARK: - Configuration

    /// What the round button means. `.include`: the row is added. `.card`: the row goes on the
    /// card picked at the top of the "Cartões" step.
    enum Mark: Equatable {
        case include
        case card(name: String?)
    }

    /// The amount the row shows: the bank's sign, or the direction the user picked (the sign
    /// question or "invert all"). The sign and the colour both come from this one number.
    static func shownCents(_ signedCents: Int, chosenType: TransactionType?) -> Int {
        switch chosenType {
        case .income: return abs(signedCents)
        case .expense: return -abs(signedCents)
        case nil: return signedCents
        }
    }

    func configure(
        row: ImportRow, title: String, category: TransactionCategory, isIncluded: Bool,
        installment: InstallmentHint? = nil, mark: Mark = .include, chosenType: TransactionType? = nil
    ) {
        defer { applyMark(mark, row: row, isIncluded: isIncluded) }
        titleLabel.text = title
        categoryIconView.image = CategoryIconImage.image(category.iconName)
        categoryIconView.tintColor = isIncluded
            ? (CategoryCatalog.shared.hasCustomColor(category) ? category.color
               : (category.builtIn?.legacyColor ?? category.color))
            : Colors.controlMuted

        let symbol = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
        includeButton.setPreferredSymbolConfiguration(symbol, forImageIn: .normal)
        includeButton.setImage(
            UIImage(systemName: isIncluded ? "checkmark.circle.fill" : "circle"), for: .normal)
        includeButton.tintColor = isIncluded ? Colors.mainMagenta : Colors.controlMuted
        includeButton.isHidden = row.disposition.isFailure
        includeButton.accessibilityLabel = isIncluded
            ? "import.review.a11y.included".localized
            : "import.review.a11y.excluded".localized

        if let parsed = row.parsed {
            let formatter = DateFormatter.displayDate
            subtitleLabel.text = "\(formatter.string(from: parsed.date)) · \(category.displayName)"

            let cents = Self.shownCents(parsed.signedCents, chosenType: chosenType)
            amountLabel.text = (cents > 0 ? "+" : cents < 0 ? "-" : "") + abs(cents).currencyString
            // Income green, so an expense is red (Colors.signedAmount). A skipped row stays grey.
            amountLabel.textColor = isIncluded
                ? Colors.signedAmount(cents)
                : Colors.gray500
        } else {
            subtitleLabel.text = row.rawCells.joined(separator: " · ")
            amountLabel.text = nil
        }

        // Dimmed rather than hidden: a row the user chose to skip must stay visible and reversible.
        contentView.alpha = isIncluded || row.disposition.isFailure ? 1.0 : 0.55

        let badge = [installment.map(Self.installmentText), Self.badgeText(for: row, usesInstallment: installment != nil)]
            .compactMap { $0 }.joined(separator: " · ")
        badgeLabel.text = badge.isEmpty ? nil : badge
        badgeLabel.isHidden = badgeLabel.text == nil
        badgeLabel.textColor = row.disposition.isFailure ? Colors.mainRed : Colors.gray500
    }

    /// The "Cartões" step: a filled card means "on the card you picked"; the badge says which card.
    private func applyMark(_ mark: Mark, row: ImportRow, isIncluded: Bool) {
        guard case .card(let name) = mark else { return }
        let symbol = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        includeButton.setPreferredSymbolConfiguration(symbol, forImageIn: .normal)
        includeButton.setImage(UIImage(systemName: name == nil ? "creditcard" : "creditcard.fill"), for: .normal)
        includeButton.tintColor = name == nil ? Colors.controlMuted : Colors.mainMagenta
        includeButton.accessibilityLabel = name ?? "import.review.a11y.notOnCard".localized
        contentView.alpha = 1.0
        contentView.backgroundColor = name == nil ? .clear : Colors.mainMagenta.withAlphaComponent(0.08)
        if let name {
            let onCard = String(format: "import.review.onCard".localized, name)
            // A tied bill payment pays that card's bill; the "left out" note no longer fits.
            badgeLabel.text = row.disposition == .statementPayment
                ? String(format: "import.review.billPaid.onCard".localized, name)
                : [onCard, badgeLabel.text].compactMap { $0 }.joined(separator: " · ")
            badgeLabel.isHidden = false
            badgeLabel.textColor = Colors.accentText
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.backgroundColor = .clear
    }

    /// "Installment 11/12 · installment 12 goes to next month". Tells the user the future
    /// installments are added too, which the row alone does not show.
    static func installmentText(_ hint: InstallmentHint) -> String {
        // The whole series is written, past bills too (1…m), each on its own bill.
        String(format: "import.review.installment.series".localized, hint.index, hint.total)
    }

    private static func badgeText(for row: ImportRow, usesInstallment: Bool = false) -> String? {
        var parts: [String] = []

        switch row.disposition {
        case .duplicateExact:
            parts.append("import.review.badge.duplicateExact".localized)
        case .duplicateLikely(_, let similarity):
            parts.append(String(format: "import.review.badge.duplicateLikely".localized,
                                Int(similarity * 100)))
        case .duplicateInFile:
            parts.append("import.review.badge.duplicateInFile".localized)
        case .alreadyImported:
            parts.append("import.review.badge.alreadyImported".localized)
        case .statementPayment:
            parts.append("import.review.badge.statementPayment".localized)
        case .needsDecision(.ambiguousSign):
            parts.append("import.review.badge.ambiguousSign".localized)
        case .needsDecision(.ambiguousDate):
            parts.append("import.review.badge.ambiguousDate".localized)
        case .needsDecision(.debitAndCreditBothSet):
            parts.append("import.review.badge.bothColumns".localized)
        case .failed(let reason):
            parts.append(describe(reason))
        case .insert:
            break
        }

        for warning in row.warnings {
            switch warning {
            case .amountRounded: parts.append("import.review.badge.rounded".localized)
            case .ambiguousNumberFormat: parts.append("import.review.badge.ambiguousNumber".localized)
            case .installmentHintIgnored:
                // On a card the "n/m" mark is used (the series is created), so "ignored" would be false.
                if !usesInstallment { parts.append("import.review.badge.installmentIgnored".localized) }
            case .titleWasEmpty: parts.append("import.review.badge.noDescription".localized)
            case .dateFarFromOthers: parts.append("import.review.badge.oddDate".localized)
            case .balanceBreak: parts.append("import.review.badge.balanceBreak".localized)
            }
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func describe(_ error: RowError) -> String {
        switch error {
        case .unparseableDate(let value):
            return String(format: "import.review.error.badDate".localized, value)
        case .unparseableAmount(let value):
            return String(format: "import.review.error.badAmount".localized, value)
        case .zeroAmount: return "import.review.error.zeroAmount".localized
        case .missingField: return "import.review.error.missingField".localized
        case .amountOutOfRange: return "import.review.error.amountOutOfRange".localized
        case .shortRow: return "import.review.error.shortRow".localized
        case .balanceLine: return "import.review.error.balanceLine".localized
        }
    }
}
