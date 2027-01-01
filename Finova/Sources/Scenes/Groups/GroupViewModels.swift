//
//  GroupViewModels.swift
//  Finova
//
//  View models of the family group screens (step 6b): create, group details, permissions editor,
//  join and the account-deletion warning. They call the new groups API (`GroupCloudKitService`,
//  `GroupRules`, `ActiveSpace`); the old 1.6.0 view models are not used. Every CloudKit call is
//  injected, so the rules here are tested without iCloud.
//

import Foundation

// MARK: - Shared text

enum GroupText {
    /// "Owner", "View only", "Member default", "Full access" or "Custom".
    static func roleLabel(_ member: GroupMember, in group: FamilyGroup, db: DBHelper = .shared) -> String {
        if group.isOwner(member.uid) { return "groups.role.owner".localized }
        if member.isRemoved {
            // A deleted account already reads "Former member" as its name; say why instead.
            let deleted = member.name == GroupMember.formerMemberKey || member.name.isEmpty
            return (deleted ? "groups.member.accountDeleted" : "groups.member.former").localized
        }
        // The owner chose what they see: that says more than the switches.
        if let access = FamilyGroupStore.member(member.uid, groupId: group.id, db: db)?.access { return FamilyUI.presetName(access) }
        switch MemberPermissionsEditorViewModel.Preset.matching(member.permissions) {
        case .viewOnly?: return "groups.preset.viewOnly".localized
        case .memberDefault?: return "groups.preset.memberDefault".localized
        case .fullAccess?: return "groups.preset.fullAccess".localized
        case nil: return "groups.preset.custom".localized
        }
    }

    /// "iCloud" or "Google Drive": where this group lives, from this login's zone of it.
    /// Nil when this device has no zone for it yet: no guess is shown.
    static func placeLabel(groupId: String, account: String? = ActiveSpace.shared.currentAccount,
                           db: DBHelper = .shared) -> String? {
        guard let account, let zone = GroupLocalStore.zone(groupId: groupId, account: account, db: db) else { return nil }
        if zone.place == .drive { return "groups.switcher.drive".localized }
        return GroupDriveCopy.place(groupId: groupId, db: db) == nil
            ? "groups.switcher.icloud".localized : "groups.switcher.both".localized
    }

    /// A member's display name. Deleted accounts carry the "Former member" key as their name.
    static func displayName(_ member: GroupMember) -> String {
        if member.name == GroupMember.formerMemberKey || member.name.isEmpty { return "groups.member.former".localized }
        return member.name
    }

    static func initials(_ name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    static func ownerName(of group: FamilyGroup) -> String {
        group.members.first { $0.uid == group.ownerUid }.map(displayName) ?? ""
    }
}

// MARK: - Create

extension SyncPlace {
    /// Drive groups need full Google Drive access, a "restricted" scope: until Google verifies
    /// Nituva, users would see "Google hasn't verified this app" and Google stops at 100 users.
    /// Arthur 2026-12-15: Family is iPhone-only in 2.0, so Drive groups are hidden in EVERY build
    /// (test builds too). The ONE switch: set to true when Google approves. Nothing else changes:
    /// Create group then offers Google Drive again, and Drive invite links join again.
    static let driveGroupsEnabled = false

    /// On for everyone (`driveGroupsEnabled`), or for the people Arthur picks: `driveGroups: true`
    /// in their gift list doc (docs/gift-list.md). Creating a Drive group still needs the Family
    /// lock; joining needs only this.
    static var driveGroupsAvailable: Bool {
        driveGroupsAvailable(enabled: driveGroupsEnabled, giftAllows: Entitlements.shared.giftAllowsDriveGroups)
    }

    static func driveGroupsAvailable(enabled: Bool, giftAllows: Bool) -> Bool { enabled || giftAllows }
}

final class CreateGroupViewModel {
    static let maxNameLength = 40

    var name = ""
    var currency: String
    /// Where the group lives (Arthur's pick 2 A): iCloud (Apple only) or Google Drive (iPhone and Android).
    var place: SyncPlace = .icloud

    private let canOwn: () -> Bool
    /// Tests: makes the group with no place.
    private let create: ((String, String) async throws -> FamilyGroup)?
    private let createIn: (String, String, SyncPlace) async throws -> FamilyGroup
    private let switchTo: (SyncSpace) -> Bool

    init(currency: String = AppConfig.currencyCode,
         canOwn: @escaping () -> Bool = GroupOwnershipGate.canOwnGroup,
         create: ((String, String) async throws -> FamilyGroup)? = nil,
         switchTo: @escaping (SyncSpace) -> Bool = { ActiveSpace.shared.switchTo($0) }) {
        self.currency = currency
        self.canOwn = canOwn
        self.switchTo = switchTo
        self.create = create
        createIn = { name, currency, place in
            guard let account = ActiveSpace.shared.currentAccount else { throw GroupServiceError.notSignedIn }
            let ownerName = UserDefaultsManager.getUser()?.name ?? ""
            return try await GroupCloudKitService.shared.createGroup(
                name: name, currency: currency, account: account, ownerName: ownerName, place: place)
        }
    }

    /// Owning a group is a plan feature (`GroupOwnershipGate`). Joining is always free.
    var canOwnGroups: Bool { canOwn() }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isValid: Bool { canOwnGroups && !trimmedName.isEmpty && trimmedName.count <= Self.maxNameLength }

    /// Creates the group and makes it the active space.
    func submit() async throws -> FamilyGroup {
        guard canOwnGroups else { throw GroupServiceError.cannotOwnGroups }
        let group: FamilyGroup
        if let create {
            group = try await create(trimmedName, currency)
        } else {
            group = try await createIn(trimmedName, currency, place)
        }
        _ = await MainActor.run { switchTo(.group(group.id)) }
        return group
    }
}

// MARK: - Group details

final class GroupDetailsViewModel {
    struct MemberRow: Equatable {
        let uid: String
        let firstName: String
        let title: String
        let subtitle: String
        let initials: String
        let isMe: Bool
        let isOwner: Bool
        let isFormer: Bool
        /// The owner may open this member's permissions.
        let opensPermissions: Bool
    }

    let groupId: String
    let account: String
    private let db: DBHelper
    private let hydrated: (String, String) -> Bool
    private let defaults: UserDefaults
    private(set) var group: FamilyGroup?

    init(groupId: String, account: String, db: DBHelper = .shared, defaults: UserDefaults = .standard,
         hydrated: ((String, String) -> Bool)? = nil) {
        self.groupId = groupId
        self.account = account
        self.db = db
        self.defaults = defaults
        self.hydrated = hydrated ?? { GroupSyncController.shared.isHydrated(groupId: $0, account: $1) }
        reload()
    }

    func reload() {
        group = GroupSpaceStore.load(groupId: groupId, db: db)
    }

    /// Money between this group and the Personal accounts (`FamilyMoneyService`).
    private(set) lazy var money = FamilyMoneyService(account: account, db: db)

    /// "Waiting for you", then my own questions nobody answered yet.
    enum MoneyRow: Equatable {
        case answer(FamilyMoneyItem)
        case mine(FamilyRequest)
    }

    var moneyRows: [MoneyRow] {
        money.waiting(groupId: groupId).map(MoneyRow.answer)
            + money.requests(groupId: groupId).filter { $0.state == .waiting }.map { .mine($0.request) }
    }

    func moneyText(_ row: MoneyRow) -> String {
        func amount(_ value: Int) -> String { value.currencyString(in: group?.currency) }
        switch row {
        case .answer(.incoming(let transfer)):
            return "family.money.row.incoming".localized(memberName(transfer.maker), amount(transfer.amount))
        case .answer(.asked(let asked)): return "family.money.row.asked".localized(memberName(asked.uid), amount(asked.request.amount))
        case .answer(.askedToSee): return "family.money.row.see".localized(group.map(GroupText.ownerName) ?? "")
        case .mine(let request): return "family.money.row.mine".localized(amount(request.amount))
        }
    }

    var exists: Bool { group?.activeMember(account) != nil }
    var isOwner: Bool { group?.isOwner(account) ?? false }

    // MARK: Alerts on a phone the owner has not confirmed (`GroupDeviceKeys`)

    /// Owner: member phones that wait for the code check.
    var addressRequests: [GroupNoticeData.AddressRequest] {
        isOwner ? GroupNoticeData.addressRequests(groupId: groupId, db: db) : []
    }

    func memberName(_ uid: String) -> String { group?.activeMember(uid).map(GroupText.displayName) ?? "" }

    /// A View only member's phone whose key is not in the group yet: the code to show the owner.
    func myAlertsCode(keys: GroupDeviceKeyStore = GroupSyncController.shared.deviceKeys) -> String? {
        guard !isOwner, GroupNoticeData.isViewOnly(groupId: groupId, uid: account, db: db),
              let key = keys.signingKey(groupId: groupId, account: account) else { return nil }
        let publicKey = GroupDeviceKeys.publicKeyText(key)
        guard GroupNoticeData.deviceKeys(groupId: groupId, uid: account, db: db)[db.syncDeviceId] != publicKey else { return nil }
        return GroupDeviceKeys.confirmCode(groupId: groupId, uid: account, device: db.syncDeviceId, publicKey: publicKey)
    }

    /// Owner saw the same code on both phones.
    func confirm(_ request: GroupNoticeData.AddressRequest) {
        if GroupNoticeData.confirmAddress(request, db: db) {
            SyncController.shared.requestSync(reason: "group alerts phone confirmed", delay: 0)
        }
    }

    func refuse(_ request: GroupNoticeData.AddressRequest) { GroupNoticeData.refuseAddress(request, db: db) }

    /// The owner can start an empty group from their personal data (`GroupPersonalCopy`).
    var canCopyPersonal: Bool { isOwner && GroupPersonalCopy.isAvailable(groupId: groupId) }
    var name: String { group?.name ?? "" }

    /// "Owner: Ana · BRL · iCloud"
    var subtitle: String {
        guard let group else { return "" }
        let owner = isOwner ? "groups.details.you".localized : GroupText.ownerName(of: group)
        let base = "groups.details.subtitle".localized(owner, group.currency)
        return GroupText.placeLabel(groupId: group.id).map { base + " · " + $0 } ?? base
    }

    /// Active members (owner first, then by join date), then former members, greyed.
    var memberRows: [MemberRow] {
        guard let group else { return [] }
        let active = group.members.filter { !$0.isRemoved }
            .sorted { lhs, rhs in
                if group.isOwner(lhs.uid) != group.isOwner(rhs.uid) { return group.isOwner(lhs.uid) }
                return lhs.joinedAt < rhs.joinedAt
            }
        let former = group.members.filter(\.isRemoved).sorted { $0.joinedAt < $1.joinedAt }
        return (active + former).map { member in
            let isMe = member.uid == account
            let name = GroupText.displayName(member)
            var title = name
            if isMe { title += " " + "groups.details.youSuffix".localized }
            return MemberRow(
                uid: member.uid, firstName: name.split(separator: " ").first.map(String.init) ?? name, title: title, subtitle: GroupText.roleLabel(member, in: group, db: db),
                initials: member.isRemoved ? "–" : GroupText.initials(GroupText.displayName(member)),
                isMe: isMe, isOwner: group.isOwner(member.uid), isFormer: member.isRemoved,
                opensPermissions: isOwner && !isMe && !member.isRemoved && !group.isOwner(member.uid))
        }
    }

    func decision(_ action: GroupAction) -> GroupDecision {
        guard let group else { return .denied(.notAMember) }
        return GroupRules.decide(action, me: account, in: group, hydrated: hydrated(groupId, account))
    }

    var inviteDecision: GroupDecision { decision(.invite) }

    /// Tapping another member's row: the owner edits permissions; anyone else gets the lock.
    func memberTapDecision(_ uid: String) -> GroupDecision { decision(.editPermissions(memberUid: uid)) }

    // MARK: Switches

    /// "Member alerts", this phone only: off also takes this phone's push address out of the group
    /// at the next run (started now), so the other phones stop sending to it.
    var notifyEnabled: Bool {
        get { GroupActivityNotifier.isEnabled(groupId: groupId, account: account, defaults: defaults) }
        set {
            GroupActivityNotifier.setEnabled(newValue, groupId: groupId, account: account, defaults: defaults)
            SyncController.shared.requestSync(reason: "member alerts switch", delay: 0)
        }
    }

    /// "Reminders" of this group, synced per login (`SpaceReminders`): off removes the group's
    /// reminders at once, on brings them back at once.
    var remindersEnabled: Bool {
        get { !SpaceReminders.isOff(groupId: groupId, uid: account, db: db) }
        set { SpaceReminders.setOff(!newValue, groupId: groupId, uid: account, db: db) }
    }

    /// Transparent Mode is the member's own switch (default OFF). The publish copy is not built
    /// yet, so the switch shows disabled with "coming soon"; personal rows never move.
    static let transparentModeAvailable = false

    var transparentModeOn: Bool { group?.activeMember(account)?.permissions.publishesPersonalLedger ?? false }

    // MARK: Delete

    /// The typed confirmation for "Delete group": the group's name, case and spaces ignored.
    func deleteConfirmationMatches(_ typed: String) -> Bool {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !wanted.isEmpty
            && typed.trimmingCharacters(in: .whitespacesAndNewlines).compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    // MARK: Actions

    func rename(to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var group, !trimmed.isEmpty else { return }
        if case .denied(let denial) = decision(.rename) { throw GroupServiceError.notAllowed(denial) }
        group.name = String(trimmed.prefix(CreateGroupViewModel.maxNameLength))
        guard GroupSpaceStore.save(group, db: db, account: account) else { throw SyncStoreError.writeFailed("rename") }
        reload()
        NotificationCenter.default.post(name: .familyGroupsChanged, object: nil)
    }

    func leave() async throws {
        try await GroupCloudKitService.shared.leave(groupId: groupId, account: account)
    }

    func deleteGroup() async throws {
        try await GroupCloudKitService.shared.deleteGroup(groupId: groupId, account: account)
    }

    // MARK: Move to the other cloud (`GroupCloudMove`)

    enum CloudRow: Equatable {
        /// The owner of an iCloud group may move it to Google Drive.
        case moveToDrive
        /// The owner of a Google Drive group may move it to iCloud (every member on iPhone or iPad).
        case moveToICloud
        /// The owner of a group in an older Drive folder: copy it to files members can choose.
        case updateDrive
        /// The owner's phone is carrying changes across until every member moved to `place`.
        case moving(place: SyncPlace, moved: Int, total: Int)
        /// A member must answer to keep syncing: connect Google (Drive) or join on iCloud.
        case connect(SyncPlace)
        /// A member answered; the owner's phone has not opened the new place yet.
        case waitingForOwner(SyncPlace)
        /// The person must choose the group's files in Google's list.
        case chooseFiles
    }

    /// The one cloud row the screen shows, if any.
    var cloudRow: CloudRow? {
        guard let group, group.activeMember(account) != nil,
              let zone = GroupLocalStore.zone(groupId: groupId, account: account, db: db) else { return nil }
        if GroupMoveStore.needsFilePick(groupId: groupId, account: account, db: db) { return .chooseFiles }
        if isOwner {
            if GroupLocalStore.moveBridges(account: account, db: db).contains(where: { $0.groupId == groupId }),
               let destination = GroupMoveStore.destination(groupId: groupId, db: db) {
                let active = GroupMoveStore.members(groupId: groupId, db: db).filter { !$0.isRemoved }
                return .moving(place: destination.place, moved: active.filter(\.isMoved).count, total: active.count)
            }
            guard zone.ownedHere else { return nil }
            if zone.isOlderDrive { return .updateDrive }
            if zone.isDrive { return .moveToICloud }
            // In both clouds already: nothing to move.
            return SyncPlace.driveGroupsAvailable && !keepsInDrive ? .moveToDrive : nil
        }
        switch GroupMoveStore.memberStep(groupId: groupId, account: account, db: db) {
        case .none: return nil
        case .connect(let place): return .connect(place)
        case .waitingForOwner(let place): return .waitingForOwner(place)
        }
    }

    var moveDecision: GroupDecision { decision(.moveCloud) }

    // MARK: In iCloud and in Google Drive (`GroupDriveCopy`)

    enum DriveCopyRow: Equatable {
        case toggle
        /// The copy is going on: what it does and how far it is.
        case progress
        /// What the owner can do when the copy is not in step.
        case fix(GroupDriveCopy.State)
        /// Someone without an iPhone joins through the Drive files.
        case invite
    }

    var keepsInDrive: Bool { GroupDriveCopy.target(groupId: groupId, account: account, db: db) != nil }

    var driveCopyProblem: SyncCloudProblem? { GroupSyncController.shared.driveCopyProblem(groupId: groupId) }

    var driveCopyState: GroupDriveCopy.State { GroupSyncController.shared.driveCopyState(groupId: groupId) }

    var driveCopyStep: GroupDriveCopy.Step? { GroupSyncController.shared.driveCopyStep(groupId: groupId) }

    /// Title, detail and how full the bar is (nil: not known yet).
    static func progressText(_ step: GroupDriveCopy.Step) -> (title: String, detail: String, fraction: Double?) {
        switch step {
        case .preparing: return ("groups.both.step.preparing".localized, "groups.both.step.preparing.detail".localized, nil)
        case .checking: return ("groups.both.step.checking".localized, "groups.both.step.checking.detail".localized, nil)
        case .sending(let sent, let total):
            return ("groups.both.step.sending".localized,
                    "groups.both.step.sending.detail".localized(SyncProgressPresenter.number(sent), SyncProgressPresenter.number(total)),
                    total > 0 ? Double(sent) / Double(total) : nil)
        }
    }

    /// Why the last copy stopped, in words the person can act on.
    static func stoppedText(_ problem: SyncCloudProblem?) -> String {
        switch problem {
        case .offline?: return "groups.both.stopped.offline".localized
        case .rateLimited?: return "groups.both.stopped.busy".localized
        case .storageFull?: return "groups.both.stopped.full".localized
        case .signedOut?: return "groups.both.detail.needsGoogle".localized
        // The code tells us what to fix when the person sends a picture of it.
        case .other(let code)?: return "groups.both.detail.failed".localized + " (\(code.prefix(60)))"
        case nil: return "groups.both.detail.failed".localized
        }
    }

    /// Only the owner of an iCloud group, and not while the group moves.
    var driveCopyRows: [DriveCopyRow] {
        guard isOwner, let zone = GroupLocalStore.zone(groupId: groupId, account: account, db: db),
              !zone.isDrive, !zone.isPart, zone.ownedHere,
              !GroupLocalStore.moveBridges(account: account, db: db).contains(where: { $0.groupId == groupId }) else { return [] }
        if driveCopyStep != nil { return [.toggle, .progress] }
        guard keepsInDrive else { return [.toggle] }
        switch driveCopyState {
        case .waiting, .inStep: return [.toggle, .invite]
        case .needsKey: return [.toggle]
        case .needsGoogle, .gone, .failed: return [.toggle, .fix(driveCopyState)]
        }
    }

    func keepInDriveToo() async throws {
        let (groupId, account) = (groupId, account)
        // A big group takes a while: it goes on for a moment when the person leaves the app, and the next
        // sync continues from the last part that was sent.
        let release = SyncController.shared.holdBackgroundTime(name: "Nituva group to Google Drive")
        defer { release() }
        try await offMain { try GroupDriveService.shared.keepInDriveToo(groupId: groupId, account: account) }
    }

    func stopKeepingInDrive() async throws {
        let (groupId, account) = (groupId, account)
        try await offMain { try GroupDriveService.shared.stopKeepingInDrive(groupId: groupId, account: account) }
    }

    private func offMain(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
        }
    }

    func moveToDrive() async throws {
        let (groupId, account) = (groupId, account)
        try await offMain { try GroupDriveService.shared.moveToDrive(groupId: groupId, account: account) }
    }

    func updateDrive() async throws {
        let (groupId, account) = (groupId, account)
        try await offMain { try GroupDriveService.shared.moveToSlotFiles(groupId: groupId, account: account) }
    }

    func moveToICloud() async throws {
        let (groupId, account) = (groupId, account)
        try await offMain { try GroupCloudKitService.shared.moveToICloud(groupId: groupId, account: account) }
    }

    func chooseFiles() async throws {
        let (groupId, account) = (groupId, account)
        try await offMain { try GroupDriveService.shared.chooseFiles(groupId: groupId, account: account) }
    }

    func requestICloudAccess() async throws {
        let (groupId, account) = (groupId, account)
        try await offMain { try GroupCloudKitService.shared.requestICloudAccess(groupId: groupId, account: account) }
    }

    func requestDriveAccess(email: String) async throws {
        let (groupId, account) = (groupId, account)
        try await offMain {
            try GroupDriveService.shared.requestDriveAccess(groupId: groupId, account: account, email: email)
        }
    }
}

// MARK: - Permissions editor

final class MemberPermissionsEditorViewModel {
    enum Preset: CaseIterable {
        case viewOnly, memberDefault, fullAccess

        var permissions: GroupPermissions {
            switch self {
            case .viewOnly: return .viewOnly
            case .memberDefault: return .memberDefault
            case .fullAccess: return .fullAccess
            }
        }

        var titleKey: String {
            switch self {
            case .viewOnly: return "groups.preset.viewOnly"
            case .memberDefault: return "groups.preset.memberDefault"
            case .fullAccess: return "groups.preset.fullAccess"
            }
        }

        /// The preset these switches equal (Transparent Mode is ignored: it is the member's own).
        static func matching(_ permissions: GroupPermissions) -> Preset? {
            var bare = permissions
            bare.publishesPersonalLedger = false
            return allCases.first { $0.permissions == bare }
        }
    }

    struct Switch: Equatable {
        let kind: GroupDataKind
        let action: GroupDataAction
    }

    /// The 15 data switches, by kind then action (plan 9.1).
    static let dataSwitches: [Switch] = GroupDataKind.allCases.flatMap { kind in
        GroupDataAction.allCases.map { Switch(kind: kind, action: $0) }
    }

    let groupId: String
    let memberUid: String
    let account: String
    let memberName: String
    private let group: FamilyGroup?
    private let hydrated: Bool
    private let original: GroupPermissions
    private(set) var permissions: GroupPermissions
    private let saveAction: (GroupPermissions) async throws -> Void
    private let removeAction: () async throws -> Void

    init(groupId: String, memberUid: String, account: String, db: DBHelper = .shared, hydrated: Bool? = nil,
         save: ((GroupPermissions) async throws -> Void)? = nil,
         remove: (() async throws -> Void)? = nil) {
        self.groupId = groupId
        self.memberUid = memberUid
        self.account = account
        let group = GroupSpaceStore.load(groupId: groupId, db: db)
        self.group = group
        self.hydrated = hydrated ?? GroupSyncController.shared.isHydrated(groupId: groupId, account: account)
        let member = group?.members.first { $0.uid == memberUid }
        memberName = member.map(GroupText.displayName) ?? ""
        original = member?.permissions ?? .viewOnly
        permissions = original
        saveAction = save ?? { permissions in
            try await GroupCloudKitService.shared.updatePermissions(
                groupId: groupId, memberUid: memberUid, permissions: permissions, account: account)
        }
        removeAction = remove ?? {
            try await GroupCloudKitService.shared.removeMember(groupId: groupId, memberUid: memberUid, account: account)
        }
    }

    private func decide(_ action: GroupAction) -> GroupDecision {
        guard let group else { return .denied(.notAMember) }
        return GroupRules.decide(action, me: account, in: group, hydrated: hydrated)
    }

    /// Only the owner edits permissions, and never their own.
    var editDecision: GroupDecision { decide(.editPermissions(memberUid: memberUid)) }
    var canEdit: Bool { editDecision.isAllowed }
    var removeDecision: GroupDecision { decide(.removeMember(uid: memberUid)) }

    var preset: Preset? { Preset.matching(permissions) }
    var hasChanges: Bool { permissions != original }

    func apply(_ preset: Preset) {
        guard canEdit else { return }
        let publishes = permissions.publishesPersonalLedger
        permissions = preset.permissions
        permissions.publishesPersonalLedger = publishes
    }

    func isOn(_ item: Switch) -> Bool { permissions.allows(item.action, on: item.kind) }

    func set(_ item: Switch, _ on: Bool) {
        guard canEdit else { return }
        permissions.set(item.action, on: item.kind, on)
    }

    var canInvite: Bool {
        get { permissions.canInvite }
        set { if canEdit { permissions.canInvite = newValue } }
    }

    var canRemoveMembers: Bool {
        get { permissions.canRemoveMembers }
        set { if canEdit { permissions.canRemoveMembers = newValue } }
    }

    func save() async throws {
        if case .denied(let denial) = editDecision { throw GroupServiceError.notAllowed(denial) }
        try await saveAction(permissions)
    }

    func removeMember() async throws {
        if case .denied(let denial) = removeDecision { throw GroupServiceError.notAllowed(denial) }
        try await removeAction()
    }

    static func kindTitle(_ kind: GroupDataKind) -> String {
        switch kind {
        case .transactions: return "permissions.section.transactions".localized
        case .budgets: return "groups.permissions.section.budgets".localized
        case .cards: return "groups.permissions.section.cards".localized
        }
    }

    static func actionTitle(_ action: GroupDataAction) -> String {
        "groups.permissions.action.\(action.rawValue)".localized
    }
}

// MARK: - Join

final class GroupJoinViewModel {
    enum State: Equatable {
        case invited
        /// The first full pull is running; `downloaded` rows are on this phone so far.
        case joining(downloaded: Int)
        case joined(groupId: String)
        case failed(String)
        case declined
    }

    let invite: GroupInvite
    private(set) var state: State = .invited {
        didSet { if state != oldValue { onChange?(state) } }
    }
    var onChange: ((State) -> Void)?

    private let join: () throws -> Void
    private let countRows: () -> Int
    private let switchTo: (SyncSpace) -> Bool
    private let workQueue: DispatchQueue
    private let callbackQueue: DispatchQueue
    private var polling: DispatchSourceTimer?

    init(invite: GroupInvite, join: @escaping () throws -> Void, countRows: (() -> Int)? = nil,
         switchTo: @escaping (SyncSpace) -> Bool = { ActiveSpace.shared.switchTo($0) },
         workQueue: DispatchQueue = .global(qos: .userInitiated), callbackQueue: DispatchQueue = .main) {
        self.invite = invite
        self.join = join
        let groupId = invite.target.groupId
        self.countRows = countRows ?? {
            DBHelper.shared.queryRows(
                "SELECT COUNT(*) AS n FROM Transactions WHERE shared_group_id = ?;", [groupId]).first?["n"] as? Int ?? 0
        }
        self.switchTo = switchTo
        self.workQueue = workQueue
        self.callbackQueue = callbackQueue
    }

    var title: String { "groups.join.title".localized(invite.groupName) }

    var subtitle: String {
        invite.ownerName.isEmpty ? "groups.join.subtitle.noOwner".localized
            : "groups.join.subtitle".localized(invite.ownerName)
    }

    /// The privacy lines (plan section 3): personal stays private, Transparent Mode starts off, the
    /// group lives in the owner's iCloud or Google Drive, and the lawyer's sync + alerts line.
    var privacyLines: [String] {
        let owner = invite.ownerName.isEmpty ? "groups.denied.theOwner".localized : invite.ownerName
        let cloudLine = invite.target.isDrive ? "groups.join.privacy.drive" : "groups.join.privacy.icloud"
        return ["groups.join.privacy.personal".localized,
                "groups.join.privacy.transparent".localized,
                cloudLine.localized(owner),
                "groups.privacy.syncAndAlerts".localized]
    }

    var isBusy: Bool { if case .joining = state { return true } else { return false } }

    func decline() {
        guard !isBusy else { return }
        state = .declined
    }

    /// Accepts and does the group's first full pull (personal data untouched), then switches to it.
    func accept() {
        guard !isBusy else { return }
        state = .joining(downloaded: 0)
        startPolling()
        workQueue.async { [self] in
            let result = Result { try join() }
            callbackQueue.async { [self] in
                stopPolling()
                switch result {
                case .success:
                    let groupId = invite.target.groupId
                    _ = switchTo(.group(groupId))
                    state = .joined(groupId: groupId)
                case .failure(let error) where GroupsUI.isGoogleSignInCancel(error):
                    // The user closed Google's sheet: back to the invite, so Join can be tapped again.
                    state = .invited
                case .failure(let error):
                    state = .failed(GroupJoinViewModel.message(for: error, isDrive: invite.target.isDrive))
                }
            }
        }
    }

    /// A Drive group's message never names iCloud (2026-12-15: a member whose Google access was
    /// taken back was told to check iCloud).
    static func message(for error: Error, isDrive: Bool = false) -> String {
        if let error = error as? GroupServiceError, case .notSignedIn = error { return "groups.join.error.signIn".localized }
        guard isDrive else { return "groups.join.error.generic".localized }
        if DriveRESTClient.needsReconnect(error) { return "groups.error.driveAccess".localized }
        if error is DriveSlotError || error is DriveFilePickError || error is DriveGroupError { return GroupsUI.message(for: error) }
        return "groups.join.error.drive".localized
    }

    private func startPolling() {
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + 0.2, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let count = self.countRows()
            self.callbackQueue.async {
                if case .joining = self.state { self.state = .joining(downloaded: count) }
            }
        }
        polling = timer
        timer.resume()
    }

    private func stopPolling() {
        polling?.cancel()
        polling = nil
    }
}

// MARK: - Account deletion warning (plan section 8)

enum AccountDeletionGroupWarning {
    /// "Casa has 2 other members. It will be deleted for them too." One line per owned group with
    /// other members, by name.
    static func lines(_ owned: [(group: FamilyGroup, otherMembers: Int)]) -> [String] {
        owned.sorted { $0.group.name.localizedCaseInsensitiveCompare($1.group.name) == .orderedAscending }
            .map { entry in
                entry.otherMembers == 1
                    ? "groups.deleteAccount.line.one".localized(entry.group.name)
                    : "groups.deleteAccount.line.other".localized(entry.group.name, entry.otherMembers)
            }
    }

    /// The alert message, nil when no owned group has other members (no warning needed).
    static func message(_ owned: [(group: FamilyGroup, otherMembers: Int)]) -> String? {
        let lines = lines(owned)
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n") + "\n\n" + "groups.deleteAccount.footer".localized
    }

    static func current(account: String?) -> String? {
        guard let account else { return nil }
        return message(GroupCloudKitService.shared.ownedGroupsWithOtherMembers(account: account))
    }
}
