//
//  SplashView.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import UIKit

class SplashView: UIView {
    
    let logoImageView: UIImageView = {
        let imageView = UIImageView(image: UIImage(named: "appLogo"))
        imageView.contentMode = .scaleAspectFit
        imageView.alpha = 0
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()
    
    let loginImageView = LogoGraphic()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupView() {
        loginImageView.alpha = 0
        addSubview(logoImageView)
        addSubview(loginImageView)
        
        setupConstraints()
    }
    
    /// The open Duo upright: the image starts below the status capsule, as on Login, so Login (shown
    /// on top) covers it and no strip of it shows above Login. iPhones never meet this rule.
    private lazy var belowCapsuleTop = loginImageView.topAnchor.constraint(
        greaterThanOrEqualTo: topAnchor)

    override func layoutSubviews() {
        if let window, window.cornerCapsuleWidth > 0 {
            belowCapsuleTop.constant = window.safeAreaInsets.top
            belowCapsuleTop.isActive = true
        } else {
            belowCapsuleTop.isActive = false
        }
        super.layoutSubviews()
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            logoImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            logoImageView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -Metrics.spacing6),
            
            loginImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing3),
            loginImageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing3)
        ])
        // The same side edges as the Login fields, so the drawn art (open or closed Duo) does not
        // jump sideways when Login takes over.
        loginImageView.alignDrawnArt(
            leading: safeAreaLayoutGuide.leadingAnchor, trailing: safeAreaLayoutGuide.trailingAnchor,
            inset: Metrics.spacing8)
    }
}
