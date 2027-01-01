//
//  GroupScreensViewModelTests.swift
//  FinovaTests
//
//  Family groups step 6b: the view models of the group screens. Presets → the 15 switches, the
//  owner-only rules of the permissions editor and the group screen, the create gate, the join
//  flow's states and the account-deletion warning (plan section 8). No iCloud: every service
//  call is injected.
//

import CloudKit
import XCTest
@testable import Finova

final class GroupScreensViewModelTests: XCTestCase {
    private let owner = "uid-owner"
    private let ana = "uid-ana"        // Member default
    private let pedro = "uid-pedro"    // Full access
    private let former = "uid-former"  // left (deleted account)
    private let groupId = "group-casa"

    private var db: DBHelper!
    private var path: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        path = FileManager.default.temporaryDirectory.appendingPathComponent("GroupScreens-\(UUID().uuidString).sqlite")
        db = DBHelper(path: path, syncDeviceId: "0000000e")
        suite = "GroupScreensViewModelTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)

        let start = Date(timeIntervalSince1970: 1_790_000_000)
        var group = FamilyGroup(id: groupId, name: "Casa", ownerUid: owner, ownerName: "Arthur", createdAt: start)
        // Saved out of join order on purpose: the screen sorts owner first, then by join date.
        group.members.append(GroupMember(uid: former, name: GroupMember.formerMemberKey,
                                         joinedAt: start.addingTimeInterval(10), isRemoved: true))
        group.members.append(GroupMember(uid: pedro, name: "Pedro", permissions: .fullAccess,
                                         joinedAt: start.addingTimeInterval(300)))
        group.members.append(GroupMember(uid: ana, name: "Ana", permissions: .memberDefault,
                                         joinedAt: start.addingTimeInterval(200)))
        XCTAssertTrue(GroupSpaceStore.save(group, db: db, account: owner))
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        super.tearDown()
    }

    private func editor(account: String, member: String,
                        save: ((GroupPermissions) async throws -> Void)? = nil,
                        remove: (() async throws -> Void)? = nil) -> MemberPermissionsEditorViewModel {
        MemberPermissionsEditorViewModel(groupId: groupId, memberUid: member, account: account, db: db, hydrated: true,
                                         save: save ?? { _ in XCTFail("save must not be called") },
                                         remove: remove ?? { XCTFail("remove must not be called") })
    }

    private func details(account: String) -> GroupDetailsViewModel {
        GroupDetailsViewModel(groupId: groupId, account: account, db: db, defaults: defaults, hydrated: { _, _ in true })
    }

    private typealias Editor = MemberPermissionsEditorViewModel

    private func onSwitches(_ vm: Editor) -> [Editor.Switch] {
        Editor.dataSwitches.filter(vm.isOn)
    }

    // MARK: - Presets → switches

    func testThereAreFifteenDataSwitchesThreeKindsByFiveActions() {
        XCTAssertEqual(Editor.dataSwitches.count, 15)
        XCTAssertEqual(Set(Editor.dataSwitches.map { "\($0.kind)-\($0.action)" }).count, 15)
        XCTAssertEqual(Editor.dataSwitches.first, Editor.Switch(kind: .transactions, action: .create))
    }

    func testPresetsSetTheSwitches() {
        let vm = editor(account: owner, member: ana)
        XCTAssertEqual(vm.preset, .memberDefault)

        vm.apply(.viewOnly)
        XCTAssertEqual(vm.preset, .viewOnly)
        XCTAssertTrue(onSwitches(vm).isEmpty)
        XCTAssertFalse(vm.canInvite)
        XCTAssertFalse(vm.canRemoveMembers)

        vm.apply(.memberDefault)
        XCTAssertEqual(Set(onSwitches(vm).map { "\($0.kind)-\($0.action)" }), [
            "transactions-create", "transactions-editOwn", "transactions-deleteOwn",
            "budgets-create", "budgets-editOwn", "budgets-deleteOwn",
        ])
        XCTAssertFalse(vm.canInvite)

        vm.apply(.fullAccess)
        XCTAssertEqual(onSwitches(vm).count, 15)
        XCTAssertTrue(vm.canInvite)
        XCTAssertTrue(vm.canRemoveMembers)
        XCTAssertTrue(vm.hasChanges)
    }

    func testOneSwitchOffAPresetIsCustomAndBackIsThePresetAgain() {
        let vm = editor(account: owner, member: pedro)
        XCTAssertEqual(vm.preset, .fullAccess)
        let item = Editor.Switch(kind: .cards, action: .deleteAll)
        vm.set(item, false)
        XCTAssertNil(vm.preset)
        XCTAssertEqual(GroupText.roleLabel(GroupMember(uid: "x", name: "X", permissions: vm.permissions),
                                           in: FamilyGroup(name: "G", ownerUid: owner, ownerName: "O")),
                       "groups.preset.custom".localized)
        vm.set(item, true)
        XCTAssertEqual(vm.preset, .fullAccess)
        XCTAssertFalse(vm.hasChanges)
    }

    func testAPresetKeepsTheMembersOwnTransparentModeSwitch() {
        var withPublish = GroupPermissions.memberDefault
        withPublish.publishesPersonalLedger = true
        var member = GroupSpaceStore.load(groupId: groupId, db: db)!.members.first { $0.uid == ana }!
        member.permissions = withPublish
        XCTAssertTrue(GroupSpaceStore.saveMember(member, groupId: groupId, db: db, account: owner))

        let vm = editor(account: owner, member: ana)
        XCTAssertEqual(vm.preset, .memberDefault, "Transparent Mode is not part of a preset")
        vm.apply(.viewOnly)
        XCTAssertTrue(vm.permissions.publishesPersonalLedger)
        XCTAssertEqual(vm.preset, .viewOnly)
    }

    // MARK: - Owner-only rules

    func testOnlyTheOwnerEditsAndSaves() async throws {
        var saved: GroupPermissions?
        let vm = editor(account: owner, member: ana, save: { saved = $0 })
        XCTAssertTrue(vm.canEdit)
        vm.apply(.viewOnly)
        try await vm.save()
        XCTAssertEqual(saved, .viewOnly)
    }

    func testAMemberCanNotEditPermissionsEvenWithFullAccess() async {
        let vm = editor(account: pedro, member: ana)
        XCTAssertFalse(vm.canEdit)
        XCTAssertEqual(vm.editDecision, .denied(.onlyOwner))
        vm.apply(.fullAccess)
        vm.set(Editor.Switch(kind: .cards, action: .create), true)
        vm.canInvite = true
        XCTAssertFalse(vm.hasChanges, "a locked editor changes nothing")
        do {
            try await vm.save()
            XCTFail("a member may not save permissions")
        } catch {
            XCTAssertEqual(error as? GroupServiceError, .notAllowed(.onlyOwner))
        }
    }

    func testTheOwnerCanNotEditTheirOwnRow() {
        XCTAssertFalse(editor(account: owner, member: owner).canEdit)
    }

    func testRemoveFollowsTheRemoveSwitchAndNeverTheOwner() async throws {
        XCTAssertTrue(editor(account: owner, member: ana).removeDecision.isAllowed)
        XCTAssertTrue(editor(account: pedro, member: ana).removeDecision.isAllowed, "Full access includes remove")
        XCTAssertFalse(editor(account: ana, member: pedro).removeDecision.isAllowed)
        XCTAssertEqual(editor(account: pedro, member: owner).removeDecision, .denied(.cannotRemoveOwner))

        var removed = false
        try await editor(account: owner, member: ana, remove: { removed = true }).removeMember()
        XCTAssertTrue(removed)
        do {
            try await editor(account: ana, member: pedro).removeMember()
            XCTFail("Ana has no remove switch")
        } catch {
            XCTAssertEqual(error as? GroupServiceError, .notAllowed(.noPermission))
        }
    }

    // MARK: - Group screen

    func testMembersAreOwnerFirstThenByJoinDateThenFormerMembersGreyed() {
        let rows = details(account: owner).memberRows
        XCTAssertEqual(rows.map(\.uid), [owner, ana, pedro, former])
        XCTAssertTrue(rows[0].isOwner)
        XCTAssertTrue(rows[0].isMe)
        XCTAssertTrue(rows[0].title.hasSuffix("groups.details.youSuffix".localized))
        XCTAssertEqual(rows[0].subtitle, "groups.role.owner".localized)
        XCTAssertEqual(rows[1].subtitle, "groups.preset.memberDefault".localized)
        XCTAssertEqual(rows[2].subtitle, "groups.preset.fullAccess".localized)
        XCTAssertTrue(rows[3].isFormer)
        XCTAssertEqual(rows[3].title, "groups.member.former".localized)
        XCTAssertFalse(rows[3].opensPermissions)
    }

    func testOnlyTheOwnerOpensOtherMembersPermissions() {
        let asOwner = details(account: owner).memberRows
        XCTAssertEqual(asOwner.filter(\.opensPermissions).map(\.uid), [ana, pedro])

        let asAna = details(account: ana)
        XCTAssertTrue(asAna.memberRows.allSatisfy { !$0.opensPermissions })
        XCTAssertEqual(asAna.memberTapDecision(pedro), .denied(.onlyOwner))
        XCTAssertFalse(asAna.isOwner)
    }

    func testInviteFollowsTheInviteSwitch() {
        XCTAssertTrue(details(account: owner).inviteDecision.isAllowed)
        XCTAssertTrue(details(account: pedro).inviteDecision.isAllowed)
        XCTAssertEqual(details(account: ana).inviteDecision, .denied(.noPermission))
        XCTAssertEqual(details(account: former).inviteDecision, .denied(.notAMember))
        XCTAssertFalse(details(account: former).exists)
    }

    func testLeaveIsForMembersAndDeleteForTheOwner() {
        XCTAssertEqual(details(account: owner).decision(.leave), .denied(.ownerCanNotLeave))
        XCTAssertTrue(details(account: owner).decision(.deleteGroup).isAllowed)
        XCTAssertTrue(details(account: ana).decision(.leave).isAllowed)
        XCTAssertEqual(details(account: pedro).decision(.deleteGroup), .denied(.onlyOwner))
    }

    func testDeleteNeedsTheGroupNameTyped() {
        let vm = details(account: owner)
        XCTAssertFalse(vm.deleteConfirmationMatches(""))
        XCTAssertFalse(vm.deleteConfirmationMatches("Cas"))
        XCTAssertTrue(vm.deleteConfirmationMatches("Casa"))
        XCTAssertTrue(vm.deleteConfirmationMatches("  casa "))
    }

    func testNotifySwitchIsOnByDefaultAndPerGroup() {
        let vm = details(account: ana)
        XCTAssertTrue(vm.notifyEnabled)
        vm.notifyEnabled = false
        XCTAssertFalse(GroupActivityNotifier.isEnabled(groupId: groupId, account: ana, defaults: defaults))
        XCTAssertTrue(GroupActivityNotifier.isEnabled(groupId: "other", account: ana, defaults: defaults))
        XCTAssertTrue(details(account: owner).notifyEnabled, "the switch is per login")
    }

    func testTransparentModeStartsOffAndIsNotOfferedYet() {
        XCTAssertFalse(details(account: ana).transparentModeOn)
        XCTAssertFalse(GroupDetailsViewModel.transparentModeAvailable)
    }

    func testOnlyTheOwnerRenames() throws {
        XCTAssertThrowsError(try details(account: pedro).rename(to: "Nova")) { error in
            XCTAssertEqual(error as? GroupServiceError, .notAllowed(.onlyOwner))
        }
        let vm = details(account: owner)
        try vm.rename(to: "  Casa Nova ")
        XCTAssertEqual(GroupSpaceStore.load(groupId: groupId, db: db)?.name, "Casa Nova")
    }

    // MARK: - Create

    func testCreateNeedsANameAndTheOwnershipGate() async throws {
        var switched: SyncSpace?
        var made: (String, String)?
        let vm = CreateGroupViewModel(currency: "BRL", canOwn: { true }, create: { name, currency in
            made = (name, currency)
            return FamilyGroup(id: "new-group", name: name, ownerUid: "me", ownerName: "Me", currency: currency)
        }, switchTo: { switched = $0; return true })
        XCTAssertFalse(vm.isValid)
        vm.name = "   "
        XCTAssertFalse(vm.isValid)
        vm.name = String(repeating: "x", count: CreateGroupViewModel.maxNameLength + 1)
        XCTAssertFalse(vm.isValid)
        vm.name = "  Casa  "
        vm.currency = "USD"
        XCTAssertTrue(vm.isValid)
        let group = try await vm.submit()
        XCTAssertEqual(made?.0, "Casa")
        XCTAssertEqual(made?.1, "USD")
        XCTAssertEqual(group.id, "new-group")
        XCTAssertEqual(switched, .group("new-group"), "the new group becomes the active space")
    }

    /// Only the Create button makes a group: not the keyboard's Done, not the copy switch.
    func testKeyboardDoneAndTheCopySwitchCreateNothing() async throws {
        let created = expectation(description: "no group is created")
        created.isInverted = true
        let vm = CreateGroupViewModel(currency: "BRL", canOwn: { true }, create: { name, currency in
            created.fulfill()
            return FamilyGroup(id: "new-group", name: name, ownerUid: "me", ownerName: "Me", currency: currency)
        }, switchTo: { _ in true })
        await MainActor.run {
            let screen = CreateGroupViewController(viewModel: vm)
            screen.loadViewIfNeeded()
            func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(views) }
            let all = views(screen.view)
            let field = all.compactMap { $0 as? UITextField }.first
            field?.text = "Casa"
            field?.sendActions(for: .editingChanged)
            let toggle = all.compactMap { $0 as? UISwitch }.first
            toggle?.isOn = true
            toggle?.sendActions(for: .valueChanged)
            field?.sendActions(for: .editingDidEndOnExit)
            XCTAssertTrue(vm.isValid, "the button would create it")
        }
        await fulfillment(of: [created], timeout: 0.5)
    }

    func testCreateIsBlockedWhenThePlanCanNotOwnGroups() async {
        let vm = CreateGroupViewModel(canOwn: { false }, create: { _, _ in
            XCTFail("must not create"); throw GroupServiceError.cannotOwnGroups
        }, switchTo: { _ in XCTFail("must not switch"); return false })
        vm.name = "Casa"
        XCTAssertFalse(vm.canOwnGroups)
        XCTAssertFalse(vm.isValid)
        do {
            _ = try await vm.submit()
            XCTFail("expected cannotOwnGroups")
        } catch {
            XCTAssertEqual(error as? GroupServiceError, .cannotOwnGroups)
        }
    }

    // MARK: - Join

    private func invite(owner: String = "Ana") -> GroupInvite {
        GroupInvite(groupName: "Casa", ownerName: owner, target: GroupZoneTarget(groupId: "joined", zoneOwner: "_ana"),
                    accept: nil)
    }

    private func waitFor(_ vm: GroupJoinViewModel, _ done: @escaping (GroupJoinViewModel.State) -> Bool) -> [GroupJoinViewModel.State] {
        var seen: [GroupJoinViewModel.State] = []
        let finished = expectation(description: "join finished")
        vm.onChange = { state in
            seen.append(state)
            if done(state) { finished.fulfill() }
        }
        vm.accept()
        wait(for: [finished], timeout: 5)
        return seen
    }

    func testJoinTextAndPrivacyLines() {
        let vm = GroupJoinViewModel(invite: invite(), join: {})
        XCTAssertEqual(vm.title, "groups.join.title".localized("Casa"))
        XCTAssertEqual(vm.subtitle, "groups.join.subtitle".localized("Ana"))
        XCTAssertEqual(vm.privacyLines.count, 4)
        XCTAssertEqual(vm.privacyLines[3], "groups.privacy.syncAndAlerts".localized,
                       "the lawyer's sync + alerts line is on the join screen")
        XCTAssertEqual(vm.privacyLines[2], "groups.join.privacy.icloud".localized("Ana"))
        XCTAssertEqual(vm.state, .invited)
    }

    /// A Google Drive group must not say the data lives in iCloud (seen on the join screen, 2026-12-15).
    func testJoinPrivacyLineNamesGoogleDriveForADriveGroup() {
        let drive = GroupInvite(groupName: "Casa", ownerName: "Ana",
                                target: .drive(groupId: "g1", folderId: "f1", ownerCloudId: "o1"), accept: nil)
        let vm = GroupJoinViewModel(invite: drive, join: {})
        XCTAssertEqual(vm.privacyLines[2], "groups.join.privacy.drive".localized("Ana"))
        XCTAssertNotEqual(vm.privacyLines[2], "groups.join.privacy.icloud".localized("Ana"))
    }

    func testJoinRunsThePullThenSwitchesToTheGroup() {
        var switched: SyncSpace?
        let gate = DispatchSemaphore(value: 0)
        let vm = GroupJoinViewModel(invite: invite(), join: { _ = gate.wait(timeout: .now() + 2) },
                                    countRows: { 42 }, switchTo: { switched = $0; return true })
        var seen: [GroupJoinViewModel.State] = []
        let joined = expectation(description: "joined")
        let counted = expectation(description: "progress counted")
        counted.assertForOverFulfill = false
        vm.onChange = { state in
            seen.append(state)
            if state == .joining(downloaded: 42) { counted.fulfill(); gate.signal() }
            if case .joined = state { joined.fulfill() }
        }
        vm.accept()
        XCTAssertTrue(vm.isBusy)
        vm.decline()  // ignored while joining
        wait(for: [counted, joined], timeout: 5)
        XCTAssertEqual(seen.first, .joining(downloaded: 0))
        XCTAssertEqual(seen.last, .joined(groupId: "joined"))
        XCTAssertFalse(seen.contains(.declined))
        XCTAssertEqual(switched, .group("joined"))
    }

    func testAFailedJoinSaysSoAndDoesNotSwitch() {
        var switched = false
        let vm = GroupJoinViewModel(invite: invite(), join: { throw GroupServiceError.notSignedIn },
                                    countRows: { 0 }, switchTo: { _ in switched = true; return true })
        let seen = waitFor(vm) { if case .failed = $0 { return true } else { return false } }
        XCTAssertEqual(seen.last, .failed("groups.join.error.signIn".localized))
        XCTAssertFalse(switched)
        XCTAssertFalse(vm.isBusy)
    }

    func testNotNowDeclinesWithoutJoining() {
        let vm = GroupJoinViewModel(invite: invite(), join: { XCTFail("must not join") })
        vm.decline()
        XCTAssertEqual(vm.state, .declined)
    }

    // MARK: - Account deletion warning

    func testAccountDeletionWarningListsOwnedGroupsWithOtherMembers() {
        let casa = FamilyGroup(name: "Casa", ownerUid: owner, ownerName: "A")
        let viagem = FamilyGroup(name: "Viagem", ownerUid: owner, ownerName: "A")
        let lines = AccountDeletionGroupWarning.lines([(viagem, 1), (casa, 2)])
        XCTAssertEqual(lines, ["groups.deleteAccount.line.other".localized("Casa", 2),
                               "groups.deleteAccount.line.one".localized("Viagem")])
        XCTAssertNil(AccountDeletionGroupWarning.message([]))
        XCTAssertTrue(AccountDeletionGroupWarning.message([(casa, 2)])?.hasSuffix("groups.deleteAccount.footer".localized) ?? false)
    }

    func testAccountDeletionWarningComesFromTheGroupsThisLoginOwns() {
        let service = GroupCloudKitService(db: db, backend: ScreensFakeBackend(), backup: { _ in true },
                                           runGroup: { _, _ in SyncRunReport() })
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: groupId, zoneOwner: CKCurrentUserDefaultName), account: owner, db: db)
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: groupId, zoneOwner: "_owner"), account: ana, db: db)
        let owned = service.ownedGroupsWithOtherMembers(account: owner)
        XCTAssertEqual(owned.map(\.group.name), ["Casa"])
        XCTAssertEqual(owned.first?.otherMembers, 2, "Ana and Pedro; the former member does not count")
        XCTAssertTrue(service.ownedGroupsWithOtherMembers(account: ana).isEmpty, "a member is not warned")
    }
}

private final class ScreensFakeBackend: GroupCloudBackend {
    func currentUserRecordName() throws -> String { "_owner" }
    func createZone(_ zoneID: CKRecordZone.ID) throws {}
    func deleteZone(_ zoneID: CKRecordZone.ID) throws {}
    func fetchShare(zoneID: CKRecordZone.ID, scope: CKDatabase.Scope) throws -> CKShare? { nil }
    func saveShare(_ share: CKShare, scope: CKDatabase.Scope) throws -> CKShare { share }
    func leaveShare(zoneID: CKRecordZone.ID) throws {}
    func accept(_ metadata: CKShare.Metadata) throws {}
    func sharedZoneIDs() throws -> [CKRecordZone.ID] { [] }
    func ownGroupZoneIDs() throws -> [CKRecordZone.ID] { [] }
    func ensureSharedSubscription() throws {}
    var container: CKContainer { fatalError("not used") }

}

extension GroupScreensViewModelTests {
    /// Arthur, 2027-01-01: one group in iCloud and in Google Drive.
    func testTheOwnerOfAnICloudGroupCanAlsoKeepItInDrive() {
        func rows(_ account: String) -> [GroupDetailsViewModel.DriveCopyRow] {
            GroupDetailsViewModel(groupId: groupId, account: account, db: db).driveCopyRows
        }
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: groupId, zoneOwner: CKCurrentUserDefaultName), account: owner, db: db)
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: groupId, zoneOwner: "_owner"), account: ana, db: db)
        XCTAssertEqual(rows(owner), [.toggle])
        XCTAssertEqual(rows(ana), [], "only the owner")
        XCTAssertTrue(GroupDriveCopy.setPlace("slots:F,S1,S2", groupId: groupId, db: db))
        XCTAssertEqual(rows(owner), [.toggle, .invite])
        XCTAssertEqual(rows(ana), [])
        XCTAssertEqual(GroupText.placeLabel(groupId: groupId, account: owner, db: db), "groups.switcher.both".localized)
        XCTAssertEqual(GroupText.placeLabel(groupId: groupId, account: ana, db: db), "groups.switcher.both".localized)
    }

    func testTheCopyToDriveSaysHowFarItIsAndWhyItStopped() {
        XCTAssertEqual(GroupDetailsViewModel.progressText(.sending(50, of: 200)).fraction, 0.25)
        XCTAssertNil(GroupDetailsViewModel.progressText(.checking).fraction)
        XCTAssertEqual(GroupDetailsViewModel.stoppedText(.offline), "groups.both.stopped.offline".localized)
        XCTAssertTrue(GroupDetailsViewModel.stoppedText(.other("Google Drive 403")).contains("(Google Drive 403)"))
    }

    /// 2026-12-14: a Drive group said "iCloud" (the label was fixed text).
    func testThePlaceLabelFollowsTheGroupZone() {
        let db = DBHelper(path: FileManager.default.temporaryDirectory.appendingPathComponent("place-\(UUID().uuidString).sqlite"), syncDeviceId: "0000abcd")
        GroupLocalStore.registerZone(.drive(groupId: "G-DRIVE", folderId: "F1", ownerCloudId: nil), account: "acct", db: db)
        GroupLocalStore.registerZone(GroupZoneTarget(groupId: "G-ICLOUD", zoneOwner: "__defaultOwner__"), account: "acct", db: db)
        XCTAssertEqual(GroupText.placeLabel(groupId: "G-DRIVE", account: "acct", db: db), "groups.switcher.drive".localized)
        XCTAssertEqual(GroupText.placeLabel(groupId: "G-ICLOUD", account: "acct", db: db), "groups.switcher.icloud".localized)
        XCTAssertNil(GroupText.placeLabel(groupId: "G-NONE", account: "acct", db: db), "no zone: no guess")
        XCTAssertFalse(SpaceSwitcherViewController.subtitle(memberCount: 2, place: nil).contains("·"))
    }

    /// 2026-12-15: with Background App Refresh off, group changes came hours late and nothing said why.
    func testTheBackgroundRefreshLineShowsOnlyWhenTheSwitchIsOffAndThereIsAGroup() {
        XCTAssertFalse(BackgroundRefreshWarning.shows(.available))
        XCTAssertTrue(BackgroundRefreshWarning.shows(.denied))
        XCTAssertTrue(BackgroundRefreshWarning.shows(.restricted), "Low Power Mode or a profile")
        let personal = SpaceSwitcherViewController.Row(space: .personal, title: "Personal", subtitle: nil)
        let group = SpaceSwitcherViewController.Row(space: .group("G1"), title: "Casa", subtitle: nil)
        XCTAssertFalse(SpaceSwitcherViewController.showsBackgroundRefreshWarning(rows: [personal], status: .denied),
                       "no group: nothing to warn about")
        XCTAssertTrue(SpaceSwitcherViewController.showsBackgroundRefreshWarning(rows: [personal, group], status: .denied))
        XCTAssertFalse(SpaceSwitcherViewController.showsBackgroundRefreshWarning(rows: [personal, group], status: .available))
        for key in ["groups.backgroundRefresh.warning", "groups.backgroundRefresh.openSettings"] {
            XCTAssertNotEqual(key.localized, key, "\(key) has a text")
        }
    }

    /// 2026-12-14: a Drive group delete without Drive access said "Check iCloud".
    func testDriveErrorsNameGoogleDriveNotICloud() {
        XCTAssertEqual(GroupsUI.message(for: DriveSyncError.notConnected), "groups.error.driveAccess".localized)
        XCTAssertEqual(GroupsUI.message(for: DriveSyncError.http(500, "x")), "groups.error.drive".localized)
        XCTAssertFalse("groups.error.drive".localized.contains("iCloud"))
    }
}
