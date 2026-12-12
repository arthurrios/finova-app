//
//  LoginViewController.swift
//  FinanceApp
//
//  Created by Arthur Rios on 07/05/25.
//

import Foundation
import LocalAuthentication
import UIKit

final class LoginViewController: UIViewController {
    let contentView: LoginView
    let viewModel: LoginViewModel
    public weak var flowDelegate: LoginFlowDelegate?
    
    init(contentView: LoginView, viewModel: LoginViewModel, flowDelegate: LoginFlowDelegate) {
        self.contentView = contentView
        self.viewModel = viewModel
        self.flowDelegate = flowDelegate
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        // No sync run starts on its own behind the login screen.
        SyncController.shared.userIsAtLogin()
        contentView.delegate = self
        setup()
        hideKeyboardWhenTappedAround()
        bindViewModel()
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        startKeyboardObservers()
    }
    
    private func bindViewModel() {
        viewModel.successResult = { [weak self] in
            self?.handleSuccessfulAuthentication()
        }
        
        viewModel.errorResult = { [weak self] title, message in
            LoadingManager.shared.hideLoading()
            self?.presentErrorAlert(title: title, message: message)
        }
    }
    
    private func presentErrorAlert(title: String, message: String) {
        let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
        let retryAction = UIAlertAction(title: "error.tryAgain".localized, style: .default)
        alertController.addAction(retryAction)
        self.present(alertController, animated: true)
    }
    
    private func handleSuccessfulAuthentication() {
        LoadingManager.shared.hideLoading()

        guard let currentUser = UserDefaultsManager.getUserWithUID() else {
            flowDelegate?.navigateToDashboard()
            return
        }

        let supportsBiometrics = FaceIDManager.shared.deviceSupportsBiometrics
        let biometricEnabled = UserDefaultsManager.getBiometricEnabled()

        // Always prompt to enable biometrics if device supports it and not enabled globally
        if supportsBiometrics && !biometricEnabled {
            askEnableFaceID(for: currentUser)
        } else {
            flowDelegate?.navigateToDashboard()
        }
    }
    
    private func presentSaveLoginAlert(for user: User) {
        let alertController = UIAlertController(
            title: "login.alert.title".localized,
            message: "login.alert.subtitle".localized + "\(user.displayName)?",
            preferredStyle: .alert
        )
        
        let okAction = UIAlertAction(title: "login.alert.ok".localized, style: .default) { _ in
            self.askEnableFaceID(for: user)
        }
        
        let cancelAction = UIAlertAction(title: "login.alert.cancel".localized, style: .cancel) { _ in
            // Save user without Face ID using UID-based system
            UserDefaultsManager.updateCurrentUserSavedStatus(saved: true)
            // Don't change global biometric setting when user cancels
            self.flowDelegate?.navigateToDashboard()
        }
        
        alertController.addAction(okAction)
        alertController.addAction(cancelAction)
        present(alertController, animated: true)
    }
    
    private func askEnableFaceID(for user: User) {
        guard FaceIDManager.shared.deviceSupportsBiometrics else {
            UserDefaultsManager.updateCurrentUserSavedStatus(saved: true)
            flowDelegate?.navigateToDashboard()
            return
        }

        let biometricType = FaceIDManager.shared.biometricTypeString
        let alertController = UIAlertController(
            title: String(format: "faceid.enable.title".localized, biometricType),
            message: String(format: "faceid.enable.message".localized, biometricType),
            preferredStyle: .alert
        )

        let yesAction = UIAlertAction(
            title: String(format: "faceid.enable.button".localized, biometricType), style: .default
        ) { _ in
            UserDefaultsManager.updateCurrentUserSavedStatus(saved: true)

            if FaceIDManager.shared.isFaceIDAvailable {
                // Biometrics enrolled — enable right away
                UserDefaultsManager.setBiometricEnabled(true)
                logInfo("\(biometricType) enabled globally for app")
                self.flowDelegate?.navigateToDashboard()
            } else {
                // Biometrics not enrolled — guide user to device Settings
                let settingsAlert = UIAlertController(
                    title: biometricType,
                    message: String(
                        format: "settings.biometric.notEnrolled.message".localized,
                        biometricType
                    ),
                    preferredStyle: .alert
                )
                let openAction = UIAlertAction(
                    title: "settings.biometric.openSettings".localized,
                    style: .default
                ) { _ in
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    self.flowDelegate?.navigateToDashboard()
                }
                let cancelAction = UIAlertAction(title: "skip".localized, style: .cancel) { _ in
                    self.flowDelegate?.navigateToDashboard()
                }
                settingsAlert.addAction(openAction)
                settingsAlert.addAction(cancelAction)
                self.present(settingsAlert, animated: true)
            }
        }

        let noAction = UIAlertAction(title: "skip".localized, style: .cancel) { _ in
            UserDefaultsManager.updateCurrentUserSavedStatus(saved: true)
            self.flowDelegate?.navigateToDashboard()
        }

        alertController.addAction(yesAction)
        alertController.addAction(noAction)
        present(alertController, animated: true)
    }
    
    private func setup() {
        view.addSubview(contentView)
        buildHierarchy()
    }
    
    private func buildHierarchy() {
        setupContentViewToBounds(contentView: contentView)
    }
    
    func animateShow(completion: (() -> Void)? = nil) {
        contentView.layoutIfNeeded()
        UIView.animate(
            withDuration: 0.7,
            animations: {
                self.contentView.containerView.alpha = 1
            })
    }
}

extension LoginViewController: LoginViewDelegate {
    func signInWithApple() {
        LoadingManager.shared.showLoading(on: self)
        viewModel.signInWithApple()
    }
    
    func signInWithGoogle() {
        LoadingManager.shared.showLoading(on: self)
        viewModel.signInWithGoogle()
    }
    
    func sendLoginData(email: String, password: String) {
        LoadingManager.shared.showLoading(on: self)
        viewModel.authenticate(userEmail: email, password: password)
    }
    
    func navigateToRegister() {
        flowDelegate?.navigateToRegister()
    }

    func forgotPassword(email: String) {
        let alert = UIAlertController(
            title: "login.forgotPassword.title".localized,
            message: "login.forgotPassword.message".localized,
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.text = email.trimmingCharacters(in: .whitespaces)
            textField.placeholder = "input.email".localized
            textField.keyboardType = .emailAddress
            textField.textContentType = .emailAddress
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "alert.cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "login.forgotPassword.send".localized, style: .default) {
            [weak self, weak alert] _ in
            let typed = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            self?.sendPasswordReset(email: typed)
        })
        present(alert, animated: true)
    }

    private func sendPasswordReset(email: String) {
        guard !email.isEmpty else {
            presentErrorAlert(title: "auth.error.title".localized, message: "auth.error.invalidEmail".localized)
            return
        }
        LoadingManager.shared.showLoading(on: self)
        viewModel.sendPasswordReset(email: email) { [weak self] error in
            LoadingManager.shared.hideLoading()
            guard let self else { return }
            if let error {
                self.presentErrorAlert(title: error.title, message: error.message)
                return
            }
            let sent = UIAlertController(
                title: "login.forgotPassword.sent.title".localized,
                message: String(format: "login.forgotPassword.sent.message".localized, email),
                preferredStyle: .alert
            )
            sent.addAction(UIAlertAction(title: "alert.ok".localized, style: .default))
            self.present(sent, animated: true)
        }
    }
}
