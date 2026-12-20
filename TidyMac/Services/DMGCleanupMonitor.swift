import AppKit
import Foundation

/// Mounted disk image metadata mapped from `hdiutil info -plist` and `NSWorkspace` mount events.
struct MountedVolumeInfo: Equatable, Sendable {
    let volumeURL: URL
    let volumeName: String
    let imagePath: String?
    let mountedAt: Date
}

/// A search location (Downloads or Desktop) scanned for `.dmg`/`.pkg` installers of installed apps.
struct InstallerSearchLocation: Equatable, Sendable {
    let kind: WatchedFolderKind
    let url: URL
}

/// Monitors `/Applications` (and `~/Applications`) for installed `.app` bundles and cross-references
/// `~/Downloads` AND `~/Desktop` (plus mounted disk images) to detect and trash matching `.dmg`/`.pkg` installers.
final class DMGCleanupMonitor: @unchecked Sendable {
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.agenttidy.dmg.monitor", qos: .utility)

    private var knownApps: Set<String> = []
    private var mountedVolumes: [String: MountedVolumeInfo] = [:]
    private var dismissedInstallerPaths: Set<String> = []
    private var mountObserver: NSObjectProtocol?
    private var unmountObserver: NSObjectProtocol?

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    deinit {
        stopObservingWorkspace()
    }

    /// Captures the initial baseline of installed `.app` bundles and starts listening to disk mount/unmount notifications.
    func start(applicationsURL: URL) {
        queue.sync {
            knownApps = snapshotInstalledApps(primaryApplicationsURL: applicationsURL)
            refreshMountedDiskImages()
        }
        startObservingWorkspace()
    }

    /// Stops `NSWorkspace` volume mount/unmount observers.
    func stopObservingWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        if let mountObserver {
            center.removeObserver(mountObserver)
            self.mountObserver = nil
        }
        if let unmountObserver {
            center.removeObserver(unmountObserver)
            self.unmountObserver = nil
        }
    }

    /// Records that the user chose to keep an installer so it is not re-prompted repeatedly.
    func markDismissed(installerPath: String) {
        queue.async { [weak self] in
            self?.dismissedInstallerPaths.insert(installerPath)
        }
    }

    /// Clears dismissed installer paths (e.g., when the user explicitly triggers a fresh manual scan).
    func clearDismissed() {
        queue.async { [weak self] in
            self?.dismissedInstallerPaths.removeAll()
        }
    }

    /// Diffs installed `.app` bundles against the last known snapshot and matches any newly added `.app` bundles
    /// against `.dmg`/`.pkg` installers across `searchLocations` (`~/Downloads` and `~/Desktop`).
    func detectNewInstallerMatches(
        applicationsURL: URL,
        searchLocations: [InstallerSearchLocation],
        minimumFileSizeMB: Int,
        existingPendingPaths: Set<String>,
        lookbackHours: Double? = nil
    ) -> [PendingDMGCleanup] {
        queue.sync {
            let currentApps = snapshotInstalledApps(primaryApplicationsURL: applicationsURL)
            let newlyAddedPaths = currentApps.subtracting(knownApps)
            knownApps = currentApps

            guard !newlyAddedPaths.isEmpty else {
                return []
            }

            refreshMountedDiskImages()
            let minBytes = Int64(max(0, minimumFileSizeMB)) * 1_000_000
            let installedApps = buildInstalledAppCatalog(from: newlyAddedPaths)

            return matchInstallers(
                in: searchLocations,
                against: installedApps,
                minBytes: minBytes,
                existingPendingPaths: existingPendingPaths,
                lookbackHours: lookbackHours,
                includeDismissed: false
            )
        }
    }

    /// Scans `~/Downloads` and `~/Desktop` for ALL `.dmg` / `.pkg` / `.mpkg` files whose corresponding app
    /// is currently installed in `/Applications` or `~/Applications` (regardless of install or download age).
    func scanInstalledAppInstallers(
        applicationsURL: URL,
        searchLocations: [InstallerSearchLocation],
        minimumFileSizeMB: Int,
        existingPendingPaths: Set<String>,
        includeDismissed: Bool = false
    ) -> [PendingDMGCleanup] {
        queue.sync {
            refreshMountedDiskImages()
            let minBytes = Int64(max(0, minimumFileSizeMB)) * 1_000_000

            let allApps = snapshotInstalledApps(primaryApplicationsURL: applicationsURL)
            knownApps.formUnion(allApps)

            guard !allApps.isEmpty else { return [] }
            let installedApps = buildInstalledAppCatalog(from: allApps)

            return matchInstallers(
                in: searchLocations,
                against: installedApps,
                minBytes: minBytes,
                existingPendingPaths: existingPendingPaths,
                lookbackHours: nil,
                includeDismissed: includeDismissed
            )
        }
    }

    /// Moves a matched `.dmg`/`.pkg` installer to Trash, optionally auto-ejecting its mounted disk image first.
    func trashInstaller(
        _ cleanup: PendingDMGCleanup,
        autoEjectMountedImage: Bool
    ) throws -> Int64 {
        if autoEjectMountedImage {
            ejectMountedVolumeIfNeeded(for: cleanup)
        }

        let installerURL = URL(fileURLWithPath: cleanup.installerPath)
        guard fileManager.fileExists(atPath: installerURL.path) else {
            return 0
        }

        let size = PathHelpers.fileSize(at: installerURL)
        try fileManager.trashItem(at: installerURL, resultingItemURL: nil)
        return size > 0 ? size : cleanup.installerSizeBytes
    }

    // MARK: - Workspace Volume Observation

    private func startObservingWorkspace() {
        stopObservingWorkspace()
        let center = NSWorkspace.shared.notificationCenter

        mountObserver = center.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            self.queue.async {
                self.refreshMountedDiskImages()
                if let volumeURL, self.mountedVolumes[volumeURL.path] == nil {
                    self.mountedVolumes[volumeURL.path] = MountedVolumeInfo(
                        volumeURL: volumeURL,
                        volumeName: volumeURL.lastPathComponent,
                        imagePath: nil,
                        mountedAt: Date()
                    )
                }
            }
        }

        unmountObserver = center.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                self.queue.async {
                    self.mountedVolumes.removeValue(forKey: volumeURL.path)
                }
            }
        }
    }

    private func ejectMountedVolumeIfNeeded(for cleanup: PendingDMGCleanup) {
        let candidateVolumePaths: [String] = queue.sync {
            refreshMountedDiskImages()
            var paths: [String] = []
            if let explicit = cleanup.mountedVolumePath {
                paths.append(explicit)
            }
            for (_, info) in mountedVolumes {
                if let imagePath = info.imagePath,
                   URL(fileURLWithPath: imagePath).standardizedFileURL.path == URL(fileURLWithPath: cleanup.installerPath).standardizedFileURL.path {
                    if !paths.contains(info.volumeURL.path) {
                        paths.append(info.volumeURL.path)
                    }
                }
            }
            return paths
        }

        for volumePath in candidateVolumePaths {
            let volumeURL = URL(fileURLWithPath: volumePath)
            guard fileManager.fileExists(atPath: volumePath) else { continue }
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)
            } catch {
                // Fallback to `hdiutil detach` for stubborn disk images.
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                process.arguments = ["detach", volumePath, "-quiet"]
                try? process.run()
                process.waitUntilExit()
            }
        }
    }

    /// Queries `hdiutil info -plist` to map mounted `/Volumes/...` paths to their backing `.dmg` files.
    private func refreshMountedDiskImages() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["info", "-plist"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard process.terminationStatus == 0,
                  let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let images = plist["images"] as? [[String: Any]] else {
                return
            }

            var discovered: [String: MountedVolumeInfo] = [:]
            for image in images {
                let imagePath = image["image-path"] as? String
                let entities = image["system-entities"] as? [[String: Any]] ?? []
                for entity in entities {
                    if let mountPoint = entity["mount-point"] as? String, !mountPoint.isEmpty {
                        let volURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
                        discovered[mountPoint] = MountedVolumeInfo(
                            volumeURL: volURL,
                            volumeName: volURL.lastPathComponent,
                            imagePath: imagePath,
                            mountedAt: mountedVolumes[mountPoint]?.mountedAt ?? Date()
                        )
                    }
                }
            }
            mountedVolumes = discovered
        } catch {
            // Non-fatal if hdiutil is temporarily unavailable.
        }
    }

    // MARK: - App Catalog & Installer Matching

    private struct InstalledAppEntry {
        let bundlePath: String
        let displayName: String
        let names: [String]
    }

    /// Snapshots `.app` bundles from both the configured Applications folder (usually `/Applications`)
    /// and the user's `~/Applications` folder when running against standard system Applications.
    private func snapshotInstalledApps(primaryApplicationsURL: URL) -> Set<String> {
        var directories: [URL] = [primaryApplicationsURL]

        // Also include ~/Applications when monitoring standard /Applications.
        if primaryApplicationsURL.standardizedFileURL.path == "/Applications" {
            let userApps = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            if fileManager.fileExists(atPath: userApps.path) {
                directories.append(userApps)
            }
        }

        var discovered: Set<String> = []
        for dir in directories {
            guard let contents = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            ) else {
                continue
            }
            for item in contents where item.pathExtension.lowercased() == "app" {
                discovered.insert(item.standardizedFileURL.path)
            }
        }
        return discovered
    }

    private func buildInstalledAppCatalog(from appPaths: Set<String>) -> [InstalledAppEntry] {
        appPaths.map { path in
            let appURL = URL(fileURLWithPath: path)
            let names = extractAppNames(from: appURL)
            let displayName = names.first ?? appURL.deletingPathExtension().lastPathComponent
            return InstalledAppEntry(bundlePath: path, displayName: displayName, names: names)
        }
    }

    private func extractAppNames(from appURL: URL) -> [String] {
        var names: [String] = []
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        if let dict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] {
            if let displayName = dict["CFBundleDisplayName"] as? String, !displayName.isEmpty {
                names.append(displayName)
            }
            if let bundleName = dict["CFBundleName"] as? String, !bundleName.isEmpty, !names.contains(bundleName) {
                names.append(bundleName)
            }
        }
        let fileStem = appURL.deletingPathExtension().lastPathComponent
        if !names.contains(fileStem) {
            names.append(fileStem)
        }
        return names
    }

    /// Installer-first matcher: checks every `.dmg` / `.pkg` / `.mpkg` across `searchLocations`
    /// (`~/Downloads` and `~/Desktop`) against all installed `.app` bundles.
    private func matchInstallers(
        in searchLocations: [InstallerSearchLocation],
        against installedApps: [InstalledAppEntry],
        minBytes: Int64,
        existingPendingPaths: Set<String>,
        lookbackHours: Double?,
        includeDismissed: Bool
    ) -> [PendingDMGCleanup] {
        guard !installedApps.isEmpty else { return [] }

        let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg"]
        let now = Date()

        // Map backing image paths -> mounted volume info for boost & auto-eject.
        var mountedByImagePath: [String: MountedVolumeInfo] = [:]
        for (_, info) in mountedVolumes {
            if let img = info.imagePath {
                mountedByImagePath[URL(fileURLWithPath: img).standardizedFileURL.path] = info
            }
        }

        var seenInstallerPaths = existingPendingPaths
        var results: [PendingDMGCleanup] = []

        for location in searchLocations {
            guard let contents = try? fileManager.contentsOfDirectory(
                at: location.url,
                includingPropertiesForKeys: [
                    .isRegularFileKey,
                    .fileSizeKey,
                    .contentModificationDateKey,
                    .addedToDirectoryDateKey
                ],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            ) else {
                continue
            }

            for fileURL in contents {
                guard installerExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
                guard !PathHelpers.isPartialOrIgnoredFile(fileURL) else { continue }

                let standardizedPath = fileURL.standardizedFileURL.path
                if seenInstallerPaths.contains(standardizedPath) {
                    continue
                }
                if !includeDismissed && dismissedInstallerPaths.contains(standardizedPath) {
                    continue
                }

                let size = PathHelpers.fileSize(at: fileURL)
                guard size >= minBytes else { continue }

                if let lookbackHours {
                    let ageHours = PathHelpers.fileAgeHours(at: fileURL, now: now)
                    guard ageHours <= lookbackHours else { continue }
                }

                let mountedInfo = mountedByImagePath[standardizedPath]

                var bestApp: InstalledAppEntry?
                var bestScore = 0.0

                for app in installedApps {
                    var score = FuzzyMatcher.matchScore(
                        appNames: app.names,
                        installerName: fileURL.lastPathComponent,
                        volumeName: mountedInfo?.volumeName
                    )

                    // Boost confidence if this exact `.dmg` is currently mounted as a volume.
                    if mountedInfo != nil && score >= 0.45 {
                        score = min(1.0, score + 0.15)
                    }

                    if score > bestScore {
                        bestScore = score
                        bestApp = app
                    }
                }

                // Require a high-confidence match to prevent false positives.
                guard let matchedApp = bestApp, bestScore >= 0.65 else { continue }

                seenInstallerPaths.insert(standardizedPath)
                results.append(PendingDMGCleanup(
                    appName: matchedApp.displayName,
                    appBundlePath: matchedApp.bundlePath,
                    installerPath: standardizedPath,
                    installerSizeBytes: size,
                    sourceFolder: location.kind,
                    mountedVolumePath: mountedInfo?.volumeURL.path,
                    matchScore: bestScore,
                    detectedAt: now
                ))
            }
        }

        return results.sorted { $0.installerSizeBytes > $1.installerSizeBytes }
    }
}
