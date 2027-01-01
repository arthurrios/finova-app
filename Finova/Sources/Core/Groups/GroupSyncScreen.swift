//
//  GroupSyncScreen.swift
//  Finova
//
//  The full sync screen of a family group, the same one the personal sync has (`SyncProgressWindow`):
//  while a group downloads for the first time, while this phone moves to what the owner now lets it see,
//  and while the owner's choices are sent after Save.
//

import Foundation

final class GroupSyncScreen {
    static let shared = GroupSyncScreen(show: { display in
        DispatchQueue.main.async { SyncProgressWindow.shared.update(display) }
    })

    private let lock = NSLock()
    private let show: (SyncProgressDisplay?) -> Void
    private var presenter = SyncProgressPresenter()
    /// The run goes on without the screen (`hide`).
    private var hidden = false

    init(show: @escaping (SyncProgressDisplay?) -> Void) { self.show = show }

    /// Any thread.
    func handle(_ progress: SyncProgress) {
        lock.withLock {
            if case .started = progress { hidden = false }
            let display = presenter.handle(progress)
            if !hidden || display == nil { show(display) }
        }
    }

    /// The person waited long enough: the sync ends behind the app.
    func hide() {
        lock.withLock {
            hidden = true
            show(nil)
        }
    }
}

extension GroupSyncController {
    /// The owner's Save, off the main thread, at most `limit` seconds. Nil: sent, or still being sent.
    /// Otherwise what stopped it; the choices are on this phone and go with the next sync.
    func sendSavedAccess(groupId: String, account: String, limit: TimeInterval = 60,
                         first work: @escaping () throws -> Void = {}) async -> SyncCloudProblem? {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var answered = false
            let answer: (SyncCloudProblem?) -> Bool = { problem in
                let isFirst = lock.withLock { () -> Bool in
                    defer { answered = true }
                    return !answered
                }
                if isFirst { continuation.resume(returning: problem) }
                return isFirst
            }
            DispatchQueue.global(qos: .userInitiated).async {
                _ = answer(self.runForSave(groupId: groupId, account: account, first: work))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
                if answer(nil) { GroupSyncScreen.shared.hide() }
            }
        }
    }
}
