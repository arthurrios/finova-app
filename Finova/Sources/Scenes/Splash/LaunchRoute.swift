//
//  LaunchRoute.swift
//  Finova
//
//  Where the app opens. iOS ends a paused app at any time (memory, a quiet reclaim) and may give a
//  live app a new scene. Before 2026-12-15, every such start showed the login to a signed-in user
//  with Face ID off, so a normal iOS end looked like a crash and a logout (Arthur, build 55).
//
//  - Face ID on: Face ID, as before (home when the phone has no Face ID).
//  - Face ID off: home, when this install already knew this login (its settings are here, it was
//    "saved", and the uid saved on the phone is the Firebase login). Logout clears the saved uid,
//    and a new install has no settings, so both still go to the login.
//  - A new scene in a process that already showed home: home at once, no splash. Face ID on still
//    goes through the splash (Face ID).
//

import Foundation

enum LaunchRoute: Equatable {
    case faceID, home, login

    /// A start with a Firebase login restored on the device.
    static func coldStart(savedUID: String?, firebaseUID: String, hasSettingsOnThisInstall: Bool,
                          isUserSaved: Bool, biometricEnabled: Bool, faceIDAvailable: Bool) -> LaunchRoute {
        if isUserSaved && biometricEnabled { return faceIDAvailable ? .faceID : .home }
        if isUserSaved && hasSettingsOnThisInstall && savedUID == firebaseUID { return .home }
        return .login
    }

    /// A new scene connects in a process that is still alive: home at once?
    static func resumesHomeOnNewScene(homeShownInProcess: Bool, firebaseUID: String?, savedUID: String?,
                                      biometricEnabled: Bool) -> Bool {
        guard homeShownInProcess, !biometricEnabled, let firebaseUID else { return false }
        return firebaseUID == savedUID
    }
}
