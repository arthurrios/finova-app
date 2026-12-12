//
//  GroupInvite.swift
//  Finova
//
//  An invite to a family group the user has not joined yet (step 6b): what the join screen shows
//  ("Join Casa? Ana invited you") before anything is accepted. From an iCloud share link, or from
//  the DEBUG groups demo.
//

import CloudKit
import Foundation

struct GroupInvite {
    let groupName: String
    let ownerName: String
    let target: GroupZoneTarget
    /// The iCloud share to accept on Join. Nil for demo invites.
    let accept: CKShare.Metadata?

    init(groupName: String, ownerName: String, target: GroupZoneTarget, accept: CKShare.Metadata?) {
        self.groupName = groupName
        self.ownerName = ownerName
        self.target = target
        self.accept = accept
    }

    /// Nil when the share is not a Nituva family group.
    init?(metadata: CKShare.Metadata) {
        guard let target = GroupZoneTarget(zoneID: metadata.share.recordID.zoneID) else { return nil }
        let title = metadata.share[CKShare.SystemFieldKey.title] as? String
        let owner = metadata.ownerIdentity.nameComponents.map {
            PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
        }
        self.init(groupName: title ?? "", ownerName: owner ?? "", target: target, accept: metadata)
    }
}
