//
//  LoginView.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import UIKit

final class LoginView: UIView {
    public weak var delegate: LoginViewDelegate?
    
    @IBOutlet private var inputFields: [Input]!
    
    private var isSmallScreen: Bool {
        return UIScreen.main.bounds.height <= 667
    }
    
    let containerView: UIView = {
        let view = UIView()
        view.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing6, leading: Metrics.spacing8, bottom: 0, trailing: Metrics.spacing8)
        view.layer.opacity = 0
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    let loginImageView = LogoGraphic()
    
    let appLogoImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "appLogo")
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.isHidden = true  // Hidden by default
        return imageView
    }()
    
    let welcomeTitleLabel: UILabel = {
        let label = UILabel()
        label.text = "login.welcome.title".localized
        label.fontStyle = Fonts.titleSM
        label.textColor = Colors.gray700
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    let welcomeSubtitleLabel: UILabel = {
        let label = UILabel()
        label.text = "login.welcome.subtitle".localized
        label.fontStyle = Fonts.textSM
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    let emailTextField = Input(type: .email, placeholder: "input.email".localized)
    let passwordTextField = Input(type: .password, placeholder: "input.password".localized)
    
    let forgotPasswordButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("login.forgotPassword".localized, for: .normal)
        button.setTitleColor(Colors.mainMagenta, for: .normal)
        button.titleLabel?.font = Fonts.textSM.font
        button.contentHorizontalAlignment = .trailing
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    let separator: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray300
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    let button = Button(label: "login.button".localized)
    
    let appleSignInButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("login.appleSignIn".localized, for: .normal)
        button.setTitleColor(Colors.gray700, for: .normal)
        button.titleLabel?.font = Fonts.buttonSM.font
        button.backgroundColor = Colors.gray100
        button.layer.cornerRadius = CornerRadius.large
        button.layer.borderWidth = 1
        button.layer.borderColor = Colors.gray300.cgColor
        
        if let appleIcon = UIImage(systemName: "applelogo") {
            let smallIcon = appleIcon.withConfiguration(
                UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            ).withTintColor(Colors.gray700, renderingMode: .alwaysOriginal)
            button.setImage(smallIcon, for: .normal)
        }
        
        button.semanticContentAttribute = .forceRightToLeft
        button.imageEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: -8)
        
        button.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight).isActive = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    let googleSignInButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("login.googleSignIn".localized, for: .normal)
        button.setTitleColor(Colors.gray700, for: .normal)
        button.titleLabel?.font = Fonts.buttonSM.font
        button.backgroundColor = Colors.gray100
        button.layer.cornerRadius = CornerRadius.large
        button.layer.borderWidth = 1
        button.layer.borderColor = Colors.gray300.cgColor
        
        if let icon = UIImage(named: "googleLogo") {
            let smallIcon = icon.resizedPreservingColor(to: CGSize(width: 20, height: 20))
            button.setImage(smallIcon, for: .normal)
        }
        
        button.semanticContentAttribute = .forceRightToLeft
        button.imageEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: -8)
        
        button.heightAnchor.constraint(equalToConstant: Metrics.buttonHeight).isActive = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    let registerLinkContainer: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    let dontHaveAccountLabel: UILabel = {
        let label = UILabel()
        label.text = "login.dontHaveAccount".localized
        label.fontStyle = Fonts.textSM
        label.textColor = Colors.gray500
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    let registerLinkButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("login.registerLink".localized, for: .normal)
        button.setTitleColor(Colors.mainMagenta, for: .normal)
        button.titleLabel?.font = Fonts.textSM.font
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    private var largeScreenConstraints: [NSLayoutConstraint] = []
    private var smallScreenConstraints: [NSLayoutConstraint] = []
    private var compactImageConstraints: [NSLayoutConstraint] = []
    private var wideImageConstraints: [NSLayoutConstraint] = []
    private var isWideLayout = false
    /// The hero image's gap below the safe area. See `keepHeroInsideScreenPadding()`.
    private lazy var heroTopConstraint = loginImageView.topAnchor.constraint(equalTo: topAnchor)
    /// The whole form fits on the iPhone Duo's short outer screen: the image gets shorter before
    /// Google sign-in and Register fall below the screen's edge. iPhone Duo only (Arthur: on an
    /// iPhone the image stays as in 1.7.0, at its full height and lined up with the inputs; a
    /// 393 x 852 iPhone 16 Pro hit this rule and got the Duo's shorter, drawn image).
    private lazy var duoFormFitsConstraint = registerLinkContainer.bottomAnchor.constraint(
        lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor, constant: -Metrics.spacing4)

    /// A wide screen (iPad, iPhone Duo inner screen) makes the hero image as wide as the inputs. A
    /// phone keeps the original layout. The small-screen layout has no hero image, so it never changes.
    override func layoutSubviews() {
        let wide = !isSmallScreen && LayoutMetrics.isWide(bounds.width)
        if wide != isWideLayout, !wideImageConstraints.isEmpty {
            isWideLayout = wide
            if wide {
                NSLayoutConstraint.deactivate(compactImageConstraints)
                loginImageView.setFillsWidth(true)
                NSLayoutConstraint.activate(wideImageConstraints)
            } else {
                NSLayoutConstraint.deactivate(wideImageConstraints)
                loginImageView.setFillsWidth(false)
                NSLayoutConstraint.activate(compactImageConstraints)
            }
        }
        keepHeroInsideScreenPadding()
        let duoFit = !isSmallScreen && !isWideLayout && !compactImageConstraints.isEmpty
            && LayoutMetrics.isIPhoneDuo(window)
        if duoFormFitsConstraint.isActive != duoFit { duoFormFitsConstraint.isActive = duoFit }
        super.layoutSubviews()
    }

    /// The hero image starts at the top of the safe area. The iPhone Duo's outer screen has no top
    /// safe area, so the image touched the screen's rounded top edge and was cut off. It now keeps at
    /// least the side padding (12 pt) from the screen's top edge. Where the safe area is already
    /// deeper than that (status bar, Dynamic Island, iPad), the gap stays 0 and nothing moves.
    private func keepHeroInsideScreenPadding() {
        guard let window else { return }
        // The view is pinned to the safe area, so its top sits `safeAreaInsets.top` below the screen
        // edge. (Not its on-screen position: the keyboard lift moves that.)
        // A wide screen (iPad, open Duo) shows the image edge to edge of the form, so it also keeps
        // a gap below the status bar; a phone keeps its original layout under the Dynamic Island.
        let gap: CGFloat
        if window.cornerCapsuleWidth > 0 {
            // The open Duo in portrait: the image is wider than the space left of the status capsule,
            // so it starts below the capsule. Inside the navigation stack the app takes the capsule's
            // top inset away (see `AppNavigationController`); shown on top of Splash, Login keeps it.
            // So only the part the screen does not already leave is added.
            let screenTop = superview?.safeAreaInsets.top ?? 0
            gap = max(0, window.safeAreaInsets.top - screenTop)
        } else {
            gap = isWideLayout
                ? Metrics.spacing4
                : max(0, Metrics.spacing3 - window.safeAreaInsets.top)
        }
        if heroTopConstraint.constant != gap { heroTopConstraint.constant = gap }
    }
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
        setupDelegates()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupView() {
        loginImageView.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(handleLoginButtonTapped), for: .touchUpInside)
        appleSignInButton.addTarget(self, action: #selector(handleAppleSignInTapped), for: .touchUpInside)
        googleSignInButton.addTarget(
            self, action: #selector(handleGoogleSignInTapped), for: .touchUpInside)
        registerLinkButton.addTarget(
            self, action: #selector(handleRegisterLinkTapped), for: .touchUpInside)
        forgotPasswordButton.addTarget(
            self, action: #selector(handleForgotPasswordTapped), for: .touchUpInside)
        
        backgroundColor = Colors.gray100
        
        if isSmallScreen {
            loginImageView.isHidden = true
            appLogoImageView.isHidden = false
            addSubview(appLogoImageView)
        } else {
            loginImageView.isHidden = false
            appLogoImageView.isHidden = true
            addSubview(loginImageView)
        }
        
        addSubview(containerView)
        containerView.addSubview(emailTextField)
        containerView.addSubview(passwordTextField)
        containerView.addSubview(forgotPasswordButton)
        containerView.addSubview(welcomeTitleLabel)
        containerView.addSubview(welcomeSubtitleLabel)
        containerView.addSubview(separator)
        containerView.addSubview(button)
        containerView.addSubview(appleSignInButton)
        containerView.addSubview(googleSignInButton)
        containerView.addSubview(registerLinkContainer)
        registerLinkContainer.addSubview(dontHaveAccountLabel)
        registerLinkContainer.addSubview(registerLinkButton)
        
        setupScreenAdaptiveConstraints()
    }
    
    private func setupScreenAdaptiveConstraints() {
        let commonConstraints = [
            containerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: bottomAnchor),
            
            welcomeTitleLabel.leadingAnchor.constraint(
                equalTo: containerView.layoutMarginsGuide.leadingAnchor),
            welcomeTitleLabel.trailingAnchor.constraint(
                equalTo: containerView.layoutMarginsGuide.trailingAnchor),
            
            welcomeSubtitleLabel.topAnchor.constraint(
                equalTo: welcomeTitleLabel.bottomAnchor, constant: Metrics.spacing2),
            welcomeSubtitleLabel.leadingAnchor.constraint(equalTo: welcomeTitleLabel.leadingAnchor),
            welcomeSubtitleLabel.trailingAnchor.constraint(equalTo: welcomeTitleLabel.trailingAnchor),
            
            emailTextField.topAnchor.constraint(
                equalTo: welcomeSubtitleLabel.bottomAnchor, constant: Metrics.spacing5),
            emailTextField.leadingAnchor.constraint(equalTo: welcomeSubtitleLabel.leadingAnchor),
            emailTextField.trailingAnchor.constraint(equalTo: welcomeSubtitleLabel.trailingAnchor),
            
            passwordTextField.topAnchor.constraint(
                equalTo: emailTextField.bottomAnchor, constant: Metrics.spacing3),
            passwordTextField.leadingAnchor.constraint(equalTo: emailTextField.leadingAnchor),
            passwordTextField.trailingAnchor.constraint(equalTo: emailTextField.trailingAnchor),
            
            forgotPasswordButton.topAnchor.constraint(equalTo: passwordTextField.bottomAnchor),
            forgotPasswordButton.trailingAnchor.constraint(equalTo: passwordTextField.trailingAnchor),
            forgotPasswordButton.heightAnchor.constraint(equalToConstant: 36),
            
            separator.topAnchor.constraint(
                equalTo: forgotPasswordButton.bottomAnchor, constant: Metrics.spacing1),
            separator.leadingAnchor.constraint(equalTo: passwordTextField.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: passwordTextField.trailingAnchor),
            
            button.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: Metrics.spacing3),
            button.leadingAnchor.constraint(equalTo: separator.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: separator.trailingAnchor),
            
            appleSignInButton.topAnchor.constraint(equalTo: button.bottomAnchor, constant: Metrics.spacing3),
            appleSignInButton.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            appleSignInButton.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            
            googleSignInButton.topAnchor.constraint(
                equalTo: appleSignInButton.bottomAnchor, constant: Metrics.spacing3),
            googleSignInButton.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            googleSignInButton.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            
            registerLinkContainer.topAnchor.constraint(
                equalTo: googleSignInButton.bottomAnchor, constant: 1),
            registerLinkContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
            registerLinkContainer.heightAnchor.constraint(equalToConstant: 44),
            
            dontHaveAccountLabel.leadingAnchor.constraint(equalTo: registerLinkContainer.leadingAnchor),
            dontHaveAccountLabel.centerYAnchor.constraint(equalTo: registerLinkContainer.centerYAnchor),
            
            registerLinkButton.leadingAnchor.constraint(
                equalTo: dontHaveAccountLabel.trailingAnchor, constant: Metrics.spacing1),
            registerLinkButton.centerYAnchor.constraint(equalTo: registerLinkContainer.centerYAnchor),
            registerLinkButton.trailingAnchor.constraint(
                lessThanOrEqualTo: registerLinkContainer.trailingAnchor)
        ]
        
        if isSmallScreen {
            // Small screen constraints (similar to register view)
            smallScreenConstraints = [
                // Small logo at top center
                appLogoImageView.topAnchor.constraint(
                    equalTo: safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing5),
                appLogoImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
                appLogoImageView.heightAnchor.constraint(equalToConstant: 100),
                appLogoImageView.widthAnchor.constraint(equalToConstant: 100),
                
                // Container starts below small logo
                containerView.topAnchor.constraint(
                    equalTo: appLogoImageView.bottomAnchor, constant: Metrics.spacing5),
                
                // Welcome title starts at container top
                welcomeTitleLabel.topAnchor.constraint(equalTo: containerView.layoutMarginsGuide.topAnchor)
            ]
            
            NSLayoutConstraint.activate(commonConstraints + smallScreenConstraints)
        } else {
            // Large screen constraints (original layout)
            largeScreenConstraints = [
                // Large logo graphic
                heroTopConstraint,
                
                // Container starts below large logo
                containerView.topAnchor.constraint(equalTo: loginImageView.bottomAnchor),
                
                // Welcome title starts at container top
                welcomeTitleLabel.topAnchor.constraint(equalTo: containerView.layoutMarginsGuide.topAnchor)
            ]
            
            NSLayoutConstraint.activate(commonConstraints + largeScreenConstraints)
            compactImageConstraints = [
                loginImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing3),
                loginImageView.trailingAnchor.constraint(
                    equalTo: trailingAnchor, constant: -Metrics.spacing3),
            ]
            wideImageConstraints = [
                // Same left and right edges as the inputs.
                loginImageView.leadingAnchor.constraint(equalTo: emailTextField.leadingAnchor),
                loginImageView.trailingAnchor.constraint(equalTo: emailTextField.trailingAnchor),
                // The whole form fits on screen: the image gets shorter (cropped) before this breaks.
                registerLinkContainer.bottomAnchor.constraint(
                    lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor, constant: -Metrics.spacing4),
            ]
            NSLayoutConstraint.activate(compactImageConstraints)
            loginImageView.alignDrawnArt(
                leading: emailTextField.leadingAnchor, trailing: emailTextField.trailingAnchor)
            // The text never gives way to that rule; only the image does.
            for label in [welcomeTitleLabel, welcomeSubtitleLabel] {
                label.setContentCompressionResistancePriority(.required, for: .vertical)
            }
        }
    }
    
    /// Where the logo mark shows on this screen, in `view`'s coordinates (lay the view out first).
    /// The splash logo animates to exactly this rect.
    func logoMarkFrame(in view: UIView) -> CGRect? {
        if isSmallScreen {
            guard let mark = appLogoImageView.imageContentFrame(markFraction: LogoMark.inAppLogo) else {
                return nil
            }
            return appLogoImageView.convert(mark, to: view)
        }
        return loginImageView.logoMarkFrame(in: view)
    }

    private func setupDelegates() {
        emailTextField.textField.delegate = self
        passwordTextField.textField.delegate = self
    }
    
    @objc
    private func handleLoginButtonTapped() {
        let inputs = [emailTextField, passwordTextField]
        
        let invalids = inputs.filter { !$0.textField.hasText }
        
        invalids.forEach { $0.setError(true) }
        
        guard invalids.isEmpty else { return }
        
        let email = emailTextField.textField.text ?? ""
        let password = passwordTextField.textField.text ?? ""
        delegate?.sendLoginData(email: email, password: password)
    }
    
    @objc
    private func handleRegisterLinkTapped() {
        delegate?.navigateToRegister()
    }
    
    @objc
    private func handleForgotPasswordTapped() {
        delegate?.forgotPassword(email: emailTextField.textField.text ?? "")
    }
    
    @objc
    private func handleGoogleSignInTapped() {
        delegate?.signInWithGoogle()
    }
    
    @objc
    private func handleAppleSignInTapped() {
        delegate?.signInWithApple()
    }
}

extension LoginView: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
