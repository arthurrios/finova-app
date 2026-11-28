//
//  LogoGraphic.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import AVFoundation
import Foundation
import UIKit

class LogoGraphic: UIView {
    let loginImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "loginImage")
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()
    
    init () {
        super.init(frame: .zero)
        setupView()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupView() {
        addSubview(loginImageView)
        translatesAutoresizingMaskIntoConstraints = false
        
        setupConstraints()
    }
    
    /// Below required: on a short screen (the iPhone Duo's outer one) the login form must fit, so
    /// the image gets shorter (and, fitting its shape, narrower) instead. Never below
    /// `minimumCompactHeight`. A tall phone has room for the full height, so it does not change.
    private lazy var fixedHeightConstraint: NSLayoutConstraint = {
        let height = loginImageView.heightAnchor.constraint(equalToConstant: Metrics.loginHeroHeight)
        // 740, below the 750 that keeps labels from being squashed: the image gives way, not the text.
        height.priority = UILayoutPriority(740)
        return height
    }()
    private static let minimumCompactHeight: CGFloat = 120

    /// On a wide screen the image is as tall as its own shape wants for the full width, but this is
    /// below required: the screen's "form must fit" rule wins and the image gets shorter instead.
    private lazy var fillWidthConstraints: [NSLayoutConstraint] = {
        let size = loginImageView.image?.size ?? CGSize(width: 1, height: 1)
        let aspect = loginImageView.heightAnchor.constraint(
            equalTo: loginImageView.widthAnchor, multiplier: size.height / max(size.width, 1))
        aspect.priority = UILayoutPriority(700)
        // Below required too: on a short wide screen (the open iPhone Duo, 669 pt tall) the
        // welcome text and the buttons must fit, so the image goes below this (not below 120 pt).
        let tallEnough = loginImageView.heightAnchor.constraint(
            greaterThanOrEqualToConstant: Metrics.loginHeroHeight)
        tallEnough.priority = UILayoutPriority(745)
        return [aspect, tallEnough]
    }()

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            loginImageView.topAnchor.constraint(equalTo: topAnchor),
            loginImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            loginImageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            loginImageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            fixedHeightConstraint,
            loginImageView.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumCompactHeight),
        ])
    }

    /// Arthur: the image's corners match the cards and inputs (`CornerRadius.extraLarge`). The artwork
    /// has its own round corners, but they are cut off when the image fills the width (iPad, open
    /// Duo), and they shrink with the image when it gets shorter (closed Duo). In those cases a mask
    /// rounds the part of the image that shows. At full size on a phone the artwork's own corners
    /// show and nothing changes.
    private let cornerMask = CAShapeLayer()
    private var fillsWidth = false

    override func layoutSubviews() {
        super.layoutSubviews()
        roundVisibleImage()
    }

    private func roundVisibleImage() {
        let bounds = loginImageView.bounds
        guard let image = loginImageView.image, bounds.width > 0, bounds.height > 0 else { return }
        let visible = fillsWidth ? bounds : AVMakeRect(aspectRatio: image.size, insideRect: bounds)
        let shrunk = visible.height < Metrics.loginHeroHeight - 0.5
        guard fillsWidth || shrunk else {
            loginImageView.layer.mask = nil
            return
        }
        cornerMask.frame = bounds
        cornerMask.path = UIBezierPath(roundedRect: visible, cornerRadius: CornerRadius.extraLarge).cgPath
        loginImageView.layer.mask = cornerMask
    }

    /// Phone: the image keeps its fixed height and fits inside it (unchanged). Wide screen: the image
    /// fills the full width and crops its pattern top and bottom when the height is capped. The logo
    /// sits in the middle of the image, so it stays in view.
    func setFillsWidth(_ fills: Bool) {
        fillsWidth = fills
        setNeedsLayout()
        loginImageView.contentMode = fills ? .scaleAspectFill : .scaleAspectFit
        loginImageView.clipsToBounds = fills
        clipsToBounds = fills
        if fills {
            fixedHeightConstraint.isActive = false
            NSLayoutConstraint.activate(fillWidthConstraints)
        } else {
            NSLayoutConstraint.deactivate(fillWidthConstraints)
            fixedHeightConstraint.isActive = true
        }
    }
}
