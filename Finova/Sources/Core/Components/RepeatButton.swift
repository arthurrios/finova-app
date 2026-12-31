//
//  RepeatButton.swift
//  Finova
//
//  "Every month · day 15" with a chevron. Opens the repeat options, in the transaction and the
//  allocation form.
//

import UIKit

final class RepeatButton: UIButton {
  init(identifier: String) {
    super.init(frame: .zero)
    var config = UIButton.Configuration.plain()
    config.image = UIImage(systemName: "repeat", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14))
    config.imagePadding = Metrics.spacing2
    config.baseForegroundColor = Colors.gray700
    config.titleLineBreakMode = .byTruncatingTail
    config.cornerStyle = .fixed
    config.background.cornerRadius = CornerRadius.large
    config.contentInsets = NSDirectionalEdgeInsets(
      top: 0, leading: Metrics.spacing3, bottom: 0, trailing: Metrics.spacing8)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = Fonts.textSM.font
      return attributes
    }
    configuration = config
    contentHorizontalAlignment = .leading
    backgroundColor = Colors.gray200
    layer.cornerRadius = CornerRadius.large
    layer.borderWidth = 1
    dynamicBorderColor = Colors.gray300
    clipsToBounds = true
    accessibilityIdentifier = identifier
    let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
    chevron.tintColor = Colors.gray500
    chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    chevron.translatesAutoresizingMaskIntoConstraints = false
    addSubview(chevron)
    NSLayoutConstraint.activate([
      chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing3),
      chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ pattern: RepeatPattern, from date: Date, showsDays: Bool = true) {
    let text = pattern.summary(from: date, showsDays: showsDays)
    configuration?.title = text
    accessibilityLabel = "repeat.title".localized + ", " + text
  }
}
