//
//  TransactionDetailsView.swift
//  Finova
//
//  Created by Arthur Rios on 05/09/25.
//

import Foundation
import UIKit

protocol TransactionDetailsViewDelegate: AnyObject {
  func didTapEdit()
  func didTapDelete()
  func didTapBack()
  func didTapMoveToStatement()
  /// Open the selection screen to bring future installments of this series forward.
  func didTapPayInstallmentsEarly()
  /// Undo an early payment, putting its installments back on their own statements.
  func didTapUndoEarlyPayment()
  /// Cancel the remainder of this installment purchase, crediting it on the next statement.
  func didTapCancelPurchase()
  /// Undo a cancellation, removing the credit and un-cancelling the purchase.
  func didTapUndoCancellation()
  /// Type the amount actually received for a locked foreign-currency income.
  func didTapEnterAmountReceived()
  /// Move part of a received income to a wallet (docs/usd-wallet-plan.md §6).
  func didTapSendToWallet()
  /// Link this single row with its other months again.
  func didTapLinkSeries()
}

final class TransactionDetailsView: UIView {
  weak var delegate: TransactionDetailsViewDelegate?

  /// Retained so a visibility toggle can re-run the configure-derived formatting.
  private var currentViewModel: TransactionDetailsViewModel?
  private var visibilityObservation: ValueVisibilityObservation?
  let hideValuesButton = HideValuesButton(style: .onHeader)

  // MARK: - UI Components
  private lazy var scrollView: UIScrollView = {
    let scrollView = UIScrollView()
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.showsVerticalScrollIndicator = false
    return scrollView
  }()

  private lazy var contentView: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  // MARK: - Header (Same as Budgets)
  private let headerContainerView: UIView = {
    let view = UIView()
    view.backgroundColor = Colors.gray100
    view.translatesAutoresizingMaskIntoConstraints = false
    view.setHeaderHeight()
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

  lazy var headerTextStackView = UIStackView(
    axis: .vertical, spacing: Metrics.spacing1,
    arrangedSubviews: [headerTitleLabel, headerSubtitleLabel])

  private let headerTitleLabel: UILabel = {
    let label = UILabel()
    label.fontStyle = Fonts.titleSM
    label.text = "transactionDetails.header.title".localized
    label.applyStyle()
    label.textColor = Colors.gray700
    label.textAlignment = .left
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let headerSubtitleLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSM.font
    label.textColor = Colors.gray500
    label.text = "transactionDetails.header.subtitle".localized
    label.textAlignment = .left
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  // MARK: - Transaction Info Section
  private let transactionInfoHeaderView = CardHeader(
    headerTitle: "transactionDetails.info.header.title".localized)

  private lazy var transactionInfoContentView: UIStackView = {
    let stackView = UIStackView(
      axis: .vertical, spacing: Metrics.spacing4,
      arrangedSubviews: [
        categoryAndAmountView, transactionTitleLabel, transactionModeLabel,
      ])
    stackView.layoutMargins = UIEdgeInsets(
      top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing5,
      right: Metrics.spacing5)
    stackView.isLayoutMarginsRelativeArrangement = true
    stackView.distribution = .fill
    stackView.backgroundColor = Colors.gray100
    stackView.layer.borderWidth = 1
    stackView.dynamicBorderColor = Colors.gray300
    stackView.layer.cornerRadius = CornerRadius.extraLarge
    stackView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stackView.clipsToBounds = true
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private lazy var categoryAndAmountView: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false

    view.addSubview(iconContainerView)
    view.addSubview(titleStackView)
    view.addSubview(amountRowStackView)

    NSLayoutConstraint.activate([
      iconContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      iconContainerView.centerYAnchor.constraint(equalTo: view.centerYAnchor),

      titleStackView.leadingAnchor.constraint(
        equalTo: iconContainerView.trailingAnchor, constant: Metrics.spacing3),
      titleStackView.centerYAnchor.constraint(equalTo: view.centerYAnchor),

      amountRowStackView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      amountRowStackView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      amountRowStackView.leadingAnchor.constraint(
        greaterThanOrEqualTo: titleStackView.trailingAnchor, constant: Metrics.spacing3),

      view.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
    ])

    return view
  }()

  // Icon styling exactly like transaction table cells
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

  private let categoryIconView: UIImageView = {
    let imageView = UIImageView()
    imageView.tintColor = Colors.mainMagenta
    imageView.contentMode = .scaleAspectFit
    imageView.translatesAutoresizingMaskIntoConstraints = false
    return imageView
  }()

  private let titleStackView: UIStackView = {
    let stackView = UIStackView()
    stackView.axis = .vertical
    stackView.spacing = Metrics.spacing1
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private lazy var categoryLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSMBold.font
    label.textColor = Colors.gray700
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let amountStackView: UIStackView = {
    let stackView = UIStackView()
    stackView.axis = .vertical
    stackView.alignment = .trailing
    stackView.spacing = 2
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private let amountRowStackView: UIStackView = {
    let stackView = UIStackView()
    stackView.axis = .horizontal
    stackView.alignment = .center
    stackView.spacing = Metrics.spacing1
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private lazy var amountLabel: UILabel = {
    let label = UILabel()
    label.textAlignment = .right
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

  private lazy var installmentInfoLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray500
    label.textAlignment = .right
    label.isHidden = true
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private lazy var transactionTitleLabel: UILabel = {
    let label = UILabel()
    label.fontStyle = Fonts.titleMD
    label.textColor = Colors.gray700
    label.numberOfLines = 0
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private lazy var transactionModeLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSM.font
    label.textColor = Colors.gray500
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  // MARK: - Transaction Details Section
  private let transactionDetailsHeaderView = CardHeader(
    headerTitle: "transactionDetails.details.header.title".localized)

  private lazy var transactionDetailsContentView: UIStackView = {
    let stackView = UIStackView(axis: .vertical, spacing: Metrics.spacing4)
    stackView.layoutMargins = UIEdgeInsets(
      top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing5,
      right: Metrics.spacing5)
    stackView.isLayoutMarginsRelativeArrangement = true
    stackView.distribution = .fill
    stackView.backgroundColor = Colors.gray100
    stackView.layer.borderWidth = 1
    stackView.dynamicBorderColor = Colors.gray300
    stackView.layer.cornerRadius = CornerRadius.extraLarge
    stackView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stackView.clipsToBounds = true
    stackView.translatesAutoresizingMaskIntoConstraints = false
    return stackView
  }()

  private var dateValueLabel: UILabel!
  private var typeValueLabel: UILabel!
  private var createdAtValueLabel: UILabel!
  private var updatedAtValueLabel: UILabel!
  private var totalValueLabel: UILabel!
  private var lastInstallmentDateLabel: UILabel!
  private var paymentMethodValueLabel: UILabel!
  /// Still-owed total for an installment series — the purchase total minus anything paid early.
  private var remainingValueLabel: UILabel?

  // MARK: - Included Installments (for early-payment debits)
  private let includedInstallmentsHeaderView = CardHeader(
    headerTitle: "earlyPayment.details.included.header".localized)

  private lazy var includedInstallmentsCard: UIStackView = {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.backgroundColor = Colors.gray100
    stack.layer.borderWidth = 1
    stack.dynamicBorderColor = Colors.gray300
    stack.layer.cornerRadius = CornerRadius.extraLarge
    stack.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stack.clipsToBounds = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  /// Holds every section below the details card that may or may not be present.
  ///
  /// A stack view rather than a chain of hand-managed top/bottom constraints: with four optional
  /// sections (move-to-statement, move-to-group, pay-early, included-installments) the chain needed
  /// rewiring on every `configure` for each combination of visibilities, and hidden arranged subviews
  /// collapse on their own.
  private lazy var tailStackView: UIStackView = {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = Metrics.spacing4
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  // MARK: - Move to Statement Row
  private lazy var moveToStatementContainer: UIView = {
    let container = UIView()
    container.backgroundColor = Colors.gray100
    container.layer.cornerRadius = CornerRadius.large
    container.isUserInteractionEnabled = true
    container.translatesAutoresizingMaskIntoConstraints = false
    container.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapMoveToStatement)))
    return container
  }()

  private let moveToStatementIcon: UIImageView = {
    let iv = UIImageView()
    iv.image = UIImage(systemName: "doc.text")
    iv.tintColor = Colors.gray600
    iv.contentMode = .scaleAspectFit
    iv.translatesAutoresizingMaskIntoConstraints = false
    return iv
  }()

  private let moveToStatementLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.titleSM.font
    label.textColor = Colors.gray700
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let moveToStatementValueLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSM.font
    label.textColor = Colors.gray500
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  private let moveToStatementChevron: UIImageView = {
    let iv = UIImageView()
    iv.image = UIImage(systemName: "chevron.right")
    iv.tintColor = Colors.gray500
    iv.contentMode = .scaleAspectFit
    iv.translatesAutoresizingMaskIntoConstraints = false
    return iv
  }()

  // MARK: - Early Payment Rows

  /// Builds one tappable settings-style row: leading icon, label, optional trailing value, chevron.
  /// The move-to-statement and move-to-group rows above predate this and are still hand-built.
  private static func makeActionRow(
    systemIcon: String,
    tintColor: UIColor = Colors.gray600,
    labelColor: UIColor = Colors.gray700
  ) -> (container: UIView, label: UILabel, value: UILabel) {
    let container = UIView()
    container.backgroundColor = Colors.gray100
    container.layer.cornerRadius = CornerRadius.large
    container.isUserInteractionEnabled = true
    container.translatesAutoresizingMaskIntoConstraints = false

    let icon = UIImageView()
    icon.image = UIImage(systemName: systemIcon)
    icon.tintColor = tintColor
    icon.contentMode = .scaleAspectFit
    icon.translatesAutoresizingMaskIntoConstraints = false

    let label = UILabel()
    label.font = Fonts.titleSM.font
    label.textColor = labelColor
    label.translatesAutoresizingMaskIntoConstraints = false

    let value = UILabel()
    value.font = Fonts.textSM.font
    value.textColor = Colors.gray500
    value.translatesAutoresizingMaskIntoConstraints = false

    let chevron = UIImageView()
    chevron.image = UIImage(systemName: "chevron.right")
    chevron.tintColor = Colors.gray500
    chevron.contentMode = .scaleAspectFit
    chevron.translatesAutoresizingMaskIntoConstraints = false

    container.addSubview(icon)
    container.addSubview(label)
    container.addSubview(value)
    container.addSubview(chevron)

    NSLayoutConstraint.activate([
      container.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),

      icon.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Metrics.spacing4),
      icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 20),
      icon.heightAnchor.constraint(equalToConstant: 20),

      label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.spacing3),
      label.centerYAnchor.constraint(equalTo: container.centerYAnchor),

      value.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -Metrics.spacing2),
      value.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      value.leadingAnchor.constraint(
        greaterThanOrEqualTo: label.trailingAnchor, constant: Metrics.spacing3),

      chevron.trailingAnchor.constraint(
        equalTo: container.trailingAnchor, constant: -Metrics.spacing4),
      chevron.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      chevron.widthAnchor.constraint(equalToConstant: 12),
      chevron.heightAnchor.constraint(equalToConstant: 12),
    ])

    return (container, label, value)
  }

  private lazy var linkSeriesRow = Self.makeActionRow(systemIcon: "link")
  private lazy var payEarlyRow = Self.makeActionRow(systemIcon: "calendar.badge.clock")
  private lazy var undoEarlyPaymentRow = Self.makeActionRow(
    systemIcon: "arrow.uturn.backward", tintColor: Colors.mainRed, labelColor: Colors.mainRed)
  private lazy var cancelPurchaseRow = Self.makeActionRow(systemIcon: "xmark.circle")
  private lazy var undoCancellationRow = Self.makeActionRow(
    systemIcon: "arrow.uturn.backward", tintColor: Colors.mainRed, labelColor: Colors.mainRed)

  // MARK: - Exchange rate (foreign-currency income)
  private let exchangeRateHeaderView = CardHeader(headerTitle: "fx.details.header".localized)

  private lazy var exchangeRateCard: UIStackView = {
    let stack = UIStackView(axis: .vertical, spacing: Metrics.spacing4)
    stack.layoutMargins = UIEdgeInsets(
      top: Metrics.spacing5, left: Metrics.spacing5, bottom: Metrics.spacing5,
      right: Metrics.spacing5)
    stack.isLayoutMarginsRelativeArrangement = true
    stack.backgroundColor = Colors.gray100
    stack.layer.borderWidth = 1
    stack.dynamicBorderColor = Colors.gray300
    stack.layer.cornerRadius = CornerRadius.extraLarge
    stack.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stack.clipsToBounds = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  private lazy var enterReceivedRow = Self.makeActionRow(systemIcon: "pencil.and.list.clipboard")
  private lazy var sendToWalletRow = Self.makeActionRow(systemIcon: "arrow.left.arrow.right")
  /// "Transfer to a wallet" note on the main leg of a transfer; such a row is not edited here.
  private let walletTransferNote: UILabel = {
    let label = UILabel()
    label.font = Fonts.textSM.font
    label.textColor = Colors.gray500
    label.numberOfLines = 0
    label.isHidden = true
    return label
  }()

  // MARK: - Split across wallets

  /// Opens one part (its wallet entry).
  var onOpenSplitPart: ((String) -> Void)?
  private let splitHeaderView = CardHeader(headerTitle: "wallet.split.detailsHeader".localized)
  private lazy var splitCard: UIStackView = {
    let stack = UIStackView(axis: .vertical, spacing: 0)
    stack.backgroundColor = Colors.gray100
    stack.layer.borderWidth = 1
    stack.dynamicBorderColor = Colors.gray300
    stack.layer.cornerRadius = CornerRadius.extraLarge
    stack.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stack.clipsToBounds = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  // MARK: - Family group: who added it, who changed what

  private let groupHistoryHeaderView = CardHeader(headerTitle: "groups.history.header".localized)
  private lazy var groupHistoryCard: UIStackView = {
    let stack = UIStackView(axis: .vertical, spacing: 0)
    stack.backgroundColor = Colors.gray100
    stack.layer.borderWidth = 1
    stack.dynamicBorderColor = Colors.gray300
    stack.layer.cornerRadius = CornerRadius.extraLarge
    stack.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stack.clipsToBounds = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  /// Most changes listed; older ones are summed up in one line.
  private static let maxHistoryRows = 8
  /// The changes are folded until the user opens them (the list can get long). Per screen.
  private var groupHistoryExpanded = false

  @objc private func toggleGroupHistory() {
    groupHistoryExpanded.toggle()
    guard let viewModel = currentViewModel else { return }
    configureGroupHistory(with: viewModel)
    setNeedsLayout()
  }

  private func groupHistoryToggleRow(count: Int) -> UIView {
    let button = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.title = groupHistoryExpanded
      ? "groups.history.hideChanges".localized
      : "groups.history.showChanges".localized(count)
    config.image = UIImage(systemName: groupHistoryExpanded ? "chevron.up" : "chevron.down")
    config.imagePlacement = .trailing
    config.imagePadding = Metrics.spacing2
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    config.baseForegroundColor = Colors.mainMagenta
    config.contentInsets = NSDirectionalEdgeInsets(top: Metrics.spacing4, leading: Metrics.spacing5,
                                                   bottom: Metrics.spacing4, trailing: Metrics.spacing5)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
      var attrs = attrs
      attrs.font = Fonts.textSM.font
      return attrs
    }
    button.configuration = config
    button.contentHorizontalAlignment = .leading
    button.accessibilityHint = "groups.history.toggleHint".localized
    button.addTarget(self, action: #selector(toggleGroupHistory), for: .touchUpInside)
    return button
  }

  /// Shown only for a row of a family group (`GroupRowHistory`): a vertical timeline. "Added by"
  /// first, then each change from oldest to newest, with old → new values when the log has them.
  private func configureGroupHistory(with viewModel: TransactionDetailsViewModel) {
    groupHistoryCard.arrangedSubviews.forEach { $0.removeFromSuperview() }
    guard let history = viewModel.groupHistory() else {
      groupHistoryHeaderView.isHidden = true
      groupHistoryCard.isHidden = true
      return
    }
    groupHistoryHeaderView.isHidden = false
    groupHistoryCard.isHidden = false
    let myPhoto = ProfileImageManager.shared.loadProfileImage()
    func avatar(_ person: GroupRowHistory.Person?) -> UIView {
      let view = GroupAvatarView(size: 32)
      let name = person?.name ?? "groups.member.former".localized
      view.configure(initials: person.map { $0.uid == nil ? "?" : GroupText.initials($0.name) } ?? "–",
                     muted: person == nil || person?.isFormer == true || person?.uid == nil)
      if person?.isMe == true { view.setImage(myPhoto) }
      view.accessibilityLabel = name
      return view
    }
    func when(_ date: Date?) -> String? {
      date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) }
    }
    func who(_ person: GroupRowHistory.Person) -> String {
      person.isMe ? "groups.history.you".localized : person.name
    }
    let currency = viewModel.walletCurrency

    let added: String
    if let person = history.addedBy {
      added = person.isMe ? "groups.history.addedByYou".localized : "groups.history.addedBy".localized(person.name)
    } else {
      added = "groups.history.addedUnknown".localized
    }
    // The amount it was added with: the old value of the first logged amount change, else today's.
    let addedAmount: String? = {
      if let first = history.firstValues["amount"] { return first }
      return viewModel.walletCurrency == nil ? String(viewModel.transaction.amount) : nil
    }()
    let addedLines = addedAmount.map { [Self.historyValueLine(label: nil, old: nil,
                                                              new: Self.historyValue("amount", $0, currency: currency))] } ?? []

    let shown = groupHistoryExpanded ? Array(history.changes.prefix(Self.maxHistoryRows).reversed()) : []
    let hiddenOlder = groupHistoryExpanded ? max(0, history.changes.count - Self.maxHistoryRows) : 0

    let timeline = UIStackView(axis: .vertical, spacing: 0)
    timeline.isLayoutMarginsRelativeArrangement = true
    timeline.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing5, bottom: 0, right: Metrics.spacing5)
    timeline.addArrangedSubview(Self.timelineItem(avatar: avatar(history.addedBy), title: added,
                                                  subtitle: when(history.addedAt), lines: addedLines,
                                                  continues: !shown.isEmpty || hiddenOlder > 0))
    if hiddenOlder > 0 {
      timeline.addArrangedSubview(Self.timelineItem(avatar: nil, title: "groups.history.more".localized(hiddenOlder),
                                                    subtitle: nil, lines: [], continues: true, muted: true))
    }
    for (i, change) in shown.enumerated() {
      let title: String
      if change.fields == [syncDeletedField], let value = change.values.first {
        title = value.new == "1" ? "groups.history.deleted".localized(who(change.who))
          : GroupRowHistoryReader.sentence(change, who: who(change.who))
      } else {
        title = GroupRowHistoryReader.sentence(change, who: who(change.who))
      }
      let lines = change.values.filter { $0.field != syncDeletedField }.map { value in
        Self.historyValueLine(label: Self.historyLabel(value.field),
                              old: Self.historyValue(value.field, value.old, currency: currency),
                              new: Self.historyValue(value.field, value.new, currency: currency))
      }
      timeline.addArrangedSubview(Self.timelineItem(avatar: avatar(change.who), title: title,
                                                    subtitle: when(change.at), lines: lines,
                                                    continues: i < shown.count - 1))
    }
    groupHistoryCard.addArrangedSubview(timeline)

    if !history.changes.isEmpty {
      groupHistoryCard.addArrangedSubview(WalletViews.divider())
      groupHistoryCard.addArrangedSubview(groupHistoryToggleRow(count: history.changes.count))
    }
    if groupHistoryExpanded, history.changes.contains(where: { $0.values.isEmpty }) {
      let note = UILabel()
      note.text = "groups.history.lastChangeNote".localized
      note.font = Fonts.textXS.font
      note.textColor = Colors.gray500
      note.numberOfLines = 0
      let wrap = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [note])
      wrap.isLayoutMarginsRelativeArrangement = true
      wrap.layoutMargins = UIEdgeInsets(top: 0, left: Metrics.spacing5, bottom: Metrics.spacing4, right: Metrics.spacing5)
      groupHistoryCard.addArrangedSubview(wrap)
    }
  }

  /// One step of the timeline: a 32 pt dot (avatar) with a line down to the next step, and the text.
  private static func timelineItem(avatar: UIView?, title: String, subtitle: String?, lines: [UIView],
                                   continues: Bool, muted: Bool = false) -> UIView {
    let rail = UIView()
    rail.translatesAutoresizingMaskIntoConstraints = false
    let dot: UIView = avatar ?? {
      let small = UIView()
      small.backgroundColor = Colors.gray300
      small.layer.cornerRadius = 5
      return small
    }()
    let dotSize: CGFloat = avatar == nil ? 10 : 32
    dot.translatesAutoresizingMaskIntoConstraints = false
    let line = UIView()
    line.backgroundColor = Colors.gray300
    line.translatesAutoresizingMaskIntoConstraints = false
    line.isHidden = !continues
    rail.addSubview(line)
    rail.addSubview(dot)
    NSLayoutConstraint.activate([
      rail.widthAnchor.constraint(equalToConstant: 32),
      dot.topAnchor.constraint(equalTo: rail.topAnchor, constant: avatar == nil ? 4 : 0),
      dot.centerXAnchor.constraint(equalTo: rail.centerXAnchor),
      dot.widthAnchor.constraint(equalToConstant: dotSize),
      dot.heightAnchor.constraint(equalToConstant: dotSize),
      line.topAnchor.constraint(equalTo: dot.bottomAnchor, constant: 4),
      line.bottomAnchor.constraint(equalTo: rail.bottomAnchor),
      line.centerXAnchor.constraint(equalTo: rail.centerXAnchor),
      line.widthAnchor.constraint(equalToConstant: 2),
    ])

    let titleLabel = UILabel()
    titleLabel.text = title
    titleLabel.font = muted ? Fonts.textSM.font : Fonts.titleMD.font
    titleLabel.textColor = muted ? Colors.gray500 : Colors.gray700
    titleLabel.numberOfLines = 0
    let content = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: [titleLabel])
    if let subtitle {
      let sub = UILabel()
      sub.text = subtitle
      sub.font = Fonts.textXS.font
      sub.textColor = Colors.gray500
      content.addArrangedSubview(sub)
    }
    if !lines.isEmpty {
      let values = UIStackView(axis: .vertical, spacing: Metrics.spacing1, arrangedSubviews: lines)
      content.addArrangedSubview(values)
      content.setCustomSpacing(Metrics.spacing2, after: content.arrangedSubviews[content.arrangedSubviews.count - 2])
    }
    content.isLayoutMarginsRelativeArrangement = true
    content.layoutMargins = UIEdgeInsets(top: avatar == nil ? 0 : Metrics.spacing1, left: 0, bottom: Metrics.spacing5, right: 0)

    let row = UIStackView(axis: .horizontal, spacing: Metrics.spacing3, arrangedSubviews: [rail, content])
    row.alignment = .fill
    row.isAccessibilityElement = true
    row.accessibilityLabel = ([title, subtitle] + lines.map { ($0 as? UILabel)?.accessibilityLabel })
      .compactMap { $0 }.joined(separator: ", ")
    return row
  }

  /// "Amount  R$ 10,00 → R$ 12,00": the old value struck through, the new one strong.
  private static func historyValueLine(label: String?, old: String?, new: String) -> UILabel {
    let text = NSMutableAttributedString()
    if let label {
      text.append(NSAttributedString(string: label + "  ", attributes: [.font: Fonts.textXS.font,
                                                                      .foregroundColor: Colors.gray500]))
    }
    if let old {
      text.append(NSAttributedString(string: old, attributes: [
        .font: Fonts.textSM.font, .foregroundColor: Colors.gray500,
        .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
      text.append(NSAttributedString(string: "  →  ", attributes: [.font: Fonts.textSM.font,
                                                                 .foregroundColor: Colors.gray500]))
    }
    text.append(NSAttributedString(string: new, attributes: [.font: Fonts.textSMBold.font,
                                                           .foregroundColor: Colors.gray700]))
    let labelView = UILabel()
    labelView.attributedText = text
    labelView.numberOfLines = 0
    labelView.accessibilityLabel = [label, old.map { "groups.history.from".localized($0) }, new]
      .compactMap { $0 }.joined(separator: " ")
    return labelView
  }

  private static func historyLabel(_ field: String) -> String {
    switch field {
    case "title": return "groups.history.label.title".localized
    case "amount": return "groups.history.label.amount".localized
    case "date": return "groups.history.label.date".localized
    case "category": return "groups.history.label.category".localized
    case "type": return "groups.history.label.type".localized
    case "credit_card_uuid": return "groups.history.label.card".localized
    case "is_recurring": return "groups.history.label.repeat".localized
    case "has_installments", "total_installments": return "groups.history.label.installments".localized
    default: return field
    }
  }

  /// A stored log value as a person reads it.
  private static func historyValue(_ field: String, _ value: String?, currency: String?) -> String {
    guard let value, !value.isEmpty else { return "groups.history.value.none".localized }
    switch field {
    case "amount":
      return Int(value).map { $0.currencyString(in: currency) } ?? value
    case "date":
      guard let seconds = Double(value) else { return value }
      return DateFormatter.localizedString(from: Date(timeIntervalSince1970: seconds), dateStyle: .medium, timeStyle: .none)
    case "category":
      return CategoryCatalog.shared.displayName(for: TransactionCategory(key: value))
    case "type":
      return value.lowercased() == "income" ? "groups.history.value.income".localized
        : "groups.history.value.expense".localized
    case "credit_card_uuid":
      return (DBHelper.shared.queryRows("SELECT name FROM CreditCards WHERE uuid = ? LIMIT 1;", [value])
        .first?["name"] as? String) ?? "groups.history.value.aCard".localized
    case "is_recurring":
      return value == "1" ? "groups.history.value.repeats".localized : "groups.history.value.oneTime".localized
    case "has_installments":
      return value == "1" ? "groups.history.value.installments".localized : "groups.history.value.noInstallments".localized
    case "total_installments":
      return "groups.history.value.nInstallments".localized(value)
    default:
      return value
    }
  }

  /// "Dividido": one line per part (wallet, amount → what arrived, rate, fee) and what stayed here.
  private func configureSplit(for transaction: Transaction) {
    let service = WalletService.shared
    guard transaction.type == .income, let id = transaction.id,
          let info = service.splitIncome(transactionId: id) else {
      splitHeaderView.isHidden = true
      splitCard.isHidden = true
      return
    }
    let entries = service.splitEntries(incomeId: id)
    splitHeaderView.isHidden = entries.isEmpty
    splitCard.isHidden = entries.isEmpty
    splitCard.arrangedSubviews.forEach { $0.removeFromSuperview() }
    guard !entries.isEmpty else { return }
    let income = info.income
    let main = service.mainCurrency
    func inMain(_ minor: Int) -> Int {
      guard income.currency != main, let rate = income.rateMicros else { return minor }
      return FxConversion.convert(fxAmount: minor, currency: income.currency, rateMicros: rate, appCurrency: main)
    }
    var rows: [UIView] = []
    var sent = 0
    for e in entries {
      guard let wallet = service.wallet(uuid: e.walletUuid) else { continue }
      let source = service.splitSource(of: e, income: income)
      sent += source
      var details: [String] = []
      if wallet.currency != income.currency { details.append("→ " + WalletText.money(e.amountMinor, wallet.currency)) }
      if let fee = e.costs?.fixedFeeMinor, fee > 0 {
        details.append("wallet.split.feeLine".localized(WalletText.money(fee, wallet.currency)))
      }
      rows.append(WalletViews.row(
        icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: wallet.currency)),
        title: "\(wallet.name) (\(ForeignCurrencyService.symbol(for: wallet.currency)))",
        subtitle: details.isEmpty ? nil : details.joined(separator: " · "),
        amount: WalletText.money(source, income.currency)))
    }
    // The account the income was added to keeps the rest.
    let rest = income.sourceMinor - sent
    let restRow = WalletViews.row(
      icon: WalletViews.icon(nil, text: ForeignCurrencyService.symbol(for: main)),
      title: "\("wallet.balances.main".localized) (\(ForeignCurrencyService.symbol(for: main)))",
      // What stayed in the main account, exactly as the list shows it: the row minus the legs.
      subtitle: income.currency == main ? "wallet.split.rest".localized
        : "→ " + WalletText.money(
          service.splitTotals()[id].map { max(0, transaction.amount - $0.mainMinor) } ?? inMain(rest), main),
      amount: WalletText.money(rest, income.currency))
    for (i, row) in ([restRow] + rows).enumerated() {
      if i > 0 { splitCard.addArrangedSubview(WalletViews.divider()) }
      splitCard.addArrangedSubview(row)
    }
  }

  // MARK: - Refunded Installments (for cancellation credits)
  private let refundedInstallmentsHeaderView = CardHeader(
    headerTitle: "cancellation.details.refunded.header".localized)

  private lazy var refundedInstallmentsCard: UIStackView = {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.backgroundColor = Colors.gray100
    stack.layer.borderWidth = 1
    stack.dynamicBorderColor = Colors.gray300
    stack.layer.cornerRadius = CornerRadius.extraLarge
    stack.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stack.clipsToBounds = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }()

  /// Explains that the remaining installments keep being charged, so the credit above does not look
  /// like free money.
  private let cancellationNoteLabel: UILabel = {
    let label = UILabel()
    label.font = Fonts.textXS.font
    label.textColor = Colors.gray500
    label.numberOfLines = 0
    label.text = "cancellation.details.note".localized
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  // MARK: - Action Buttons (Bottom)
  private lazy var actionButtonsContainerView: UIView = {
    let view = UIView()
    view.backgroundColor = Colors.gray100
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private lazy var footerBorderView: UIView = {
    let view = UIView()
    view.backgroundColor = Colors.gray300
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private lazy var actionButtonsStackView: UIStackView = {
    let stackView = UIStackView(
      axis: .vertical,
      spacing: Metrics.spacing3,
      arrangedSubviews: [editButton, deleteButton]
    )
    stackView.translatesAutoresizingMaskIntoConstraints = false
    stackView.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: Metrics.spacing4, leading: Metrics.spacing4, bottom: Metrics.spacing4,
      trailing: Metrics.spacing4)
    stackView.isLayoutMarginsRelativeArrangement = true
    // The side margins skip the side safe area: the Duo's status capsule sits only at the top, so
    // the bottom buttons reach the right edge like everywhere else (Arthur).
    stackView.insetsLayoutMarginsFromSafeArea = false
    return stackView
  }()

  private lazy var editButton = Button(
    variant: .base,
    label: "transactionDetails.button.edit".localized
  )

  private lazy var deleteButton = Button(
    variant: .outlined,
    label: "transactionDetails.button.delete".localized
  )

  // MARK: - Initialization
  override init(frame: CGRect) {
    super.init(frame: frame)
    setupViews()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupViews() {
    backgroundColor = Colors.gray200

    // Setup hierarchy (following budgets pattern)
    addSubview(headerContainerView)
    headerContainerView.addSubview(headerItemsView)
    headerItemsView.addSubview(backButtonGlassContainer)
    backButtonGlassContainer.addSubview(backButton)
    setupBackButtonGlassEffect()
    headerItemsView.addSubview(hideValuesButton)
    headerItemsView.addSubview(headerTextStackView)

    addSubview(scrollView)
    scrollView.addSubview(contentView)

    // Add transaction info section
    contentView.addSubview(transactionInfoHeaderView)
    contentView.addSubview(transactionInfoContentView)

    // Setup icon container and title stack
    iconContainerView.addSubview(categoryIconView)
    titleStackView.addArrangedSubview(categoryLabel)

    // Setup amount stack with proper hierarchy to match TransactionCell exactly
    amountRowStackView.addArrangedSubview(amountStackView)
    amountRowStackView.addArrangedSubview(transactionTypeIconView)
    amountStackView.addArrangedSubview(amountLabel)
    amountStackView.addArrangedSubview(installmentInfoLabel)

    NSLayoutConstraint.activate([
      categoryIconView.centerXAnchor.constraint(equalTo: iconContainerView.centerXAnchor),
      categoryIconView.centerYAnchor.constraint(equalTo: iconContainerView.centerYAnchor),
    ])

    // Add transaction details section
    contentView.addSubview(transactionDetailsHeaderView)
    contentView.addSubview(transactionDetailsContentView)

    // Optional sections below the details card, in display order. The stack collapses whichever are
    // hidden, so `configure` only has to set `isHidden`.
    contentView.addSubview(tailStackView)

    groupHistoryHeaderView.isHidden = true
    groupHistoryCard.isHidden = true
    tailStackView.addArrangedSubview(groupHistoryHeaderView)
    tailStackView.addArrangedSubview(groupHistoryCard)
    tailStackView.setCustomSpacing(0, after: groupHistoryHeaderView)

    moveToStatementContainer.addSubview(moveToStatementIcon)
    moveToStatementContainer.addSubview(moveToStatementLabel)
    moveToStatementContainer.addSubview(moveToStatementValueLabel)
    moveToStatementContainer.addSubview(moveToStatementChevron)
    moveToStatementContainer.isHidden = true
    tailStackView.addArrangedSubview(moveToStatementContainer)

    exchangeRateHeaderView.isHidden = true
    exchangeRateCard.isHidden = true
    enterReceivedRow.container.isHidden = true
    tailStackView.addArrangedSubview(exchangeRateHeaderView)
    tailStackView.addArrangedSubview(exchangeRateCard)
    tailStackView.setCustomSpacing(0, after: exchangeRateHeaderView)
    enterReceivedRow.container.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapEnterAmountReceived)))
    tailStackView.addArrangedSubview(enterReceivedRow.container)
    sendToWalletRow.container.isHidden = true
    sendToWalletRow.container.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapSendToWallet)))
    tailStackView.addArrangedSubview(sendToWalletRow.container)
    tailStackView.addArrangedSubview(walletTransferNote)
    splitHeaderView.isHidden = true
    splitCard.isHidden = true
    tailStackView.addArrangedSubview(splitHeaderView)
    tailStackView.addArrangedSubview(splitCard)
    tailStackView.setCustomSpacing(0, after: splitHeaderView)

    linkSeriesRow.container.isHidden = true
    linkSeriesRow.container.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapLinkSeries)))
    tailStackView.addArrangedSubview(linkSeriesRow.container)

    payEarlyRow.container.isHidden = true
    payEarlyRow.container.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapPayInstallmentsEarly)))
    tailStackView.addArrangedSubview(payEarlyRow.container)

    includedInstallmentsHeaderView.isHidden = true
    includedInstallmentsCard.isHidden = true
    tailStackView.addArrangedSubview(includedInstallmentsHeaderView)
    tailStackView.addArrangedSubview(includedInstallmentsCard)
    // The header sits directly on top of its card, matching the other CardHeader sections.
    tailStackView.setCustomSpacing(0, after: includedInstallmentsHeaderView)

    undoEarlyPaymentRow.container.isHidden = true
    undoEarlyPaymentRow.container.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapUndoEarlyPayment)))
    tailStackView.addArrangedSubview(undoEarlyPaymentRow.container)

    cancelPurchaseRow.container.isHidden = true
    cancelPurchaseRow.container.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapCancelPurchase)))
    tailStackView.addArrangedSubview(cancelPurchaseRow.container)

    refundedInstallmentsHeaderView.isHidden = true
    refundedInstallmentsCard.isHidden = true
    cancellationNoteLabel.isHidden = true
    tailStackView.addArrangedSubview(refundedInstallmentsHeaderView)
    tailStackView.addArrangedSubview(refundedInstallmentsCard)
    tailStackView.addArrangedSubview(cancellationNoteLabel)
    tailStackView.setCustomSpacing(0, after: refundedInstallmentsHeaderView)
    tailStackView.setCustomSpacing(Metrics.spacing2, after: refundedInstallmentsCard)

    undoCancellationRow.container.isHidden = true
    undoCancellationRow.container.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapUndoCancellation)))
    tailStackView.addArrangedSubview(undoCancellationRow.container)

    // Add action buttons at bottom with gradient overlay
    addSubview(actionButtonsContainerView)
    actionButtonsContainerView.addSubview(footerBorderView)
    actionButtonsContainerView.addSubview(actionButtonsStackView)

    // Setup actions
    backButtonGlassContainer.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(didTapBack)))
    backButton.addTarget(self, action: #selector(didTapBack), for: .touchUpInside)
    editButton.addTarget(self, action: #selector(didTapEdit), for: .touchUpInside)
    deleteButton.addTarget(self, action: #selector(didTapDelete), for: .touchUpInside)

    setupConstraints()
  }

  // MARK: - Columns

  /// Phone layout: one column; the info card, the details card, then the optional sections.
  private lazy var phoneColumnConstraints: [NSLayoutConstraint] = [
    transactionInfoHeaderView.trailingAnchor.constraint(
      equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
    transactionDetailsHeaderView.topAnchor.constraint(
      equalTo: transactionInfoContentView.bottomAnchor, constant: Metrics.spacing6),
    transactionDetailsHeaderView.leadingAnchor.constraint(
      equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),
    transactionDetailsHeaderView.trailingAnchor.constraint(
      equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
    tailStackView.topAnchor.constraint(
      equalTo: transactionDetailsContentView.bottomAnchor, constant: Metrics.spacing4),
    tailStackView.leadingAnchor.constraint(
      equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),
    tailStackView.bottomAnchor.constraint(
      equalTo: contentView.bottomAnchor, constant: -Metrics.spacing4),
  ]

  /// Open iPhone Duo (Arthur's balanced layout): the first cards on the left, the rest on the right
  /// from the top. Either column can be the taller one, so the page ends below the taller.
  private lazy var twoColumnSharedConstraints: [NSLayoutConstraint] = [
    transactionInfoHeaderView.widthAnchor.constraint(
      equalTo: contentView.widthAnchor, multiplier: LayoutMetrics.leadingColumnFraction,
      constant: -Metrics.spacing4),
    contentView.bottomAnchor.constraint(
      greaterThanOrEqualTo: tailStackView.bottomAnchor, constant: Metrics.spacing4),
    contentView.bottomAnchor.constraint(
      greaterThanOrEqualTo: transactionDetailsContentView.bottomAnchor, constant: Metrics.spacing4),
    contentView.bottomAnchor.constraint(
      greaterThanOrEqualTo: transactionInfoContentView.bottomAnchor, constant: Metrics.spacing4),
    // Otherwise the page could be any height above the taller column.
    contentView.heightAnchor.constraint(equalToConstant: 0).withPriority(.fittingSizeLevel),
  ]
  /// Info on the left; details and the optional sections on the right.
  private lazy var detailsOnRightConstraints: [NSLayoutConstraint] = [
    transactionDetailsHeaderView.topAnchor.constraint(
      equalTo: contentView.topAnchor, constant: Metrics.spacing4),
    transactionDetailsHeaderView.leadingAnchor.constraint(
      equalTo: transactionInfoHeaderView.trailingAnchor, constant: LayoutMetrics.columnGap),
    transactionDetailsHeaderView.trailingAnchor.constraint(
      equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
    tailStackView.topAnchor.constraint(
      equalTo: transactionDetailsContentView.bottomAnchor, constant: Metrics.spacing4),
    tailStackView.leadingAnchor.constraint(equalTo: transactionDetailsHeaderView.leadingAnchor),
  ]
  /// Info and details on the left; the optional sections on the right.
  private lazy var detailsOnLeftConstraints: [NSLayoutConstraint] = [
    transactionDetailsHeaderView.topAnchor.constraint(
      equalTo: transactionInfoContentView.bottomAnchor, constant: Metrics.spacing6),
    transactionDetailsHeaderView.leadingAnchor.constraint(equalTo: transactionInfoHeaderView.leadingAnchor),
    transactionDetailsHeaderView.trailingAnchor.constraint(equalTo: transactionInfoHeaderView.trailingAnchor),
    tailStackView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Metrics.spacing4),
    tailStackView.leadingAnchor.constraint(
      equalTo: transactionInfoHeaderView.trailingAnchor, constant: LayoutMetrics.columnGap),
  ]

  private enum Columns { case phone, detailsOnRight, detailsOnLeft }
  private var columns = Columns.phone

  private func constraints(for columns: Columns) -> [NSLayoutConstraint] {
    switch columns {
    case .phone: return phoneColumnConstraints
    case .detailsOnRight: return twoColumnSharedConstraints + detailsOnRightConstraints
    case .detailsOnLeft: return twoColumnSharedConstraints + detailsOnLeftConstraints
    }
  }

  private func applyColumns() {
    let wanted: Columns
    if LayoutMetrics.showsOneCard(width: bounds.width, idiom: traitCollection.userInterfaceIdiom) {
      // The split that makes the two columns closest in height. The optional sections are often
      // all hidden; then the details card goes on the right.
      let info = Self.fittingHeight(transactionInfoHeaderView) + Self.fittingHeight(transactionInfoContentView)
      let details = Self.fittingHeight(transactionDetailsHeaderView)
        + Self.fittingHeight(transactionDetailsContentView) + Metrics.spacing6
      let tail = tailStackView.arrangedSubviews.contains { !$0.isHidden }
        ? Self.fittingHeight(tailStackView) : 0
      let leftAlone = abs(info - (details + tail))
      let leftWithDetails = abs(info + details - tail)
      // A card's height shifts a little with its column's width, so a switch must win clearly;
      // otherwise the page could flip back and forth between layout passes.
      let margin: CGFloat = 40
      switch columns {
      case .detailsOnLeft: wanted = leftAlone + margin < leftWithDetails || tail == 0 ? .detailsOnRight : .detailsOnLeft
      case .detailsOnRight: wanted = tail > 0 && leftWithDetails + margin < leftAlone ? .detailsOnLeft : .detailsOnRight
      case .phone: wanted = tail > 0 && leftWithDetails < leftAlone ? .detailsOnLeft : .detailsOnRight
      }
    } else {
      wanted = .phone
    }
    guard wanted != columns else { return }
    NSLayoutConstraint.deactivate(constraints(for: columns))
    columns = wanted
    NSLayoutConstraint.activate(constraints(for: wanted))
  }

  private static func fittingHeight(_ view: UIView) -> CGFloat {
    view.bounds.width > 0
      ? view.systemLayoutSizeFitting(
        CGSize(width: view.bounds.width, height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
      : 0
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // After the layout pass, so the cards have their real sizes to weigh. A change needs one more
    // pass to place them.
    let before = columns
    applyColumns()
    if columns != before { setNeedsLayout() }
  }

  private func setupConstraints() {
    NSLayoutConstraint.activate(phoneColumnConstraints)
    // Set content priorities to match TransactionCell behavior
    amountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    amountLabel.setContentHuggingPriority(.required, for: .horizontal)
    amountRowStackView.setContentCompressionResistancePriority(.required, for: .horizontal)
    amountRowStackView.setContentHuggingPriority(.required, for: .horizontal)
    amountStackView.setContentCompressionResistancePriority(.required, for: .horizontal)
    amountStackView.setContentHuggingPriority(.required, for: .horizontal)
    installmentInfoLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    installmentInfoLabel.setContentHuggingPriority(.required, for: .horizontal)
    transactionTypeIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
    transactionTypeIconView.setContentHuggingPriority(.required, for: .horizontal)

    NSLayoutConstraint.activate([
      // Header (same as budgets)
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

      hideValuesButton.trailingAnchor.constraint(
        equalTo: headerItemsView.layoutMarginsGuide.trailingAnchor),
      hideValuesButton.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),

      headerTextStackView.leadingAnchor.constraint(
        equalTo: backButtonGlassContainer.trailingAnchor, constant: Metrics.spacing4),
      headerTextStackView.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),
      headerTextStackView.trailingAnchor.constraint(
        lessThanOrEqualTo: hideValuesButton.leadingAnchor, constant: -Metrics.spacing3),

      // Scroll view
      scrollView.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: actionButtonsContainerView.topAnchor),

      // Content view
      contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
      contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
      contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
      contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
      contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

      // Transaction info section
      transactionInfoHeaderView.topAnchor.constraint(
        equalTo: contentView.topAnchor, constant: Metrics.spacing4),
      transactionInfoHeaderView.leadingAnchor.constraint(
        equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),

      transactionInfoContentView.topAnchor.constraint(
        equalTo: transactionInfoHeaderView.bottomAnchor),
      transactionInfoContentView.leadingAnchor.constraint(
        equalTo: transactionInfoHeaderView.leadingAnchor),
      transactionInfoContentView.trailingAnchor.constraint(
        equalTo: transactionInfoHeaderView.trailingAnchor),

      // Transaction details section

      transactionDetailsContentView.topAnchor.constraint(
        equalTo: transactionDetailsHeaderView.bottomAnchor),
      transactionDetailsContentView.leadingAnchor.constraint(
        equalTo: transactionDetailsHeaderView.leadingAnchor),
      transactionDetailsContentView.trailingAnchor.constraint(
        equalTo: transactionDetailsHeaderView.trailingAnchor),

      // Tail sections
      tailStackView.trailingAnchor.constraint(
        equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),

      // Move to statement row
      moveToStatementContainer.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),

      moveToStatementIcon.leadingAnchor.constraint(
        equalTo: moveToStatementContainer.leadingAnchor, constant: Metrics.spacing4),
      moveToStatementIcon.centerYAnchor.constraint(equalTo: moveToStatementContainer.centerYAnchor),
      moveToStatementIcon.widthAnchor.constraint(equalToConstant: 20),
      moveToStatementIcon.heightAnchor.constraint(equalToConstant: 20),

      moveToStatementLabel.leadingAnchor.constraint(
        equalTo: moveToStatementIcon.trailingAnchor, constant: Metrics.spacing3),
      moveToStatementLabel.centerYAnchor.constraint(equalTo: moveToStatementContainer.centerYAnchor),

      moveToStatementValueLabel.trailingAnchor.constraint(
        equalTo: moveToStatementChevron.leadingAnchor, constant: -Metrics.spacing2),
      moveToStatementValueLabel.centerYAnchor.constraint(equalTo: moveToStatementContainer.centerYAnchor),
      moveToStatementValueLabel.leadingAnchor.constraint(
        greaterThanOrEqualTo: moveToStatementLabel.trailingAnchor, constant: Metrics.spacing3),

      moveToStatementChevron.trailingAnchor.constraint(
        equalTo: moveToStatementContainer.trailingAnchor, constant: -Metrics.spacing4),
      moveToStatementChevron.centerYAnchor.constraint(equalTo: moveToStatementContainer.centerYAnchor),
      moveToStatementChevron.widthAnchor.constraint(equalToConstant: 12),
      moveToStatementChevron.heightAnchor.constraint(equalToConstant: 12),
    ])
    backButtonGlassContainer.keepClearOfWindowControls()

    NSLayoutConstraint.activate([
      // Action buttons container at bottom
      // Action buttons container - extend to bottom of screen
      actionButtonsContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
      actionButtonsContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),
      actionButtonsContainerView.bottomAnchor.constraint(equalTo: bottomAnchor),

      // Footer border (top border like header has bottom border)
      footerBorderView.topAnchor.constraint(equalTo: actionButtonsContainerView.topAnchor),
      footerBorderView.leadingAnchor.constraint(equalTo: actionButtonsContainerView.leadingAnchor),
      footerBorderView.trailingAnchor.constraint(equalTo: actionButtonsContainerView.trailingAnchor),
      footerBorderView.heightAnchor.constraint(equalToConstant: 1),

      // Action buttons stack view - bottom respects safe area
      actionButtonsStackView.topAnchor.constraint(equalTo: footerBorderView.bottomAnchor),
      actionButtonsStackView.leadingAnchor.constraint(
        equalTo: actionButtonsContainerView.leadingAnchor),
      actionButtonsStackView.trailingAnchor.constraint(
        equalTo: actionButtonsContainerView.trailingAnchor),
      actionButtonsStackView.bottomAnchor.constraint(
        equalTo: safeAreaLayoutGuide.bottomAnchor),
    ])
  }

  private func setupBackButtonGlassEffect() {
    backButtonGlassContainer.applyClearGlass(cornerRadius: 18)
  }

  private func createDetailRow(
    title: String, value: String, isDate: Bool = false, isCreatedAt: Bool = false,
    isUpdatedAt: Bool = false, isTotalValue: Bool = false, isLastInstallmentDate: Bool = false,
    isPaymentMethod: Bool = false, isRemaining: Bool = false
  ) -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false

    let titleLabel = UILabel()
    titleLabel.text = title
    titleLabel.font = Fonts.textSM.font
    titleLabel.textColor = Colors.gray600
    titleLabel.translatesAutoresizingMaskIntoConstraints = false

    let valueLabel = UILabel()
    valueLabel.text = value
    valueLabel.font = Fonts.textSM.font
    valueLabel.textColor = Colors.gray700
    valueLabel.textAlignment = .right
    valueLabel.translatesAutoresizingMaskIntoConstraints = false

    // Store references to update later
    if isDate {
      dateValueLabel = valueLabel
    } else if isCreatedAt {
      createdAtValueLabel = valueLabel
    } else if isUpdatedAt {
      updatedAtValueLabel = valueLabel
    } else if isTotalValue {
      totalValueLabel = valueLabel
    } else if isLastInstallmentDate {
      lastInstallmentDateLabel = valueLabel
    } else if isPaymentMethod {
      paymentMethodValueLabel = valueLabel
    } else if isRemaining {
      remainingValueLabel = valueLabel
    } else {
      typeValueLabel = valueLabel
    }

    container.addSubview(titleLabel)
    container.addSubview(valueLabel)

    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),

      valueLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      valueLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      valueLabel.leadingAnchor.constraint(
        greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: Metrics.spacing3),

      container.heightAnchor.constraint(equalToConstant: 24),
    ])

    return container
  }

  private func setupTransactionDetailsContent(with viewModel: TransactionDetailsViewModel) {
    // Clear existing arranged subviews
    transactionDetailsContentView.arrangedSubviews.forEach { $0.removeFromSuperview() }

    // Add basic detail rows
    transactionDetailsContentView.addArrangedSubview(
      createDetailRow(title: "transactionDetails.label.date".localized, value: "", isDate: true))
    transactionDetailsContentView.addArrangedSubview(
      createDetailRow(title: "transactionDetails.label.type".localized, value: ""))

    // Add payment method row if transaction has a credit card
    if viewModel.transaction.creditCardId != nil {
      transactionDetailsContentView.addArrangedSubview(
        createDetailRow(
          title: "transactionDetails.label.paymentMethod".localized, value: "",
          isPaymentMethod: true))
    }

    // Add installment-specific rows if this is an installment transaction
    if viewModel.transaction.mode == .installments {
      remainingValueLabel = nil
      transactionDetailsContentView.addArrangedSubview(
        createDetailRow(
          title: "transactionDetails.label.totalValue".localized, value: "", isTotalValue: true))
      // Only shown once part of the series has been paid early — otherwise "remaining" is the same
      // number as the total sitting directly above it.
      if viewModel.hasEarlyPaidInstallments() {
        transactionDetailsContentView.addArrangedSubview(
          createDetailRow(
            title: "earlyPayment.label.remaining".localized, value: "", isRemaining: true))
      }
      transactionDetailsContentView.addArrangedSubview(
        createDetailRow(
          title: "transactionDetails.label.lastInstallmentDate".localized, value: "",
          isLastInstallmentDate: true))
    }

    // A wallet's income or expense: which wallet, and an income's value in the main currency then.
    if let entry = viewModel.walletEntry, let wallet = WalletService.shared.wallet(uuid: entry.walletUuid) {
      transactionDetailsContentView.addArrangedSubview(
        row("wallet.details.wallet".localized, "\(wallet.name) · \(wallet.currency)"))
      if entry.kind == .income, let counter = entry.counterAmountMinor {
        transactionDetailsContentView.addArrangedSubview(row(
          "wallet.details.valueThen".localized,
          ValueMask.isActive ? ValueMask.placeholder : "≈ " + WalletText.main(counter)))
      }
    }
  }

  // MARK: - Configuration
  func configure(with viewModel: TransactionDetailsViewModel) {
    // The cards' heights change with the data, so the column split is weighed again.
    defer { setNeedsLayout() }
    currentViewModel = viewModel
    configureWalletActions(for: viewModel.transaction, walletMode: viewModel.walletCurrency != nil)
    configureGroupHistory(with: viewModel)
    if visibilityObservation == nil {
      visibilityObservation = ValueVisibilityStore.shared.observe { [weak self] _ in
        guard let self, let viewModel = self.currentViewModel else { return }
        // Re-runs the whole configure pass rather than patching individual labels: the masked
        // amounts are spread across the hero row, the installment rows and the refund row.
        self.configure(with: viewModel)
      }
    }

    // Remove amount from header subtitle - just use default subtitle
    headerSubtitleLabel.text = "transactionDetails.header.subtitle".localized

    // Configure main info with transaction table cell styling
    let iconName = viewModel.transaction.category.iconName(for: viewModel.transaction.type)
    categoryIconView.image = CategoryIconImage.image(iconName)?.withRenderingMode(.alwaysTemplate)
    categoryIconView.tintColor = viewModel.transaction.category.color

    categoryLabel.text = viewModel.getCategoryDisplayName()

    // Configure amount with currency attributed string (bold) like table cells
    let symbolFont = Fonts.textXS.font
    let isValueHidden = ValueMask.isActive
    amountLabel.attributedText = viewModel.transaction.amount.maskedCurrencyAttributedString(
      symbolFont: symbolFont, font: Fonts.titleMD, hidden: isValueHidden, currencyCode: viewModel.walletCurrency)
    amountLabel.accessibilityLabel = isValueHidden
      ? ValueMask.accessibilityLabel
      : viewModel.getFormattedAmount()

    // Configure transaction type icon like table cells
    if viewModel.transaction.type == .income {
      transactionTypeIconView.image = UIImage(named: "arrowUp")
      transactionTypeIconView.tintColor = Colors.mainGreen
    } else {
      transactionTypeIconView.image = UIImage(named: "arrowDown")
      transactionTypeIconView.tintColor = Colors.mainRed
    }

    transactionTitleLabel.text = viewModel.transaction.title

    // Show mode description (just "Installment" for installments, not "Installment 1 of 2")
    switch viewModel.transaction.mode {
    case .normal:
      transactionModeLabel.text = "transaction.mode.normal".localized
    case .recurring:
      transactionModeLabel.text = "transaction.mode.recurring".localized
    case .installments:
      transactionModeLabel.text = "transaction.mode.installments".localized
    }

    // Show installment info under the amount (using same format as table cells)
    if viewModel.transaction.mode == .installments,
      let installmentNumber = viewModel.transaction.installmentNumber,
      let totalInstallments = viewModel.transaction.totalInstallments
    {
      installmentInfoLabel.text = "(\(installmentNumber)/\(totalInstallments))"
      installmentInfoLabel.isHidden = false
    } else {
      installmentInfoLabel.isHidden = true
    }

    // Setup transaction details content dynamically
    setupTransactionDetailsContent(with: viewModel)

    // Configure details
    dateValueLabel.text = viewModel.getFormattedDate()
    typeValueLabel.text =
      viewModel.transaction.type == .income
      ? "transactionDetails.type.income".localized : "transactionDetails.type.expense".localized

    // Configure payment method
    if let card = viewModel.getCreditCard() {
      paymentMethodValueLabel?.text = "\(card.name) ****\(card.lastFourDigits)"
    }

    // Configure installment-specific details
    if viewModel.transaction.mode == .installments {
      let relatedInstallments = viewModel.getRelatedInstallments()
      if !relatedInstallments.isEmpty {
        // The purchase total stays the full amount — paying installments early changes WHEN the money
        // leaves, not what was bought. What is still owed goes in the separate "Remaining" row below.
        let totalValue = relatedInstallments.reduce(0) { $0 + $1.amount }
        totalValueLabel.text = totalValue.maskedCurrencyString(in: viewModel.walletCurrency)

        // Remaining and "last installment" both read from the unsettled installments only: an
        // installment already paid early is neither still owed nor the series' last outstanding date.
        let outstanding = viewModel.getOutstandingInstallments()
        remainingValueLabel?.text =
          outstanding.reduce(0) { $0 + $1.amount }.maskedCurrencyString(in: viewModel.walletCurrency)

        let lastInstallment = (outstanding.isEmpty ? relatedInstallments : outstanding)
          .max { $0.date < $1.date }
        lastInstallmentDateLabel.text =
          lastInstallment.map { DateFormatter.displayDate.string(from: $0.date) } ?? "N/A"
      } else {
        totalValueLabel.text = "N/A"
        remainingValueLabel?.text = "N/A"
        lastInstallmentDateLabel.text = "N/A"
      }
    }

    // Configure move-to-statement row (only for CC transactions)
    let isCCTransaction = viewModel.isCreditCardTransaction()
    moveToStatementContainer.isHidden = !isCCTransaction
    if isCCTransaction, let stmt = viewModel.getCurrentStatement() {
      moveToStatementLabel.text = "transactionDetails.moveToStatement".localized
      let formatter = DateFormatter.monthYearFormatter
      moveToStatementValueLabel.text = formatter.string(from: stmt.dueDate)
    }

    // A lost month offers to link; a repeat with old copies next to it offers to delete them.
    let looseSeries = viewModel.looseSeriesPlan()
    let oldCopies = looseSeries == nil ? viewModel.oldCopiesPlan() : nil
    linkSeriesRow.container.isHidden = looseSeries == nil && oldCopies == nil
    linkSeriesRow.label.text = (oldCopies == nil ? "linkSeries.entry.title" : "oldCopies.entry.title").localized
    linkSeriesRow.value.text = (looseSeries?.count ?? oldCopies?.ids.count).map { "linkSeries.entry.count".localized($0) }

    configureEarlyPaymentSections(with: viewModel)
    configureExchangeRate(with: viewModel.transaction, valueHidden: isValueHidden)
  }

  /// The two faces of early payment on this screen: the entry point on an installment that still has
  /// future siblings, and the breakdown + undo on the debit that paid some of them.
  private func configureEarlyPaymentSections(with viewModel: TransactionDetailsViewModel) {
    let payableCount = viewModel.getPayableInstallmentCount()
    payEarlyRow.container.isHidden = payableCount == 0
    payEarlyRow.label.text = "earlyPayment.entry.title".localized
    payEarlyRow.value.text = String(
      format: payableCount == 1
        ? "earlyPayment.entry.count.singular".localized
        : "earlyPayment.entry.count.plural".localized,
      payableCount)

    let included = viewModel.getIncludedInstallments()
    let isEarlyPayment = viewModel.isEarlyPayment()

    includedInstallmentsHeaderView.isHidden = !isEarlyPayment
    includedInstallmentsCard.isHidden = !isEarlyPayment || included.isEmpty
    undoEarlyPaymentRow.container.isHidden = !isEarlyPayment
    undoEarlyPaymentRow.label.text = "earlyPayment.undo.title".localized

    configureCancellationSections(with: viewModel)

    guard isEarlyPayment else { return }

    includedInstallmentsHeaderView.configure(
      headerTitle: "earlyPayment.details.included.header".localized,
      itemsQuantity: "\(included.count)"
    )

    includedInstallmentsCard.arrangedSubviews.forEach {
      includedInstallmentsCard.removeArrangedSubview($0)
      $0.removeFromSuperview()
    }

    for (index, installment) in included.enumerated() {
      includedInstallmentsCard.addArrangedSubview(includedInstallmentRow(for: installment))
      if index < included.count - 1 {
        let separator = UIView()
        separator.backgroundColor = Colors.gray300
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        includedInstallmentsCard.addArrangedSubview(separator)
      }
    }
  }

  /// The two faces of cancellation: the entry point on a purchase that still has installments to
  /// bill, and the breakdown + undo on the credit that refunded them.
  private func configureCancellationSections(with viewModel: TransactionDetailsViewModel) {
    let canCancel = viewModel.canCancelPurchase()
    cancelPurchaseRow.container.isHidden = !canCancel
    cancelPurchaseRow.label.text = "cancellation.entry.title".localized
    if canCancel {
      cancelPurchaseRow.value.text =
        viewModel.getCancellationRefundAmount().maskedCurrencyString()
    }

    let refunded = viewModel.getRefundedInstallments()
    let isRefund = viewModel.isCancellationRefund()

    refundedInstallmentsHeaderView.isHidden = !isRefund
    refundedInstallmentsCard.isHidden = !isRefund || refunded.isEmpty
    cancellationNoteLabel.isHidden = !isRefund
    undoCancellationRow.container.isHidden = !isRefund
    undoCancellationRow.label.text = "cancellation.undo.title".localized

    guard isRefund else { return }

    refundedInstallmentsHeaderView.configure(
      headerTitle: "cancellation.details.refunded.header".localized,
      itemsQuantity: "\(refunded.count)"
    )

    refundedInstallmentsCard.arrangedSubviews.forEach {
      refundedInstallmentsCard.removeArrangedSubview($0)
      $0.removeFromSuperview()
    }

    for (index, installment) in refunded.enumerated() {
      refundedInstallmentsCard.addArrangedSubview(includedInstallmentRow(for: installment))
      if index < refunded.count - 1 {
        let separator = UIView()
        separator.backgroundColor = Colors.gray300
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        refundedInstallmentsCard.addArrangedSubview(separator)
      }
    }
  }

  /// A read-only line naming one covered installment and the month it would have been billed in.
  private func includedInstallmentRow(for transaction: Transaction) -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false

    let titleLabel = UILabel()
    titleLabel.font = Fonts.textSMBold.font
    titleLabel.textColor = Colors.gray700
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    if let number = transaction.installmentNumber, let total = transaction.totalInstallments {
      titleLabel.text = String(
        format: "earlyPayment.installmentRow".localized, number, total,
        DateFormatter.monthYearShortFormatter.string(from: transaction.date))
    } else {
      titleLabel.text = transaction.title
    }

    let amountLabel = UILabel()
    amountLabel.font = Fonts.textSM.font
    amountLabel.textColor = Colors.gray500
    amountLabel.textAlignment = .right
    amountLabel.text = transaction.amount.maskedCurrencyString()
    amountLabel.translatesAutoresizingMaskIntoConstraints = false
    amountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    container.addSubview(titleLabel)
    container.addSubview(amountLabel)

    NSLayoutConstraint.activate([
      container.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight),
      titleLabel.leadingAnchor.constraint(
        equalTo: container.leadingAnchor, constant: Metrics.spacing4),
      titleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      amountLabel.trailingAnchor.constraint(
        equalTo: container.trailingAnchor, constant: -Metrics.spacing4),
      amountLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      amountLabel.leadingAnchor.constraint(
        greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: Metrics.spacing3),
    ])

    return container
  }

  // MARK: - Loading State
  /// Family groups: a lock on Edit / Delete the member may not use (the tap explains why).
  func setGroupLocks(edit: Bool, delete: Bool) {
    GroupLockedAction.applyLock(to: editButton, locked: edit)
    GroupLockedAction.applyLock(to: deleteButton, locked: delete)
  }

  func startDeleteLoading() { deleteButton.startLoading() }
  func stopDeleteLoading() { deleteButton.stopLoading() }

  // MARK: - Actions
  @objc private func didTapEdit() {
    delegate?.didTapEdit()
  }

  @objc private func didTapDelete() {
    delegate?.didTapDelete()
  }

  @objc private func didTapBack() {
    delegate?.didTapBack()
  }

  @objc private func didTapMoveToStatement() {
    delegate?.didTapMoveToStatement()
  }

  @objc private func didTapLinkSeries() {
    delegate?.didTapLinkSeries()
  }

  @objc private func didTapPayInstallmentsEarly() {
    delegate?.didTapPayInstallmentsEarly()
  }

  @objc private func didTapUndoEarlyPayment() {
    delegate?.didTapUndoEarlyPayment()
  }

  @objc private func didTapCancelPurchase() {
    delegate?.didTapCancelPurchase()
  }

  @objc private func didTapUndoCancellation() {
    delegate?.didTapUndoCancellation()
  }
}

// MARK: - Foreign-currency income

extension TransactionDetailsView {
  @objc fileprivate func didTapSendToWallet() {
    delegate?.didTapSendToWallet()
  }

  /// Wallet actions: an income can send part to a wallet; a transfer's main row shows where the
  /// money went and cannot be edited here (both legs must stay in step).
  private func configureWalletActions(for transaction: Transaction, walletMode: Bool = false) {
    configureSplit(for: transaction)
    // Inside a wallet: no transfer note and no "send to wallet" (the money is already there).
    if walletMode {
      walletTransferNote.isHidden = true
      editButton.isHidden = false
      sendToWalletRow.container.isHidden = true
      return
    }
    let leg = transaction.id.flatMap { WalletService.shared.transferEntry(forTransactionId: $0) }
    if let leg, let wallet = WalletService.shared.wallet(uuid: leg.walletUuid) {
      walletTransferNote.isHidden = false
      walletTransferNote.text = "wallet.details.transferNote".localized(
        wallet.name, WalletText.money(leg.amountMinor, wallet.currency))
      editButton.isHidden = true
      sendToWalletRow.container.isHidden = true
      return
    }
    walletTransferNote.isHidden = true
    editButton.isHidden = false
    // A split income is divided in its edit form, not sent as a transfer.
    let isSplit = transaction.id.map { !WalletService.shared.splitEntries(incomeId: $0).isEmpty } ?? false
    let canSend = transaction.type == .income && transaction.creditCardId == nil && WalletService.shared.hasWallets && !isSplit
    sendToWalletRow.container.isHidden = !canSend
    sendToWalletRow.label.text = "wallet.details.sendToWallet".localized
    sendToWalletRow.value.text = nil
  }

  @objc fileprivate func didTapEnterAmountReceived() {
    delegate?.didTapEnterAmountReceived()
  }

  /// The EXCHANGE RATE card: received in, rate, rate date, change since added, and a footnote. The
  /// "Enter amount received" row shows only after the lock.
  fileprivate func configureExchangeRate(with transaction: Transaction, valueHidden: Bool) {
    guard let fx = transaction.foreign else {
      exchangeRateHeaderView.isHidden = true
      exchangeRateCard.isHidden = true
      enterReceivedRow.container.isHidden = true
      return
    }
    let app = AppConfig.currencyCode
    let received = ForeignCurrencyService.format(amountMinor: fx.amount, currency: fx.currency)
    let receivedShown = valueHidden
      ? "\(ForeignCurrencyService.symbol(for: fx.currency)) \(ValueMask.placeholder)" : received

    // "One-time transaction · US$ 5,000.00", like the row.
    transactionModeLabel.text = (transactionModeLabel.text ?? "") + " · " + receivedShown

    let live = ForeignCurrencyService.shared.cachedLatest(for: fx.currency)
    let rateMicros = fx.isLocked ? fx.rateMicros : live?.rateMicros
    // Locked: the saved quote time and source. Live: the cached market quote (or ECB fallback).
    let rateDateText: String? = {
      if fx.isLocked {
        guard let date = fx.rateDate else { return nil }
        let when = Date(timeIntervalSince1970: TimeInterval(date))
        if fx.rateSource == FxSource.market.rawValue {
          return DateFormatter.displayDate.string(from: when) + " "
            + ForeignCurrencyService.shortTime(epoch: date) + " · " + "fx.details.market".localized
        }
        return DateFormatter.displayDate.string(from: when) + " · " + "fx.details.ecb".localized
      }
      guard let quote = live else { return nil }
      if quote.source == .market, let at = quote.quotedAt {
        return DateFormatter.displayDate.string(from: Date(timeIntervalSince1970: TimeInterval(at)))
          + " " + ForeignCurrencyService.shortTime(epoch: at) + " · " + "fx.details.market".localized
      }
      return FxDay.epoch(of: quote.date).map {
        DateFormatter.displayDate.string(from: Date(timeIntervalSince1970: TimeInterval($0)))
      }.map { $0 + " · " + "fx.details.ecb".localized }
    }()

    exchangeRateCard.arrangedSubviews.forEach { $0.removeFromSuperview() }
    exchangeRateCard.addArrangedSubview(row("fx.details.receivedIn".localized, receivedShown))
    if let micros = rateMicros {
      exchangeRateCard.addArrangedSubview(row(
        fx.isReceivedAmount ? "fx.details.impliedRate".localized : "fx.details.rate".localized,
        ForeignCurrencyService.rateText(rateMicros: micros, currency: fx.currency, appCurrency: app)))
    }
    if let text = rateDateText, !fx.isReceivedAmount {
      exchangeRateCard.addArrangedSubview(row("fx.details.rateDate".localized, text))
    }
    if let spread = fx.spreadMicros, spread > 0, !fx.isReceivedAmount {
      // "R$ 0,05 per US$ 1", then the rate the provider really pays: market minus the difference.
      let formatter = NumberFormatter()
      formatter.numberStyle = .currency
      formatter.locale = .autoupdatingCurrent
      formatter.currencyCode = app
      formatter.minimumFractionDigits = 2
      formatter.maximumFractionDigits = 4
      let diff = Decimal(spread) / Decimal(FxMath.microsPerUnit)
      let diffText = formatter.string(from: NSDecimalNumber(decimal: diff)) ?? "\(diff)"
      exchangeRateCard.addArrangedSubview(row(
        "fx.details.diff".localized,
        "fx.details.diffValue".localized(diffText, "\(ForeignCurrencyService.symbol(for: fx.currency)) 1")))
      if let micros = rateMicros {
        let effective = FxMath.effectiveRateMicros(rateMicros: micros, spreadMicros: spread)
        exchangeRateCard.addArrangedSubview(row(
          "fx.details.yourRate".localized,
          ForeignCurrencyService.rateText(rateMicros: effective, currency: fx.currency, appCurrency: app)))
      }
    }
    if let fee = fx.feeBps, fee > 0, !fx.isReceivedAmount {
      exchangeRateCard.addArrangedSubview(row(
        "fx.details.fee".localized, AddTransactionModalView.feeDisplay(fee) + "%"))
    }
    if let tenths = fx.changeTenths(liveRateMicros: live?.rateMicros) {
      let badge = FxBadgeLabel()
      badge.configure(
        tenths: tenths, isIncome: transaction.type == .income, isLocked: fx.isLocked)
      let base = badge.attributedText.map(NSMutableAttributedString.init) ?? NSMutableAttributedString()
      base.append(NSAttributedString(string: " " + "fx.details.sinceAdded".localized))
      badge.attributedText = base
      exchangeRateCard.addArrangedSubview(row("fx.details.change".localized, nil, trailing: badge))
    }

    let note = UILabel()
    note.font = Fonts.textXS.font
    note.textColor = Colors.gray500
    note.numberOfLines = 0
    var lines: [String] = []
    if let entry = fx.entryRateMicros, let entryDate = fx.entryRateDate {
      let was = Decimal(entry) / Decimal(FxMath.microsPerUnit)
      let formatter = NumberFormatter()
      formatter.numberStyle = .currency
      formatter.currencyCode = app
      formatter.minimumFractionDigits = 4
      formatter.maximumFractionDigits = 4
      let wasText = formatter.string(from: NSDecimalNumber(decimal: was)) ?? "\(was)"
      lines.append("fx.details.was".localized(wasText, ForeignCurrencyService.shortDate(epoch: entryDate)))
    }
    if fx.isReceivedAmount {
      lines.append("fx.details.receivedNote".localized)
    } else {
      lines.append(fx.isLocked
        ? "fx.details.lockedOn".localized(ForeignCurrencyService.shortDate(epoch: fx.lockedAt ?? 0))
        : "fx.details.locksOnPayday".localized)
    }
    var noteText = lines.joined(separator: " ")
    if !fx.isReceivedAmount { noteText += "\n" + "fx.details.estimate".localized }
    note.text = noteText
    exchangeRateCard.addArrangedSubview(note)

    exchangeRateHeaderView.isHidden = false
    exchangeRateCard.isHidden = false
    // A split income: the amount received is for the share that stayed in the main account. When
    // every unit went to wallets there is no share, so the row hides.
    let sentToWallets = transaction.id.map {
      WalletService.shared.splitParts(incomeId: $0).reduce(0) { $0 + $1.sourceMinor }
    } ?? 0
    enterReceivedRow.container.isHidden = !fx.isLocked || fx.amount - sentToWallets <= 0
    enterReceivedRow.label.text = "fx.details.enterReceived".localized
    enterReceivedRow.value.text = nil
  }

  private func row(_ title: String, _ value: String?, trailing: UIView? = nil) -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    let titleLabel = UILabel()
    titleLabel.text = title
    titleLabel.font = Fonts.textSM.font
    titleLabel.textColor = Colors.gray600
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    let right: UIView = trailing ?? {
      let label = UILabel()
      label.text = value
      label.font = Fonts.textSM.font
      label.textColor = Colors.gray700
      label.textAlignment = .right
      label.adjustsFontSizeToFitWidth = true
      label.minimumScaleFactor = 0.8
      return label
    }()
    right.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(titleLabel)
    container.addSubview(right)
    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      right.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      right.centerYAnchor.constraint(equalTo: container.centerYAnchor),
      right.leadingAnchor.constraint(
        greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: Metrics.spacing3),
      container.heightAnchor.constraint(equalToConstant: 24),
    ])
    return container
  }
}
