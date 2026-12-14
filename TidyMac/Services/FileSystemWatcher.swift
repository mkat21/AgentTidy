import Foundation

/// Debounced macOS directory monitor built on `DispatchSource.makeFileSystemObjectSource`.
/// Watches `~/Downloads`, `~/Desktop`, and `/Applications` with a 1.5-second debounce window
/// so partial downloads (`.crdownload`, `.download`, `.part`) are ignored until complete.
final class FileSystemWatcher: @unchecked Sendable {
    typealias ChangeHandler = @Sendable (WatchedFolderKind, URL) -> Void

    private let queue = DispatchQueue(label: "com.agenttidy.filesystem.watcher", qos: .utility)
    private let debounceInterval: TimeInterval
    private let onChange: ChangeHandler

    private var sources: [WatchedFolderKind: DispatchSourceFileSystemObject] = [:]
    private var watchedURLs: [WatchedFolderKind: URL] = [:]
    private var pendingWorkItems: [WatchedFolderKind: DispatchWorkItem] = [:]
    private var isRunning = false

    init(debounceInterval: TimeInterval = 1.5, onChange: @escaping ChangeHandler) {
        self.debounceInterval = debounceInterval
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Starts watching the specified folders. Calling again cleanly restarts watchers for updated URLs.
    func start(folders: [WatchedFolderKind: URL]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopInternal()
            self.watchedURLs = folders
            self.isRunning = true

            for (kind, url) in folders {
                self.attachWatcher(for: kind, url: url)
            }
        }
    }

    /// Stops all active file system monitors and cancels pending debounced callbacks.
    func stop() {
        queue.async { [weak self] in
            self?.stopInternal()
        }
    }

    // MARK: - Internal Implementation

    private func stopInternal() {
        isRunning = false
        for (_, workItem) in pendingWorkItems {
            workItem.cancel()
        }
        pendingWorkItems.removeAll()

        for (_, source) in sources {
            source.cancel()
        }
        sources.removeAll()
    }

    private func attachWatcher(for kind: WatchedFolderKind, url: URL) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            return
        }

        let mask: DispatchSource.FileSystemEvent = [.write, .extend, .rename, .delete, .attrib, .link]
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: mask,
            queue: queue
        )

        source.setEventHandler { [weak self] in
            guard let self, self.isRunning else { return }
            let flags = source.data

            // If directory was renamed or deleted, re-attach after debounce.
            if flags.contains(.delete) || flags.contains(.rename) {
                source.cancel()
                self.sources.removeValue(forKey: kind)
                self.queue.asyncAfter(deadline: .now() + self.debounceInterval) { [weak self] in
                    guard let self, self.isRunning, let targetURL = self.watchedURLs[kind] else { return }
                    self.attachWatcher(for: kind, url: targetURL)
                    self.scheduleDebouncedCallback(for: kind, url: targetURL)
                }
                return
            }

            self.scheduleDebouncedCallback(for: kind, url: url)
        }

        source.setCancelHandler {
            close(fd)
        }

        sources[kind] = source
        source.resume()
    }

    private func scheduleDebouncedCallback(for kind: WatchedFolderKind, url: URL) {
        pendingWorkItems[kind]?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.pendingWorkItems.removeValue(forKey: kind)

            // If a directory currently only has active partial downloads settling, defer once more.
            if kind == .downloads && self.hasRecentlyModifiedPartialDownloads(in: url) {
                self.queue.asyncAfter(deadline: .now() + self.debounceInterval) { [weak self] in
                    guard let self, self.isRunning else { return }
                    self.onChange(kind, url)
                }
                return
            }

            self.onChange(kind, url)
        }

        pendingWorkItems[kind] = workItem
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }

    /// Checks whether a directory contains a partial download file modified in the last 3 seconds.
    private func hasRecentlyModifiedPartialDownloads(in directory: URL) -> Bool {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return false
        }

        let now = Date()
        for fileURL in contents where PathHelpers.isPartialOrIgnoredFile(fileURL) {
            let name = fileURL.lastPathComponent
            if name.hasPrefix(".") { continue }
            if let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]),
               let modDate = values.contentModificationDate,
               now.timeIntervalSince(modDate) < 3.0 {
                return true
            }
        }
        return false
    }
}
