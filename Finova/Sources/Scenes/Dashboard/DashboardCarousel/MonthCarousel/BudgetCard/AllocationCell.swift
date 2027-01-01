//
//  AllocationCell.swift
//  Finova
//
//  Created by Arthur Rios on 02/02/26.
//

import UIKit

final class AllocationCell: UITableViewCell {

    static let reuseIdentifier = "AllocationCell"

    // MARK: - Properties

    private var tapAction: (() -> Void)?

    // MARK: - UI Components

    private lazy var iconContainer: UIView = {
        let view = UIView()
        view.layer.cornerRadius = CornerRadius.medium
        view.backgroundColor = Colors.gray200
        view.dynamicBorderColor = Colors.gray300
        view.layer.borderWidth = 1
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var iconView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = Colors.mainMagenta
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private lazy var textStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 2
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var categoryLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSMBold.font
        label.textColor = Colors.gray700
        return label
    }()

    private lazy var usageLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.accessibilityIdentifier = "allocationCell.usage"
        return label
    }()

    private lazy var remainingStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 4
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var arrowImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let progressBar: RoundedProgressBar = {
        let bar = RoundedProgressBar()
        bar.trackTintColor = Colors.gray300
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 88),
            bar.heightAnchor.constraint(equalToConstant: 8),
        ])
        return bar
    }()

    private lazy var remainingLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSMBold.font
        label.textAlignment = .right
        label.accessibilityIdentifier = "allocationCell.remaining"
        return label
    }()

    // MARK: - Initialization

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func setupUI() {
        backgroundColor = .clear
        contentView.backgroundColor = Colors.gray100
        selectionStyle = .none

        // Add content
        contentView.addSubview(iconContainer)
        iconContainer.addSubview(iconView)
        contentView.addSubview(textStackView)
        textStackView.addArrangedSubview(categoryLabel)
        textStackView.addArrangedSubview(usageLabel)
        contentView.addSubview(remainingStackView)
        remainingStackView.addArrangedSubview(arrowImageView)
        remainingStackView.addArrangedSubview(remainingLabel)
        remainingStackView.addArrangedSubview(progressBar)

        setupConstraints()
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            // Icon container
            iconContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Metrics.spacing5),
            iconContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
            iconContainer.heightAnchor.constraint(equalToConstant: Metrics.spacing8),

            iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Metrics.spacing5),
            iconView.heightAnchor.constraint(equalToConstant: Metrics.spacing5),

            // Text stack
            textStackView.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: Metrics.spacing3),
            textStackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            textStackView.trailingAnchor.constraint(lessThanOrEqualTo: remainingStackView.leadingAnchor, constant: -Metrics.spacing3),

            // Remaining amount with arrow
            remainingStackView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Metrics.spacing5),
            remainingStackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            arrowImageView.widthAnchor.constraint(equalToConstant: 16),
            arrowImageView.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    // MARK: - Configuration

    func configure(with allocation: BudgetAllocation) {
        // Reset to allocated style
        resetToAllocatedStyle()

        // Set icon
        let iconName = allocation.category.iconName(for: .expense)
        iconView.image = CategoryIconImage.image(iconName)?.withRenderingMode(.alwaysTemplate)
        iconView.tintColor = allocation.category.color

        // Set category name
        categoryLabel.text = allocation.category.displayName

        // Set spent / allocated below category name. Masked it collapses to one placeholder rather
        // than "•••••• / ••••••", which reads as noise where a single mask reads as hidden.
        if ValueMask.isActive {
            usageLabel.text = ValueMask.placeholder
        } else {
            usageLabel.text = "\(compactCurrency(allocation.usedAmount)) / \(compactCurrency(allocation.allocatedAmount))"
        }

        // Set remaining amount with arrow and color
        let remaining = allocation.remainingAmount
        let isPositive = remaining >= 0

        // Arrow image (up for positive/under budget, down for negative/over budget)
        let arrowName = isPositive ? "arrowUp" : "arrowDown"
        arrowImageView.image = UIImage(named: arrowName)?.withRenderingMode(.alwaysTemplate)

        // The arrow survives masking: direction is a status signal, not an amount, and without it a
        // masked row says nothing at all about whether the category is over or under.
        arrowImageView.tintColor = isPositive ? Colors.mainGreen : Colors.mainRed
        // Value uses dark gray like transaction values
        remainingLabel.textColor = Colors.gray700
        remainingLabel.text = compactCurrency(abs(remaining))
    }

    func configure(with unallocatedSpending: UnallocatedCategorySpending) {
        // Apply unallocated style (grayed out)
        applyUnallocatedStyle()

        // Set icon (grayed out - darker for better visibility)
        let iconName = unallocatedSpending.category.iconName(for: .expense)
        iconView.image = CategoryIconImage.image(iconName)?.withRenderingMode(.alwaysTemplate)
        iconView.tintColor = Colors.gray500

        // Set category name
        categoryLabel.text = unallocatedSpending.category.displayName

        // Show "Unallocated" as subtitle
        usageLabel.text = "allocation.unallocated.label".localized

        // Show spent amount as deficit (red, down arrow)
        arrowImageView.image = UIImage(named: "arrowDown")?.withRenderingMode(.alwaysTemplate)
        arrowImageView.tintColor = Colors.mainRed
        remainingLabel.textColor = Colors.gray700
        remainingLabel.text = compactCurrency(unallocatedSpending.spentAmount)
    }

    /// A repeating transaction without an allocation. The plus says that a tap creates one.
    func configure(with draft: AllocationDraft) {
        applyUnallocatedStyle()
        iconView.image = CategoryIconImage.image(draft.category.iconName(for: .expense))?
            .withRenderingMode(.alwaysTemplate)
        iconView.tintColor = Colors.gray500
        categoryLabel.text = draft.title
        usageLabel.text = "allocation.missing.subtitle".localized(draft.category.displayName)
        arrowImageView.image = UIImage(named: "plus")?.withRenderingMode(.alwaysTemplate)
        arrowImageView.tintColor = Colors.mainMagenta
        remainingLabel.textColor = Colors.gray700
        remainingLabel.text = compactCurrency(draft.amount)
        accessibilityHint = "allocation.missing.hint".localized
    }

    /// An allocation a family member sees in part: a rounded bar, or only that they may add to it.
    /// No amount is ever given to these rows.
    func configure(with row: AllocationsFace.MemberRow) {
        resetToAllocatedStyle()
        let category: TransactionCategory
        switch row {
        case .progress(let key, let name, let percent):
            category = TransactionCategory(key: key)
            categoryLabel.text = name
            usageLabel.text = "family.progress.about".localized(percent)
            arrowImageView.isHidden = true
            progressBar.isHidden = false
            progressBar.progress = Float(percent) / 100
        case .addOnly(let key, let name):
            category = TransactionCategory(key: key)
            categoryLabel.text = name
            usageLabel.text = "family.share.addOnly".localized
            arrowImageView.image = UIImage(named: "plus")?.withRenderingMode(.alwaysTemplate)
            arrowImageView.tintColor = Colors.mainMagenta
        }
        iconView.image = CategoryIconImage.image(category.iconName(for: .expense))?.withRenderingMode(.alwaysTemplate)
        iconView.tintColor = category.color
        remainingLabel.text = nil
    }

    private func resetToAllocatedStyle() {
        arrowImageView.isHidden = false
        progressBar.isHidden = true

        // Reset icon container to normal style
        iconContainer.backgroundColor = Colors.gray200
        iconContainer.dynamicBorderColor = Colors.gray300
        iconView.tintColor = Colors.mainMagenta

        // Reset labels
        categoryLabel.textColor = Colors.gray700
        usageLabel.textColor = Colors.gray500
    }

    private func applyUnallocatedStyle() {
        // Gray out the icon container
        iconContainer.backgroundColor = Colors.gray200
        iconContainer.dynamicBorderColor = Colors.gray300

        // Labels remain the same color but icon is grayed
        categoryLabel.textColor = Colors.gray700
        usageLabel.textColor = Colors.gray500  // Slightly more muted for "Unallocated"
    }

    // MARK: - Helpers

    /// A foreign wallet's currency. Nil = the main currency.
    var currencyCode: String?

    private func compactCurrency(_ amount: Int) -> String {
        return amount.maskedCompactCurrencyString(in: currencyCode)
    }

    func setTapAction(_ action: @escaping () -> Void) {
        self.tapAction = action
        let tap = UITapGestureRecognizer(target: self, action: #selector(cellTapped))
        contentView.addGestureRecognizer(tap)
    }

    @objc private func cellTapped() {
        tapAction?()
    }

    func highlight() {
        UIView.animate(withDuration: 0.2) {
            self.contentView.backgroundColor = Colors.lowMagenta
        } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 0.3) {
                self.contentView.backgroundColor = Colors.gray100
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tapAction = nil
        contentView.gestureRecognizers?.forEach { contentView.removeGestureRecognizer($0) }
        accessibilityHint = nil
        resetToAllocatedStyle()
    }
}
