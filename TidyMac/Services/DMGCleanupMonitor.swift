import AppKit
import Foundation

/// Mounted disk image metadata mapped from `hdiutil info -plist` and `NSWorkspace` mount events.
struct MountedVolumeInfo: Equatable, Sendable {
    let volumeURL: URL
    let volumeName: String
    let imagePath: String?
    let mountedAt: Date
}

/// Monitors `/Applications` for newly installed `.app` bundles and cross-references `~/Downloads`
/// and mounted disk images to suggest trashing matching `.dmg`/`.pkg` installers.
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

    /// Captures the initial baseline of `/Applications` and starts listening to disk mount/unmount notifications.
    func start(applicationsURL: URL) {
        queue.sync {
            knownApps = snapshotApps(in: applicationsURL)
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

    /// Diffs `/Applications` against the last known snapshot and matches any newly added `.app` bundles
    /// against `.dmg`/`.pkg` installers in `downloadsURL` and currently mounted disk images.
    func detectNewInstallerMatches(
        applicationsURL: URL,
        downloadsURL: URL,
        minimumFileSizeMB: Int,
        existingPendingPaths: Set<String>,
        lookbackHours: Double = 72
    ) -> [PendingDMGCleanup] {
        queue.sync {
            let currentApps = snapshotApps(in: applicationsURL)
            let newlyAddedPaths = currentApps.subtracting(knownApps)
            knownApps = currentApps

            guard !newlyAddedPaths.isEmpty else {
                return []
            }

            refreshMountedDiskImages()
            let minBytes = Int64(max(0, minimumFileSizeMB)) * 1_000_000

            var results: [PendingDMGCleanup] = []
            for appPath in newlyAddedPaths {
                let appURL = URL(fileURLWithPath: appPath)
                let appNames = extractAppNames(from: appURL)
                let displayName = appNames.first ?? appURL.deletingPathExtension().lastPathComponent

                if let match = findBestInstallerMatch(
                    appNames: appNames,
                    appDisplayName: displayName,
                    appBundlePath: appPath,
                    downloadsURL: downloadsURL,
                    minBytes: minBytes,
                    existingPendingPaths: existingPendingPaths,
                    lookbackHours: lookbackHours
                ) {
                    results.append(match)
                }
            }
            return results
        }
    }

    /// Manual scan option used by "Run Cleanup Now" to match recently installed apps (within 24h)
    /// against still-present installers in `~/Downloads`.
    func scanRecentInstalls(
        applicationsURL: URL,
        downloadsURL: URL,
        minimumFileSizeMB: Int,
        existingPendingPaths: Set<String>,
        recentAppHours: Double = 24
    ) -> [PendingDMGCleanup] {
        queue.sync {
            refreshMountedDiskImages()
            let minBytes = Int64(max(0, minimumFileSizeMB)) * 1_000_000
            let now = Date()

            let apps = snapshotApps(in: applicationsURL)
            knownApps.formUnion(apps)

            var results: [PendingDMGCleanup] = []
            var claimedInstallers = existingPendingPaths

            for appPath in apps {
                let appURL = URL(fileURLWithPath: appPath)
                let ageHours = PathHelpers.fileAgeHours(at: appURL, now: now)
                guard ageHours <= recentAppHours else { continue }

                let appNames = extractAppNames(from: appURL)
                let displayName = appNames.first ?? appURL.deletingPathExtension().lastPathComponent

                if let match = findBestInstallerMatch(
                    appNames: appNames,
                    appDisplayName: displayName,
                    appBundlePath: appPath,
                    downloadsURL: downloadsURL,
                    minBytes: minBytes,
                    existingPendingPaths: claimedInstallers,
                    lookbackHours: 72
                ) {
                    claimedInstallers.insert(match.installerPath)
                    results.append(match)
                }
            }
            return results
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

    // MARK: - App & Installer Matching

    private func snapshotApps(in applicationsURL: URL) -> Set<String> {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: applicationsURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else {
            return []
        }

        return Set(
            contents
                .filter { $0.pathExtension.lowercased() == "app" }
                .map { $0.standardizedFileURL.path }
        )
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

    private func findBestInstallerMatch(
        appNames: [String],
        appDisplayName: String,
        appBundlePath: String,
        downloadsURL: URL,
        minBytes: Int64,
        existingPendingPaths: Set<String>,
        lookbackHours: Double
    ) -> PendingDMGCleanup? {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: downloadsURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .addedToDirectoryDateKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else {
            return nil
        }

        let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg"]
        let now = Date()

        // Map backing image paths -> mounted volume info for boost & auto-eject.
        var mountedByImagePath: [String: MountedVolumeInfo] = [:]
        for (_, info) in mountedVolumes {
            if let img = info.imagePath {
                mountedByImagePath[URL(fileURLWithPath: img).standardizedFileURL.path] = info
            }
        }

        var bestCandidate: PendingDMGCleanup?
        var bestScore = 0.0

        for fileURL in contents {
            guard installerExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
            guard !PathHelpers.isPartialOrIgnoredFile(fileURL) else { continue }

            let standardizedPath = fileURL.standardizedFileURL.path
            if existingPendingPaths.contains(standardizedPath) || dismissedInstallerPaths.contains(standardizedPath) {
                continue
            }

            let size = PathHelpers.fileSize(at: fileURL)
            guard size >= minBytes else { continue }

            let ageHours = PathHelpers.fileAgeHours(at: fileURL, now: now)
            guard ageHours <= lookbackHours else { continue }

            let mountedInfo = mountedByImagePath[standardizedPath]
            var score = FuzzyMatcher.matchScore(
                appNames: appNames,
                installerName: fileURL.lastPathComponent,
                volumeName: mountedInfo?.volumeName
            )

            // Boost confidence if this exact `.dmg` is currently mounted as a volume.
            if mountedInfo != nil && score >= 0.45 {
                score = min(1.0, score + 0.15)
            }

            // Require a meaningful fuzzy similarity score to prevent false positives.
            guard score >= 0.58 else { continue }

            if score > bestScore {
                bestScore = score
                bestCandidate = PendingDMGCleanup(
                    appName: appDisplayName,
                    appBundlePath: appBundlePath,
                    installerPath: standardizedPath,
                    installerSizeBytes: size,
                    mountedVolumePath: mountedInfo?.volumeURL.path,
                    matchScore: score,
                    detectedAt: now
                )
            }
        }

        return bestCandidate
    }
}
