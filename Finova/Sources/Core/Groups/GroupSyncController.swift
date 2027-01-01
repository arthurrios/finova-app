//
//  GroupSyncController.swift
//  Finova
//
//  Syncs every family group this login reaches, one `SyncSession` per group, one after the other,
//  after the personal pass (`SyncController` calls `runAll` once at the end of a pass, and routes
//  shared-database pushes here). Each group is its own space: store =
//  `DatabaseSyncStore(space: .group(id))`, cloud = `GroupGuardedCloud` around the group's zone.
//  Personal rows are never read or written here.
//
//  - Hydration per group is the group store's `firstPullDone` (`isHydrated`).
//  - A group zone that is gone (owner deleted the group, or removed this login) is removed from
//    this device: backup, rows out with no tombstones (`GroupLocalStore.removeGroupLocally`).
//  - Owner's phones: refused fields are restamped (sent back), members' device lists are vouched
//    for, and the share follows the member rows (`applySharePermissions`).
//  - `onChanges` gets each run's `report.changed` and who made what (group activity notices, step 5).
//

import CloudKit
import Foundation

/// What the group sync needs from one group's cloud on top of `SyncCloud`.
protocol GroupZoneCloud: SyncCloud {
    /// The zone was deleted, or this login can no longer reach it.
    var zoneWasDeleted: Bool { get }
    func clearFlags()
    func beginRun()
    /// Takes rows out of the cloud for good (a limited person's part, `FamilyPartService`).
    func removeRows(_ keys: [SyncRowKey]) throws
    /// Called while a pull runs, with the rows received so far. Nil stops it.
    func reportFetched(_ tell: ((Int) -> Void)?)
}

extension GroupZoneCloud {
    func removeRows(_ keys: [SyncRowKey]) throws { throw GroupServiceError.noShare }
    func reportFetched(_ tell: ((Int) -> Void)?) {}
}

extension CloudKitSyncCloud: GroupZoneCloud {
    func reportFetched(_ tell: ((Int) -> Void)?) { onFetched = tell }
}

/// A zone whose first page was already read (`FamilyPartService.movePlace` looks before it moves), so the
/// move does not download the group twice.
private final class PrefetchedZone: GroupZoneCloud {
    private let inner: GroupZoneCloud
    private var page: SyncPullPage?

    init(_ inner: GroupZoneCloud, page: SyncPullPage) {
        self.inner = inner
        self.page = page
    }

    func pull(after token: String?, limit: Int) throws -> SyncPullPage {
        defer { page = nil }
        if token == nil, let page { return page }
        return try inner.pull(after: token, limit: limit)
    }

    func accountMarker() throws -> String? { try inner.accountMarker() }
    func claim(account: String) throws { try inner.claim(account: account) }
    func push(_ changes: [SyncChange], from device: String) throws { try inner.push(changes, from: device) }
    var zoneWasDeleted: Bool { inner.zoneWasDeleted }
    func clearFlags() { inner.clearFlags() }
    func beginRun() { inner.beginRun() }
    func removeRows(_ keys: [SyncRowKey]) throws { try inner.removeRows(keys) }
    func reportFetched(_ tell: ((Int) -> Void)?) { inner.reportFetched(tell) }
}

struct GroupSyncStatus: Equatable {
    var lastRun: Date?
    var lastStatus: SyncRunStatus?
    var lastError: String?
    /// The kind of the last failure (nil after a run that ended). `.offline` asks the network
    /// waiter (SyncNetworkWaiter) to run again when the internet comes back.
    var lastProblem: SyncCloudProblem?
    var hydrated = false
    var pulled = 0
    var sent = 0
    var refusedFields = 0
}

/// One group run's result for the activity callback.
struct GroupRunChanges {
    let groupId: String
    /// The login this run synced for (this phone's user).
    var account: String = ""
    let changed: Set<SyncRowKey>
    /// Member uid of the maker of each accepted change, where known.
    let makers: [SyncRowKey: String]
    /// True for the run that did the group's first full pull on this device (no notices then).
    let wasFirstPull: Bool
    /// Each changed row before the run (nil inside = no row yet) and after it. Empty on a first pull.
    var before: [SyncRowKey: SyncRowState?] = [:]
    var after: [SyncRowKey: SyncRowState] = [:]
}

final class GroupSyncController {
    static let defaultBackend: GroupCloudBackend = {
        #if DEBUG || DEMO
        // Screenshot demo on a simulator with no iCloud (`-GroupsDemo`, never in Release).
        if GroupsDemo.isOn { return GroupsDemo.backend }
        #endif
        #if DEMO
        return DemoNoICloudGroupBackend()
        #else
        return CloudKitGroupBackend()
        #endif
    }()
    /// Drive groups' Google calls. Nil in the demo (no Google there).
    static let defaultDriveBackend: DriveGroupBackend? = {
        #if DEBUG || DEMO
        if GroupsDemo.isOn { return nil }
        #endif
        return DriveGroupRESTBackend()
    }()
    static let defaultKeyStore: GroupKeyStore = {
        #if DEBUG || DEMO
        if GroupsDemo.isOn { return MemoryGroupKeyStore() }
        #endif
        return KeychainGroupKeyStore.shared
    }()
    static let defaultRelay: GroupWakeRelaying = {
        #if DEBUG || DEMO
        if GroupsDemo.isOn { return NoWakeRelay() }
        #endif
        return GroupWakeRelay.shared
    }()
    /// The relay of encrypted group notices (none in the groups demo).
    static let defaultNoticeSender: GroupNoticeSending = {
        #if DEBUG || DEMO
        if GroupsDemo.isOn { return NoGroupNoticeSender() }
        #endif
        return GroupNoticeSender.shared
    }()
    static let shared: GroupSyncController = {
        #if DEBUG || DEMO
        let controller = GroupsDemo.isOn ? GroupSyncController(makeCloud: GroupsDemo.cloud(for:))
            : GroupSyncController(relay: defaultRelay)
        #else
        let controller = GroupSyncController(relay: defaultRelay)
        #endif
        controller.onChanges = { GroupActivityNotifier.shared.handle($0) }
        controller.noticeSender = defaultNoticeSender
        controller.onProgress = { GroupSyncScreen.shared.handle($0) }
        controller.familyLedgers = { FamilyLedgerReader.ledgers(groupId: $0, account: $1, withBalance: $2) }
        controller.shownGroup = { ActiveSpace.shared.savedGroupId(for: $0) }
        controller.pushToken = { GroupNoticeData.savedPushToken() }
        controller.deviceKeys = KeychainGroupDeviceKeys.shared
        controller.profilePhoto = { ProfileImageManager.shared.imageData(for: $0) }
        controller.onDriveSent = { controller.relay.groupChanged($0) }
        controller.personalFiles = GroupWebAccess.personalFiles
        controller.onGroupRemoved = {
            GroupActivityNotifier.shared.groupGone(groupId: $0, name: $1, ownerUid: $2, account: $3)
            GroupNoticeShared.removeKey(groupId: $0)
        }
        return controller
    }()

    private let db: DBHelper
    private let backend: GroupCloudBackend?
    private let driveBackend: DriveGroupBackend?
    private let keys: GroupKeyStore
    let relay: GroupWakeRelaying
    /// Drive group actions the sync itself needs (folder permissions, adopting listed folders).
    private lazy var driveService = GroupDriveService(
        db: db, backend: { [driveBackend] in driveBackend }, keys: keys, relay: relay, backup: backup,
        runGroup: { [unowned self] in try self.run($0, account: $1) })
    /// iCloud group actions the sync itself needs (share permissions, the move to iCloud). Nil with no
    /// iCloud backend (tests of Drive alone).
    private lazy var icloudService: GroupCloudKitService? = backend.map { [unowned self] backend in
        GroupCloudKitService(db: db, backend: backend, backup: backup,
                             runGroup: { [unowned self] in try self.run($0, account: $1) },
                             drive: { [unowned self] in self.driveService })
    }
    /// Limited people's own parts of an iCloud group. Nil with no iCloud backend.
    private lazy var parts: FamilyPartService? = backend.map { [unowned self] backend in
        FamilyPartService(db: db, backend: backend, cloud: { [unowned self] in self.cloud($0) },
                          cloudIdentity: cloudIdentity, backup: backup, ledgers: familyLedgers)
    }
    /// The same for people who came in through Google Drive. Nil without Google.
    private lazy var driveParts: FamilyDriveParts? = driveBackend.map { [unowned self] google in
        FamilyDriveParts(db: db, google: google, keys: keys, ledgers: familyLedgers, onNewKey: { [relay] groupId, chain in
            guard let key = chain.currentKey else { return }
            relay.rotateJoinSecret(groupId, joinHash: GroupDriveCrypto.joinHash(secret: GroupDriveCrypto.joinSecret(groupKey: key)))
        })
    }
    /// A group's months as its owner sees them, for the amounts a limited person gets. Tests set their own.
    var familyLedgers: (_ groupId: String, _ account: String, _ withBalance: Bool) -> [String: FamilyLedger] = { _, _, _ in [:] }
    private let makeCloud: (GroupZoneTarget) -> GroupZoneCloud
    private let backup: (String) -> Bool
    private let cloudIdentity: () -> String?
    /// This login's Google permission id (the `cloud_id` of its member rows in Drive groups).
    private let driveIdentity: () -> String?
    private var lastDriveListed = Date.distantPast
    /// Google gave the family groups permission on this phone (no Google calls otherwise).
    private let driveConnected: () -> Bool
    /// The group runs, the service and the push path may come from different threads: one at a time.
    private let runLock = NSRecursiveLock()
    /// Only for `driveCopies`, which a screen reads while a run holds `runLock`.
    private let copyLock = NSLock()
    private var clouds: [GroupZoneTarget: GroupZoneCloud] = [:]
    private var statusByGroup: [String: GroupSyncStatus] = [:]
    private var lastListed = Date.distantPast
    /// The Drive copies of this login's iCloud groups (`GroupDriveCopy`), by group id.
    private var driveCopies: [String: GroupDriveCopy.State] = [:]
    private var copyProblems: [String: SyncCloudProblem] = [:]
    private var copySteps: [String: GroupDriveCopy.Step] = [:]
    /// How often the zone list is read from iCloud on a normal pass (a push or launch reads it at once).
    static let listInterval: TimeInterval = 300

    /// The steps of a run the person waits for (any thread): a group's first download, a move to another
    /// place, and the owner's Save (`runForSave`). `SyncController` shows them on the full sync screen.
    var onProgress: ((SyncProgress) -> Void)?
    /// How many of those are going on inside each other: only the outer one starts and ends the screen.
    private var progressDepth = 0

    /// Called after a group run that changed rows on this device (any thread).
    var onChanges: ((GroupRunChanges) -> Void)?
    /// The group this login's screens were on last, also when this phone no longer holds it.
    var shownGroup: (_ account: String) -> String? = { _ in nil }
    /// This phone's FCM push address, for the member row (`GroupNoticeData`). Only the app's
    /// `shared` controller reads the saved one; a test sets its own (the simulator may hold a real one).
    var pushToken: () -> String? = { nil }
    /// This phone's signing keys for group addresses (`GroupDeviceKeys`). Only `shared` uses the keychain.
    var deviceKeys: GroupDeviceKeyStore = MemoryGroupDeviceKeys()
    /// This login's profile photo file, shown to the other members (`GroupMemberPhotos`). Only `shared` has one.
    var profilePhoto: (_ account: String) -> Data? = { _ in nil }
    /// Where this phone keeps its per-group "Member alerts" switch (`GroupActivityNotifier`).
    var alertDefaults: UserDefaults = .standard
    /// Sends the encrypted notice for what this phone sent (`GroupNoticeSender`). Tests set a spy.
    var noticeSender: GroupNoticeSending = NoGroupNoticeSender()
    /// Called after a JOINED group was removed from this device because its zone is gone (the
    /// owner deleted it, or removed this login): group id, its name, the owner's uid, this login.
    var onGroupRemoved: ((String, String, String, String) -> Void)?
    /// This person's own app folder in Google Drive, for the website (`GroupWebAccess`). Only `shared` has one.
    var personalFiles: () -> DriveAPI? = { nil }
    /// Called after a run that sent changes to a Drive group (the wake-up relay tells the others).
    var onDriveSent: ((String) -> Void)?

    init(db: DBHelper = .shared, backend: GroupCloudBackend? = GroupSyncController.defaultBackend,
         backup: ((String) -> Bool)? = nil,
         cloudIdentity: (() -> String?)? = nil,
         driveBackend: DriveGroupBackend? = GroupSyncController.defaultDriveBackend,
         keys: GroupKeyStore = GroupSyncController.defaultKeyStore,
         driveIdentity: (() -> String?)? = nil,
         driveConnected: @escaping () -> Bool = { DriveRESTClient.groupsConnected },
         relay: GroupWakeRelaying = NoWakeRelay(),
         makeCloud: ((GroupZoneTarget) -> GroupZoneCloud)? = nil) {
        self.db = db
        self.backend = backend
        self.driveBackend = driveBackend
        self.keys = keys
        self.relay = relay
        self.driveConnected = driveConnected
        self.cloudIdentity = cloudIdentity ?? { try? backend?.currentUserRecordName() }
        self.driveIdentity = driveIdentity ?? { try? driveBackend?.myPermissionId() }
        self.backup = backup ?? { reason in
            BackupService.shared.createBackup(tag: reason, snapshot: { db.snapshotDatabase(tag: $0) }) != nil
        }
        self.makeCloud = makeCloud ?? { target in
            if target.isDrive, let driveBackend {
                let device = db.syncDeviceId
                return DriveGroupCloud(target: target, backend: driveBackend, keys: keys, device: device,
                                       seqStore: UserDefaultsDriveSeqStore(space: GroupDriveCopy.seqSpace(target, db: db), device: device))
            }
            #if DEMO
            return DemoNoICloudCloud()
            #else
            return CloudKitSyncCloud(systemFields: SyncSystemFieldsCache(db: db), scope: target.scope, zoneID: target.zoneID)
            #endif
        }
    }

    // MARK: - When groups run

    /// Family groups do not follow the personal sync switch, its clouds or the Plus gate: a group
    /// lives in iCloud by itself, and a member may join without buying anything (subscription plan
    /// 2b). Only a login that already holds a group here is run, so nobody else gets iCloud calls.
    static func runsWithoutPersonalSync(holdsGroup: Bool, syncPaused: Bool) -> Bool {
        holdsGroup && !syncPaused
    }

    /// A group zone is registered on this device for `account`.
    /// Or one was lost a short time ago: this phone keeps looking for it (`GroupLocalStore.noteLost`).
    func holdsGroup(account: String) -> Bool {
        !GroupLocalStore.registeredZones(account: account, db: db).isEmpty || looksForLostGroup(account: account)
    }

    private func looksForLostGroup(account: String) -> Bool {
        // A phone that lost its group before this build: the group its screens were on is still noted.
        if let shown = shownGroup(account), GroupLocalStore.zone(groupId: shown, account: account, db: db) == nil {
            GroupLocalStore.noteLost(groupId: shown, account: account, db: db)
        }
        return GroupLocalStore.looksForLostGroup(account: account, db: db)
    }

    // MARK: - Status

    func status(groupId: String) -> GroupSyncStatus? { runLock.withLock { statusByGroup[groupId] } }
    var statuses: [String: GroupSyncStatus] { runLock.withLock { statusByGroup } }
    /// How the Drive copy of an iCloud group is doing. Does not wait for a sync that is going on.
    func driveCopyState(groupId: String) -> GroupDriveCopy.State { copyLock.withLock { driveCopies[groupId] } ?? .waiting }
    /// Why the last copy stopped (`.failed`).
    func driveCopyProblem(groupId: String) -> SyncCloudProblem? { copyLock.withLock { copyProblems[groupId] } }
    /// What the copy does now; nil when it does nothing, or so little that it is not worth showing.
    func driveCopyStep(groupId: String) -> GroupDriveCopy.Step? { copyLock.withLock { copySteps[groupId] } }

    /// Any thread. The screen of the group follows `driveCopyStepChanged` (object: the group id).
    func noteCopyStep(_ step: GroupDriveCopy.Step?, _ groupId: String) {
        let isNews = copyLock.withLock { () -> Bool in
            defer { copySteps[groupId] = step }
            return copySteps[groupId] != step
        }
        if isNews { DispatchQueue.main.async { NotificationCenter.default.post(name: .driveCopyStepChanged, object: groupId) } }
    }

    private func noteCopyFailure(_ error: Error, _ groupId: String) {
        Logger.errorCode("[Groups] Drive copy stopped:", error)
        copyLock.withLock { copyProblems[groupId] = SyncCloudProblem.classify(error) }
        noteCopy(DriveRESTClient.needsReconnect(error) ? .needsGoogle : .failed, groupId)
    }

    private func noteCopy(_ state: GroupDriveCopy.State, _ groupId: String) {
        let isNews = copyLock.withLock { () -> Bool in
            defer { driveCopies[groupId] = state }
            return driveCopies[groupId] != state
        }
        if isNews { DispatchQueue.main.async { NotificationCenter.default.post(name: .familyGroupsChanged, object: nil) } }
    }

    /// The group's first full pull is done on this device. Before it: no delete, no generated row,
    /// no repair in the group (`GroupRules` `hydrated`).
    func isHydrated(groupId: String, account: String) -> Bool {
        GroupLocalStore.isHydrated(groupId: groupId, account: account, db: db)
    }

    // MARK: - Push

    /// True for a silent push about the shared database (a group this login joined changed).
    static func isSharedDatabasePush(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let note = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKDatabaseNotification,
              note.containerIdentifier == SyncCloudRecordFormat.containerId else { return false }
        return note.databaseScope == .shared
    }

    // MARK: - Runs

    /// Every group of this login, one after the other. Never throws: a failure stays on its group.
    @discardableResult
    func runAll(account: String, refreshList: Bool = false,
                shouldStop: () -> Bool = { false }) -> [String: SyncRunReport] {
        runLock.lock()
        defer { runLock.unlock() }
        noticeSender.retryPendingDeletes()
        if let user = UserDefaultsManager.getUser()?.name, db === DBHelper.shared {
            GroupCloudKitService.shared.acceptPendingShare(account: account, memberName: user)
        }
        let targets = targets(account: account, refreshList: refreshList)
        guard !targets.isEmpty else { return [:] }
        if backend != nil { try? backend?.ensureSharedSubscription() }

        // Groups moving from iCloud to Google Drive (`GroupCloudMove`): first the owner's old iCloud
        // zone, so members who did not move yet reach Drive in this same pass.
        for bridge in GroupLocalStore.moveBridges(account: account, db: db) {
            if shouldStop() { break }
            runMoveBridge(bridge, account: account)
        }

        var reports: [String: SyncRunReport] = [:]
        for target in targets {
            if shouldStop() { break }
            do {
                reports[target.groupId] = try run(target, account: account)
            } catch {
                logError("[Groups] \(target.groupId.prefix(8)) run failed: \(error)")
                statusByGroup[target.groupId, default: GroupSyncStatus()].lastRun = Date()
                statusByGroup[target.groupId, default: GroupSyncStatus()].lastError = "\(error)"
                statusByGroup[target.groupId, default: GroupSyncStatus()].lastProblem = SyncCloudProblem.classify(error)
            }
            if !target.ownedHere { memberPlaceStep(target, account: account) }
            if target.ownedHere { ownerMoveStep(target, account: account) } else { memberMoveStep(target, account: account) }
            if !shouldStop() { runDriveCopy(of: target, account: account, shouldStop: shouldStop) }
        }
        // After the Drive runs: a member's "on Drive" note may have just come in.
        for bridge in GroupLocalStore.moveBridges(account: account, db: db)
        where GroupMoveStore.everyoneMoved(groupId: bridge.groupId, db: db) {
            GroupLocalStore.endMoveBridge(groupId: bridge.groupId, account: account, db: db)
            logInfo("[Groups] \(bridge.groupId.prefix(8)) every member moved: the bridge to the old place ends")
        }
        return reports
    }

    /// The owner's phone: keep the old place in step, open the new place to members who asked.
    /// `runAll` stops it once every member moved. Never deletes the old copy.
    private func runMoveBridge(_ bridge: GroupZoneTarget, account: String) {
        let groupId = bridge.groupId
        do {
            if bridge.isDrive, driveBackend == nil || !driveConnected() { return }
            _ = try run(bridge, account: account, bridge: true)
            switch GroupMoveStore.destination(groupId: groupId, db: db) {
            case .drive?:
                if bridge.isDrive {
                    if let place = GroupLocalStore.zone(groupId: groupId, account: account, db: db)?.driveFolderId {
                        try driveService.openSlotFiles(place, older: bridge, account: account)
                    }
                } else if driveBackend != nil, driveConnected() {
                    try driveService.shareWithMovingMembers(groupId: groupId, account: account)
                }
            case .icloud?:
                try icloudService?.shareICloudWithMovingMembers(groupId: groupId, account: account)
            case nil:
                break
            }
        } catch {
            logWarning("[Groups] \(groupId.prefix(8)) bridge to the old place waits: \(error)")
        }
    }

    /// The owner's phone: the group's copy in Google Drive, right after iCloud. What came from Drive goes on
    /// to iCloud in the same pass. A failure stays on the copy: iCloud's sync is not touched by it.
    /// Returns what stopped it.
    @discardableResult
    private func runDriveCopy(of main: GroupZoneTarget, account: String, shouldStop: () -> Bool = { false }) -> Error? {
        let groupId = main.groupId
        guard let copy = GroupDriveCopy.target(groupId: groupId, account: account, db: db), driveBackend != nil,
              isHydrated(groupId: groupId, account: account) else { return nil }
        guard driveConnected() else {
            noteCopy(.needsGoogle, groupId)
            return DriveSyncError.notConnected
        }
        guard keys.load(groupId: groupId) != nil else {
            noteCopy(.needsKey, groupId)
            return DriveGroupError.noKey
        }
        var problem: Error?
        do {
            // Who may open the files, on every pass: a change made without Google is caught up here. First, so
            // a removed person does not get what this pass sends.
            let permissions = Result { try driveService.applyFolderPermissions(groupId: groupId, account: account) }
            // What limited people changed in their own parts comes first, so the runs below send it on.
            let fromParts = driveParts?.collect(copy, account: account) ?? []
            for changes in fromParts {
                Self.afterApply(changes.changed, db: db)
                GroupChangeLog.record(changes, db: db)
                onChanges?(changes)
            }
            let report = try run(copy, account: account, shouldStop: shouldStop)
            guard report.status != .interrupted else { return nil }
            guard driveCopyState(groupId: groupId) != .gone else { return DriveGroupError.folderNotReachable }
            try permissions.get()
            if report.changed.contains(where: { $0.table == GroupWire.membersTable }) {
                try driveService.applyFolderPermissions(groupId: groupId, account: account)
            }
            // Every limited person's part follows the group. Their row says where it is: sent after the part is whole.
            let hasNews = !fromParts.isEmpty || !report.changed.isEmpty || report.pushedChanges > 0
            if !shouldStop(), driveParts?.fill(copy, account: account, hasNews: hasNews) == true { _ = try run(copy, account: account) }
        } catch {
            logWarning("[Groups] \(groupId.prefix(8)) Drive copy waits: \(error)")
            noteCopyFailure(error, groupId)
            problem = error
        }
        // What came from Drive goes on to iCloud. Trouble there is iCloud's, not the copy's.
        let store = GroupSpaceStore.syncStore(db: db, account: account, groupId: groupId, place: main.place, variant: main.storeVariant)
        guard store.dirtyFieldCount() > 0, !shouldStop() else { return problem }
        do { _ = try run(main, account: account) } catch {
            logWarning("[Groups] \(groupId.prefix(8)) iCloud after the Drive copy waits: \(error)")
        }
        return problem
    }

    /// After a run with a group's Drive files: what the website needs to open them, in the person's own app folder.
    private func publishWebAccess(_ target: GroupZoneTarget, account: String) {
        guard target.isSlots, let files = personalFiles(), let chain = keys.load(groupId: target.groupId),
              let owner = target.ownedHere ? driveIdentity() : target.cloudOwner,
              let record = GroupWebAccess.record(target, name: GroupSpaceStore.load(groupId: target.groupId, db: db)?.name ?? "",
                                                 ownerCloudId: owner, chain: chain) else { return }
        do { try GroupWebAccess.publish(record, account: account, files: files) } catch {
            logWarning("[Groups] Website access of \(target.groupId.prefix(8)) waits: \(error)")
        }
    }

    /// The owner's phone, when the group row names new Drive files and this phone still syncs with the
    /// older folder: another phone of the owner moved the group, or the move stopped half way.
    private func ownerMoveStep(_ target: GroupZoneTarget, account: String) {
        guard target.isOlderDrive, driveBackend != nil, driveConnected(),
              GroupLocalStore.zone(groupId: target.groupId, account: account, db: db) == target,
              case .drive(let invite)? = GroupMoveStore.destination(groupId: target.groupId, db: db),
              GroupMoveDestination.drive(invite).isNew(for: target) else { return }
        do {
            try driveService.finishOwnerMove(target, to: invite, account: account)
        } catch {
            logWarning("[Groups] \(target.groupId.prefix(8)) move to the new files waits: \(error)")
        }
    }

    /// A member's phone, for a group the owner moved to the other cloud: the notice, then the join
    /// once the owner opened the new place to this login.
    private func memberMoveStep(_ target: GroupZoneTarget, account: String) {
        if db === DBHelper.shared { GroupMoveNotice.showIfNeeded(groupId: target.groupId, account: account, db: db) }
        do {
            var joined = false
            switch GroupMoveStore.memberStep(groupId: target.groupId, account: account, db: db) {
            case .waitingForOwner(.drive):
                guard driveBackend != nil, driveConnected() else { return }
                joined = try driveService.finishMemberMove(groupId: target.groupId, account: account)
            case .waitingForOwner(.icloud):
                joined = try icloudService?.finishMemberMoveToICloud(groupId: target.groupId, account: account) ?? false
            default:
                return
            }
            if joined {
                clouds[target] = nil
                statusByGroup[target.groupId] = nil
            }
        } catch {
            logWarning("[Groups] \(target.groupId.prefix(8)) move to the other cloud waits: \(error)")
        }
    }

    /// A person's phone: the owner gave this login its own part of the group, or the whole group back.
    private func memberPlaceStep(_ target: GroupZoneTarget, account: String) {
        guard let parts, GroupLocalStore.zone(groupId: target.groupId, account: account, db: db) == target else { return }
        do {
            // A move that stopped half way: what it took along goes back first, and is sent.
            if try parts.putBack(target, account: account) { _ = try run(target, account: account) }
            guard let next = try parts.nextPlace(target, account: account) else { return }
            try move(from: target, to: next, account: account)
        } catch {
            logWarning("[Family] \(target.groupId.prefix(8)) move to the new place waits: \(error)")
        }
    }

    @discardableResult
    private func move(from old: GroupZoneTarget, to next: GroupZoneTarget, account: String) throws -> Bool {
        guard let parts else { return false }
        progressStarted()
        defer { progressEnded() }
        // A cloud of its own: this read must not move the pull position of the one in use.
        let zone = makeCloud(next)
        zone.beginRun()
        zone.reportFetched { [onProgress] in onProgress?(.downloading(received: $0)) }
        defer { zone.reportFetched(nil) }
        guard try parts.movePlace(from: old, to: next, look: zone, account: account, run: { [unowned self] target, page in
            self.clouds[target] = PrefetchedZone(zone, page: page)
            self.clouds[old] = nil
            self.statusByGroup[target.groupId] = nil
            _ = try self.run(target, account: account)
        }) else { return false }
        logInfo("[Family] \(next.groupId.prefix(8)) this phone now uses \(next.isPart ? "its own part" : "the whole group")")
        DispatchQueue.main.async { NotificationCenter.default.post(name: .familyGroupsChanged, object: nil) }
        return true
    }

    /// The place this phone syncs `target`'s group with is closed or gone. The group itself may still be
    /// open to this login somewhere else: the owner gave it a part, or the whole group back, before this
    /// phone took it. Follows it there. False only when this login reaches the group nowhere.
    /// Throws when that is not known yet: the group stays on this phone and the next run looks again.
    private func follow(_ target: GroupZoneTarget, account: String, listed: Set<GroupZoneTarget>? = nil) throws -> Bool {
        guard let backend, let parts, !target.isDrive, !target.ownedHere else { return false }
        let listed = try listed ?? Set(backend.sharedZoneIDs().compactMap(GroupZoneTarget.init(zoneID:)))
        if listed.contains(target) {
            // Still open (left and let in again): read it from the start.
            clouds[target] = nil
            db.runStatement("DELETE FROM SyncState WHERE key = ?;", [FamilyPartService.tokenKey(target, account: account)])
            return true
        }
        guard let next = try listed.first(where: { $0.groupId == target.groupId && !$0.ownedHere })
            ?? parts.nextPlace(target, account: account, leavesUnsent: true) else { return false }
        guard try move(from: target, to: next, account: account) else { throw GroupServiceError.noShare }
        return true
    }

    // MARK: - The full sync screen

    private func progressStarted() {
        progressDepth += 1
        if progressDepth == 1 { onProgress?(.started(firstSync: true)) }
    }

    private func progressEnded() {
        progressDepth -= 1
        if progressDepth == 0 { onProgress?(.finished) }
    }

    /// The owner saved what people may see: this group's run now, with the steps on the sync screen. Nil
    /// when everything was sent; otherwise why not (`runAll` sends it later).
    /// `first`: what goes before the run, in the same wait.
    func runForSave(groupId: String, account: String, first work: () throws -> Void = {}) -> SyncCloudProblem? {
        // The screen first: another group run may hold the lock for a while.
        onProgress?(.started(firstSync: true))
        runLock.lock()
        defer { runLock.unlock() }
        progressDepth += 1
        defer { progressEnded() }
        guard let target = GroupLocalStore.zone(groupId: groupId, account: account, db: db) else { return nil }
        do {
            try work()
            _ = try run(target, account: account)
            // People who came in through Google Drive get the change there.
            if target.ownedHere, FamilyGroupStore.members(groupId: groupId, db: db).contains(where: { $0.isOnDrive && !$0.isRemoved }),
               let problem = runDriveCopy(of: target, account: account) { throw problem }
            return nil
        } catch {
            logError("[Groups] \(groupId.prefix(8)) not sent after Save: \(error)")
            return SyncCloudProblem.classify(error)
        }
    }

    /// The zones to run: the ones this device registered, plus any the iCloud lists show (a group
    /// joined on another phone of this login, or owned and made there). Gone joined zones go.
    /// A group of this login has changes this phone did not send yet. A run iOS stopped at the
    /// group step must ask for the resume task (before 2026-12-16 only the personal ledger did).
    func hasUnsentChanges(account: String) -> Bool {
        let zones = GroupLocalStore.registeredZones(account: account, db: db)
        let copies = driveConnected() ? zones.compactMap { GroupDriveCopy.target(groupId: $0.groupId, account: account, db: db) } : []
        return (zones + copies.filter { keys.load(groupId: $0.groupId) != nil && driveCopyState(groupId: $0.groupId) != .gone }).contains { target in
            GroupSpaceStore.syncStore(db: db, account: account, groupId: target.groupId, place: target.place,
                                      variant: target.storeVariant)
                .dirtyFieldCount() > 0
        }
    }

    /// One group ahead of the others (the one on screen). Never throws: `runAll` tries it again.
    /// Returns the rows it changed on this phone.
    @discardableResult
    func runShownGroup(groupId: String, account: String) -> Set<SyncRowKey> {
        runLock.lock()
        defer { runLock.unlock() }
        guard let target = GroupLocalStore.zone(groupId: groupId, account: account, db: db) else { return [] }
        do {
            let changed = try run(target, account: account).changed
            if !target.ownedHere { memberPlaceStep(target, account: account) }
            return changed
        } catch {
            logError("[Groups] \(groupId.prefix(8)) first run failed: \(error)")
            return []
        }
    }

    private func targets(account: String, refreshList: Bool) -> [GroupZoneTarget] {
        var known = GroupLocalStore.registeredZones(account: account, db: db)
        // Drive groups made or joined on another phone of this person (the key comes by iCloud
        // Keychain). Only adds: a Drive group leaves this phone only when Google says the folder is
        // gone for this account (`DriveGroupCloud`).
        if driveBackend != nil, driveConnected(),
           refreshList || Date().timeIntervalSince(lastDriveListed) > Self.listInterval {
            do {
                known += try driveService.adoptListedFolders(account: account)
                lastDriveListed = Date()
            } catch {
                logWarning("[Groups] Could not list Drive group folders: \(error)")
            }
        }
        guard let backend, refreshList || Date().timeIntervalSince(lastListed) > Self.listInterval else { return known }
        do {
            let joined = try backend.sharedZoneIDs().compactMap(GroupZoneTarget.init(zoneID:))
            let owned = try backend.ownGroupZoneIDs().compactMap(GroupZoneTarget.init(zoneID:))
            lastListed = Date()
            let listed = Set(joined + owned)
            // A new phone of the owner found the group's Drive copy before iCloud: iCloud is its place.
            for target in owned {
                guard let index = known.firstIndex(where: { $0.groupId == target.groupId && $0.isDrive && $0.ownedHere }),
                      let copy = GroupDriveCopy.place(groupId: target.groupId, db: db), let held = known[index].driveFolderId,
                      DriveSlotPlace.folderId(copy) == DriveSlotPlace.folderId(held) else { continue }
                GroupLocalStore.registerZone(target, account: account, db: db)
                known[index] = target
            }
            // Another phone of this login already moved to its own part, or back to the whole group, and
            // the old place is closed: this phone follows.
            // A joined group this device holds in full and that is open to this login nowhere: removed from
            // the group, or the group was deleted. Never a Drive group: iCloud does not list those.
            for old in known where !old.isDrive && !old.ownedHere && !listed.contains(old) {
                do {
                    if try follow(old, account: account, listed: listed) {
                        known.removeAll { $0 == old }
                        if let now = GroupLocalStore.zone(groupId: old.groupId, account: account, db: db) { known.append(now) }
                    } else if isHydrated(groupId: old.groupId, account: account) {
                        removeGone(old, account: account)
                        known.removeAll { $0 == old }
                    }
                } catch {
                    logWarning("[Family] \(old.groupId.prefix(8)) the new place waits: \(error)")
                }
            }
            // A group id this login already syncs elsewhere (moved to Google Drive) keeps that place.
            // Its own part first: a limited person's new phone may still see the group's zone for a moment.
            for target in listed.sorted(by: { $0.isPart && !$1.isPart }) where !known.contains(where: { $0.groupId == target.groupId }) {
                GroupLocalStore.registerZone(target, account: account, db: db)
                known.append(target)
            }
        } catch {
            logWarning("[Groups] Could not list group zones: \(error)")
        }
        return known
    }

    private func cloud(_ target: GroupZoneTarget) -> GroupZoneCloud {
        if let cloud = clouds[target] { return cloud }
        let made = makeCloud(target)
        clouds[target] = made
        return made
    }

    private func removeGone(_ target: GroupZoneTarget, account: String) {
        let group = GroupSpaceStore.load(groupId: target.groupId, db: db)  // read before it goes
        do {
            try GroupLocalStore.removeGroupLocally(groupId: target.groupId, account: account, db: db,
                                                   backup: backup, reason: "gone")
        } catch {
            logError("[Groups] Could not remove gone group \(target.groupId.prefix(8)): \(error)")
            return
        }
        if target.isDrive { GroupWebAccess.remove(groupId: target.groupId, account: account, files: personalFiles()) }
        clouds[target] = nil
        statusByGroup[target.groupId] = nil
        if !target.ownedHere, !target.isDrive { GroupLocalStore.noteLost(groupId: target.groupId, account: account, db: db) }
        if !target.ownedHere, let group {
            onGroupRemoved?(group.id, group.name, group.ownerUid, account)
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .familyGroupsChanged, object: nil) }
    }

    /// One group: pull (judged), merge, send. Then the owner's follow-ups.
    /// `bridge`: the owner's old iCloud zone of a group that moved to Drive (`GroupCloudMove`):
    /// synced, but not registered as the group's place, and no share or status follow-ups.
    @discardableResult
    func run(_ target: GroupZoneTarget, account: String, bridge: Bool = false,
             shouldStop: () -> Bool = { false }) throws -> SyncRunReport {
        runLock.lock()
        defer { runLock.unlock() }
        let isCopy = target.isDrive && GroupDriveCopy.target(groupId: target.groupId, account: account, db: db) == target
        guard isCopy else { return try runOnce(target, account: account, bridge: bridge, isCopy: false, shouldStop: shouldStop) }
        // The person turned it on and waits: their steps end there, not with this run.
        let waits = driveCopyStep(groupId: target.groupId) != nil
        defer { if !waits { noteCopyStep(nil, target.groupId) } }
        do { return try runOnce(target, account: account, bridge: true, isCopy: true, shouldStop: shouldStop) } catch {
            noteCopyFailure(error, target.groupId)
            throw error
        }
    }

    private func runOnce(_ target: GroupZoneTarget, account: String, bridge: Bool, isCopy: Bool,
                         shouldStop: () -> Bool) throws -> SyncRunReport {
        let groupId = target.groupId
        // The Drive copy of an iCloud group is carried across like the old place of a group that moved (`bridge`).
        let store = GroupSpaceStore.syncStore(db: db, account: account, groupId: groupId, place: target.place,
                                              variant: target.storeVariant, backup: backup)
        let wasHydrated = store.firstPullDone
        // The first runs with the place a group moved to only copy it: no alerts until one is done.
        if !bridge, !wasHydrated, GroupMoveStore.destination(groupId: groupId, db: db)?.isNew(for: target) == false {
            GroupLocalStore.setCopying(true, groupId: groupId, account: account, db: db)
        }
        if !bridge {
            GroupMemberPhotos.publishBeforeRun(profilePhoto(account), store: store, groupId: groupId, uid: account, db: db)
        }
        let money = FamilyMoneyService(account: account, db: db)
        // What this person lets the owner see of their Personal, as it is now.
        if !bridge, wasHydrated { money.refreshShared(groupId: groupId) }
        // What limited people changed in their own parts comes first, so this run sends it on.
        let isFamilyOwner = !bridge && !target.isDrive && target.ownedHere && wasHydrated
        let fromParts = isFamilyOwner ? parts?.collect(groupId: groupId, account: account) ?? [] : []
        for changes in fromParts {
            Self.afterApply(changes.changed, db: db)
            GroupChangeLog.record(changes, db: db)
            onChanges?(changes)
        }
        let zone = cloud(target)
        zone.beginRun()
        let clock = HybridLogicalClockGenerator(device: db.syncDeviceId)
        if let local = store.currentLocalClock() { clock.observe(local) }
        let guarded = GroupGuardedCloud(inner: zone, groupId: groupId, me: account,
                                        myCloudId: target.isDrive ? driveIdentity() : cloudIdentity(),
                                        zoneOwnerCloudId: target.cloudOwner, store: store, clock: clock,
                                        loadGroup: { [db] in GroupSpaceStore.load(groupId: groupId, db: db) })
        if target.isPart {
            guarded.trustsSpace = true
            guarded.onRemoved = { [db] keys in
                try GroupLocalStore.removeRows(keys, groupId: groupId, db: db)
                Self.afterApply(Set(keys), db: db)
            }
        }
        let session = SyncSession(store: store, cloud: guarded, clock: clock,
                                  pushBatchSize: isCopy ? GroupDriveCopy.rowsPerUpload : 100) { [db] changed in
            Self.afterApply(changed, db: db)
        }
        if isCopy {
            session.onSendStart = { [unowned self] total in
                if driveCopyStep(groupId: groupId) != nil || total >= GroupDriveCopy.showsFrom {
                    noteCopyStep(.sending(0, of: total), groupId)
                }
            }
            session.onProgress = { [unowned self] progress in
                let shown = driveCopyStep(groupId: groupId) != nil
                switch progress {
                case .downloading, .saving: if shown { noteCopyStep(.checking, groupId) }
                case .sending(let sent, let total):
                    if shown || total >= GroupDriveCopy.showsFrom { noteCopyStep(.sending(sent, of: total), groupId) }
                case .started, .finished: break
                }
            }
        }
        // The person waits for a group's first download: the full sync screen.
        // Not for a group this phone just made, and not for Drive, which has screens of its own.
        let isFirstDownload = !wasHydrated && !target.isDrive && GroupSpaceStore.load(groupId: groupId, db: db) == nil
        let showsProgress = !bridge && (isFirstDownload || progressDepth > 0)
        if showsProgress {
            progressStarted()
            session.onProgress = { [onProgress] progress in
                switch progress {
                case .started, .finished: break  // the outer one
                default: onProgress?(progress)
                }
            }
            zone.reportFetched { [onProgress] in onProgress?(.downloading(received: $0)) }
        }
        defer {
            if showsProgress {
                zone.reportFetched(nil)
                progressEnded()
            }
        }
        var report: SyncRunReport
        do {
            report = try withoutActuallyEscaping(shouldStop) { stop in
                try session.run(isCopy ? SyncRunOptions(shouldStop: stop) : SyncRunOptions())
            }
        } catch {
            // Sending into a zone that is gone fails: the same as a gone zone.
            guard zone.zoneWasDeleted else { throw error }
            report = SyncRunReport()
        }

        if zone.zoneWasDeleted {
            zone.clearFlags()
            if bridge {
                // The old iCloud copy is gone: nothing left to carry across.
                if isCopy { noteCopy(.gone, groupId) } else {
                    GroupLocalStore.endMoveBridge(groupId: groupId, account: account, db: db)
                }
                return report
            }
            if try !follow(target, account: account) { removeGone(target, account: account) }
            return report
        }
        if !bridge { GroupLocalStore.registerZone(target, account: account, db: db) }

        // Owner's phones: send back refused values, vouch for members' device lists.
        var restamped = false
        let putBack = guarded.restores
        if !guarded.restores.isEmpty || !guarded.endorsements.isEmpty {
            for (key, fields) in putBack {
                GroupLocalStore.restamp(key, fields: fields, clock: clock, db: db)
            }
            for key in guarded.endorsements {
                GroupLocalStore.restamp(key, fields: [GroupWire.deviceIds], clock: clock, db: db)
            }
            restamped = true
        }
        // This phone in this login's member row (a second phone of a member, or of the owner).
        if store.firstPullDone, var me = GroupSpaceStore.load(groupId: groupId, db: db)?.activeMember(account),
           !me.deviceIds.contains(db.syncDeviceId) {
            me.deviceIds.insert(db.syncDeviceId)
            restamped = GroupSpaceStore.saveMember(me, groupId: groupId, db: db, account: account) || restamped
        }
        // A member's phone already syncs with the place the group moved to (it joined with a new invite,
        // or the join stopped half way): say so, or the owner's phone keeps the old place in step for ever.
        if store.firstPullDone, !bridge, !target.ownedHere,
           let destination = GroupMoveStore.destination(groupId: groupId, db: db), !destination.isNew(for: target),
           GroupMoveStore.member(account, groupId: groupId, db: db)?.isMoved == false,
           !GroupNoticeData.isViewOnly(groupId: groupId, uid: account, db: db) {
            restamped = GroupMoveStore.setMoved(uid: account, groupId: groupId, db: db) || restamped
        }
        // Encrypted notices: the owner's phone makes the group's notice key once; every phone puts
        // its push address on its own member row (`GroupNoticeData`). Not on the iCloud bridge.
        // Not in a limited person's own part: their phone makes its own alerts (`FamilyAlerts`), and the
        // owner's phone closed the addresses.
        if store.firstPullDone, !bridge, !FamilyGroupStore.isLimited(uid: account, groupId: groupId, db: db) {
            // An owner's new phone may not have the key yet: it must not make another one.
            if target.ownedHere, !guarded.needsRepull, GroupNoticeData.ensureNoticeKey(groupId: groupId, db: db) { restamped = true }
            // A member left or was removed: a new key, so their copy of the old one stops working.
            if target.ownedHere, GroupNoticeData.rotateIfMemberLeft(groupId: groupId, db: db) { restamped = true }
            let viewOnly = GroupNoticeData.isViewOnly(groupId: groupId, uid: account, db: db)
            // While this phone can write: its public signing key on its own row, so the owner can
            // trust its signed address later, if this member becomes View only.
            if !viewOnly, let key = deviceKeys.signingKey(groupId: groupId, account: account),
               GroupNoticeData.setMyDeviceKey(GroupDeviceKeys.publicKeyText(key), groupId: groupId, uid: account,
                                              deviceId: db.syncDeviceId, db: db) {
                restamped = true
            }
            if !viewOnly, let photo = profilePhoto(account),
               GroupMemberPhotos.publish(photo, groupId: groupId, uid: account, db: db) {
                restamped = true
            }
            if viewOnly { sendPhotoToOwner(groupId: groupId, account: account) }
            if let pushed = pushToken() {
                // "Member alerts" off on this phone: its address leaves the group, so the other
                // phones stop sending to it (iOS can not drop a pushed alert in the extension).
                let token = GroupActivityNotifier.isEnabled(groupId: groupId, account: account, defaults: alertDefaults)
                    ? pushed : ""
                if viewOnly {
                    sendAddressToOwner(token, groupId: groupId, account: account)
                } else if GroupNoticeData.setMyToken(token, groupId: groupId, uid: account,
                                                     deviceId: db.syncDeviceId, db: db) {
                    restamped = true
                }
            }
        }
        // Group rows that point at this login's personal custom categories get a group copy, so
        // every member sees the name. Only after the first full pull (the copy uuid is fixed).
        if store.firstPullDone {
            do {
                if try GroupCategoryCopies.ensure(groupId: groupId, account: account, db: db) > 0 {
                    restamped = true
                    Self.afterApply([SyncRowKey(table: "categories", id: "")], db: db)
                }
            } catch {
                logWarning("[Groups] Category copies not added: \(error)")
            }
        }
        // The other side of each transfer with someone's Personal, and money that was sent back.
        if store.firstPullDone, !bridge, money.settle(groupId: groupId) { restamped = true }
        // Every limited person's part follows the group.
        let hasNews = !fromParts.isEmpty || restamped || !report.changed.isEmpty || report.pushedChanges > 0
        parts?.onSend = progressDepth > 0 ? { [onProgress] in onProgress?(.sending(sent: $0, total: $1)) } : nil
        if isFamilyOwner, parts?.fill(target, account: account, hasNews: hasNews) == true { restamped = true }
        if guarded.needsRepull {
            // Phones became known in this pull: read the zone again so their changes are judged anew.
            db.runStatement("DELETE FROM SyncState WHERE key = ?;",
                            ["sync_pull_token@\(target.place.rawValue)\(target.storeVariant)\(SyncSpace.group(groupId).stateSuffix):\(account)"])
        }
        if restamped || guarded.needsRepull {
            let second = try SyncSession(store: store, cloud: guarded, clock: clock) { [db] changed in
                Self.afterApply(changed, db: db)
            }.run()
            report.changed.formUnion(second.changed)
            report.pushedChanges += second.pushedChanges
            report.pulledChanges += second.pulledChanges
            // Refused in the second read: put back now, sent with the next sync.
            for (key, fields) in guarded.restores {
                let more = fields.subtracting(putBack[key] ?? [])
                if !more.isEmpty { GroupLocalStore.restamp(key, fields: more, clock: clock, db: db) }
            }
        }

        if !bridge, target.ownedHere, report.changed.contains(where: { $0.table == GroupWire.membersTable }) {
            do {
                if target.isDrive, let driveBackend {
                    try driveService.applyFolderPermissions(groupId: groupId, account: account)
                } else if !target.isDrive, let icloudService {
                    try icloudService.applySharePermissions(groupId: groupId, account: account)
                }
            } catch {
                logWarning("[Groups] Share not updated: \(error)")
            }
        }
        if target.isDrive, report.pushedChanges > 0 { onDriveSent?(groupId) }
        if isCopy { noteCopy(report.status == .ok ? .inStep : .waiting, groupId) }
        publishWebAccess(target, account: account)
        if !bridge, store.firstPullDone {
            if GroupLocalStore.isCopying(groupId: groupId, account: account, db: db) {
                GroupLocalStore.setCopying(false, groupId: groupId, account: account, db: db)
            } else {
                sendNotices(groupId: groupId, account: account, target: target, guarded: guarded, store: store)
            }
        }

        if bridge {
            if !report.changed.isEmpty {
                var changes = GroupRunChanges(groupId: groupId, account: account, changed: report.changed,
                                              makers: guarded.makers.filter { report.changed.contains($0.key) },
                                              wasFirstPull: !wasHydrated)
                if wasHydrated {
                    changes.before = guarded.before.filter { report.changed.contains($0.key) }
                    for key in report.changed { changes.after[key] = store.row(key) }
                }
                GroupChangeLog.record(changes, db: db)
                onChanges?(changes)
            }
            logInfo("[Groups] \(groupId.prefix(8)) \(target.isDrive ? "Drive" : "iCloud") bridge run: pulled \(report.pulledChanges), sent \(report.pushedChanges)")
            return report
        }

        var status = statusByGroup[groupId] ?? GroupSyncStatus()
        status.lastRun = Date()
        status.lastStatus = report.status
        status.lastError = nil
        status.lastProblem = nil
        status.hydrated = store.firstPullDone
        status.pulled = report.pulledChanges
        status.sent = report.pushedChanges
        status.refusedFields = guarded.refusals.values.reduce(0) { $0 + $1.count }
        statusByGroup[groupId] = status

        if !report.changed.isEmpty {
            var changes = GroupRunChanges(groupId: groupId, account: account, changed: report.changed,
                                          makers: guarded.makers.filter { report.changed.contains($0.key) },
                                          wasFirstPull: !wasHydrated)
            if wasHydrated {
                changes.before = guarded.before.filter { report.changed.contains($0.key) }
                for key in report.changed { changes.after[key] = store.row(key) }
            }
            GroupChangeLog.record(changes, db: db)
            onChanges?(changes)
        }
        logInfo("[Groups] \(groupId.prefix(8)) run: \(report.status.rawValue), pulled \(report.pulledChanges), sent \(report.pushedChanges), refused \(status.refusedFields)")
        return report
    }

    /// A View only member's phone: its address goes to the owner's phones (the owner writes it), once
    /// per new address and again after `addressResendSeconds` while it is not on the row.
    private func sendAddressToOwner(_ token: String, groupId: String, account: String) {
        guard !GroupNoticeData.hasToken(token, groupId: groupId, uid: account, deviceId: db.syncDeviceId, db: db),
              GroupNoticeData.addressDue(groupId: groupId, token: token, db: db),
              let key = GroupNoticeData.noticeKey(groupId: groupId, db: db),
              let signing = deviceKeys.signingKey(groupId: groupId, account: account) else { return }
        let owners = GroupNoticeData.ownerTokens(groupId: groupId, db: db)
        guard !owners.isEmpty else { return }
        let address = GroupDeviceKeys.signed(GroupNoticeAddress(u: account, d: db.syncDeviceId, t: token),
                                             groupId: groupId, key: signing)
        noticeSender.sendAddress(groupId: groupId, address: address, noticeKey: key, tokens: owners)
        GroupNoticeData.noteAddressSent(groupId: groupId, token: token, db: db)
    }

    /// A View only member's phone: its photo goes to the owner's phones the same way (`GroupPhotoRelay`).
    private func sendPhotoToOwner(groupId: String, account: String) {
        guard let photo = profilePhoto(account), let key = GroupNoticeData.noticeKey(groupId: groupId, db: db),
              let signing = deviceKeys.signingKey(groupId: groupId, account: account) else { return }
        let owners = GroupNoticeData.ownerTokens(groupId: groupId, db: db)
        guard !owners.isEmpty else { return }
        let parts = GroupPhotoRelay.due(photo, groupId: groupId, uid: account, db: db, signing: signing)
        if !parts.isEmpty { noticeSender.sendPhoto(groupId: groupId, parts: parts, noticeKey: key, tokens: owners) }
    }

    /// End-to-end encrypted notice for what this phone sent, to the other members' phones only.
    /// The owner's phone also keeps the group on the relay. Nothing without a notice key.
    private func sendNotices(groupId: String, account: String, target: GroupZoneTarget,
                             guarded: GroupGuardedCloud, store: SyncLocalStore) {
        guard let key = GroupNoticeData.noticeKey(groupId: groupId, db: db) else { return }
        // The extension opens boxes with it (this build's App Group keychain; none in Demo or tests).
        if db === DBHelper.shared { GroupNoticeShared.saveKey(key, groupId: groupId) }
        if target.ownedHere { noticeSender.registerOwner(groupId: groupId, noticeKey: key) }
        // Not what this phone only carried across from the old place of a group that moved.
        let sent = guarded.sent.filter { change in change.clocks.values.contains { $0.device == db.syncDeviceId } }
        guard !sent.isEmpty, let group = GroupSpaceStore.load(groupId: groupId, db: db) else { return }
        let mine = GroupNoticeData.myTokens(groupId: groupId, me: account, db: db)
        let tokens = GroupNoticeData.otherMembersTokens(groupId: groupId, me: account, db: db).filter { !mine.contains($0) }
        guard !tokens.isEmpty else { return }
        let run = GroupNoticeOutgoing.run(groupId: groupId, sent: sent, me: account,
                                          newFields: guarded.sentFields) { store.row($0) }
        let notices = GroupActivityNotifier.notices(for: run, group: group, lookup: GroupActivityNotifier.lookup(db))
        guard !notices.isEmpty else { return }
        noticeSender.send(groupId: groupId, notices: notices, rows: run.changed, noticeKey: key, tokens: tokens)
    }

    /// This login's Drive groups on this device (the relay registers a push address for each).
    func driveGroupIds(account: String) -> [String] {
        GroupLocalStore.registeredZones(account: account, db: db)
            .filter { $0.isDrive || GroupDriveCopy.target(groupId: $0.groupId, account: account, db: db) != nil }.map(\.groupId)
    }

    /// What the relay needs to put this phone on each Drive group's list again. A group with no
    /// key or no group row on this phone yet is left out (the next pass adds it).
    func driveRelayGroups(account: String) -> [RelayGroupProof] {
        driveGroupIds(account: account).compactMap { id in
            guard let key = keys.load(groupId: id)?.currentKey,
                  let group = GroupSpaceStore.load(groupId: id, db: db) else { return nil }
            return RelayGroupProof(groupId: id, isOwner: group.isOwner(account),
                                   joinSecret: GroupDriveCrypto.joinSecret(groupKey: key))
        }
    }

    /// The same follow-up jobs as an inbound personal change: caches, screens and reminders.
    private static func afterApply(_ changed: Set<SyncRowKey>, db: DBHelper) {
        TransactionRepository.invalidateCache()
        guard db === DBHelper.shared, !changed.isEmpty else { return }
        let txUuids = changed.filter { $0.table == "transactions" }.map(\.id)
        let tables = Set(changed.map(\.table))
        DispatchQueue.main.async {
            if tables.contains("categories") {
                // The group's categories changed: names and pickers read them again.
                CategoryCatalog.shared.reload()
                NotificationCenter.default.post(name: .categoriesDidChange, object: nil)
            }
            // Live rows and deleted ones: a row deleted on another phone loses its reminder too.
            SyncNotificationPlan.apply(uuids: txUuids, db: db)
            if tables.contains("settings") {
                // A reminder switch may have changed on another phone (`SpaceReminders`).
                ReminderRebuild.run(db: db)
            } else if !txUuids.isEmpty {
                ReminderSweep.run(db: db)
            }
            if !txUuids.isEmpty { NotificationCenter.default.post(name: .transactionDataChanged, object: nil) }
            if tables.contains("budgets") { NotificationCenter.default.post(name: .budgetDataChanged, object: nil) }
            if tables.contains("budget_allocations") { NotificationCenter.default.post(name: .allocationDataChanged, object: nil) }
            if tables.contains("credit_cards") || tables.contains("credit_card_statements") {
                NotificationCenter.default.post(name: .creditCardDataChanged, object: nil)
                StatementNotificationManager.shared.rescheduleAllNotifications()
            }
            if tables.contains("wallets") || tables.contains("wallet_entries") || tables.contains("currency_budgets") {
                NotificationCenter.default.post(name: .walletDataChanged, object: nil)
            }
            if tables.contains("currency_budget_allocations") {
                NotificationCenter.default.post(name: .allocationDataChanged, object: nil)
            }
            // The group row holds the owner's adjusted balance: balances read it.
            if tables.contains(GroupWire.groupsTable) {
                NotificationCenter.default.post(name: .transactionDataChanged, object: nil)
            }
            if tables.contains(GroupWire.groupsTable) || tables.contains(GroupWire.membersTable) {
                NotificationCenter.default.post(name: .familyGroupsChanged, object: nil)
            }
        }
    }
}
