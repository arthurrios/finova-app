//
//  UserSyncRequests.swift
//  Finova
//
//  What the user asked the sync to do (Connect or "Sync now") and did not get yet.
//
//  Every run shares one queue with the family groups, and a group's download may take minutes. A tap
//  behind it showed a loading button and "Not connected", with no word about the wait, and the button
//  kept loading after the personal clouds ended, until every group ended too (real phone, 2027-01-01).
//

import Foundation

struct UserSyncRequests: Equatable {
    private struct Request: Equatable {
        let id: Int
        /// The cloud to connect. Nil for "Sync now".
        let place: SyncPlace?
        var started = false
    }

    private var requests: [Request] = []
    private var lastId = 0
    /// A family group syncs now.
    var groupsRun = false

    /// The user tapped. Returns the id for `start` and `end`.
    mutating func add(connecting place: SyncPlace?) -> Int {
        lastId += 1
        requests.append(Request(id: lastId, place: place))
        return lastId
    }

    /// Its run starts now.
    mutating func start(_ id: Int) {
        if let index = requests.firstIndex(where: { $0.id == id }) { requests[index].started = true }
    }

    /// The personal clouds ended. Groups may still run: the user does not wait for them.
    mutating func end(_ id: Int) { requests.removeAll { $0.id == id } }

    var isActive: Bool { !requests.isEmpty }
    /// A request waits for the run before it.
    var isWaiting: Bool { requests.contains { !$0.started } }
    /// A Connect waits: the groups still to run go after it.
    var connectWaits: Bool { requests.contains { !$0.started && $0.place != nil } }

    /// `place` waits: its own Connect, or "Sync now" on a connected cloud.
    func waits(_ place: SyncPlace, connected: Bool) -> Bool {
        requests.contains { !$0.started && ($0.place == place || ($0.place == nil && connected)) }
    }
}
