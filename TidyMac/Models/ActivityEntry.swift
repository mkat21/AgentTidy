import Foundation

/// Kind of automated action recorded in AgentTidy's activity log.
enum ActivityActionType: String, Codable, Sendable {
    case movedFile
    case archivedScreenshots
    case trashedInstaller
    case cleanedDisk
    case revertedMove

    var iconName: String {
        switch self {
        case .movedFile: return "folder.badge.arrow.right"
        case .archivedScreenshots: return "archivebox.fill"
        case .trashedInstaller: return "trash.fill"
        case .cleanedDisk: return "internaldrive"
        case .revertedMove: return "arrow.uturn.backward.circle.fill"
        }
    }
}

/// Persistent undoable log entry recording every automated file action.
struct ActivityEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let originalPath: String
    let newPath: String
    let timestamp: Date
    let ruleName: String
    let actionType: ActivityActionType
    let fileSizeBytes: Int64
    var isUndone: Bool
    let detail: String?

    init(
        id: UUID = UUID(),
        originalPath: String,
        newPath: String,
        timestamp: Date = Date(),
        ruleName: String,
        actionType: ActivityActionType = .movedFile,
        fileSizeBytes: Int64 = 0,
        isUndone: Bool = false,
        detail: String? = nil
    ) {
        self.id = id
        self.originalPath = originalPath
        self.newPath = newPath
        self.timestamp = timestamp
        self.ruleName = ruleName
        self.actionType = actionType
        self.fileSizeBytes = fileSizeBytes
        self.isUndone = isUndone
        self.detail = detail
    }

    var fileName: String {
        let candidate = newPath.isEmpty ? originalPath : newPath
        return URL(fileURLWithPath: candidate).lastPathComponent
    }

    var canUndo: Bool {
        actionType == .movedFile && !isUndone && !newPath.isEmpty && !originalPath.isEmpty
    }

    var displayPathForIcon: String {
        let fm = FileManager.default
        if !newPath.isEmpty && fm.fileExists(atPath: newPath) {
            return newPath
        }
        if !originalPath.isEmpty && fm.fileExists(atPath: originalPath) {
            return originalPath
        }
        return newPath.isEmpty ? originalPath : newPath
    }
}
