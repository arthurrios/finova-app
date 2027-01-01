//
//  TransactionCell.swift
//  FinanceApp
//
//  Created by Arthur Rios on 15/05/25.
//

import Foundation
import UIKit

struct TransactionCellConfiguration {
  let category: TransactionCategory
  let title: String
  let date: Date
  let value: Int
  let transactionType: TransactionType
  let transactionMode: TransactionMode
  let installmentNumber: Int?
  let totalInstallments: Int?
  let isCreditCardStatement: Bool
  let statementTransactionCount: Int?
  let creditCardId: Int?
  /// An installment already paid ahead of schedule.
  ///
  /// It stays in every list it belongs to — hiding it would make the month look like the purchase
  /// never had an installment there — but it is dimmed, because it no longer counts toward that
  /// month's totals. Carried on the configuration rather than applied ad-hoc by each table so the
  /// dashboard, allocation details and statement details cannot drift apart on how it looks.
  var isSettledEarly: Bool = false
  /// Received in another currency (1.7.0): shows the foreign amount and the % badge.
  var foreign: ForeignAmount? = nil
  /// The dashboard shows the month and year above the list, so its rows show only the day.
  /// Other lists keep the full date, because a statement or an allocation can cross months.
  var showsFullDate: Bool = true
  /// The amount's currency when it is not the app currency (a wallet's rows). Nil: app currency.
  var currencyCode: String? = nil
  /// An income split across wallets: a small split icon after the date.
  var isSplit: Bool = false
  /// Who added the row. In a family group of two or more, their photo and name go before the date.
  var addedByUid: String? = nil
  /// The person to show when they are not a member of the active group (the family preview).
  var face: GroupFace? = nil
  /// False for a family member who may not delete this row: no trash and no swipe.
  var canDelete = true
}

public final class TransactionCell: UITableViewCell {
  static let reuseID = "TransactionCell"

  var onDelete: ((_ completion: @escaping (Bool) -> Void) -> Void)?
  private var isDeletionInProgress = false

  private let iconView: UIImageView = {
    let imageView = UIImageView()
    imageView.tintColor = Colors.iconAccent
    imageView.contentMode = .scaleAspectFit
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let iconContainerView: UIView = {
    let view = UIView()
    view.layer.cornerRadius = CornerRadius.medium
    view.backgroundColor = Colors.gray200
    view.dynamicBorderColor = Colors.gray300
    view.layer.borderWidth = 1
    view.layer.masksToBounds = true
    view.heightAnchor.constraint(equalToConstant: Metrics.spacing8).isActive = true
    view.widthAnchor.constraint(equalToConstant: Metrics.spacing8).isActive = true
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  /// Family groups: the photo (or initials) and name of the member who added the row, before the date:
  /// "Ana · 28". The name can be shortened, never the date: see `GroupMemberLine`.
  private let memberAvatar = GroupAvatarView(size: 18)
  private let memberStackView: UIStackView = {
    let stack = UIStackView()
    stack.axis = .horizontal
    stack.spacing = Metrics.spacing1
    stack.alignment = .center
    stack.isHidden = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()
  private let memberNameLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray500
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()
  private var configuration: TransactionCellConfiguration?
  private var hasMember = false

  private let titleStackView: UIStackView = {
    let stackView = UIStackView()
    stackView.axis = .vertical
    stackView.alignment = .leading
    stackView.spacing = Metrics.spacing1
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private let titleLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSMBold.font
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.textColor = Colors.gray700
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let dateStackView: UIStackView = {
    let stack = UIStackView()
    stack.axis = .horizontal
    stack.spacing = Metrics.spacing1
    stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  private let dateLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray500
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  /// `· US$ 5,000.00` after the date. Its own label, never appended to `dateLabel`: that one is
  /// `.required` and statement rows reuse it. This one is the first thing to cut on a narrow row.
  private let fxAmountLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray500
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.isHidden = true
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  /// `+8.0%` under the value, Stocks-style. Colour means good or bad for the user, not up or down.
  private let changeBadgeLabel: FxBadgeLabel = {
    let label = FxBadgeLabel()
    label.isHidden = true
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let creditCardIndicator: UIImageView = {
    let imageView = UIImageView()
    imageView.image = UIImage(named: "lucide_iconCreditCard")
    imageView.contentMode = .scaleAspectFit
    imageView.tintColor = Colors.iconAccent
    imageView.isHidden = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    imageView.heightAnchor.constraint(equalToConstant: 16).isActive = true
    imageView.widthAnchor.constraint(equalToConstant: 16).isActive = true
    return imageView
  }()

  private let splitIndicator: UIImageView = {
    let imageView = UIImageView(image: UIImage(systemName: "arrow.triangle.branch"))
    imageView.contentMode = .scaleAspectFit
    imageView.tintColor = Colors.gray500
    imageView.isHidden = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    imageView.heightAnchor.constraint(equalToConstant: 14).isActive = true
    imageView.widthAnchor.constraint(equalToConstant: 14).isActive = true
    return imageView
  }()

  private let valueStackView: UIStackView = {
    let stackView = UIStackView()
    stackView.axis = .vertical
    stackView.alignment = .trailing
    stackView.spacing = 2
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private let valueRowStackView: UIStackView = {
    let stackView = UIStackView()
    stackView.axis = .horizontal
    stackView.alignment = .center
    stackView.distribution = .fillProportionally
    stackView.spacing = Metrics.spacing1
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private let recurringIcon: UIImageView = {
    let imageView = UIImageView()
    imageView.image = UIImage(named: "reload")
    imageView.contentMode = .scaleAspectFit
    imageView.tintColor = Colors.gray500
    imageView.isHidden = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let valueLabel: UILabel = {
    let label = UILabel()
    label.textColor = Colors.gray700
    label.textAlignment = .right
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let installmentLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray500
    label.textAlignment = .right
    label.isHidden = true
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let transactionTypeIconView: UIImageView = {
    let imageView = UIImageView()
    imageView.heightAnchor.constraint(equalToConstant: 14).isActive = true
    imageView.widthAnchor.constraint(equalToConstant: 14).isActive = true
    imageView.contentMode = .scaleAspectFit
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  let trashIconView: UIImageView = {
    let imageView = UIImageView()
    imageView.image = UIImage(named: "trash")
    imageView.heightAnchor.constraint(equalToConstant: Metrics.spacing4).isActive = true
    imageView.tintColor = Colors.iconAccent
    imageView.contentMode = .scaleAspectFit
    imageView.isUserInteractionEnabled = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let actionContainerView: UIView = {
    let view = UIView()
    view.backgroundColor = Colors.accentFill
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private let actionIconView: UIImageView = {
    let imageView = UIImageView()
    imageView.image = UIImage(named: "trash")
    imageView.tintColor = Colors.textOnColor
    imageView.contentMode = .scaleAspectFit
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let actionLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.buttonSM.font
    label.textColor = Colors.textOnColor
    label.text = "delete.action.label".localized
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private var actionWidthConstraint: NSLayoutConstraint!
  private var valueTrailingToTrash: NSLayoutConstraint!
  private var valueTrailingToEdge: NSLayoutConstraint!
  private var panStartX: CGFloat = 0

  private lazy var panGR: UIPanGestureRecognizer = {
    let gestureRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    gestureRecognizer.delegate = self
    gestureRecognizer.cancelsTouchesInView = true
    gestureRecognizer.delaysTouchesBegan = false
    gestureRecognizer.delaysTouchesEnded = false
    return gestureRecognizer
  }()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    setupView()
    clipsToBounds = false
    contentView.clipsToBounds = false
    contentView.addGestureRecognizer(panGR)
    NotificationCenter.default.addObserver(
      self, selector: #selector(facesChanged), name: .groupFacesChanged, object: nil)
  }

  override public func prepareForReuse() {
    super.prepareForReuse()
    contentView.transform = .identity
    isDeletionInProgress = false
    contentView.alpha = 1.0
    isUserInteractionEnabled = true
    trashIconView.isHidden = false
    creditCardIndicator.isHidden = true
    configuration = nil
    panGR.isEnabled = true
    valueTrailingToTrash.isActive = true
    valueTrailingToEdge.isActive = false
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupView() {
    contentView.backgroundColor = Colors.gray100

    contentView.addSubview(iconContainerView)
    iconContainerView.addSubview(iconView)
    contentView.addSubview(titleStackView)
    titleStackView.addArrangedSubview(titleLabel)
    memberStackView.addArrangedSubview(memberAvatar)
    memberStackView.addArrangedSubview(memberNameLabel)
    dateStackView.addArrangedSubview(memberStackView)
    dateStackView.addArrangedSubview(dateLabel)
    dateStackView.addArrangedSubview(fxAmountLabel)
    dateStackView.addArrangedSubview(creditCardIndicator)
    dateStackView.addArrangedSubview(splitIndicator)
    titleStackView.addArrangedSubview(dateStackView)
    contentView.addSubview(valueRowStackView)
    valueRowStackView.addArrangedSubview(recurringIcon)
    valueRowStackView.addArrangedSubview(valueStackView)
    valueRowStackView.addArrangedSubview(transactionTypeIconView)
    valueStackView.addArrangedSubview(valueLabel)
    valueStackView.addArrangedSubview(installmentLabel)
    valueStackView.addArrangedSubview(changeBadgeLabel)
    contentView.addSubview(trashIconView)

    contentView.addSubview(actionContainerView)
    actionContainerView.addSubview(actionIconView)
    actionContainerView.addSubview(actionLabel)

    actionWidthConstraint = actionContainerView.widthAnchor
      .constraint(equalTo: contentView.widthAnchor)

    setupConstraints()
  }

  private func setupConstraints() {
    valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    valueLabel.setContentHuggingPriority(.required, for: .horizontal)
    valueRowStackView.setContentCompressionResistancePriority(.required, for: .horizontal)
    valueRowStackView.setContentHuggingPriority(.required, for: .horizontal)
    valueStackView.setContentCompressionResistancePriority(.required, for: .horizontal)
    valueStackView.setContentHuggingPriority(.required, for: .horizontal)

    installmentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    installmentLabel.setContentHuggingPriority(.required, for: .horizontal)

    recurringIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
    recurringIcon.setContentHuggingPriority(.required, for: .horizontal)

    transactionTypeIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
    transactionTypeIconView.setContentHuggingPriority(.required, for: .horizontal)

    trashIconView.setContentHuggingPriority(.required, for: .horizontal)
    trashIconView.setContentCompressionResistancePriority(.required, for: .horizontal)

    dateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    dateLabel.setContentHuggingPriority(.required, for: .horizontal)
    fxAmountLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    memberNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for icon in [creditCardIndicator, splitIndicator] {
      icon.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    changeBadgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    changeBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleStackView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    titleStackView.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let titleToValue = titleStackView.trailingAnchor
      .constraint(
        lessThanOrEqualTo: valueRowStackView.leadingAnchor,
        constant: -Metrics.spacing4)
    titleToValue.priority = .required

    let titleExpansion = titleStackView.trailingAnchor
      .constraint(
        equalTo: valueRowStackView.leadingAnchor,
        constant: -Metrics.spacing4)
    titleExpansion.priority = .defaultLow

    valueTrailingToTrash = valueRowStackView.trailingAnchor.constraint(
      equalTo: trashIconView.leadingAnchor, constant: -Metrics.spacing3)
    valueTrailingToEdge = valueRowStackView.trailingAnchor.constraint(
      equalTo: contentView.trailingAnchor, constant: -Metrics.spacing5)
    valueTrailingToEdge.isActive = false

    NSLayoutConstraint.activate([
      iconContainerView.leadingAnchor.constraint(
        equalTo: contentView.leadingAnchor, constant: Metrics.spacing5),
      iconContainerView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

      iconView.centerXAnchor.constraint(equalTo: iconContainerView.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: iconContainerView.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: Metrics.spacing5),
      iconView.heightAnchor.constraint(equalToConstant: Metrics.spacing5),

      titleStackView.leadingAnchor.constraint(
        equalTo: iconContainerView.trailingAnchor, constant: Metrics.spacing4),
      titleStackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      titleToValue,
      titleExpansion,

      trashIconView.trailingAnchor.constraint(
        equalTo: contentView.trailingAnchor, constant: -Metrics.spacing5),
      trashIconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      trashIconView.widthAnchor.constraint(equalToConstant: Metrics.spacing4),

      valueTrailingToTrash,
      valueRowStackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

      valueRowStackView.leadingAnchor.constraint(
        greaterThanOrEqualTo: titleStackView.trailingAnchor, constant: Metrics.spacing4),

      recurringIcon.heightAnchor.constraint(equalToConstant: 16),
      recurringIcon.widthAnchor.constraint(equalToConstant: 16),

      actionContainerView.topAnchor.constraint(equalTo: contentView.topAnchor),
      actionContainerView.leadingAnchor.constraint(equalTo: contentView.trailingAnchor),
      actionContainerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      actionWidthConstraint,

      actionIconView.leadingAnchor.constraint(
        equalTo: actionContainerView.leadingAnchor, constant: Metrics.spacing6),
      actionIconView.centerYAnchor.constraint(equalTo: actionContainerView.centerYAnchor),
      actionIconView.heightAnchor.constraint(equalToConstant: Metrics.spacing5),
      actionIconView.widthAnchor.constraint(equalToConstant: Metrics.spacing5),

      actionLabel.leadingAnchor.constraint(
        equalTo: actionIconView.trailingAnchor, constant: Metrics.spacing3),
      actionLabel.centerYAnchor.constraint(equalTo: actionContainerView.centerYAnchor),
    ])
  }

  @objc private func facesChanged() {
    if let configuration { showMember(configuration) }
  }

  /// The person and the date. Runs on configure, and again when a photo or a name arrives.
  private func showMember(_ configuration: TransactionCellConfiguration) {
    // A card statement is made of many people's purchases: no one added it, and its line is a count.
    guard !configuration.isCreditCardStatement else {
      hasMember = false
      place(.dateOnly)
      return
    }
    let face = configuration.face ?? GroupFaces.shared.listFace(of: configuration.addedByUid)
    hasMember = face != nil
    guard let face else {
      place(.dateOnly)
      setDate(configuration, afterName: false)
      return
    }
    memberAvatar.configure(initials: face.initials, muted: face.isFormer)
    memberAvatar.setImage(face.photo)
    memberNameLabel.text = face.shortName
    memberNameLabel.accessibilityLabel = "groups.history.addedBy".localized(face.name)
    memberAvatar.accessibilityLabel = memberNameLabel.accessibilityLabel
    setDate(configuration, afterName: false)
    setNeedsLayout()
  }

  /// The dashboard list is one month, so its rows say only the day, also after a name: "Ana · 28"
  /// (Arthur, 2026-12-31).
  private func dateText(_ configuration: TransactionCellConfiguration) -> String {
    (configuration.showsFullDate ? DateFormatter.displayDate : .dayFormatter).string(from: configuration.date)
  }

  /// The dot after the name is part of the date's text, so a full row can not lose it.
  private func setDate(_ configuration: TransactionCellConfiguration, afterName: Bool) {
    let date = dateText(configuration)
    let text = afterName ? "· " + date : date
    if dateLabel.text != text { dateLabel.text = text }
    dateLabel.accessibilityLabel = date
  }

  /// The amount side as it is drawn: each visible part at its full width.
  private var valueWidth: CGFloat {
    let texts = [valueLabel, installmentLabel, changeBadgeLabel].filter { !$0.isHidden }
      .map { $0.intrinsicContentSize.width }
    let recurring = recurringIcon.isHidden ? 0 : 16 + Metrics.spacing1
    return ceil(texts.max() ?? 0) + recurring + Metrics.spacing1 + 14
  }

  /// Picks where the member goes, from the room left by the amount. Measured rather than left to
  /// Auto Layout, which would cut the date on a small phone or with large text.
  private func fitMember() {
    guard hasMember, let configuration, contentView.bounds.width > 0 else { return }
    let left = Metrics.spacing5 + Metrics.spacing8 + Metrics.spacing4
    let right = Metrics.spacing4 + valueWidth + Metrics.spacing3 + Metrics.spacing4 + Metrics.spacing5
    let date = dateText(configuration) as NSString
    let extras: CGFloat = (fxAmountLabel.isHidden ? 0 : fxAmountLabel.intrinsicContentSize.width + Metrics.spacing1)
      + (creditCardIndicator.isHidden ? 0 : 16 + Metrics.spacing1)
      + (splitIndicator.isHidden ? 0 : 14 + Metrics.spacing1)
    let font = Fonts.textXS.font
    let line = GroupMemberLine.fitting(
      width: contentView.bounds.width - left - right,
      height: contentView.bounds.height,
      photo: 18 + Metrics.spacing1,
      name: memberNameLabel.intrinsicContentSize.width,
      shortestName: font.pointSize * 4,
      dot: ceil(("· " as NSString).size(withAttributes: [.font: font]).width) + Metrics.spacing1,
      date: ceil(date.size(withAttributes: [.font: font]).width),
      extras: extras,
      twoLineHeight: titleLabel.intrinsicContentSize.height + Metrics.spacing1
        + max(18, font.lineHeight) + font.lineHeight + 2)
    place(line)
    setDate(configuration, afterName: line == .oneLine)
  }

  private func place(_ line: GroupMemberLine) {
    let isAbove = line == .twoLines
    if isAbove, memberStackView.superview !== titleStackView {
      titleStackView.insertArrangedSubview(memberStackView, at: 1)
      titleStackView.setCustomSpacing(1, after: memberStackView)
    } else if !isAbove, memberStackView.superview !== dateStackView {
      dateStackView.insertArrangedSubview(memberStackView, at: 0)
    }
    memberStackView.isHidden = line == .dateOnly
    memberNameLabel.isHidden = line == .photoAndDate
    memberAvatar.isAccessibilityElement = line == .photoAndDate
  }

  func configure(with configuration: TransactionCellConfiguration) {
    self.configuration = configuration
    self.titleLabel.text = configuration.title
    showMember(configuration)

    // Dimmed, and reset explicitly on the other branch — cells are reused, so a settled row would
    // otherwise leave the next transaction that lands in this cell looking settled too.
    self.contentView.alpha = configuration.isSettledEarly ? 0.45 : 1.0
    splitIndicator.isHidden = !configuration.isSplit
    self.accessibilityLabel = configuration.isSettledEarly
      ? "\(configuration.title), \("earlyPayment.badge.settled".localized)"
      : nil

    // This cell is shared by the dashboard, statement details and allocation details, so masking
    // here covers all three. The visibility flag is read at render time rather than threaded
    // through `TransactionCellConfiguration`, which would push it onto all three call sites.
    let symbolFont = Fonts.textXS.font
    let isValueHidden = ValueMask.isActive
    self.valueLabel.attributedText = configuration.value.maskedCurrencyAttributedString(
      symbolFont: symbolFont, font: Fonts.titleMD, hidden: isValueHidden,
      currencyCode: configuration.currencyCode)
    // Spoken, not bulleted: VoiceOver reading the real amount would defeat the feature, and reading
    // six bullets aloud says nothing.
    self.valueLabel.accessibilityLabel = isValueHidden
      ? ValueMask.accessibilityLabel
      : CurrencyUtils.localizedString(amountMinor: configuration.value, currencyCode: configuration.currencyCode)

    // Credit card statement uses special icon and compact title
    if configuration.isCreditCardStatement {
      self.iconView.image = UIImage(named: "lucide_iconCreditCard")
      self.titleLabel.font = Fonts.textSM.font

      // Show transaction count as subtitle
      if let count = configuration.statementTransactionCount {
        let key = count == 1
          ? "creditCard.statement.subtitle.singular"
          : "creditCard.statement.subtitle"
        self.dateLabel.text = String(format: key.localized, count)
        self.dateLabel.accessibilityLabel = nil
      }
    } else {
      let iconName = configuration.category.iconName(for: configuration.transactionType)
      self.iconView.image = CategoryIconImage.image(iconName)
      // The category's colour (magenta unless the user picked one).
      self.iconView.tintColor = configuration.category.color
      self.titleLabel.font = Fonts.textSMBold.font
    }

    if configuration.transactionType == .income {
      self.transactionTypeIconView.image = UIImage(named: "arrowUp")
      self.transactionTypeIconView.tintColor = Colors.mainGreen
    } else {
      self.transactionTypeIconView.image = UIImage(named: "arrowDown")
      self.transactionTypeIconView.tintColor = Colors.mainRed
    }

    switch configuration.transactionMode {
    case .recurring:
      self.recurringIcon.isHidden = false
      self.installmentLabel.isHidden = true

    case .installments:
      self.recurringIcon.isHidden = true
      self.installmentLabel.isHidden = false

    case .normal:
      self.recurringIcon.isHidden = true
      self.installmentLabel.isHidden = true
    }

    if configuration.transactionMode == .installments,
      let currentInstallment = configuration.installmentNumber,
      let totalInstallments = configuration.totalInstallments
    {
      let installmentText = "(\(currentInstallment)/\(totalInstallments))"
      self.installmentLabel.text = installmentText
      self.installmentLabel.isHidden = false
    } else if configuration.transactionMode == .installments,
      configuration.installmentNumber == nil,
      let totalInstallments = configuration.totalInstallments
    {
      // The whole card purchase on its purchase day (`MonthList`): how many installments it has.
      self.installmentLabel.text = "\(totalInstallments)x"
      self.installmentLabel.isHidden = false
    }

    // Show credit card indicator for transactions linked to a card (but not statement rows themselves)
    let hasCard = configuration.creditCardId != nil && !configuration.isCreditCardStatement
    creditCardIndicator.isHidden = !hasCard

    configureForeign(configuration, valueHidden: isValueHidden)

    // Hide trash icon and disable swipe for credit card statement rows
    // Move value stack to the edge when trash is hidden
    let isFixed = configuration.isCreditCardStatement || !configuration.canDelete
    trashIconView.isHidden = isFixed
    panGR.isEnabled = !isFixed
    // Off before on: both at once would conflict.
    (isFixed ? valueTrailingToTrash : valueTrailingToEdge)?.isActive = false
    (isFixed ? valueTrailingToEdge : valueTrailingToTrash)?.isActive = true
  }

  override public func layoutSubviews() {
    super.layoutSubviews()
    // The swipe moves `contentView` by setting its frame, and a row whose list got wider kept the old
    // content width; the hidden delete panel (just right of the content) then showed on every row.
    // Closed rows keep their content exactly as wide as the row. On a phone the two already match.
    if contentView.frame.origin.x == 0, contentView.frame.width != bounds.width {
      contentView.frame.size.width = bounds.width
    }
    fitMember()
  }

  @objc
  private func handlePan(_ gesture: UIPanGestureRecognizer) {
    let fullWidth = contentView.bounds.width
    let translationX = gesture.translation(in: self).x

    switch gesture.state {
    case .began:
      panStartX = contentView.frame.origin.x

    case .changed:
      let rawX = panStartX + translationX
      contentView.frame.origin.x = max(-fullWidth, min(0, rawX))

    case .ended, .cancelled:
      let shouldOpen = contentView.frame.origin.x < -fullWidth / 3

      UIView.animate(
        withDuration: 0.2,
        animations: {
          self.contentView.frame.origin.x = shouldOpen ? -fullWidth : 0
        },
        completion: { _ in
          guard shouldOpen else { return }

          // Prevent multiple deletion attempts
          guard !self.isDeletionInProgress else {
            UIView.animate(withDuration: 0.2) {
              self.contentView.frame.origin.x = 0
            }
            return
          }

          self.isDeletionInProgress = true
          self.showDeletionLoadingState()

          self.onDelete? { didDelete in
            DispatchQueue.main.async {
              self.isDeletionInProgress = false

              if didDelete {
                // Keep the cell in deleted state
                return
              } else {
                // Reset cell to normal state
                self.hideDeletionLoadingState()
                UIView.animate(withDuration: 0.2) {
                  self.contentView.frame.origin.x = 0
                }
              }
            }
          }
        })

    default:
      break
    }
  }

  // MARK: - Loading State Management

  private func showDeletionLoadingState() {
    // Disable user interaction to prevent multiple taps
    isUserInteractionEnabled = false

    // Add subtle loading indication
    UIView.animate(withDuration: 0.3) {
      self.contentView.alpha = 0.6
    }

    // Optional: Add a subtle pulsing animation
    let pulseAnimation = CABasicAnimation(keyPath: "opacity")
    pulseAnimation.duration = 0.8
    pulseAnimation.fromValue = 0.6
    pulseAnimation.toValue = 0.8
    pulseAnimation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    pulseAnimation.autoreverses = true
    pulseAnimation.repeatCount = .infinity
    contentView.layer.add(pulseAnimation, forKey: "deletionPulse")
  }

  private func hideDeletionLoadingState() {
    // Re-enable user interaction
    isUserInteractionEnabled = true

    // Remove loading animations
    contentView.layer.removeAnimation(forKey: "deletionPulse")

    // Restore normal appearance
    UIView.animate(withDuration: 0.3) {
      self.contentView.alpha = 1.0
    }
  }
}

extension TransactionCell {
  override public func gestureRecognizerShouldBegin(_ gr: UIGestureRecognizer) -> Bool {
    guard let pan = gr as? UIPanGestureRecognizer else { return true }
    let velocity = pan.velocity(in: contentView)
    return Self.swipeOpensDelete(velocity: velocity, rowOffset: contentView.frame.origin.x)
  }

  /// Only a swipe to the left opens delete (or one on a row already pulled open). A swipe to the right
  /// on a closed row moves nothing here, so it is left to the carousel, which pages to the month
  /// before. Arthur (2026-12-12): with the card folded the rows fill the screen, and they took every
  /// sideways swipe.
  static func swipeOpensDelete(velocity: CGPoint, rowOffset: CGFloat) -> Bool {
    guard abs(velocity.x) > abs(velocity.y) else { return false }
    return velocity.x < 0 || rowOffset < 0
  }

  override public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    guard gestureRecognizer === panGR,
      let otherPan = otherGestureRecognizer as? UIPanGestureRecognizer
    else {
      return false
    }
    let vel = otherPan.velocity(in: contentView)

    return abs(vel.y) > abs(vel.x)
  }

  override public func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    // Allow simultaneous recognition with table view gestures only for vertical scrolling
    guard gestureRecognizer === panGR else { return false }

    // If this is a horizontal pan (swipe), don't allow simultaneous recognition
    // This prevents the table view's tap gesture from firing during swipe-to-delete
    if let panGesture = gestureRecognizer as? UIPanGestureRecognizer {
      let velocity = panGesture.velocity(in: contentView)
      let isHorizontalSwipe = abs(velocity.x) > abs(velocity.y)

      if isHorizontalSwipe {
        return false
      }
    }

    return true
  }
}

// MARK: - Foreign-currency income

extension TransactionCell {
  /// Reset on every configure: cells are reused, and a plain row must never keep a foreign row's
  /// badge or amount.
  fileprivate func configureForeign(_ configuration: TransactionCellConfiguration, valueHidden: Bool) {
    guard let fx = configuration.foreign, !configuration.isCreditCardStatement else {
      fxAmountLabel.isHidden = true
      fxAmountLabel.text = nil
      changeBadgeLabel.isHidden = true
      return
    }
    let formatted = ForeignCurrencyService.format(amountMinor: fx.amount, currency: fx.currency)
    // Hide values: the foreign amount is money too. The badge is a percent, so it stays.
    let shown = valueHidden
      ? "\(ForeignCurrencyService.symbol(for: fx.currency)) \(ValueMask.placeholder)" : formatted
    fxAmountLabel.text = "· " + shown
    fxAmountLabel.accessibilityLabel = valueHidden ? ValueMask.accessibilityLabel : formatted
    fxAmountLabel.isHidden = false

    let live = ForeignCurrencyService.shared.cachedLatest(for: fx.currency)?.rateMicros
    guard let tenths = fx.changeTenths(liveRateMicros: live) else {
      changeBadgeLabel.isHidden = true
      return
    }
    changeBadgeLabel.configure(
      tenths: tenths, isIncome: configuration.transactionType == .income, isLocked: fx.isLocked)
    changeBadgeLabel.isHidden = false
  }
}

/// The small Stocks-style pill: tinted background, coloured text, `+8.0%`.
final class FxBadgeLabel: UILabel {
  var insets = UIEdgeInsets(top: 1, left: Metrics.spacing1, bottom: 1, right: Metrics.spacing1)

  override init(frame: CGRect) {
    super.init(frame: frame)
    font = Fonts(size: 10, weight: .bold).font
    textAlignment = .center
    layer.cornerRadius = CornerRadius.small
    layer.masksToBounds = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(tenths: Int, isIncome: Bool, isLocked: Bool) {
    let tone = FxBadgeTone.tone(isIncome: isIncome, changeTenths: tenths)
    let color: UIColor
    switch tone {
    case .good: color = Colors.mainGreen
    case .bad: color = Colors.mainRed
    case .neutral: color = Colors.gray500
    }
    textColor = color
    backgroundColor = color.withAlphaComponent(0.12)
    let text = NSMutableAttributedString(string: FxMath.formatChange(tenths: tenths))
    if isLocked, let lock = UIImage(systemName: "lock.fill")?.withTintColor(color, renderingMode: .alwaysOriginal) {
      let attachment = NSTextAttachment(image: lock)
      let side = (font?.capHeight ?? 7)
      attachment.bounds = CGRect(x: 0, y: 0, width: side, height: side)
      text.insert(NSAttributedString(string: " "), at: 0)
      text.insert(NSAttributedString(attachment: attachment), at: 0)
    }
    attributedText = text
    let direction = tenths > 0 ? "fx.badge.a11y.up" : (tenths < 0 ? "fx.badge.a11y.down" : "fx.badge.a11y.flat")
    accessibilityLabel = direction.localized(FxMath.changeMagnitude(tenths: tenths))
  }

  override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

  override var intrinsicContentSize: CGSize {
    let size = super.intrinsicContentSize
    return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
  }
}
