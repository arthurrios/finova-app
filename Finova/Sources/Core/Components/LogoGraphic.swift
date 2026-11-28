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
    
    /// The art drawn for the exact space (see `LoginPatternView`), shown instead of the picture on a
    /// phone when the picture would be cropped or shrunk.
    private let drawnArtView: LoginPatternView = {
        let view = LoginPatternView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        view.layer.cornerRadius = CornerRadius.extraLarge
        view.clipsToBounds = true
        return view
    }()

    private lazy var drawnArtSides: [NSLayoutConstraint] = [
        drawnArtView.leadingAnchor.constraint(equalTo: loginImageView.leadingAnchor),
        drawnArtView.trailingAnchor.constraint(equalTo: loginImageView.trailingAnchor),
    ]

    /// Lines the drawn art up with other content (the Login fields). The square picture sits in the
    /// middle, so its own wider frame never showed; the drawn art fills its frame, so it does.
    func alignDrawnArt(leading: NSLayoutXAxisAnchor, trailing: NSLayoutXAxisAnchor, inset: CGFloat = 0) {
        NSLayoutConstraint.deactivate(drawnArtSides)
        drawnArtSides = [
            drawnArtView.leadingAnchor.constraint(equalTo: leading, constant: inset),
            drawnArtView.trailingAnchor.constraint(equalTo: trailing, constant: -inset),
        ]
        NSLayoutConstraint.activate(drawnArtSides)
    }

    private func setupView() {
        addSubview(loginImageView)
        addSubview(drawnArtView)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            drawnArtView.topAnchor.constraint(equalTo: loginImageView.topAnchor),
            drawnArtView.bottomAnchor.constraint(equalTo: loginImageView.bottomAnchor),
        ] + drawnArtSides)
        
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

    /// The image may get shorter only on the iPhone Duo (its short screens need the room). Every other
    /// phone keeps the 1.7.0 rule: exactly `loginHeroHeight`, required. With the lower priority a
    /// 393 x 852 iPhone 16 Pro let the image change size (Arthur: "It was aligned to the inputs
    /// before, it was good").
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        let priority: UILayoutPriority = LayoutMetrics.isIPhoneDuo(window) ? UILayoutPriority(740) : .required
        guard fixedHeightConstraint.priority != priority else { return }
        // A priority may not change between required and optional while the constraint is active.
        let wasActive = fixedHeightConstraint.isActive
        fixedHeightConstraint.isActive = false
        fixedHeightConstraint.priority = priority
        fixedHeightConstraint.isActive = wasActive
    }

    private func roundVisibleImage() {
        let bounds = loginImageView.bounds
        guard let image = loginImageView.image, bounds.width > 0, bounds.height > 0 else { return }
        let visible = fillsWidth ? bounds : AVMakeRect(aspectRatio: image.size, insideRect: bounds)
        let shrunk = visible.height < Metrics.loginHeroHeight - 0.5
        // Arthur: a crop works on the iPad's big space; on a phone (the Duo, a short iPhone) the
        // picture's square shape does not fit, so a version drawn for the space is shown instead.
        // A phone wider than any iPhone is the open Duo: there the square picture leaves wide empty
        // sides, so it gets the drawn version too.
        let widerThanIPhone = bounds.width > 500  // the widest iPhone is 440 pt
        // A shorter picture is the Duo's outer screen only; an iPhone keeps the picture (1.7.0).
        let drawsArt = (fillsWidth || widerThanIPhone || (shrunk && LayoutMetrics.isIPhoneDuo(window)))
            && traitCollection.userInterfaceIdiom == .phone
        drawnArtView.isHidden = !drawsArt
        loginImageView.alpha = drawsArt ? 0 : 1
        guard fillsWidth || shrunk, !drawsArt else {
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
