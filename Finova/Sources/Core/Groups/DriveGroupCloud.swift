//
//  DriveGroupCloud.swift
//  Finova
//
//  The cloud of one family group on Google Drive (docs/family-groups-plan.md section 1, Drive A).
//  Only the transport differs from an iCloud group: `GroupGuardedCloud`, `GroupChangeGuard`,
//  `GroupRules`, the notices and the change log are the same.
//
//  - The group is a normal Drive folder ("Nituva – <group>") made by the owner with scope
//    `drive`, shared by e-mail with each member (writer; reader for View only, layer 3).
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
    /// Their Google email, when Google tells it (to the folder's owner).
    var email: String?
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
    /// Makes the group's folder and slot files in this account's Drive; returns their place
    /// (`DriveSlotPlace`). Every `folderId` below is such a place, or the folder id of an older group.
    func createFolder(name: String, groupId: String) throws -> String
    /// Makes the two files of one limited person's part (`FamilyDriveParts`): the owner's, and a free one.
    /// Never listed by `groupFolders`.
    func createPart(name: String, groupId: String) throws -> String
    /// The slot files themselves: the owner's file of a part is written as a whole.
    func slotStore(_ folderId: String) throws -> DriveSlotStore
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
    /// The files of this group that the person must still choose in Google's list.
    func filesToPick(_ folderId: String) throws -> [String]
    /// The person chose all of them.
    func notePicked(_ folderId: String) throws
    /// The place to put in a new invite.
    func currentPlace(_ folderId: String) throws -> String
}

extension DriveGroupBackend {
    func createPart(name: String, groupId: String) throws -> String { throw DriveSlotError.noSlot }
    func slotStore(_ folderId: String) throws -> DriveSlotStore { throw DriveSlotError.noSlot }
    func filesToPick(_ folderId: String) throws -> [String] { DriveSlotPlace(text: folderId)?.slots ?? [] }
    func notePicked(_ folderId: String) throws {}
    func currentPlace(_ folderId: String) throws -> String { folderId }
}

/// The small form of a change file: the byte 1, then raw DEFLATE (RFC 1951). A plain change file
/// starts with "{", so both forms are read. A slot is sent again as a whole with every change, so its
/// size counts. The same bytes as Android `GroupDrivePacking`.
enum GroupDrivePacking {
    private static let mark: UInt8 = 1

    static func pack(_ plain: Data) throws -> Data {
        guard !plain.isEmpty else { return plain }
        return try Data([mark]) + ((plain as NSData).compressed(using: .zlib) as Data)
    }

    static func unpack(_ data: Data) throws -> Data {
        guard data.first == mark else { return data }
        do {
            let plain = try (Data(data.dropFirst()) as NSData).decompressed(using: .zlib) as Data
            guard !plain.isEmpty || data.count > 1 else { throw DriveSyncError.badFile("packed changes") }
            return plain
        } catch {
            throw DriveSyncError.badFile("packed changes")
        }
    }
}

/// The change files of a group folder, sealed with the group key on the way out and opened on the
/// way in. List and delete pass through.
final class SealedDriveFolder: DriveBatchAPI {
    private let inner: DriveAPI
    private let groupId: String
    private let keys: () -> GroupKeyChain?
    /// Make the data small before it is sealed. Only in slot files: apps before them can not read it.
    private let packs: Bool

    init(inner: DriveAPI, groupId: String, packs: Bool = false, keys: @escaping () -> GroupKeyChain?) {
        self.inner = inner
        self.groupId = groupId
        self.keys = keys
        self.packs = packs
    }

    func list(properties: [String: String]) throws -> [DriveFile] { try inner.list(properties: properties) }

    func download(id: String) throws -> Data {
        let sealed = try inner.download(id: id)
        guard let chain = keys() else { throw GroupDriveCryptoError.missingKey(epoch: GroupDriveCrypto.epoch(of: sealed) ?? 0) }
        return try GroupDrivePacking.unpack(GroupDriveCrypto.open(sealed, keys: chain.keys, groupId: groupId))
    }

    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        try inner.create(name: name, properties: properties, data: seal(data))
    }

    func create(_ files: [DriveNewFile]) throws {
        let sealed = try files.map { DriveNewFile(name: $0.name, properties: $0.properties, data: try seal($0.data)) }
        if let together = inner as? DriveBatchAPI { return try together.create(sealed) }
        for file in sealed { _ = try inner.create(name: file.name, properties: file.properties, data: file.data) }
    }

    private func seal(_ data: Data) throws -> Data {
        guard let chain = keys(), let key = chain.currentKey else { throw GroupDriveCryptoError.missingKey(epoch: 0) }
        return try GroupDriveCrypto.seal(packs ? GroupDrivePacking.pack(data) : data, key: key, epoch: chain.current, groupId: groupId)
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
        let sealed = SealedDriveFolder(inner: files, groupId: groupId, packs: target.isSlots, keys: { keys.load(groupId: groupId) })
        inner = DriveSyncCloud(api: sealed, space: Self.space(groupId: groupId), device: device, seqStore: seqStore)
    }

    // MARK: - GroupZoneCloud

    var zoneWasDeleted: Bool { deleted }
    func clearFlags() { deleted = false }

    func beginRun() {
        (files as? DriveRESTClient)?.beginRun(shouldKeepWaiting: { true })
        (files as? SlotDriveFolder)?.onBeginRun?()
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
        if let slots = files as? SlotDriveFolder {
            // A View only member can not write; the next run tries again after any other failure.
            do { try slots.repair() } catch { logWarning("[Groups] Slot check of \(target.groupId.prefix(8)) waits: \(error)") }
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
        try writeKeyFile(chain, groupId: target.groupId, folder: folder, backend: backend)
        keys.save(chain, groupId: target.groupId)
        return chain
    }

    /// The key file of the newest key, for the phones that sync with `folder`.
    static func writeKeyFile(_ chain: GroupKeyChain, groupId: String, folder: String, backend: DriveGroupBackend) throws {
        let epoch = chain.current
        let body = try GroupDriveCrypto.keyFile(chain: chain, epoch: epoch, groupId: groupId)
        let space = space(groupId: groupId)
        _ = try backend.files(in: folder).create(
            name: "\(space).key.\(String(format: "%06d", epoch)).json",
            properties: ["space": space, "kind": keyKind, "epoch": String(epoch)], data: body)
    }
}

// MARK: - Google Drive web calls

/// Folder, file and sharing calls of Drive groups (Drive v3, scope `drive.file`).
final class DriveGroupRESTBackend: DriveGroupBackend, @unchecked Sendable {
    static let folderMime = "application/vnd.google-apps.folder"
    private let client = DriveRESTClient(location: .folder("root"))
    private let lock = NSLock()
    /// The Google user the cached id belongs to: another account on this phone has another id.
    private var cachedPermissionId: (user: String?, id: String)?
    private let access = DriveSlotAccess()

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
        let user = DriveRESTClient.googleUserId
        if let cached = lock.withLock({ cachedPermissionId }), cached.user == user { return cached.id }
        let answer = object(try call("GET", "about", query: [URLQueryItem(name: "fields", value: "user(permissionId)")]))
        guard let id = (answer["user"] as? [String: Any])?["permissionId"] as? String else { throw DriveSyncError.notConnected }
        lock.withLock { cachedPermissionId = (user, id) }
        return id
    }

    func createFolder(name: String, groupId: String) throws -> String {
        try makeFiles(name: name, groupId: groupId, mark: "nituvaGroup", kind: "slot", count: DriveSlotPlace.slotCount)
    }

    func createPart(name: String, groupId: String) throws -> String {
        try makeFiles(name: name, groupId: groupId, mark: "nituvaPart", kind: "part", count: DriveSlotPlace.partSlots)
    }

    private func makeFiles(name: String, groupId: String, mark: String, kind: String, count: Int) throws -> String {
        let me = try myPermissionId()
        let folder = try make(["name": name, "mimeType": Self.folderMime, "appProperties": [mark: "1", "groupId": groupId]])
        do {
            // The owner has the first slot. The others wait, free, until the owner shares the group.
            let slots = try Array(0..<count).concurrentMap { index in
                try make(["name": "Nituva \(index + 1)", "mimeType": "application/json", "parents": [folder],
                          "appProperties": ["kind": kind, "nituvaSlot": String(index + 1), "groupId": groupId, "folder": folder,
                                            DriveSlotRESTStore.personKey: index == 0 ? me : ""]])
            }
            let place = DriveSlotPlace(folder: folder, slots: slots)
            // An empty first version: a slot always has one, written by the owner.
            let store = slotStore(place)
            _ = try slots.concurrentMap { try store.write(slot: $0, data: Data()) }
            access.noteOpened(folder, me: me)
            return place.text
        } catch {
            try? trashFolder(folder)  // half a group is of no use
            throw error
        }
    }

    private func make(_ json: [String: Any]) throws -> String {
        let answer = object(try call("POST", "files", query: [URLQueryItem(name: "fields", value: "id")], json: json))
        guard let id = answer["id"] as? String else { throw DriveSyncError.badFile("group file") }
        return id
    }

    private func slotStore(_ place: DriveSlotPlace) -> DriveSlotRESTStore {
        DriveSlotRESTStore(ids: place.slots) { [client] in try client.send($0) }
    }

    func slotStore(_ folderId: String) throws -> DriveSlotStore {
        guard let place = DriveSlotPlace(text: folderId) else { throw DriveSlotError.noSlot }
        return slotStore(place)
    }

    func folderOwner(_ folderId: String) throws -> String? {
        guard let place = DriveSlotPlace(text: folderId) else {
            if let owner = try fileOwner(folderId) { return owner }
            // Without the whole-Drive access a member never sees an older group's folder: not "gone".
            if !DriveRESTClient.hasFullDrive { throw DriveSlotError.oldGroup }
            return nil
        }
        // A member can not open the folder; the slots tell the same.
        return try access.owner(place.slots.concurrentMap(fileOwner), folder: place.folder, me: myPermissionId(),
                                fullDrive: DriveRESTClient.hasFullDrive)
    }

    /// The files this person must still choose, the owner's file first.
    func filesToPick(_ folderId: String) throws -> [String] {
        guard let place = DriveSlotPlace(text: folderId) else { return [] }
        // An older login opens everything without a pick: it must choose all of them.
        if DriveRESTClient.hasFullDrive { return try allSlots(place) }
        let closed = try closedFiles(place.slots)
        return try closed.isEmpty ? closedFiles(allSlots(place)) : closed
    }

    private func closedFiles(_ ids: [String]) throws -> [String] {
        let owners = try ids.concurrentMap(fileOwner)
        return zip(ids, owners).filter { $0.1 == nil }.map(\.0)
    }

    func notePicked(_ folderId: String) throws {
        guard let place = DriveSlotPlace(text: folderId) else { return }
        access.noteOpened(place.folder, me: try myPermissionId())
    }

    /// The group's place for a new invite: with the slots added later.
    func currentPlace(_ folderId: String) throws -> String {
        guard let place = DriveSlotPlace(text: folderId) else { return folderId }
        return DriveSlotPlace(folder: place.folder, slots: try allSlots(place)).text
    }

    private func allSlots(_ place: DriveSlotPlace) throws -> [String] {
        guard let first = place.slots.first else { return [] }
        do {
            let more = DriveSlotRESTStore.more(try properties(first))
            return place.slots + more.filter { !place.slots.contains($0) }
        } catch DriveSyncError.http(404, _) {
            return place.slots  // the owner's file is not picked yet
        }
    }

    private func properties(_ id: String) throws -> [String: String] {
        object(try call("GET", "files/\(id)", query: [URLQueryItem(name: "fields", value: "appProperties")]))["appProperties"]
            as? [String: String] ?? [:]
    }

    private func fileOwner(_ id: String) throws -> String? {
        do {
            let answer = object(try call("GET", "files/\(id)",
                                         query: [URLQueryItem(name: "fields", value: "id,trashed,owners(permissionId)")]))
            if answer["trashed"] as? Bool == true { return nil }
            return ((answer["owners"] as? [[String: Any]])?.first?["permissionId"] as? String) ?? ""
        } catch DriveSyncError.http(let code, _) where code == 403 || code == 404 {
            return nil
        }
    }

    func groupFolders() throws -> [DriveGroupFolder] {
        var older: [DriveGroupFolder] = []
        var slots: [String: [(number: Int, id: String)]] = [:]
        var about: [String: (groupId: String, owner: String?)] = [:]
        let folderQuery = "mimeType = '\(Self.folderMime)' and appProperties has { key='nituvaGroup' and value='1' } and trashed = false"
        for file in try search(folderQuery) {
            guard let id = file["id"] as? String, let groupId = Self.property("groupId", file) else { continue }
            older.append(DriveGroupFolder(folderId: id, groupId: groupId, ownerId: Self.owner(file)))
        }
        for file in try search("appProperties has { key='kind' and value='slot' } and trashed = false") {
            guard let id = file["id"] as? String, let groupId = Self.property("groupId", file),
                  let number = Self.property("nituvaSlot", file).flatMap(Int.init),
                  let folder = Self.property("folder", file) else { continue }
            slots[folder, default: []].append((number, id))
            about[folder] = (groupId, Self.owner(file))
        }
        // Slots added later (`kind` = later) are found through the owner's slot, not here.
        // Google's search can be late: a group counts only when all of its slots are there.
        let complete = slots.filter { Set($0.value.map(\.number)).count == DriveSlotPlace.slotCount && $0.value.count == DriveSlotPlace.slotCount }
        let found = complete.map { folder, files in
            DriveGroupFolder(folderId: DriveSlotPlace(folder: folder, slots: files.sorted { $0.number < $1.number }.map(\.id)).text,
                             groupId: about[folder]!.groupId, ownerId: about[folder]!.owner)
        }
        // Never a slot group as if it were an older one: its folder has slots.
        return older.filter { slots[$0.folderId] == nil && !isSlotFolder($0.folderId) } + found
    }

    /// A slot group whose slots the search does not show yet. A failure counts as yes: the group then
    /// waits for the next look.
    private func isSlotFolder(_ id: String) -> Bool {
        guard let children = try? search("'\(DriveRESTClient.quote(id))' in parents and trashed = false") else { return true }
        return children.contains { Self.property("nituvaSlot", $0) != nil } || children.isEmpty
    }

    private static func property(_ key: String, _ file: [String: Any]) -> String? {
        (file["appProperties"] as? [String: String])?[key]
    }

    private static func owner(_ file: [String: Any]) -> String? {
        (file["owners"] as? [[String: Any]])?.first?["permissionId"] as? String
    }

    private func search(_ q: String) throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        var pageToken: String?
        repeat {
            var query = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "spaces", value: "drive"),
                         URLQueryItem(name: "fields", value: "nextPageToken,files(id,appProperties,owners(permissionId))")]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let answer = object(try call("GET", "files", query: query))
            out += answer["files"] as? [[String: Any]] ?? []
            pageToken = answer["nextPageToken"] as? String
        } while pageToken != nil
        return out
    }

    func share(folderId: String, email: String, role: DriveShareRole) throws -> String {
        let folder = DriveSlotPlace.folderId(folderId)
        let answer = object(try call("POST", "files/\(folder)/permissions",
                                     query: [URLQueryItem(name: "sendNotificationEmail", value: "false"),
                                             URLQueryItem(name: "fields", value: "id")],
                                     json: ["type": "user", "role": role.rawValue, "emailAddress": email]))
        guard let id = answer["id"] as? String else { throw DriveSyncError.badFile("permission") }
        if let place = DriveSlotPlace(text: folderId) {
            do {
                guard try permissions(folderId: folderId).count <= DriveSlotPlace.slotCount else { throw DriveSlotError.full }
                try giveSlot(place, to: id)
            } catch {
                // No file for this person: they must not keep access to the folder either.
                try? removePermission(folderId: folderId, permissionId: id)
                throw error
            }
        }
        return id
    }

    /// Writes the person on a free slot, once. A person who comes back keeps the slot they had. A
    /// removed person's slot keeps their changes, so when none is free the group gets one more.
    private func giveSlot(_ place: DriveSlotPlace, to person: String) throws {
        let ids = try allSlots(place)
        let files = try ids.concurrentMap { ($0, try properties($0)) }
        if files.contains(where: { $0.1[DriveSlotRESTStore.personKey] == person }) { return }
        if let free = files.first(where: { ($0.1[DriveSlotRESTStore.personKey] ?? "").isEmpty }) {
            _ = try call("PATCH", "files/\(free.0)", json: ["appProperties": [DriveSlotRESTStore.personKey: person]])
            return
        }
        let number = ids.count + 1
        let slot = try make(["name": "Nituva \(number)", "mimeType": "application/json", "parents": [place.folder],
                             "appProperties": ["kind": "later", DriveSlotRESTStore.personKey: person]])
        _ = try slotStore(place).write(slot: slot, data: Data())
        _ = try call("PATCH", "files/\(place.slots[0])",
                     json: ["appProperties": ["\(DriveSlotRESTStore.moreKey)\(number)": slot]])
    }

    func permissions(folderId: String) throws -> [DriveFolderPermission] {
        let answer = object(try call("GET", "files/\(DriveSlotPlace.folderId(folderId))/permissions",
                                     query: [URLQueryItem(name: "fields", value: "permissions(id,role,emailAddress)")]))
        return (answer["permissions"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String, let role = item["role"] as? String else { return nil }
            return DriveFolderPermission(id: id, role: role, email: item["emailAddress"] as? String)
        }
    }

    func setRole(folderId: String, permissionId: String, role: DriveShareRole) throws {
        _ = try call("PATCH", "files/\(DriveSlotPlace.folderId(folderId))/permissions/\(permissionId)", json: ["role": role.rawValue])
    }

    func removePermission(folderId: String, permissionId: String) throws {
        do {
            _ = try call("DELETE", "files/\(DriveSlotPlace.folderId(folderId))/permissions/\(permissionId)")
        } catch DriveSyncError.http(404, _) {
            return  // already gone
        }
    }

    func trashFolder(_ folderId: String) throws {
        do {
            _ = try call("PATCH", "files/\(DriveSlotPlace.folderId(folderId))", json: ["trashed": true])
        } catch DriveSyncError.http(404, _) {
            return
        }
    }

    func files(in folderId: String) -> DriveAPI {
        guard let place = DriveSlotPlace(text: folderId) else { return DriveRESTClient(location: .folder(folderId)) }
        let client = DriveRESTClient(location: .folder(place.folder))
        let store = DriveSlotRESTStore(ids: place.slots) { try client.send($0) }
        store.onLaterSlotClosed = { [access] in access.setNeedsPick($0, place.folder) }
        let files = SlotDriveFolder(store: store,
                                    me: { [self] in try myPermissionId() },
                                    journal: { DriveSlotFileJournal(name: "\(place.folder)-\($0)") })
        files.onBeginRun = { client.beginRun(shouldKeepWaiting: { true }) }
        return files
    }
}
