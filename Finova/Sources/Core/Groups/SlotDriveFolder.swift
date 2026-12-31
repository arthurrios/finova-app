//
//  SlotDriveFolder.swift
//  Finova
//
//  A group folder made of fixed files, for the small Google access `drive.file`
//  (docs/drive-file-groups-plan.md). With that access a member sees only the files they picked once,
//  never a file added later. So the owner makes a fixed set of files ("slots"), one per person, and
//  every new change goes INTO the person's slot instead of into a new file.
//
//  `DriveSyncCloud` does not know this: it still lists, reads and creates numbered files. Each of
//  those "files" is an entry inside a slot here.
//
//  - Join proof: an entry counts only when the slot's last writer is the slot's person (both come from
//    Google or the group owner). The entry then carries that person as its owner stamp.
//  - Two phones of one person share a slot, and Drive has no "write only if unchanged". So a write is
//    checked after it: a version of the same person that came in between is read and merged.
//  - A phone keeps its own entries (`DriveSlotJournal`). If someone overwrote the slot, the next write
//    puts them back.
//

import Foundation

/// One person's file in the group folder.
struct DriveSlot: Equatable {
    let id: String
    /// Google permission id of the person it belongs to; nil when it is still free.
    let person: String?
    /// The newest version of the file, and who wrote it.
    let revision: String
    let lastWriter: String?
}

struct DriveSlotRevision: Equatable {
    let id: String
    let writer: String?
}

/// The Drive calls slots need. The app uses `DriveSlotRESTStore`; tests use a fake.
protocol DriveSlotStore: AnyObject {
    func slots(space: String) throws -> [DriveSlot]
    /// Oldest first.
    func revisions(slot: String) throws -> [DriveSlotRevision]
    func read(slot: String, revision: String) throws -> Data
    /// Replaces the whole content; returns the new version's id.
    func write(slot: String, data: Data) throws -> String
}

/// The entries this phone wrote, kept on the phone.
protocol DriveSlotJournal: AnyObject {
    func load() -> [DriveSlotEntry]
    func save(_ entries: [DriveSlotEntry]) throws
}

struct DriveSlotEntry: Codable, Equatable {
    let id: String
    let name: String
    let properties: [String: String]
    let data: Data
}

/// The content of a slot. `gone` keeps the ids of deleted entries, so a merge can not bring them back.
struct DriveSlotContent: Codable, Equatable {
    var version = 1
    var entries: [DriveSlotEntry] = []
    var gone: [String] = []

    mutating func merge(_ other: DriveSlotContent) {
        gone = Set(gone).union(other.gone).sorted()
        add(other.entries)
    }

    mutating func add(_ more: [DriveSlotEntry]) {
        let known = Set(entries.map(\.id))
        let dead = Set(gone)
        entries = (entries + more.filter { !known.contains($0.id) }).filter { !dead.contains($0.id) }
    }

    static func decode(_ data: Data, slot: String) throws -> DriveSlotContent {
        if data.isEmpty { return DriveSlotContent() }
        guard let content = try? JSONDecoder().decode(DriveSlotContent.self, from: data) else {
            throw DriveSyncError.badFile("slot \(slot)")
        }
        // A newer app may have changed the format. Never overwrite what this version can not read.
        guard content.version == 1 else { throw DriveSlotError.needsNewerApp }
        return content
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }
}

enum DriveSlotError: Error, Equatable {
    /// This Google account has no slot, or did not pick it yet.
    case noSlot
    case needsNewerApp
    /// Other phones wrote at the same moment too many times; the next sync tries again.
    case busy
}

final class SlotDriveFolder: DriveAPI, @unchecked Sendable {
    static let maxTries = 5

    private let store: DriveSlotStore
    private let space: String
    private let me: String
    private let journal: DriveSlotJournal
    private let lock = NSRecursiveLock()
    /// Slot contents already read, by "slot@version". A version never changes.
    private var known: [String: DriveSlotContent] = [:]

    init(store: DriveSlotStore, space: String, me: String, journal: DriveSlotJournal) {
        self.store = store
        self.space = space
        self.me = me
        self.journal = journal
    }

    // MARK: - DriveAPI

    func list(properties: [String: String]) throws -> [DriveFile] {
        try lock.withLock {
            var out: [DriveFile] = []
            var live: Set<String> = []
            for slot in try store.slots(space: space) {
                guard let person = slot.person else { continue }
                guard slot.lastWriter == person else {
                    // A new slot is written by the owner (empty). Anything else is not this person's word.
                    logWarning("[Groups] Slot \(slot.id.prefix(6)) skipped: its last writer is not its person")
                    continue
                }
                live.insert(Self.key(slot.id, slot.revision))
                let content = try content(slot: slot.id, revision: slot.revision)
                out += content.entries
                    .filter { entry in properties.allSatisfy { entry.properties[$0.key] == $0.value } }
                    .map { Self.file($0, slot: slot.id, revision: slot.revision, person: person) }
            }
            known = known.filter { live.contains($0.key) }
            return out
        }
    }

    func download(id: String) throws -> Data {
        try lock.withLock {
            let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { throw DriveSyncError.badFile(id) }
            guard let entry = try content(slot: parts[0], revision: parts[1]).entries.first(where: { $0.id == parts[2] }) else {
                throw DriveSyncError.http(404, "no entry")
            }
            return entry.data
        }
    }

    func create(name: String, properties: [String: String], data: Data) throws -> DriveFile {
        try lock.withLock {
            let entry = DriveSlotEntry(id: UUID().uuidString.lowercased(), name: name, properties: properties, data: data)
            let slot = try mySlot()
            let revision = try update(slot) { $0.add([entry]) }
            // Kept only once Google has it: a failed send is sent again by sync with the same number.
            try journal.save(journal.load() + [entry])
            return Self.file(entry, slot: slot.id, revision: revision, person: me)
        }
    }

    func delete(id: String) throws {
        try lock.withLock {
            let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            let slot = try mySlot()
            // Another person's entries are not this phone's to delete.
            guard parts.count == 3, parts[0] == slot.id else { throw DriveSyncError.http(403, "not my slot") }
            try journal.save(journal.load().filter { $0.id != parts[2] })
            _ = try update(slot) { content in
                content.gone = Set(content.gone).union([parts[2]]).sorted()
                content.add([])
            }
        }
    }

    /// Puts this phone's entries back when the slot lost them. Returns true when it wrote.
    @discardableResult
    func repair() throws -> Bool {
        try lock.withLock {
            let slot = try mySlot()
            let own = journal.load()
            guard !own.isEmpty else { return false }
            if slot.lastWriter == me {
                let content = try content(slot: slot.id, revision: slot.revision)
                let there = Set(content.entries.map(\.id)).union(content.gone)
                if own.allSatisfy({ there.contains($0.id) }) { return false }
            }
            logWarning("[Groups] This phone's entries were missing in its slot; sending them again")
            _ = try update(slot) { _ in }
            return true
        }
    }

    // MARK: - Writing

    private func mySlot() throws -> DriveSlot {
        let mine = try store.slots(space: space).filter { $0.person == me }.sorted { $0.id < $1.id }
        guard let slot = mine.first else { throw DriveSlotError.noSlot }
        return slot
    }

    /// Reads this person's newest version, changes it, writes it, and then looks for versions this
    /// write did not include. Two phones writing at once both land here: the later one always sees the
    /// earlier one's version, so nothing is lost.
    private func update(_ slot: DriveSlot, _ change: (inout DriveSlotContent) -> Void) throws -> String {
        var content = DriveSlotContent()
        // One read of the list: a version that comes after it is "missed" below, never skipped.
        let before = try store.revisions(slot: slot.id)
        if let newest = before.last(where: { $0.writer == me }) {
            content = try self.content(slot: slot.id, revision: newest.id)
        }
        // Older versions were merged by the writer of the newest one. If that phone stopped halfway,
        // `repair` on the other phone puts its entries back.
        var skip = Set(before.map(\.id))
        for _ in 0..<Self.maxTries {
            content.add(journal.load())
            change(&content)
            let written = try store.write(slot: slot.id, data: content.encoded())
            known[Self.key(slot.id, written)] = content
            skip.insert(written)
            let missed = try store.revisions(slot: slot.id).filter { $0.writer == me && !skip.contains($0.id) }
            if missed.isEmpty { return written }
            for revision in missed {
                content.merge(try self.content(slot: slot.id, revision: revision.id))
                skip.insert(revision.id)
            }
        }
        throw DriveSlotError.busy
    }

    private func content(slot: String, revision: String) throws -> DriveSlotContent {
        let key = Self.key(slot, revision)
        if let ready = known[key] { return ready }
        let content = try DriveSlotContent.decode(store.read(slot: slot, revision: revision), slot: slot)
        known[key] = content
        return content
    }

    private static func key(_ slot: String, _ revision: String) -> String { "\(slot)@\(revision)" }

    private static func file(_ entry: DriveSlotEntry, slot: String, revision: String, person: String) -> DriveFile {
        DriveFile(id: "\(slot)/\(revision)/\(entry.id)", name: entry.name, appProperties: entry.properties,
                  owners: [DriveFileOwner(permissionId: person)])
    }
}
