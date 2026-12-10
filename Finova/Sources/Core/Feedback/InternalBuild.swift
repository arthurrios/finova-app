//
//  InternalBuild.swift
//  Finova
//

import Foundation

/// True on builds only the team sees: Xcode (DEBUG), Nituva Demo (DEMO) and TestFlight.
/// The App Store build answers false, so internal tools such as the micro-interactions tour stay
/// out of users' hands.
enum InternalBuild {
    static var isInternal: Bool {
        #if DEBUG || DEMO
        return true
        #else
        return isTestFlight(receiptURL: Bundle.main.appStoreReceiptURL)
        #endif
    }

    /// TestFlight installs carry a sandbox receipt; App Store installs carry "receipt".
    static func isTestFlight(receiptURL: URL?) -> Bool {
        receiptURL?.lastPathComponent == "sandboxReceipt"
    }
}
