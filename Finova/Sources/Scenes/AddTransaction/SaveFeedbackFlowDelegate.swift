//
//  SaveFeedbackFlowDelegate.swift
//  Finova
//

import ObjectiveC
import UIKit

/// Sits between the add/edit transaction sheet and its real flow delegate and plays the "saved"
/// haptic when a write has landed.
///
/// The sheet calls `didAddTransaction` / `didUpdateTransaction` only after the database write
/// succeeded, on main, as it dismisses. That is exactly the moment the user should feel, and it
/// covers every save path (single, installments, recurring, scoped edits) without touching them.
/// The view model stays silent, so the demo seeder and tests that drive it never buzz.
final class SaveFeedbackFlowDelegate: AddTransactionModalFlowDelegate {
    private weak var wrapped: AddTransactionModalFlowDelegate?

    private init(wrapping wrapped: AddTransactionModalFlowDelegate) {
        self.wrapped = wrapped
    }

    func didAddTransaction() {
        Haptics.play(.saved)
        wrapped?.didAddTransaction()
    }

    func didUpdateTransaction() {
        Haptics.play(.saved)
        wrapped?.didUpdateTransaction()
    }

    func didTapCreateCreditCard() {
        wrapped?.didTapCreateCreditCard()
    }

    private static var retainKey: UInt8 = 0

    /// Wraps `viewController.flowDelegate`. The sheet holds its delegate weakly, so the wrapper is
    /// kept alive by the sheet itself and goes away with it.
    static func install(on viewController: AddTransactionModalViewController) {
        guard let current = viewController.flowDelegate, !(current is SaveFeedbackFlowDelegate) else { return }
        let wrapper = SaveFeedbackFlowDelegate(wrapping: current)
        objc_setAssociatedObject(viewController, &retainKey, wrapper, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        viewController.flowDelegate = wrapper
    }
}
