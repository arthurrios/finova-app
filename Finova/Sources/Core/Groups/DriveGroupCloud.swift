//
//  DriveGroupCloud.swift
//  Finova
//
//  The cloud of one family group on Google Drive (docs/family-groups-plan.md section 1, Drive A).
//  Only the transport differs from an iCloud group: `GroupGuardedCloud`, `GroupChangeGuard`,
//  `GroupRules`, the notices and the change log are the same.
//
//  - The group is a normal Drive folder ("Nituva – <group>") made by the owner with scope
//    `drive.file`, shared by e-mail with each member (writer; reader for View only, layer 3).
//  - Inside, the same files as personal Drive sync (`DriveSyncCloud`): each device writes only its
//    own numbered change files, never edits one. Space = `group-<groupId>`.
//  - Every change file is sealed with the group key (`GroupDriveCrypto`). Key files (`kind = key`)
//    count only when the folder owner made them (Google's owner stamp).
//  - Join proof: Google stamps each file with its owner (`owners[].permissionId`). That is the
//    change's `savedBy`, as CloudKit's `lastModifiedUserRecordID` is for an iCloud group.
//  - The folder is gone (deleted by the owner, or this login was removed: Google answers 404) →
//    `zoneWasDeleted`, and `GroupSyncController` removes the group from this device only. A network
//    error is NOT "gone": the run fails and tries again later.
//

import Foundation

/// A group folder this app can see (owned, or picked by the user).
struct DriveGroupFolder: Equatable {
    let folderId: String
    let groupId: String
    let ownerId: String?
}

/// One person's access to a group folder.
struct DriveFolderPermission: Equatable {
    /// Google's permission id of the person (the same as their `about.user.permissionId`).
    let id: String
    let role: String
}

enum DriveShareRole: String {
    case writer
    case reader
}

/// What Drive groups need from Google beyond the files of one folder. The app uses
/// `DriveGroupRESTBackend`; tests use a fake shared Drive.
protocol DriveGroupBackend: AnyObject {
    /// This Google account's permission id (the `cloud_id` of its member rows).
    func myPermissionId() throws -> String
    /// Makes the group's folder in this account's Drive; returns its id.
    func createFolder(name: String, groupId: String) throws -> String
    /// The folder's owner (Google permission id), or nil when the folder is gone for this account
    /// (deleted, trashed, or no access any more). Throws on any other failure.
    func folderOwner(_ folderId: String) throws -> String?
    /// Every group folder the app can see (a second phone of the same person finds its groups).
    func groupFolders() throws -> [DriveGroupFolder]
    /// Gives `email` access; returns the new permission id.
    @discardableResult
    func share(folderId: String, email: String, role: DriveShareRole) throws -> String
    func permissions(folderId: String) throws -> [DriveFolderPermission]
    func setRole(folderId: String, permissionId: String, role: DriveShareRole) throws
    func removePermission(folderId: String, permissionId: String) throws
    func trashFolder(_ folderId: String) throws
    /// The files of one folder.
    func files(in folderId: String) -> DriveAPI
}

/// The change files of a group folder, sealed with the group key on the way out and opened on the
/// way in. List and delete pass through.
final class SealedDriveFolder: DriveAPI {
    private let inner: DriveAPI
    private let groupId: String
    private let keys: () -> GroupKeyChain?

    init(inner: DriveAPI, groupId: String, keys: @escaping () -> GroupKeyChain?) {
        self.inner = inner
        self.groupId = groupId
        self.keys = keys
    }

    func list(properties: [String: String]) throws -> [DriveFile] { try inner.list(properties: properties) }

    func download(id: String) throws -> Data {
        let sealed = try inner.download(id: id)
        guard let chain = keys() else { throw GroupDriveCryptoError.missingKey(epoch: GroupDriveCrypto.epoch(of: sealed) ?? 0) }
        return try GroupDriveCrypto.open(sealed, keys: chain.keys, groupId: groupId)
    }

    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        guard let chain = keys(), let key = chain.currentKey else { throw GroupDriveCryptoError.missingKey(epoch: 0) }
        let sealed = try GroupDriveCrypto.seal(data, key: key, epoch: chain.current, groupId: groupId)
        return try inner.create(name: name, properties: properties, data: sealed)
    }

    func delete(id: String) throws { try inner.delete(id: id) }
}

final class DriveGroupCloud: GroupZoneCloud {
    let target: GroupZoneTarget
    private let backend: DriveGroupBackend
    private let keyStore: GroupKeyStore
    private let files: DriveAPI
    private let inner: DriveSyncCloud
    private var deleted = false

    static func space(groupId: String) -> String { "group-\(groupId)" }

    init(target: GroupZoneTarget, backend: DriveGroupBackend, keys: GroupKeyStore, device: String,
         seqStore: DriveSeqStore?) {
        precondition(target.isDrive, "not a Drive group")
        self.target = target
        self.backend = backend
        keyStore = keys
        files = backend.files(in: target.driveFolderId ?? "")
        let groupId = target.groupId
        let sealed = SealedDriveFolder(inner: files, groupId: groupId, keys: { keys.load(groupId: groupId) })
        inner = DriveSyncCloud(api: sealed, space: Self.space(groupId: groupId), device: device, seqStore: seqStore)
    }

    // MARK: - GroupZoneCloud

    var zoneWasDeleted: Bool { deleted }
    func clearFlags() { deleted = false }

    func beginRun() {
        (files as? DriveRESTClient)?.beginRun(shouldKeepWaiting: { true })
    }

    /// Groups have no owner marker (`GroupGuardedCloud` never asks).
    func accountMarker() throws -> String? { nil }
    func claim(account: String) throws {}

    func push(_ changes: [SyncChange], from device: String) throws {
        guard !deleted else { return }
        try inner.push(changes, from: device)
    }

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        guard let folder = target.driveFolderId, let owner = try backend.folderOwner(folder) else {
            logWarning("[Groups] Drive folder of \(target.groupId.prefix(8)) is gone for this account")
            deleted = true
            return SyncPullPage(changes: [], nextToken: token ?? DriveSyncCloud.encodeToken([:]), hasMore: false)
        }
        try refreshKeys(folderOwner: owner)
        return try inner.pull(after: token, limit: limit)
    }

    // MARK: - Keys

    static let keyKind = "key"

    /// Reads the key files the folder owner wrote and adds the keys this phone did not have.
    func refreshKeys(folderOwner: String) throws {
        let space = Self.space(groupId: target.groupId)
        let listed = try files.list(properties: ["space": space, "kind": Self.keyKind])
            .filter { $0.ownerId == folderOwner }
        guard var chain = keyStore.load(groupId: target.groupId), !listed.isEmpty else { return }
        let unknown = listed.filter { file in
            guard let epoch = file.appProperties?["epoch"].flatMap(Int.init) else { return false }
            return chain.keys[epoch] == nil || (0..<epoch).contains { chain.keys[$0] == nil }
        }
        guard !unknown.isEmpty else { return }
        let bodies = unknown.compactMap { file -> GroupDriveCrypto.KeyFileBody? in
            guard let data = try? files.download(id: file.id) else { return nil }
            return try? JSONDecoder().decode(GroupDriveCrypto.KeyFileBody.self, from: data)
        }
        if GroupDriveCrypto.absorb(bodies, into: &chain, groupId: target.groupId) {
            keyStore.save(chain, groupId: target.groupId)
            logInfo("[Groups] \(target.groupId.prefix(8)): group key now at epoch \(chain.current)")
        }
    }

    /// Owner only: a new key for the files from now on (a member was removed). The key file goes
    /// first; the keychain keeps the new key only once the file is written.
    @discardableResult
    static func rotateKey(target: GroupZoneTarget, backend: DriveGroupBackend, keys: GroupKeyStore) throws -> GroupKeyChain {
        guard var chain = keys.load(groupId: target.groupId), let folder = target.driveFolderId else {
            throw GroupDriveCryptoError.missingKey(epoch: 0)
        }
        let epoch = chain.current + 1
        chain.add(GroupDriveCrypto.newKey(), epoch: epoch)
        let body = try GroupDriveCrypto.keyFile(chain: chain, epoch: epoch, groupId: target.groupId)
        let space = space(groupId: target.groupId)
        _ = try backend.files(in: folder).create(
            name: "\(space).key.\(String(format: "%06d", epoch)).json",
            properties: ["space": space, "kind": keyKind, "epoch": String(epoch)], data: body)
        keys.save(chain, groupId: target.groupId)
        return chain
    }
}

// MARK: - Google Drive web calls

/// Folder and sharing calls of Drive groups (Drive v3, scope `drive.file`).
final class DriveGroupRESTBackend: DriveGroupBackend, @unchecked Sendable {
    static let folderMime = "application/vnd.google-apps.folder"
    private let client = DriveRESTClient(location: .folder("root"))
    private let lock = NSLock()
    private var cachedPermissionId: String?

    private func call(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Any? = nil) throws -> Data {
        var parts = URLComponents(string: "https://www.googleapis.com/drive/v3/\(path)")!
        parts.queryItems = query.isEmpty ? nil : query
        let url = parts.url!
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0) }
        return try client.send { token in
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            return request
        }
    }

    private func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func myPermissionId() throws -> String {
        if let cached = lock.withLock({ cachedPermissionId }) { return cached }
        let answer = object(try call("GET", "about", query: [URLQueryItem(name: "fields", value: "user(permissionId)")]))
        guard let id = (answer["user"] as? [String: Any])?["permissionId"] as? String else { throw DriveSyncError.notConnected }
        lock.withLock { cachedPermissionId = id }
        return id
    }

    func createFolder(name: String, groupId: String) throws -> String {
        let answer = object(try call("POST", "files", query: [URLQueryItem(name: "fields", value: "id")], json: [
            "name": name, "mimeType": Self.folderMime,
            "appProperties": ["nituvaGroup": "1", "groupId": groupId],
        ]))
        guard let id = answer["id"] as? String else { throw DriveSyncError.badFile("folder") }
        return id
    }

    func folderOwner(_ folderId: String) throws -> String? {
        do {
            let answer = object(try call("GET", "files/\(folderId)",
                                         query: [URLQueryItem(name: "fields", value: "id,trashed,owners(permissionId)")]))
            if answer["trashed"] as? Bool == true { return nil }
            return ((answer["owners"] as? [[String: Any]])?.first?["permissionId"] as? String) ?? ""
        } catch DriveSyncError.http(404, _) {
            return nil
        }
    }

    func groupFolders() throws -> [DriveGroupFolder] {
        let q = "mimeType = '\(Self.folderMime)' and appProperties has { key='nituvaGroup' and value='1' } and trashed = false"
        var out: [DriveGroupFolder] = []
        var pageToken: String?
        repeat {
            var query = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "spaces", value: "drive"),
                         URLQueryItem(name: "fields", value: "nextPageToken,files(id,appProperties,owners(permissionId))")]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let answer = object(try call("GET", "files", query: query))
            for file in answer["files"] as? [[String: Any]] ?? [] {
                guard let id = file["id"] as? String,
                      let groupId = (file["appProperties"] as? [String: String])?["groupId"] else { continue }
                let owner = (file["owners"] as? [[String: Any]])?.first?["permissionId"] as? String
                out.append(DriveGroupFolder(folderId: id, groupId: groupId, ownerId: owner))
            }
            pageToken = answer["nextPageToken"] as? String
        } while pageToken != nil
        return out
    }

    func share(folderId: String, email: String, role: DriveShareRole) throws -> String {
        let answer = object(try call("POST", "files/\(folderId)/permissions",
                                     query: [URLQueryItem(name: "sendNotificationEmail", value: "false"),
                                             URLQueryItem(name: "fields", value: "id")],
                                     json: ["type": "user", "role": role.rawValue, "emailAddress": email]))
        guard let id = answer["id"] as? String else { throw DriveSyncError.badFile("permission") }
        return id
    }

    func permissions(folderId: String) throws -> [DriveFolderPermission] {
        let answer = object(try call("GET", "files/\(folderId)/permissions",
                                     query: [URLQueryItem(name: "fields", value: "permissions(id,role)")]))
        return (answer["permissions"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String, let role = item["role"] as? String else { return nil }
            return DriveFolderPermission(id: id, role: role)
        }
    }

    func setRole(folderId: String, permissionId: String, role: DriveShareRole) throws {
        _ = try call("PATCH", "files/\(folderId)/permissions/\(permissionId)", json: ["role": role.rawValue])
    }

    func removePermission(folderId: String, permissionId: String) throws {
        do {
            _ = try call("DELETE", "files/\(folderId)/permissions/\(permissionId)")
        } catch DriveSyncError.http(404, _) {
            return  // already gone
        }
    }

    func trashFolder(_ folderId: String) throws {
        do {
            _ = try call("PATCH", "files/\(folderId)", json: ["trashed": true])
        } catch DriveSyncError.http(404, _) {
            return
        }
    }

    func files(in folderId: String) -> DriveAPI { DriveRESTClient(location: .folder(folderId)) }
}
