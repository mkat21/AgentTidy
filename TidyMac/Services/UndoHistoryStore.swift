import Foundation

enum UndoError: LocalizedError {
    case entryNotFound
    case alreadyUndone
    case notUndoable
    case sourceMissing(String)

    var errorDescription: String? {
        switch self {
        case .entryNotFound:
            return "The activity entry could not be found."
        case .alreadyUndone:
            return "This action has already been undone."
        case .notUndoable:
            return "Only file move actions can be automatically undone."
        case .sourceMissing(let path):
            return "The moved file is no longer at \(PathHelpers.abbreviatePath(path))."
        }
    }
}

/// Persists automated actions in a local JSON log and supports single-item or last-action Undo.
@MainActor
final class UndoHistoryStore: ObservableObject {
    @Published private(set) var entries: [ActivityEntry] = []

    private let storageURL: URL
    private let fileManager: FileManager
    private let maxEntries: Int

    init(
        storageURL: URL = PathHelpers.appSupportDirectory.appendingPathComponent("undo_history.json"),
        fileManager: FileManager = .default,
        maxEntries: Int = 500
    ) {
        self.storageURL = storageURL
        self.fileManager = fileManager
        self.maxEntries = maxEntries
        load()
    }

    var latestUndoableEntry: ActivityEntry? {
        entries.first(where: { $0.canUndo })
    }

    /// Records a new entry at the top of the activity log and persists to disk.
    func record(_ entry: ActivityEntry) {
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        save()
    }

    /// Reverts the most recent undoable file move action.
    @discardableResult
    func undoLastAction() throws -> ActivityEntry {
        guard let latest = latestUndoableEntry else {
            throw UndoError.entryNotFound
        }
        return try undo(entryID: latest.id)
    }

    /// Reverts a specific file move entry back to its original path (collision-safe).
    @discardableResult
    func undo(entryID: UUID) throws -> ActivityEntry {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else {
            throw UndoError.entryNotFound
        }
        let entry = entries[index]
        guard !entry.isUndone else {
            throw UndoError.alreadyUndone
        }
        guard entry.canUndo else {
            throw UndoError.notUndoable
        }

        let currentURL = URL(fileURLWithPath: entry.newPath)
        guard fileManager.fileExists(atPath: currentURL.path) else {
            throw UndoError.sourceMissing(entry.newPath)
        }

        let originalURL = URL(fileURLWithPath: entry.originalPath)
        let originalDir = originalURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: originalDir.path) {
            try fileManager.createDirectory(at: originalDir, withIntermediateDirectories: true)
        }

        let targetURL = PathHelpers.uniqueDestinationURL(
            for: originalURL.lastPathComponent,
            in: originalDir,
            fileManager: fileManager
        )

        try fileManager.moveItem(at: currentURL, to: targetURL)

        entries[index].isUndone = true
        let revertEntry = ActivityEntry(
            originalPath: entry.newPath,
            newPath: targetURL.path,
            timestamp: Date(),
            ruleName: "Undo: \(entry.ruleName)",
            actionType: .revertedMove,
            fileSizeBytes: entry.fileSizeBytes,
            isUndone: true,
            detail: "Restored to \(PathHelpers.abbreviatePath(targetURL.deletingLastPathComponent()))"
        )
        entries.insert(revertEntry, at: 0)
        save()
        return revertEntry
    }

    /// Clears all recorded history entries.
    func clearHistory() {
        entries.removeAll()
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard fileManager.fileExists(atPath: storageURL.path) else {
            entries = []
            return
        }
        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([ActivityEntry].self, from: data)
        } catch {
            entries = []
        }
    }

    private func save() {
        do {
            let parent = storageURL.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(entries)
            try data.write(to: storageURL, options: [.atomic])
        } catch {
            // Non-fatal persistence error; keep in-memory state consistent.
        }
    }
}
