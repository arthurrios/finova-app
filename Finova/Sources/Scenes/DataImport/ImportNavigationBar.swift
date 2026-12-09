//
//  ImportNavigationBar.swift
//  Finova
//
//  The app hides the system navigation bar everywhere and draws its own headers. The import
//  screens rely on the system bar for their title and back button, so they show it while they are
//  on top and hide it again when the user leaves the import flow (back to Settings, or on to
//  "Create card", which draws its own header).
//

import UIKit

/// Marks the screens of the import flow, so leaving one for another keeps the bar.
protocol ImportFlowScreen: UIViewController {}

extension ImportHistoryViewController: ImportFlowScreen {}
extension ImportMappingViewController: ImportFlowScreen {}
extension ImportReviewViewController: ImportFlowScreen {}

extension ImportFlowScreen {
    /// Call from `viewWillAppear`.
    func showImportNavigationBar(animated: Bool) {
        guard let navigationController else { return }
        navigationController.setNavigationBarHidden(false, animated: animated)
        navigationController.navigationBar.tintColor = Colors.gray700
        navigationController.navigationBar.titleTextAttributes = [
            .foregroundColor: Colors.gray700,
            .font: Fonts.titleSM.font,
        ]
        // A hidden bar turns the edge swipe off; with the bar back, give the swipe back too.
        navigationController.interactivePopGestureRecognizer?.isEnabled = true
    }

    /// Call from `viewWillDisappear`. During a push or a pop `topViewController` is already the
    /// screen coming in, so the bar stays only when that screen is part of the import flow.
    func hideImportNavigationBarIfLeaving(animated: Bool) {
        guard let navigationController else { return }
        if navigationController.topViewController is ImportFlowScreen { return }
        navigationController.setNavigationBarHidden(true, animated: animated)
    }
}
