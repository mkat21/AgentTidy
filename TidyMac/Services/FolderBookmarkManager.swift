import AppKit
import Foundation

/// Manages persistent (and security-scoped when sandboxed) bookmarks for watched and destination folders.
@MainActor
final class FolderBookmarkManager: ObservableObject {
    @Published private(set) var accessStates: [WatchedFolderKind: FolderAccessState] = [:]

    private let userDefaults: UserDefaults
    private nonisolated(unsafe) var activeSecurityScopedURLs: [URL] = []

    /// True when the process is running inside the macOS App Sandbox.
    var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        refreshAllStates()
    }

    deinit {
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Resolves persisted bookmarks for all watched folders and verifies filesystem readability.
    func refreshAllStates() {
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedURLs.removeAll()

        var updated: [WatchedFolderKind: FolderAccessState] = [:]
        for kind in WatchedFolderKind.allCases {
            updated[kind] = resolveState(for: kind)
        }
        accessStates = updated
    }

    /// Returns the resolved URL for a watched folder (bookmarked URL if saved, otherwise default system URL).
    func url(for kind: WatchedFolderKind) -> URL {
        accessStates[kind]?.resolvedURL ?? kind.defaultURL
    }

    /// Prompts the user via `NSOpenPanel` to grant persistent folder access for a watched folder.
    @discardableResult
    func requestAccess(for kind: WatchedFolderKind) -> FolderAccessState {
        let panel = NSOpenPanel()
        panel.title = "Grant Access to \(kind.displayName)"
        panel.message = "Select your \(kind.displayName) folder so AgentTidy can monitor and organize it automatically across reboots."
        panel.prompt = "Grant Access"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = false
        panel.directoryURL = url(for: kind)

        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        if response == .OK, let selectedURL = panel.url {
            do {
                try saveBookmark(for: selectedURL, key: kind.bookmarkStorageKey)
                let state = resolveState(for: kind)
                accessStates[kind] = state
                return state
            } catch {
                let state = FolderAccessState(
                    kind: kind,
                    resolvedURL: selectedURL,
                    hasBookmark: false,
                    isAccessible: checkAccess(at: selectedURL),
                    lastVerified: Date(),
                    errorMessage: "Failed to save bookmark: \(error.localizedDescription)"
                )
                accessStates[kind] = state
                return state
            }
        }

        let current = resolveState(for: kind)
        accessStates[kind] = current
        return current
    }

    /// Opens a directory picker for rule destinations or screenshot archive folders, saving an auxiliary bookmark.
    func pickDirectory(
        title: String,
        message: String,
        startingAt initialURL: URL? = nil,
        bookmarkKey: String? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = "Choose Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let initialURL {
            panel.directoryURL = initialURL
        }

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let chosen = panel.url else {
            return nil
        }

        if let bookmarkKey {
            try? saveBookmark(for: chosen, key: bookmarkKey)
        }
        return chosen
    }

    /// Resolves an auxiliary bookmarked folder (e.g., Screenshot archive folder) if one exists.
    func resolveAuxiliaryURL(forKey key: String, fallback: URL) -> URL {
        guard let data = userDefaults.data(forKey: key) else {
            return fallback
        }
        var isStale = false
        let options: URL.BookmarkResolutionOptions = isSandboxed ? [.withSecurityScope] : []
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: options,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return fallback
        }
        if isStale {
            try? saveBookmark(for: url, key: key)
        }
        if isSandboxed && url.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs.append(url)
        }
        return url
    }

    /// Removes a stored bookmark for a watched folder and refreshes status.
    func clearBookmark(for kind: WatchedFolderKind) {
        userDefaults.removeObject(forKey: kind.bookmarkStorageKey)
        accessStates[kind] = resolveState(for: kind)
    }

    // MARK: - Private Helpers

    private func saveBookmark(for url: URL, key: String) throws {
        let options: URL.BookmarkCreationOptions = isSandboxed ? [.withSecurityScope] : [.minimalBookmark]
        let data = try url.bookmarkData(
            options: options,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        userDefaults.set(data, forKey: key)
    }

    private func resolveState(for kind: WatchedFolderKind) -> FolderAccessState {
        guard let data = userDefaults.data(forKey: kind.bookmarkStorageKey) else {
            let fallback = kind.defaultURL
            return FolderAccessState(
                kind: kind,
                resolvedURL: fallback,
                hasBookmark: false,
                isAccessible: checkAccess(at: fallback),
                lastVerified: Date(),
                errorMessage: nil
            )
        }

        var isStale = false
        let options: URL.BookmarkResolutionOptions = isSandboxed ? [.withSecurityScope] : []
        do {
            let resolved = try URL(
                resolvingBookmarkData: data,
                options: options,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if isStale {
                try? saveBookmark(for: resolved, key: kind.bookmarkStorageKey)
            }
            if isSandboxed && resolved.startAccessingSecurityScopedResource() {
                activeSecurityScopedURLs.append(resolved)
            }
            let accessible = checkAccess(at: resolved)
            return FolderAccessState(
                kind: kind,
                resolvedURL: resolved,
                hasBookmark: true,
                isAccessible: accessible,
                lastVerified: Date(),
                errorMessage: accessible ? nil : "Folder is currently unreadable. Re-grant access."
            )
        } catch {
            let fallback = kind.defaultURL
            return FolderAccessState(
                kind: kind,
                resolvedURL: fallback,
                hasBookmark: false,
                isAccessible: checkAccess(at: fallback),
                lastVerified: Date(),
                errorMessage: "Bookmark could not be resolved: \(error.localizedDescription)"
            )
        }
    }

    private func checkAccess(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: url.path) else { return false }
        // Attempt a lightweight directory listing to verify macOS TCC permission.
        return (try? fm.contentsOfDirectory(atPath: url.path)) != nil
    }
}
