//
//  GroupFaces.swift
//  Finova
//
//  The face (photo, or initials) of each member of a family group, for the transaction list, the
//  history timeline and the member list. Photos come from the member rows (`GroupMemberPhotos`); my own
//  comes from this phone, so a new photo shows at once.
//

import UIKit

extension Notification.Name {
    /// A member's photo or name changed: visible avatars draw again.
    static let groupFacesChanged = Notification.Name("groupFacesChanged")
}

extension GroupMemberPhotos {
    /// The middle square of a photo, 192 px, as a JPEG with none of the original's metadata.
    static func small(_ file: Data) -> Data? { square(file, side: side, quality: 0.7) }

    static func square(_ file: Data, side: Int, quality: Double) -> Data? {
        guard let image = UIImage(data: file), image.size.width > 0, image.size.height > 0 else { return nil }
        let side = CGFloat(side)
        let scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .jpegData(withCompressionQuality: quality) { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: side, height: side))
                image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                      width: size.width, height: size.height))
            }
    }
}

struct GroupFace {
    let name: String
    /// The first name, for a list row. The full name when two members share a first name.
    let shortName: String
    let initials: String
    let isFormer: Bool
    let photo: UIImage?
}

/// Main thread only.
final class GroupFaces {
    static let shared = GroupFaces()

    private struct Loaded {
        let groupId: String
        let account: String?
        let faces: [String: GroupFace]
        let isShared: Bool
    }
    private var loaded: Loaded?

    private init() {
        for name in [Notification.Name.familyGroupsChanged, .activeSpaceChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reset()
            }
        }
    }

    /// Reads the members again the next time a face is asked for.
    func reset() {
        loaded = nil
        NotificationCenter.default.post(name: .groupFacesChanged, object: nil)
    }

    /// The person on a list row: who added it. Nil in the personal space, in a group of one person, and
    /// for an old row with no maker.
    func listFace(of uid: String?) -> GroupFace? {
        guard let uid, let groupId = ActiveSpace.shared.groupId else { return nil }
        let group = load(groupId)
        guard group.isShared else { return nil }
        return group.faces[uid] ?? GroupFace(name: "groups.member.former".localized, shortName: "groups.member.former".localized, initials: "–", isFormer: true, photo: nil)
    }

    /// Who added a wallet entry (`WalletEntry` does not carry it). Nil outside a group.
    func maker(ofEntry uuid: String) -> String? {
        guard ActiveSpace.shared.groupId != nil else { return nil }
        return ActiveSpace.shared.database.queryRows("SELECT created_by_uid FROM WalletEntries WHERE uuid = ?;", [uuid])
            .first?["created_by_uid"] as? String
    }

    func photo(of uid: String?, groupId: String?) -> UIImage? {
        guard let uid, let groupId else { return nil }
        return load(groupId).faces[uid]?.photo
    }

    static func shortName(_ name: String, among names: [String]) -> String {
        func first(_ text: String) -> String { text.split(separator: " ").first.map(String.init) ?? text }
        let short = first(name)
        // "Former member" is not a person's name: it stays whole.
        if name == "groups.member.former".localized { return name }
        return names.filter { first($0).lowercased() == short.lowercased() }.count > 1 ? name : short
    }

    private func load(_ groupId: String) -> Loaded {
        let account = ActiveSpace.shared.currentAccount
        if let loaded, loaded.groupId == groupId, loaded.account == account { return loaded }
        let db = ActiveSpace.shared.database
        let members = GroupSpaceStore.loadMembers(groupId: groupId, db: db)
        var photos = GroupMemberPhotos.load(groupId: groupId, db: db)
        if let account, let file = ProfileImageManager.shared.imageData(for: account),
           let mine = GroupMemberPhotos.small(file) {
            photos[account] = mine
        }
        var faces: [String: GroupFace] = [:]
        let names = members.map(GroupText.displayName)
        for (member, name) in zip(members, names) {
            faces[member.uid] = GroupFace(name: name, shortName: Self.shortName(name, among: names), initials: member.isRemoved ? "–" : GroupText.initials(name),
                                          isFormer: member.isRemoved,
                                          photo: member.isRemoved ? nil : photos[member.uid].flatMap(UIImage.init(data:)))
        }
        let made = Loaded(groupId: groupId, account: account, faces: faces, isShared: members.count > 1)
        loaded = made
        return made
    }
}
