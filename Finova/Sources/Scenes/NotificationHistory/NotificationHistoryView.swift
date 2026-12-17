//
//  NotificationHistoryView.swift
//  Finova
//
//  Created by Claude on 29/01/2026.
//

import UIKit

protocol NotificationHistoryViewDelegate: AnyObject {
  func handleDidTapBackButton()
  func handleDidTapClearAll()
  func didSelectNotification(at index: Int)
  func viewDidAppear()
}

final class NotificationHistoryView: UIView {
  weak var delegate: NotificationHistoryViewDelegate?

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
    label.text = "notificationHistory.header.title".localized
    label.applyStyle()
    label.textColor = Colors.gray700
    label.textAlignment = .left
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let clearAllButton: UIButton = {
    let button = UIButton(type: .system)
    button.setTitle("notificationHistory.clearAll".localized, for: .normal)
    button.titleLabel?.font = Fonts.textSM.font
    button.setTitleColor(Colors.accentText, for: .normal)
    button.translatesAutoresizingMaskIntoConstraints = false
    return button
  }()

  let tableView: UITableView = {
    let table = UITableView(frame: .zero, style: .plain)
    table.backgroundColor = Colors.gray200
    table.separatorStyle = .none
    table.translatesAutoresizingMaskIntoConstraints = false
    table.register(NotificationHistoryCell.self, forCellReuseIdentifier: NotificationHistoryCell.identifier)
    return table
  }()

  private let emptyStateView: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.isHidden = true
    return view
  }()

  private let emptyStateIcon: UIImageView = {
    let imageView = UIImageView()
    imageView.image = UIImage(systemName: "bell.slash")
    imageView.tintColor = Colors.gray400
    imageView.contentMode = .scaleAspectFit
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let emptyStateLabel: UILabel = {
    let label = UILabel()
    label.text = "notificationHistory.empty.title".localized
    label.font = Fonts.titleSM.font
    label.textColor = Colors.gray500
    label.textAlignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let emptyStateSubtitleLabel: UILabel = {
    let label = UILabel()
    label.text = "notificationHistory.empty.subtitle".localized
    label.font = Fonts.textSM.font
    label.textColor = Colors.gray500
    label.textAlignment = .center
    label.numberOfLines = 0
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  override init(frame: CGRect) {
    super.init(frame: .zero)
    setupView()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupView() {
    backgroundColor = Colors.gray200

    backButton.addTarget(self, action: #selector(handleDidTapBackButton), for: .touchUpInside)
    clearAllButton.addTarget(self, action: #selector(handleDidTapClearAll), for: .touchUpInside)

    addSubview(headerContainerView)
    headerContainerView.addSubview(headerItemsView)
    headerItemsView.addSubview(backButtonGlassContainer)
    backButtonGlassContainer.addSubview(backButton)
    setupBackButtonGlassEffect()
    headerItemsView.addSubview(headerTitleLabel)
    headerItemsView.addSubview(clearAllButton)

    addSubview(tableView)
    addSubview(emptyStateView)
    emptyStateView.addSubview(emptyStateIcon)
    emptyStateView.addSubview(emptyStateLabel)
    emptyStateView.addSubview(emptyStateSubtitleLabel)

    setupConstraints()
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

  private func setupConstraints() {
    NSLayoutConstraint.activate([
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

      clearAllButton.trailingAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.trailingAnchor),
      clearAllButton.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),

      tableView.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
      tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: bottomAnchor),

      emptyStateView.centerXAnchor.constraint(equalTo: centerXAnchor),
      emptyStateView.centerYAnchor.constraint(equalTo: centerYAnchor),
      emptyStateView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing6),
      emptyStateView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing6),

      emptyStateIcon.topAnchor.constraint(equalTo: emptyStateView.topAnchor),
      emptyStateIcon.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
      emptyStateIcon.widthAnchor.constraint(equalToConstant: 48),
      emptyStateIcon.heightAnchor.constraint(equalToConstant: 48),

      emptyStateLabel.topAnchor.constraint(equalTo: emptyStateIcon.bottomAnchor, constant: Metrics.spacing4),
      emptyStateLabel.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),

      emptyStateSubtitleLabel.topAnchor.constraint(equalTo: emptyStateLabel.bottomAnchor, constant: Metrics.spacing2),
      emptyStateSubtitleLabel.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor),
      emptyStateSubtitleLabel.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor),
      emptyStateSubtitleLabel.bottomAnchor.constraint(equalTo: emptyStateView.bottomAnchor)
    ])
    backButtonGlassContainer.keepClearOfWindowControls()
  }

  func showEmptyState(_ show: Bool) {
    emptyStateView.isHidden = !show
    tableView.isHidden = show
    clearAllButton.isHidden = show
  }

  @objc
  private func handleDidTapBackButton() {
    delegate?.handleDidTapBackButton()
  }

  @objc
  private func handleDidTapClearAll() {
    delegate?.handleDidTapClearAll()
  }
}

// MARK: - NotificationHistoryCell

protocol NotificationHistoryCellDelegate: AnyObject {
  func cellDidRequestExpand(_ cell: NotificationHistoryCell)
  /// A line of a group notice's sublist was tapped: the row ("transactions|<uuid>") it opens.
  func cell(_ cell: NotificationHistoryCell, didTapGroupRow row: String)
}

final class NotificationHistoryCell: UITableViewCell {
  static let identifier = "NotificationHistoryCell"

  weak var delegate: NotificationHistoryCellDelegate?
  private var isExpanded = false

  private let containerView: UIView = {
    let view = UIView()
    view.backgroundColor = Colors.gray100
    view.layer.cornerRadius = CornerRadius.large
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private let iconContainerView: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private let iconView: UIImageView = {
    let imageView = UIImageView()
    imageView.tintColor = Colors.gray600
    imageView.contentMode = .scaleAspectFit
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let unreadBadge: UIView = {
    let badge = UIView()
    badge.backgroundColor = Colors.accentFill
    badge.layer.cornerRadius = 4
    badge.translatesAutoresizingMaskIntoConstraints = false
    return badge
  }()

  private let titleLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.titleSM.font
    label.textColor = Colors.gray700
    label.numberOfLines = 1
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let bodyLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSM.font
    label.textColor = Colors.gray500
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let dateLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray500
    label.textAlignment = .right
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  /// A group notice's sublist, grouped by kind (shown when expanded).
  private let groupLinesStack: UIStackView = {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = Metrics.spacing1
    stack.alignment = .fill
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  private var groupLines: [GroupNoticeLine] = []
  /// No gap under the body while the sublist is empty.
  private lazy var groupLinesTop = groupLinesStack.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor)

  private let expandButton: UIButton = {
    let button = UIButton(type: .system)
    button.setImage(UIImage(systemName: "chevron.down"), for: .normal)
    button.tintColor = Colors.gray400
    button.translatesAutoresizingMaskIntoConstraints = false
    button.isHidden = true
    return button
  }()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    setupCell()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupCell() {
    backgroundColor = .clear
    selectionStyle = .none

    contentView.addSubview(containerView)
    containerView.addSubview(iconContainerView)
    iconContainerView.addSubview(iconView)
    iconContainerView.addSubview(unreadBadge)
    containerView.addSubview(titleLabel)
    containerView.addSubview(bodyLabel)
    containerView.addSubview(groupLinesStack)
    containerView.addSubview(dateLabel)
    containerView.addSubview(expandButton)

    expandButton.addTarget(self, action: #selector(expandButtonTapped), for: .touchUpInside)
    let emptyLines = groupLinesStack.heightAnchor.constraint(equalToConstant: 0)
    emptyLines.priority = .defaultLow
    emptyLines.isActive = true

    NSLayoutConstraint.activate([
      containerView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Metrics.spacing2),
      containerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),
      containerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
      containerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      iconContainerView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: Metrics.spacing3),
      iconContainerView.topAnchor.constraint(equalTo: containerView.topAnchor, constant: Metrics.spacing3),
      iconContainerView.widthAnchor.constraint(equalToConstant: 24),

      iconView.topAnchor.constraint(equalTo: iconContainerView.topAnchor),
      iconView.centerXAnchor.constraint(equalTo: iconContainerView.centerXAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 24),
      iconView.heightAnchor.constraint(equalToConstant: 24),

      unreadBadge.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: Metrics.spacing1),
      unreadBadge.centerXAnchor.constraint(equalTo: iconContainerView.centerXAnchor),
      unreadBadge.widthAnchor.constraint(equalToConstant: 8),
      unreadBadge.heightAnchor.constraint(equalToConstant: 8),
      unreadBadge.bottomAnchor.constraint(equalTo: iconContainerView.bottomAnchor),
      // A one-line notice (family groups) is shorter than the icon and its dot: the card grows
      // so the dot stays inside it.
      iconContainerView.bottomAnchor.constraint(lessThanOrEqualTo: containerView.bottomAnchor, constant: -Metrics.spacing3),

      titleLabel.topAnchor.constraint(equalTo: containerView.topAnchor, constant: Metrics.spacing3),
      titleLabel.leadingAnchor.constraint(equalTo: iconContainerView.trailingAnchor, constant: Metrics.spacing3),
      titleLabel.trailingAnchor.constraint(equalTo: dateLabel.leadingAnchor, constant: -Metrics.spacing2),

      bodyLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: Metrics.spacing1),
      bodyLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
      bodyLabel.trailingAnchor.constraint(equalTo: expandButton.leadingAnchor, constant: -Metrics.spacing1),
      bodyLabel.bottomAnchor.constraint(lessThanOrEqualTo: containerView.bottomAnchor, constant: -Metrics.spacing3),

      groupLinesTop,
      groupLinesStack.leadingAnchor.constraint(equalTo: bodyLabel.leadingAnchor),
      groupLinesStack.trailingAnchor.constraint(equalTo: bodyLabel.trailingAnchor),
      groupLinesStack.bottomAnchor.constraint(lessThanOrEqualTo: containerView.bottomAnchor, constant: -Metrics.spacing3),

      dateLabel.topAnchor.constraint(equalTo: containerView.topAnchor, constant: Metrics.spacing3),
      dateLabel.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -Metrics.spacing3),
      dateLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 80),

      expandButton.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -Metrics.spacing3),
      expandButton.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -Metrics.spacing2),
      expandButton.widthAnchor.constraint(equalToConstant: 24),
      expandButton.heightAnchor.constraint(equalToConstant: 24)
    ])
  }

  private var currentBodyText: String = ""

  func configure(with item: NotificationHistoryItem, isExpanded: Bool = false) {
    self.isExpanded = isExpanded
    titleLabel.text = item.title
    bodyLabel.text = item.body
    currentBodyText = item.body
    dateLabel.text = formatDate(item.date)

    // Update read/unread state
    unreadBadge.isHidden = item.isRead
    titleLabel.font = item.isRead ? Fonts.textSM.font : Fonts.titleSM.font
    titleLabel.textColor = item.isRead ? Colors.gray600 : Colors.gray700

    // Set icon based on type
    iconView.image = icon(for: item.type)

    // Update expand state
    bodyLabel.numberOfLines = isExpanded ? 0 : 1
    expandButton.setImage(
      UIImage(systemName: isExpanded ? "chevron.up" : "chevron.down"),
      for: .normal
    )

    // A group notice's sublist: only when expanded.
    groupLines = item.groupLines ?? []
    groupLinesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    if isExpanded {
      for (index, line) in groupLines.enumerated() { groupLinesStack.addArrangedSubview(lineView(line, index: index)) }
    }
    groupLinesStack.isHidden = groupLinesStack.arrangedSubviews.isEmpty
    groupLinesTop.constant = groupLinesStack.isHidden ? 0 : Metrics.spacing2

    // Initially hide expand button, will show in layoutSubviews if needed
    expandButton.isHidden = true
  }

  /// A header ("DELETED (30)"), a line, or a line that opens its transaction (added and edited).
  private func lineView(_ line: GroupNoticeLine, index: Int) -> UIView {
    let label = UILabel()
    label.numberOfLines = 0
    label.text = line.x
    if line.isHeader {
      label.font = Fonts.titleXS.font
      label.textColor = Colors.gray600
      return label
    }
    label.font = Fonts.textSM.font
    let opens = line.r != nil && line.k != "d"
    label.textColor = opens ? Colors.accentText : Colors.gray500
    if opens {
      label.tag = index
      label.isUserInteractionEnabled = true
      label.accessibilityTraits = .button
      label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(lineTapped(_:))))
    }
    return label
  }

  @objc private func lineTapped(_ gesture: UITapGestureRecognizer) {
    guard let index = gesture.view?.tag, groupLines.indices.contains(index),
          let row = groupLines[index].r else { return }
    Haptics.play(.selection)
    delegate?.cell(self, didTapGroupRow: row)
  }

  override func layoutSubviews() {
    super.layoutSubviews()

    // A group notice with a sublist can always open.
    if !groupLines.isEmpty {
      expandButton.isHidden = false
      return
    }

    // Check if text would be truncated when limited to 1 line
    guard !currentBodyText.isEmpty, let font = bodyLabel.font else {
      expandButton.isHidden = true
      return
    }

    // Calculate available width for body text
    let availableWidth = bodyLabel.bounds.width
    guard availableWidth > 0 else { return }

    // Calculate the size needed for full text in single line
    let textSize = (currentBodyText as NSString).boundingRect(
      with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
      options: .usesLineFragmentOrigin,
      attributes: [.font: font],
      context: nil
    ).size

    // Show expand button only if text would be truncated (wider than available space)
    // A body with more lines (a group summary with its sublist) is always cut at one line.
    let wouldBeTruncated = textSize.width > availableWidth || currentBodyText.contains("\n")
    expandButton.isHidden = !wouldBeTruncated && !isExpanded
  }

  /// One tick for "show more" or "show less".
  @objc private func expandButtonTapped() {
    Haptics.play(.selection)
    delegate?.cellDidRequestExpand(self)
  }

  private func formatDate(_ date: Date) -> String {
    let calendar = Calendar.current

    if calendar.isDateInToday(date) {
      let formatter = DateFormatter()
      formatter.dateFormat = "HH:mm"
      return formatter.string(from: date)
    } else if calendar.isDateInYesterday(date) {
      return "notificationHistory.yesterday".localized
    } else {
      return DateFormatter.displayDayMonth.string(from: date)
    }
  }
 
  private func icon(for type: NotificationHistoryItem.NotificationType) -> UIImage? {
    switch type {
    case .transaction:
      return UIImage(systemName: "creditcard")
    case .negativeBalance:
      return UIImage(systemName: "exclamationmark.triangle")
    case .appUpdate:
      return UIImage(systemName: "arrow.down.app")
    case .installment:
      return UIImage(systemName: "calendar")
    case .recurring:
      return UIImage(systemName: "arrow.clockwise")
    case .monthly:
      return UIImage(systemName: "calendar.badge.clock")
    case .creditCardStatement:
      return UIImage(systemName: "creditcard.and.123")
    case .groupInvitation:
      return UIImage(systemName: "envelope")
    case .other:
      return UIImage(systemName: "bell")
    }
  }
}

