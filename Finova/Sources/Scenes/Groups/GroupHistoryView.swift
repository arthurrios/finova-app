//
//  GroupHistoryView.swift
//  Finova
//
//  "In the group": who added a row of a family group and who changed what since, with each person's
//  photo (`GroupRowHistory`, `GroupFaces`). On the details of a transaction or a wallet entry, of an
//  allocation, and on the form that edits a card. Hidden for a personal row.
//

import UIKit

final class GroupHistoryView: UIStackView {

  /// The changes were opened or folded, so the height changed.
  var onToggle: (() -> Void)?

  private var history: GroupRowHistory?
  /// The currency of the amounts, when it is not the app's.
  private var currency: String?
  /// Today's amount, shown as the amount it was added with when the log has no change of it.
  private var amount: Int?

  private let card: UIStackView = {
    let stack = UIStackView(axis: .vertical, spacing: 0)
    stack.backgroundColor = Colors.gray100
    stack.layer.borderWidth = 1
    stack.dynamicBorderColor = Colors.gray300
    stack.layer.cornerRadius = CornerRadius.extraLarge
    stack.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    stack.clipsToBounds = true
    return stack
  }()

  init() {
    super.init(frame: .zero)
    axis = .vertical
    translatesAutoresizingMaskIntoConstraints = false
    addArrangedSubview(CardHeader(headerTitle: "groups.history.header".localized))
    addArrangedSubview(card)
    isHidden = true
    // A photo that arrives while the screen is open.
    NotificationCenter.default.addObserver(self, selector: #selector(facesChanged), name: .groupFacesChanged, object: nil)
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(history: GroupRowHistory?, currency: String? = nil, amount: Int? = nil) {
    self.history = history
    self.currency = currency
    self.amount = amount
    show()
  }

  @objc private func facesChanged() { show() }

  /// Most changes listed at first; the line about the older ones opens them all.
  private static let maxHistoryRows = 8
  /// The changes are folded until the user opens them (the list can get long). Per screen.
  private var expanded = false
  private var showsAll = false

  @objc private func showOlder() {
    showsAll = true
    show()
    onToggle?()
  }

  private func olderRow(count: Int) -> UIView {
    let button = UIButton(type: .system)
    button.setTitle("groups.history.more".localized(count), for: .normal)
    button.titleLabel?.font = Fonts.textSM.font
    button.setTitleColor(Colors.accentText, for: .normal)
    button.contentHorizontalAlignment = .leading
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.addTarget(self, action: #selector(showOlder), for: .touchUpInside)
    return button
  }

  @objc private func toggle() {
    expanded.toggle()
    showsAll = false
    show()
    onToggle?()
  }

  private func toggleRow(count: Int) -> UIView {
    let button = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.title = expanded
      ? "groups.history.hideChanges".localized
      : "groups.history.showChanges".localized(count)
    config.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down")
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
    button.addTarget(self, action: #selector(toggle), for: .touchUpInside)
    return button
  }

  /// Shown only for a row of a family group (`GroupRowHistory`): a vertical timeline. "Added by"
  /// first, then each change from oldest to newest, with old → new values when the log has them.
  private func show() {
    card.arrangedSubviews.forEach { $0.removeFromSuperview() }
    guard let history else {
      isHidden = true
      return
    }
    isHidden = false
    func avatar(_ person: GroupRowHistory.Person?) -> UIView {
      let view = GroupAvatarView(size: 32)
      let name = person?.name ?? "groups.member.former".localized
      view.configure(initials: person.map { $0.uid == nil ? "?" : GroupText.initials($0.name) } ?? "–",
                     muted: person == nil || person?.isFormer == true || person?.uid == nil)
      if person?.isFormer == false { view.setImage(GroupFaces.shared.photo(of: person?.uid, groupId: history.groupId)) }
      view.accessibilityLabel = name
      return view
    }
    func when(_ date: Date?) -> String? {
      date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) }
    }
    func who(_ person: GroupRowHistory.Person) -> String {
      person.isMe ? "groups.history.you".localized : person.name
    }
    let added: String
    if let person = history.addedBy {
      added = person.isMe ? "groups.history.addedByYou".localized : "groups.history.addedBy".localized(person.name)
    } else {
      added = "groups.history.addedUnknown".localized
    }
    // The amount it was added with: the old value of the first logged amount change, else today's.
    let addedAmount: String? = {
      if let first = history.firstValues["amount"] { return first }
      return amount.map { String($0) }
    }()
    let addedLines = addedAmount.map { [Self.historyValueLine(label: nil, old: nil,
                                                              new: Self.historyValue("amount", $0, currency: currency))] } ?? []

    let most = showsAll ? history.changes.count : Self.maxHistoryRows
    let shown = expanded ? Array(history.changes.prefix(most).reversed()) : []
    let hiddenOlder = expanded ? max(0, history.changes.count - most) : 0

    let timeline = UIStackView(axis: .vertical, spacing: 0)
    timeline.isLayoutMarginsRelativeArrangement = true
    timeline.layoutMargins = UIEdgeInsets(top: Metrics.spacing4, left: Metrics.spacing5, bottom: 0, right: Metrics.spacing5)
    timeline.addArrangedSubview(Self.timelineItem(avatar: avatar(history.addedBy), title: added,
                                                  subtitle: when(history.addedAt), lines: addedLines,
                                                  continues: !shown.isEmpty || hiddenOlder > 0))
    if hiddenOlder > 0 {
      timeline.addArrangedSubview(olderRow(count: hiddenOlder))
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
    card.addArrangedSubview(timeline)

    if !history.changes.isEmpty {
      card.addArrangedSubview(WalletViews.divider())
      card.addArrangedSubview(toggleRow(count: history.changes.count))
    }
    if expanded, history.changes.contains(where: { $0.values.isEmpty }) {
      let note = UILabel()
      note.text = "groups.history.lastChangeNote".localized
      note.font = Fonts.textXS.font
      note.textColor = Colors.gray500
      note.numberOfLines = 0
      let wrap = UIStackView(axis: .vertical, spacing: 0, arrangedSubviews: [note])
      wrap.isLayoutMarginsRelativeArrangement = true
      wrap.layoutMargins = UIEdgeInsets(top: 0, left: Metrics.spacing5, bottom: Metrics.spacing4, right: Metrics.spacing5)
      card.addArrangedSubview(wrap)
    }
  }

  /// One step of the timeline: a 32 pt dot (avatar) with a line down to the next step, and the text.
  private static func timelineItem(avatar dot: UIView, title: String, subtitle: String?, lines: [UIView],
                                   continues: Bool) -> UIView {
    let rail = UIView()
    rail.translatesAutoresizingMaskIntoConstraints = false
    let dotSize: CGFloat = 32
    dot.translatesAutoresizingMaskIntoConstraints = false
    let line = UIView()
    line.backgroundColor = Colors.gray300
    line.translatesAutoresizingMaskIntoConstraints = false
    line.isHidden = !continues
    rail.addSubview(line)
    rail.addSubview(dot)
    NSLayoutConstraint.activate([
      rail.widthAnchor.constraint(equalToConstant: 32),
      dot.topAnchor.constraint(equalTo: rail.topAnchor, constant: 0),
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
    titleLabel.font = Fonts.titleMD.font
    titleLabel.textColor = Colors.gray700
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
    content.layoutMargins = UIEdgeInsets(top: Metrics.spacing1, left: 0, bottom: Metrics.spacing5, right: 0)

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
}
