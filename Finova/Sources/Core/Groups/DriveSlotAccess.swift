//
//  DriveSlotAccess.swift
//  Finova
//
//  Google answers "not found" both for a deleted group and for files this person did not pick yet
//  (or must pick again, because they removed Nituva in their Google Account). The two must never be
//  mixed up: the first takes the group off this phone. So the phone remembers which Google login
//  opened a group's files, and only that login's "not found" means "gone".
//

import Foundation

struct DriveSlotAccess {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private static let countKey = "groups.slots.loginCount"
    private static func openedKey(_ folder: String) -> String { "groups.slots.opened.\(folder)" }
    private static func askKey(_ folder: String) -> String { "groups.slots.ask.\(folder)" }

    /// A new value after each time Google took the access back: older picks do not count then.
    private func login(_ me: String) -> String { "\(me)#\(defaults.integer(forKey: Self.countKey))" }

    func accessTakenBack() { defaults.set(defaults.integer(forKey: Self.countKey) + 1, forKey: Self.countKey) }

    /// This login picked (or made, or could open) all files of the group.
    func noteOpened(_ folder: String, me: String) {
        defaults.set(login(me), forKey: Self.openedKey(folder))
        defaults.removeObject(forKey: Self.askKey(folder))
    }

    /// The person must choose the group's files: the group screen shows a row for it.
    func needsPick(_ folder: String) -> Bool { defaults.bool(forKey: Self.askKey(folder)) }
    func setNeedsPick(_ needed: Bool, _ folder: String) {
        if needed { defaults.set(true, forKey: Self.askKey(folder)) } else { defaults.removeObject(forKey: Self.askKey(folder)) }
    }

    /// The group's owner from its files' owners (nil = Google does not show that file). Nil: the group
    /// is gone. Throws `notAllPicked` when the person must choose the files.
    /// `fullDrive`: an older login that may open every file. It must pick too, because that access goes
    /// away, and then the files would look deleted.
    func owner(_ owners: [String?], folder: String, me: String, fullDrive: Bool) throws -> String? {
        let openedBefore = defaults.string(forKey: Self.openedKey(folder)) == login(me)
        if owners.allSatisfy({ $0 == nil }), openedBefore { return nil }
        guard let owner = owners.first ?? nil, owners.allSatisfy({ $0 == owner }),
              owner == me || openedBefore || !fullDrive else {
            setNeedsPick(true, folder)
            throw DriveSlotError.notAllPicked
        }
        noteOpened(folder, me: me)
        return owner
    }
}
