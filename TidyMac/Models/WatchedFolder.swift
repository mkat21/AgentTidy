import Foundation

/// The core system directories monitored by AgentTidy.
enum WatchedFolderKind: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case downloads
    case desktop
    case applications

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .downloads: return "Downloads"
        case .desktop: return "Desktop"
        case .applications: return "Applications"
        }
    }

    var systemImage: String {
        switch self {
        case .downloads: return "arrow.down.circle"
        case .desktop: return "menubar.dock.rectangle"
        case .applications: return "square.grid.2x2"
        }
    }

    var purposeDescription: String {
        switch self {
        case .downloads:
            return "Watch incoming downloads, sort project files, archive screenshots, and match app installers."
        case .desktop:
            return "Clean up stray files older than 24 hours and archive old macOS screenshots."
        case .applications:
            return "Detect newly installed .app bundles to trigger smart .dmg/.pkg cleanup prompts."
        }
    }

    var defaultURL: URL {
        switch self {
        case .downloads:
            return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        case .desktop:
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        case .applications:
            return URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
    }

    var bookmarkStorageKey: String {
        "AgentTidy.Bookmark.\(rawValue)"
    }
}

/// Access verification state for a watched folder.
struct FolderAccessState: Equatable, Sendable {
    let kind: WatchedFolderKind
    let resolvedURL: URL
    let hasBookmark: Bool
    let isAccessible: Bool
    let lastVerified: Date?
    let errorMessage: String?

    var statusLabel: String {
        if hasBookmark && isAccessible {
            return "Granted"
        } else if isAccessible {
            return "Accessible (No Bookmark)"
        } else {
            return "Needs Access"
        }
    }
}
