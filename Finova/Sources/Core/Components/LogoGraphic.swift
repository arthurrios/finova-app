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

    /// Where the logo mark shows, in `view`'s coordinates: on the drawn art or inside the picture.
    /// The splash logo lands exactly here, so Login's own layout is the one source of truth.
    func logoMarkFrame(in view: UIView) -> CGRect? {
        if !drawnArtView.isHidden {
            return drawnArtView.convert(drawnArtView.markRect, to: view)
        }
        guard let mark = loginImageView.imageContentFrame(markFraction: LogoMark.inLoginImage) else {
            return nil
        }
        return loginImageView.convert(mark, to: view)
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

/// Where the logo mark (the two tiles) sits inside each picture, as fractions of the picture.
/// Measured from the pixels of the assets: the tiles in `appLogo` (144 x 144) span x 9-137 and
/// y 23-121; in `loginImage` (549 x 539) x 166-385 and y 186-353. If an asset changes, measure again.
enum LogoMark {
    // CGFloat on purpose: with plain numbers CGRect picks its Int init and every fraction is 0.
    static let inAppLogo = CGRect(
        x: CGFloat(9) / 144, y: CGFloat(23) / 144, width: CGFloat(128) / 144, height: CGFloat(98) / 144)
    static let inLoginImage = CGRect(
        x: CGFloat(166) / 549, y: CGFloat(186) / 539, width: CGFloat(219) / 549, height: CGFloat(167) / 539)
}

extension UIImageView {
    /// The rect, in this view's bounds, of a part of the image given as fractions of the image.
    /// Follows `contentMode` (aspect fit, aspect fill, or fill), so it matches what is on screen.
    func imageContentFrame(markFraction fraction: CGRect) -> CGRect? {
        guard let size = image?.size, size.width > 0, size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return nil }
        let shown: CGRect
        switch contentMode {
        case .scaleAspectFit:
            shown = AVMakeRect(aspectRatio: size, insideRect: bounds)
        case .scaleAspectFill:
            let scale = max(bounds.width / size.width, bounds.height / size.height)
            let fill = CGSize(width: size.width * scale, height: size.height * scale)
            shown = CGRect(
                x: bounds.midX - fill.width / 2, y: bounds.midY - fill.height / 2,
                width: fill.width, height: fill.height)
        default:
            shown = bounds
        }
        return CGRect(
            x: shown.minX + fraction.minX * shown.width, y: shown.minY + fraction.minY * shown.height,
            width: fraction.width * shown.width, height: fraction.height * shown.height)
    }
}
