import Foundation

/// Files picked together, still to review. One at a time: each file is read only when its turn
/// comes, so it is checked against the rows the files before it added. Each file is its own
/// import, with its own review and its own undo. Kept apart from the view model so it can be tested.
struct ImportFileQueue<Item> {
    private var items: [Item] = []
    private var total = 0

    /// "2 of 3" for the file under review, nil for a single file.
    private(set) var position: (current: Int, total: Int)?

    /// The newest added row over all files of this pick. The dashboard opens on its month after
    /// the last file.
    private(set) var newestAddedDate: Date?

    var hasMore: Bool { !items.isEmpty }

    /// Replaces the queue with a new pick. Call [next] to get the first file.
    mutating func start(_ items: [Item]) {
        self.items = items
        total = items.count
        position = nil
        newestAddedDate = nil
    }

    /// The next file, or nil when none is left.
    mutating func next() -> Item? {
        guard !items.isEmpty else {
            position = nil
            return nil
        }
        let item = items.removeFirst()
        position = total > 1 ? (total - items.count, total) : nil
        return item
    }

    mutating func noteAdded(newest: Date?) {
        guard let newest else { return }
        newestAddedDate = max(newestAddedDate ?? newest, newest)
    }
}
