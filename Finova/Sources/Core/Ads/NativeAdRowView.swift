//
//  NativeAdRowView.swift
//  Finova
//
//  Ads (1.7.0): a native ad drawn like a Finova list row — icon, "Ad" pill + headline, one line of
//  body, and the call-to-action. Fixed colors like the rest of the app (it is light-only).
//

import GoogleMobileAds
import UIKit

final class NativeAdRowView: NativeAdView {
    private let iconImageView = UIImageView()
    private let badgeLabel = PaddedLabel()
    private let headlineLabel = UILabel()
    private let bodyLabel = UILabel()
    private let actionButton = UIButton(type: .custom)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        iconImageView.contentMode = .scaleAspectFill
        iconImageView.backgroundColor = Colors.gray200
        iconImageView.layer.cornerRadius = CornerRadius.large
        iconImageView.clipsToBounds = true

        badgeLabel.text = "ads.badge".localized
        badgeLabel.font = Fonts.title2XS.font
        badgeLabel.textColor = Colors.mainMagenta
        badgeLabel.backgroundColor = Colors.mainMagenta.withAlphaComponent(0.1)
        badgeLabel.layer.cornerRadius = CornerRadius.small
        badgeLabel.clipsToBounds = true
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        headlineLabel.font = Fonts.textSMBold.font
        headlineLabel.textColor = Colors.gray700
        headlineLabel.lineBreakMode = .byTruncatingTail

        bodyLabel.font = Fonts.textXS.font
        bodyLabel.textColor = Colors.gray500
        bodyLabel.lineBreakMode = .byTruncatingTail

        actionButton.titleLabel?.font = Fonts.textSMBold.font.withSize(12)
        actionButton.setTitleColor(Colors.mainMagenta, for: .normal)
        actionButton.layer.borderColor = Colors.mainMagenta.cgColor
        actionButton.layer.borderWidth = 1
        actionButton.layer.cornerRadius = 15
        actionButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        // The SDK handles the tap on the call-to-action; the button only has to look like one.
        actionButton.isUserInteractionEnabled = false
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleLine = UIStackView(arrangedSubviews: [badgeLabel, headlineLabel])
        titleLine.axis = .horizontal
        titleLine.alignment = .center
        titleLine.spacing = 6

        let texts = UIStackView(arrangedSubviews: [titleLine, bodyLabel])
        texts.axis = .vertical
        texts.spacing = 2

        let row = UIStackView(arrangedSubviews: [iconImageView, texts, actionButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = Metrics.spacing3
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            iconImageView.widthAnchor.constraint(equalToConstant: 36),
            iconImageView.heightAnchor.constraint(equalToConstant: 36),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing5),
            // Room on the right for the AdChoices icon the SDK draws in the top-right corner.
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            row.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.spacing3),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.spacing3),
        ])

        headlineView = headlineLabel
        bodyView = bodyLabel
        iconView = iconImageView
        callToActionView = actionButton
    }

    func bind(_ ad: NativeAd) {
        headlineLabel.text = ad.headline
        let body = ad.body ?? ad.advertiser
        bodyLabel.text = body
        bodyLabel.isHidden = (body ?? "").isEmpty
        iconImageView.image = ad.icon?.image
        iconImageView.isHidden = ad.icon?.image == nil
        actionButton.setTitle(ad.callToAction, for: .normal)
        actionButton.isHidden = (ad.callToAction ?? "").isEmpty
        nativeAd = ad
    }
}

/// The ad row inside the dashboard transaction table.
final class NativeAdTableCell: UITableViewCell {
    static let reuseID = "NativeAdTableCell"
    static let height: CGFloat = 67

    private let adView = NativeAdRowView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        adView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(adView)
        NSLayoutConstraint.activate([
            adView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            adView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            adView.topAnchor.constraint(equalTo: contentView.topAnchor),
            adView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with ad: NativeAd) {
        adView.bind(ad)
    }
}

/// A UILabel with a little padding, for the "Ad" pill.
private final class PaddedLabel: UILabel {
    private let insets = UIEdgeInsets(top: 1, left: 5, bottom: 1, right: 5)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}
