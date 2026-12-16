//
//  GroupWakeRelay.swift
//  Finova
//
//  The phone side of the wake-up relay (docs/group-wakeup-relay-plan.md). Google Drive can not push
//  to a phone, so after this phone sends changes to a Drive group (or to the personal Drive space),
//  it asks our Firebase function to wake the other phones. The function sends a data-only push:
//  `{"type": "group-wake", "g": <group id>}` or `{"type": "account-wake"}`. Nothing else: no
//  names, no amounts. The woken phone pulls from Drive and shows its own notice, as iCloud groups do.
//
//  - Calls are Firebase callable functions over HTTPS (no extra pod): `POST .../<name>` with
//    `{"data": {...}}` and the Firebase ID token. The server checks the login and the membership.
//  - Every call is fire-and-forget on its own queue: it never slows a sync run, and a failure only
//    means the other phones learn of the change at their next pull.
//  - iCloud groups do not use it: CloudKit already pushes.
//

import FirebaseAuth
import FirebaseCore
import FirebaseMessaging
import Foundation

/// What the Drive groups and the Drive sync tell the relay. Tests use a spy.
protocol GroupWakeRelaying: AnyObject {
    func createGroup(_ groupId: String, joinHash: String)
    func joinGroup(_ groupId: String, joinSecret: String)
    func leaveGroup(_ groupId: String)
    func removeMember(_ groupId: String, uid: String)
    func rotateJoinSecret(_ groupId: String, joinHash: String)
    func deleteGroup(_ groupId: String)
    /// This phone sent changes to the Drive group: wake the other members' phones.
    func groupChanged(_ groupId: String)
    /// This phone sent changes to the personal Drive space: wake this login's other phones.
    func accountChanged()
    /// This phone's push address for the personal space and for each Drive group it holds. For each
    /// group it first proves the membership again (create for the owner, join for a member), so a
    /// group made while the relay was down still gets on the relay.
    func registerDevice(account: Bool, groups: [RelayGroupProof])
}

/// What a phone sends to put itself on a Drive group's relay list.
struct RelayGroupProof: Equatable {
    let groupId: String
    /// This login owns the group: it sends `createRelayGroup`, else `joinRelayGroup`.
    let isOwner: Bool
    /// `GroupDriveCrypto.joinSecret(groupKey:)` of the group's current key.
    let joinSecret: String
}

/// A push from the relay, read from `didReceiveRemoteNotification`.
enum GroupWake: Equatable {
    case group(String)
    case account

    init?(userInfo: [AnyHashable: Any]) {
        switch userInfo["type"] as? String {
        case "group-wake":
            guard let id = userInfo["g"] as? String, !id.isEmpty else { return nil }
            self = .group(id)
        case "account-wake":
            self = .account
        default:
            return nil
        }
    }
}

final class GroupWakeRelay: GroupWakeRelaying {
    static let shared = GroupWakeRelay()
    static let region = "us-central1"

    private let queue = DispatchQueue(label: "nituva.wake-relay", qos: .utility)
    private let session: URLSession
    private let defaults: UserDefaults
    private static let registeredKey = "groups.relay.registered.v1"

    init(session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
    }

    // MARK: - GroupWakeRelaying

    func createGroup(_ groupId: String, joinHash: String) { call("createRelayGroup", ["groupId": groupId, "joinHash": joinHash], thenRegister: true) }
    func joinGroup(_ groupId: String, joinSecret: String) { call("joinRelayGroup", ["groupId": groupId, "joinSecret": joinSecret], thenRegister: true) }
    func leaveGroup(_ groupId: String) { call("leaveRelayGroup", ["groupId": groupId]) }
    func removeMember(_ groupId: String, uid: String) { call("removeRelayMember", ["groupId": groupId, "uid": uid]) }
    func rotateJoinSecret(_ groupId: String, joinHash: String) { call("rotateJoinSecret", ["groupId": groupId, "joinHash": joinHash]) }
    func deleteGroup(_ groupId: String) { call("deleteRelayGroup", ["groupId": groupId]) }

    func groupChanged(_ groupId: String) {
        withToken { token in self.call("groupChanged", ["groupId": groupId, "token": token ?? ""]) }
    }

    func accountChanged() {
        withToken { token in self.call("accountChanged", ["token": token ?? ""]) }
    }

    func registerDevice(account: Bool, groups: [RelayGroupProof]) {
        withToken { token in
            guard let token, !token.isEmpty else { return }
            // Only when something changed: the token, the groups, or the personal Drive switch.
            let ids = groups.map { "\($0.groupId):\($0.isOwner ? "o" : "m")" }.sorted()
            let stamp = "\(token)|\(account)|\(ids.joined(separator: ","))"
            guard self.defaults.string(forKey: Self.registeredKey) != stamp else { return }
            let all = DispatchGroup()
            let lock = NSLock()
            var allOK = true
            func done(_ ok: Bool) { lock.withLock { allOK = allOK && ok }; all.leave() }
            if account {
                all.enter()
                self.call("registerAccountDevice", ["token": token, "platform": "ios"], done: done)
            }
            for group in groups {
                all.enter()
                // Create and join are safe to send again: the server keeps the members it has.
                let proof: (String, [String: Any]) = group.isOwner
                    ? ("createRelayGroup", ["groupId": group.groupId,
                                            "joinHash": GroupDriveCrypto.joinHash(secret: group.joinSecret)])
                    : ("joinRelayGroup", ["groupId": group.groupId, "joinSecret": group.joinSecret])
                self.call(proof.0, proof.1) { ok in
                    guard ok else { return done(false) }
                    self.call("registerGroupDevice",
                              ["groupId": group.groupId, "token": token, "platform": "ios"], done: done)
                }
            }
            // The stamp only after every call got a 200: a failed call is sent again next time.
            all.notify(queue: self.queue) {
                if lock.withLock({ allOK }) { self.defaults.set(stamp, forKey: Self.registeredKey) }
            }
        }
    }

    /// A new FCM token: register again on the next chance.
    func tokenChanged() { defaults.removeObject(forKey: Self.registeredKey) }

    // MARK: - Calls

    private func withToken(_ work: @escaping (String?) -> Void) {
        guard FirebaseApp.app() != nil else { return }
        // Held from here to the start of the call, which takes its own (`SendHold`).
        let release = SendHold.take("Nituva wake")
        Messaging.messaging().token { [queue] token, _ in
            queue.async {
                work(token)
                release()
            }
        }
    }

    private func endpoint(_ name: String) -> URL? {
        guard let project = FirebaseApp.app()?.options.projectID else { return nil }
        return URL(string: "https://\(Self.region)-\(project).cloudfunctions.net/\(name)")
    }

    private func call(_ name: String, _ data: [String: Any], thenRegister: Bool = false,
                      done: ((Bool) -> Void)? = nil) {
        let release = SendHold.take("Nituva wake")
        let finish: (Bool) -> Void = { ok in
            done?(ok)
            release()
        }
        queue.async {
            guard let user = Auth.auth().currentUser, let url = self.endpoint(name) else { finish(false); return }
            user.getIDToken { idToken, error in
                guard let idToken, error == nil else {
                    logWarning("[Relay] \(name): no sign-in token")
                    finish(false)
                    return
                }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 20
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
                request.httpBody = try? JSONSerialization.data(withJSONObject: ["data": data])
                self.session.dataTask(with: request) { _, response, error in
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if let error {
                        logWarning("[Relay] \(name) failed: \(error.localizedDescription)")
                        finish(false)
                        return
                    }
                    if code != 200 { logWarning("[Relay] \(name) answered \(code)"); finish(false); return }
                    if thenRegister { self.queue.async { self.tokenChanged() } }
                    finish(true)
                }.resume()
            }
        }
    }
}

/// No relay (tests, the demo).
final class NoWakeRelay: GroupWakeRelaying {
    func createGroup(_ groupId: String, joinHash: String) {}
    func joinGroup(_ groupId: String, joinSecret: String) {}
    func leaveGroup(_ groupId: String) {}
    func removeMember(_ groupId: String, uid: String) {}
    func rotateJoinSecret(_ groupId: String, joinHash: String) {}
    func deleteGroup(_ groupId: String) {}
    func groupChanged(_ groupId: String) {}
    func accountChanged() {}
    func registerDevice(account: Bool, groups: [RelayGroupProof]) {}
}
