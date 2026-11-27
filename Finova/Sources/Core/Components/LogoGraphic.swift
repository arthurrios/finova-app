//
//  LogoGraphic.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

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
    
    private lazy var fixedHeightConstraint = loginImageView.heightAnchor.constraint(
        equalToConstant: Metrics.loginHeroHeight)

    /// On a wide screen the image is as tall as its own shape wants for the full width, but this is
    /// below required: the screen's "form must fit" rule wins and the image gets shorter instead.
    private lazy var fillWidthConstraints: [NSLayoutConstraint] = {
        let size = loginImageView.image?.size ?? CGSize(width: 1, height: 1)
        let aspect = loginImageView.heightAnchor.constraint(
            equalTo: loginImageView.widthAnchor, multiplier: size.height / max(size.width, 1))
        aspect.priority = UILayoutPriority(700)
        return [
            aspect,
            loginImageView.heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.loginHeroHeight),
        ]
    }()

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            loginImageView.topAnchor.constraint(equalTo: topAnchor),
            loginImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            loginImageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            loginImageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            fixedHeightConstraint,
        ])
    }

    /// Phone: the image keeps its fixed height and fits inside it (unchanged). Wide screen: the image
    /// fills the full width and crops its pattern top and bottom when the height is capped. The logo
    /// sits in the middle of the image, so it stays in view.
    func setFillsWidth(_ fills: Bool) {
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
