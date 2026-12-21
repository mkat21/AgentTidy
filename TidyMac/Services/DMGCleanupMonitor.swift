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

/// Diagnostic record explaining every `.dmg`/`.pkg` file discovered during a scan.
struct ScannedInstallerDiagnostic: Identifiable, Equatable, Sendable {
    let id: String
    let fileName: String
    let filePath: String
    let sourceFolder: WatchedFolderKind
    let fileSizeBytes: Int64
    let matchedAppName: String?
    let matchScore: Double
    let isMatched: Bool
    let statusReason: String
}

/// Detailed report produced by scanning Downloads & Desktop against installed apps.
struct DMGScanReport: Equatable, Sendable {
    let matches: [PendingDMGCleanup]
    let diagnostics: [ScannedInstallerDiagnostic]
    let directoryErrors: [String]
    let scannedAppsCount: Int
    let scannedFolderPaths: [String]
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
            let (apps, _) = snapshotInstalledApps(primaryApplicationsURL: applicationsURL)
            knownApps = apps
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
            let (currentApps, _) = snapshotInstalledApps(primaryApplicationsURL: applicationsURL)
            let newlyAddedPaths = currentApps.subtracting(knownApps)
            knownApps = currentApps

            guard !newlyAddedPaths.isEmpty else {
                return []
            }

            refreshMountedDiskImages()
            let minBytes = Int64(max(0, minimumFileSizeMB)) * 1_000_000
            let installedApps = buildInstalledAppCatalog(from: newlyAddedPaths)

            let report = performMatchScan(
                in: searchLocations,
                against: installedApps,
                minBytes: minBytes,
                existingPendingPaths: existingPendingPaths,
                lookbackHours: lookbackHours,
                includeDismissed: false,
                initialErrors: []
            )
            return report.matches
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
        scanInstalledAppInstallersDetailed(
            applicationsURL: applicationsURL,
            searchLocations: searchLocations,
            minimumFileSizeMB: minimumFileSizeMB,
            existingPendingPaths: existingPendingPaths,
            includeDismissed: includeDismissed
        ).matches
    }

    /// Detailed scan returning matched installers, per-file diagnostics, and any macOS TCC/readability errors.
    func scanInstalledAppInstallersDetailed(
        applicationsURL: URL,
        searchLocations: [InstallerSearchLocation],
        minimumFileSizeMB: Int,
        existingPendingPaths: Set<String>,
        includeDismissed: Bool = false
    ) -> DMGScanReport {
        queue.sync {
            refreshMountedDiskImages()
            let minBytes = Int64(max(0, minimumFileSizeMB)) * 1_000_000

            let (allApps, appErrors) = snapshotInstalledApps(primaryApplicationsURL: applicationsURL)
            knownApps.formUnion(allApps)

            let installedApps = buildInstalledAppCatalog(from: allApps)
            return performMatchScan(
                in: searchLocations,
                against: installedApps,
                minBytes: minBytes,
                existingPendingPaths: existingPendingPaths,
                lookbackHours: nil,
                includeDismissed: includeDismissed,
                initialErrors: appErrors
            )
        }
    }

    /// Moves a matched `.dmg`/`.pkg` installer to Trash, optionally auto-ejecting its mounted disk image first.
    func trashInstaller(
        _ cleanup: PendingDMGCleanup,
        autoEjectMountedImage: Bool
    ) throws -> Int64 {
        try trashInstallerFile(
            atPath: cleanup.installerPath,
            explicitVolumePath: cleanup.mountedVolumePath,
            fallbackSize: cleanup.installerSizeBytes,
            autoEjectMountedImage: autoEjectMountedImage
        )
    }

    /// Moves an installer file at any path to Trash, optionally auto-ejecting its mounted disk image first.
    func trashInstallerFile(
        atPath installerPath: String,
        explicitVolumePath: String? = nil,
        fallbackSize: Int64 = 0,
        autoEjectMountedImage: Bool
    ) throws -> Int64 {
        if autoEjectMountedImage {
            ejectMountedVolumeIfNeeded(installerPath: installerPath, explicitVolumePath: explicitVolumePath)
        }

        let installerURL = URL(fileURLWithPath: installerPath)
        guard fileManager.fileExists(atPath: installerURL.path) else {
            return 0
        }

        let size = PathHelpers.fileSize(at: installerURL)
        try fileManager.trashItem(at: installerURL, resultingItemURL: nil)
        return size > 0 ? size : fallbackSize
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

    private func ejectMountedVolumeIfNeeded(installerPath: String, explicitVolumePath: String?) {
        let normalizedInstaller = URL(fileURLWithPath: installerPath).resolvingSymlinksInPath().standardizedFileURL.path
        let candidateVolumePaths: [String] = queue.sync {
            refreshMountedDiskImages()
            var paths: [String] = []
            if let explicit = explicitVolumePath {
                paths.append(explicit)
            }
            for (_, info) in mountedVolumes {
                if let imagePath = info.imagePath {
                    let normalizedImg = URL(fileURLWithPath: imagePath).resolvingSymlinksInPath().standardizedFileURL.path
                    if normalizedImg == normalizedInstaller, !paths.contains(info.volumeURL.path) {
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
        let bundleIdentifier: String?
        let names: [String]
    }

    /// Snapshots `.app` bundles from the configured Applications folder (including 1-level subfolders)
    /// and `~/Applications` when monitoring standard `/Applications`.
    private func snapshotInstalledApps(primaryApplicationsURL: URL) -> (Set<String>, [String]) {
        var directories: [URL] = [primaryApplicationsURL]

        if primaryApplicationsURL.standardizedFileURL.path == "/Applications" {
            let userApps = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            if fileManager.fileExists(atPath: userApps.path) {
                directories.append(userApps)
            }
        }

        var discovered: Set<String> = []
        var errors: [String] = []

        for dir in directories {
            do {
                let contents = try fileManager.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                    options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
                )
                for item in contents {
                    if item.pathExtension.lowercased() == "app" {
                        discovered.insert(item.standardizedFileURL.path)
                    } else if let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                              vals.isDirectory == true && vals.isPackage != true {
                        // Also check 1-level subfolders (e.g., /Applications/Utilities, /Applications/Setapp)
                        if let nested = try? fileManager.contentsOfDirectory(
                            at: item,
                            includingPropertiesForKeys: nil,
                            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
                        ) {
                            for nestedItem in nested where nestedItem.pathExtension.lowercased() == "app" {
                                discovered.insert(nestedItem.standardizedFileURL.path)
                            }
                        }
                    }
                }
            } catch {
                errors.append("Cannot read \(PathHelpers.abbreviatePath(dir)): \(error.localizedDescription)")
            }
        }
        return (discovered, errors)
    }

    private func buildInstalledAppCatalog(from appPaths: Set<String>) -> [InstalledAppEntry] {
        appPaths.map { path in
            let appURL = URL(fileURLWithPath: path)
            let (names, bundleID) = extractAppMetadata(from: appURL)
            let displayName = names.first ?? appURL.deletingPathExtension().lastPathComponent
            return InstalledAppEntry(
                bundlePath: path,
                displayName: displayName,
                bundleIdentifier: bundleID,
                names: names
            )
        }
    }

    private func extractAppMetadata(from appURL: URL) -> (names: [String], bundleID: String?) {
        var names: [String] = []
        var bundleID: String?
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")

        if let dict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] {
            for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"] {
                if let val = dict[key] as? String {
                    let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Skip generic runtime executable names like Electron or applet
                    let genericExecs: Set<String> = ["electron", "applet", "launcher", "main", "helper"]
                    if !trimmed.isEmpty,
                       !(key == "CFBundleExecutable" && genericExecs.contains(trimmed.lowercased())),
                       !names.contains(trimmed) {
                        names.append(trimmed)
                    }
                }
            }

            if let id = dict["CFBundleIdentifier"] as? String, !id.isEmpty {
                bundleID = id.lowercased()
                let genericSegments: Set<String> = ["com", "org", "net", "io", "app", "mac", "macos", "desktop", "client", "main", "release"]
                let segments = id.split(separator: ".").map(String.init)
                if let last = segments.last, last.count >= 3, !genericSegments.contains(last.lowercased()), !names.contains(last) {
                    names.append(last)
                }
            }
        }

        let fileStem = appURL.deletingPathExtension().lastPathComponent
        if !names.contains(fileStem) {
            names.append(fileStem)
        }
        return (names, bundleID)
    }

    /// Inspects any `.app` bundles inside a mounted `.dmg` volume (`/Volumes/<Name>/*.app`)
    /// so mounted disk images match installed apps with 100% accuracy via `CFBundleIdentifier` or exact bundle name.
    private func matchMountedVolumeDirectly(
        mountedInfo: MountedVolumeInfo,
        installedApps: [InstalledAppEntry]
    ) -> InstalledAppEntry? {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: mountedInfo.volumeURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else {
            return nil
        }

        let volumeApps = contents.filter { $0.pathExtension.lowercased() == "app" }
        guard !volumeApps.isEmpty else { return nil }

        for volApp in volumeApps {
            let (volNames, volBundleID) = extractAppMetadata(from: volApp)
            if let volBundleID,
               let exact = installedApps.first(where: { $0.bundleIdentifier == volBundleID }) {
                return exact
            }
            let volStem = volApp.deletingPathExtension().lastPathComponent.lowercased()
            let lowerVolNames = Set(volNames.map { $0.lowercased() })
            if let exactByName = installedApps.first(where: { app in
                app.names.contains(where: { name in
                    let lower = name.lowercased()
                    return lower == volStem || lowerVolNames.contains(lower)
                })
            }) {
                return exactByName
            }
        }
        return nil
    }

    /// Installer-first matcher: checks every `.dmg` / `.pkg` / `.mpkg` across `searchLocations`
    /// (`~/Downloads` and `~/Desktop`) against all installed `.app` bundles, reporting per-file diagnostics and errors.
    private func performMatchScan(
        in searchLocations: [InstallerSearchLocation],
        against installedApps: [InstalledAppEntry],
        minBytes: Int64,
        existingPendingPaths: Set<String>,
        lookbackHours: Double?,
        includeDismissed: Bool,
        initialErrors: [String]
    ) -> DMGScanReport {
        let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg"]
        let now = Date()

        // Map backing image paths -> mounted volume info for direct bundle inspection & auto-eject.
        var mountedByImagePath: [String: MountedVolumeInfo] = [:]
        for (_, info) in mountedVolumes {
            if let img = info.imagePath {
                let normalized = URL(fileURLWithPath: img).resolvingSymlinksInPath().standardizedFileURL.path
                mountedByImagePath[normalized] = info
            }
        }

        // Deduplicate search locations by resolved real path.
        var uniqueLocations: [InstallerSearchLocation] = []
        var visitedDirPaths: Set<String> = []
        for loc in searchLocations {
            let resolved = loc.url.resolvingSymlinksInPath().standardizedFileURL.path
            if visitedDirPaths.insert(resolved).inserted {
                uniqueLocations.append(loc)
            }
        }

        var seenInstallerPaths = existingPendingPaths
        var results: [PendingDMGCleanup] = []
        var diagnostics: [ScannedInstallerDiagnostic] = []
        var errors = initialErrors
        var scannedFolderPaths: [String] = []

        for location in uniqueLocations {
            scannedFolderPaths.append(PathHelpers.abbreviatePath(location.url))
            let contents: [URL]
            do {
                contents = try fileManager.contentsOfDirectory(
                    at: location.url,
                    includingPropertiesForKeys: [
                        .isRegularFileKey,
                        .fileSizeKey,
                        .contentModificationDateKey,
                        .addedToDirectoryDateKey
                    ],
                    options: [.skipsSubdirectoryDescendants]
                )
            } catch {
                errors.append("Cannot read \(location.kind.displayName) (\(PathHelpers.abbreviatePath(location.url))): \(error.localizedDescription)")
                continue
            }

            for fileURL in contents {
                let fileName = fileURL.lastPathComponent

                // Detect iCloud evicted `.dmg.icloud` stub files on iCloud Desktop/Downloads.
                if fileName.hasPrefix(".") && fileName.lowercased().hasSuffix(".dmg.icloud") {
                    let cleanName = String(fileName.dropFirst().dropLast(".icloud".count))
                    diagnostics.append(ScannedInstallerDiagnostic(
                        id: fileURL.path,
                        fileName: cleanName,
                        filePath: fileURL.path,
                        sourceFolder: location.kind,
                        fileSizeBytes: 0,
                        matchedAppName: nil,
                        matchScore: 0,
                        isMatched: false,
                        statusReason: "Stored in iCloud (not downloaded locally)"
                    ))
                    continue
                }

                guard installerExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
                guard !PathHelpers.isPartialOrIgnoredFile(fileURL) else { continue }

                let standardizedPath = fileURL.standardizedFileURL.path
                let resolvedPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                let size = PathHelpers.fileSize(at: fileURL)

                if let lookbackHours {
                    let ageHours = PathHelpers.fileAgeHours(at: fileURL, now: now)
                    if ageHours > lookbackHours { continue }
                }

                let mountedInfo = mountedByImagePath[resolvedPath] ?? mountedByImagePath[standardizedPath]

                var bestApp: InstalledAppEntry?
                var bestScore = 0.0

                // Priority 1: Exact bundle-ID / app-name match inside a currently mounted `.dmg` volume.
                if let mountedInfo, let directApp = matchMountedVolumeDirectly(mountedInfo: mountedInfo, installedApps: installedApps) {
                    bestApp = directApp
                    bestScore = 1.0
                } else {
                    // Priority 2: Fuzzy token matching across app DisplayName, BundleName, BundleID, Executable, and Stem.
                    for app in installedApps {
                        var score = FuzzyMatcher.matchScore(
                            appNames: app.names,
                            installerName: fileName,
                            volumeName: mountedInfo?.volumeName
                        )
                        if mountedInfo != nil && score >= 0.45 {
                            score = min(1.0, score + 0.15)
                        }
                        if score > bestScore {
                            bestScore = score
                            bestApp = app
                        }
                    }
                }

                if size < minBytes {
                    diagnostics.append(ScannedInstallerDiagnostic(
                        id: standardizedPath,
                        fileName: fileName,
                        filePath: standardizedPath,
                        sourceFolder: location.kind,
                        fileSizeBytes: size,
                        matchedAppName: bestScore >= 0.60 ? bestApp?.displayName : nil,
                        matchScore: bestScore,
                        isMatched: false,
                        statusReason: "Skipped by size filter (\(PathHelpers.formatBytes(size)) < \(minBytes / 1_000_000) MB)"
                    ))
                    continue
                }

                guard let matchedApp = bestApp, bestScore >= 0.60 else {
                    let nearNote = bestApp.map { "Closest: \($0.displayName) (\(Int((bestScore * 100).rounded()))%)" } ?? "No installed apps found"
                    diagnostics.append(ScannedInstallerDiagnostic(
                        id: standardizedPath,
                        fileName: fileName,
                        filePath: standardizedPath,
                        sourceFolder: location.kind,
                        fileSizeBytes: size,
                        matchedAppName: bestApp?.displayName,
                        matchScore: bestScore,
                        isMatched: false,
                        statusReason: "Not matched to an installed app (\(nearNote))"
                    ))
                    continue
                }

                let alreadyPending = seenInstallerPaths.contains(standardizedPath)
                let wasDismissed = !includeDismissed && dismissedInstallerPaths.contains(standardizedPath)

                diagnostics.append(ScannedInstallerDiagnostic(
                    id: standardizedPath,
                    fileName: fileName,
                    filePath: standardizedPath,
                    sourceFolder: location.kind,
                    fileSizeBytes: size,
                    matchedAppName: matchedApp.displayName,
                    matchScore: bestScore,
                    isMatched: true,
                    statusReason: wasDismissed
                        ? "Matched \(matchedApp.displayName) (previously kept)"
                        : "Matched \(matchedApp.displayName) (\(Int((bestScore * 100).rounded()))%)"
                ))

                if alreadyPending || wasDismissed {
                    continue
                }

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

        return DMGScanReport(
            matches: results.sorted { $0.installerSizeBytes > $1.installerSizeBytes },
            diagnostics: diagnostics.sorted {
                if $0.isMatched != $1.isMatched { return $0.isMatched && !$1.isMatched }
                return $0.fileSizeBytes > $1.fileSizeBytes
            },
            directoryErrors: errors,
            scannedAppsCount: installedApps.count,
            scannedFolderPaths: scannedFolderPaths
        )
    }
}
