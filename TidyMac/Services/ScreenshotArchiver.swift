import Foundation

/// Result of running a screenshot archiving pass.
struct ScreenshotArchiveSummary: Equatable, Sendable {
    let archivedCount: Int
    let archivesUpdated: [URL]
    let originalBytes: Int64
    let archiveDeltaBytes: Int64
    let bytesReclaimed: Int64
    let errors: [String]
}

/// Detects macOS screenshots on Desktop/Downloads, archives them into monthly `.zip` bundles
/// via `/usr/bin/ditto -c -k --sequesterRsrc`, verifies archive integrity, and trashes originals.
final class ScreenshotArchiver: @unchecked Sendable {
    private let fileManager: FileManager
    private var backgroundScheduler: NSBackgroundActivityScheduler?
    private var fallbackTimer: Timer?

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    deinit {
        stopSchedule()
    }

    /// Configures periodic background execution (Daily or Weekly).
    func configureSchedule(
        enabled: Bool,
        frequency: ScreenshotScheduleFrequency,
        onTrigger: @escaping @Sendable () -> Void
    ) {
        stopSchedule()
        guard enabled else { return }

        let scheduler = NSBackgroundActivityScheduler(identifier: "com.agenttidy.screenshot.archiver")
        scheduler.repeats = true
        scheduler.interval = frequency.intervalSeconds
        scheduler.tolerance = min(3600, frequency.intervalSeconds * 0.1)
        scheduler.qualityOfService = .utility
        scheduler.schedule { completion in
            onTrigger()
            completion(.finished)
        }
        backgroundScheduler = scheduler

        // Also register an in-process timer on the main run loop so long-running sessions stay reliable.
        DispatchQueue.main.async { [weak self] in
            self?.fallbackTimer?.invalidate()
            self?.fallbackTimer = Timer.scheduledTimer(
                withTimeInterval: frequency.intervalSeconds,
                repeats: true
            ) { _ in
                onTrigger()
            }
        }
    }

    func stopSchedule() {
        backgroundScheduler?.invalidate()
        backgroundScheduler = nil
        DispatchQueue.main.async { [weak self] in
            self?.fallbackTimer?.invalidate()
            self?.fallbackTimer = nil
        }
    }

    /// Finds and archives screenshots older than `olderThanDays` from `sourceDirectories`
    /// into `<archiveDirectory>/Screenshots-YYYY-MM.zip`.
    func archiveOldScreenshots(
        from sourceDirectories: [URL],
        archiveDirectory: URL,
        olderThanDays: Int,
        now: Date = Date()
    ) -> ScreenshotArchiveSummary {
        let cutoffInterval = TimeInterval(max(0, olderThanDays)) * 24.0 * 3600.0
        var groupedByMonth: [String: [URL]] = [:]

        for directory in sourceDirectories {
            guard let files = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [
                    .isRegularFileKey,
                    .creationDateKey,
                    .contentModificationDateKey,
                    .fileSizeKey
                ],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            ) else {
                continue
            }

            for fileURL in files {
                guard !PathHelpers.isPartialOrIgnoredFile(fileURL) else { continue }
                guard SpotlightMetadata.isScreenshot(url: fileURL) else { continue }

                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .creationDateKey, .contentModificationDateKey])
                guard values?.isRegularFile == true else { continue }

                let fileDate = values?.creationDate ?? values?.contentModificationDate ?? now
                let age = now.timeIntervalSince(fileDate)
                guard age >= cutoffInterval else { continue }

                let monthKey = PathHelpers.yearMonthString(from: fileDate)
                groupedByMonth[monthKey, default: []].append(fileURL)
            }
        }

        guard !groupedByMonth.isEmpty else {
            return ScreenshotArchiveSummary(
                archivedCount: 0,
                archivesUpdated: [],
                originalBytes: 0,
                archiveDeltaBytes: 0,
                bytesReclaimed: 0,
                errors: []
            )
        }

        do {
            if !fileManager.fileExists(atPath: archiveDirectory.path) {
                try fileManager.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
            }
        } catch {
            return ScreenshotArchiveSummary(
                archivedCount: 0,
                archivesUpdated: [],
                originalBytes: 0,
                archiveDeltaBytes: 0,
                bytesReclaimed: 0,
                errors: ["Could not create archive folder: \(error.localizedDescription)"]
            )
        }

        var totalArchived = 0
        var updatedArchives: [URL] = []
        var totalOriginalBytes: Int64 = 0
        var totalArchiveDelta: Int64 = 0
        var errors: [String] = []

        for (monthKey, screenshots) in groupedByMonth.sorted(by: { $0.key < $1.key }) {
            let targetZip = archiveDirectory.appendingPathComponent("Screenshots-\(monthKey).zip")
            let existingZipSize = fileManager.fileExists(atPath: targetZip.path)
                ? PathHelpers.fileSize(at: targetZip)
                : 0

            let batchBytes = screenshots.reduce(Int64(0)) { $0 + PathHelpers.fileSize(at: $1) }

            do {
                try compressAndVerify(screenshots: screenshots, into: targetZip)
                let newZipSize = PathHelpers.fileSize(at: targetZip)
                let delta = max(0, newZipSize - existingZipSize)

                // Move originals to Trash only after archive creation and verification succeed.
                var trashedCount = 0
                for screenshot in screenshots {
                    do {
                        try fileManager.trashItem(at: screenshot, resultingItemURL: nil)
                        trashedCount += 1
                    } catch {
                        errors.append("Archived but failed to trash \(screenshot.lastPathComponent): \(error.localizedDescription)")
                    }
                }

                totalArchived += trashedCount
                totalOriginalBytes += batchBytes
                totalArchiveDelta += delta
                updatedArchives.append(targetZip)
            } catch {
                errors.append("Failed archiving \(monthKey): \(error.localizedDescription)")
            }
        }

        let reclaimed = max(0, totalOriginalBytes - totalArchiveDelta)
        return ScreenshotArchiveSummary(
            archivedCount: totalArchived,
            archivesUpdated: updatedArchives,
            originalBytes: totalOriginalBytes,
            archiveDeltaBytes: totalArchiveDelta,
            bytesReclaimed: reclaimed,
            errors: errors
        )
    }

    // MARK: - Ditto Compression & Integrity Verification

    private func compressAndVerify(screenshots: [URL], into targetZip: URL) throws {
        let stagingRoot = fileManager.temporaryDirectory
            .appendingPathComponent("AgentTidy-Screenshots-\(UUID().uuidString)", isDirectory: true)
        let contentDir = stagingRoot.appendingPathComponent("content", isDirectory: true)
        let candidateZip = stagingRoot.appendingPathComponent(targetZip.lastPathComponent)

        try fileManager.createDirectory(at: contentDir, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: stagingRoot)
        }

        // If a monthly archive already exists, unpack it into the staging directory so we append cleanly.
        if fileManager.fileExists(atPath: targetZip.path) {
            try runProcess(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", targetZip.path, contentDir.path]
            )
        }

        // Copy new screenshots into the staging folder with collision-safe names.
        for screenshot in screenshots {
            let dest = PathHelpers.uniqueDestinationURL(
                for: screenshot.lastPathComponent,
                in: contentDir,
                fileManager: fileManager
            )
            try fileManager.copyItem(at: screenshot, to: dest)
        }

        // Create archive using `/usr/bin/ditto -c -k --sequesterRsrc`.
        try runProcess(
            executable: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--sequesterRsrc", contentDir.path, candidateZip.path]
        )

        // Verify archive exists, is non-empty, and passes zip integrity verification.
        guard fileManager.fileExists(atPath: candidateZip.path),
              PathHelpers.fileSize(at: candidateZip) > 0 else {
            throw NSError(
                domain: "com.agenttidy.screenshotarchiver",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Generated zip archive is missing or empty."]
            )
        }

        try verifyArchiveIntegrity(at: candidateZip)

        // Atomically replace or move the verified archive into place.
        if fileManager.fileExists(atPath: targetZip.path) {
            _ = try fileManager.replaceItemAt(targetZip, withItemAt: candidateZip)
        } else {
            try fileManager.moveItem(at: candidateZip, to: targetZip)
        }
    }

    private func verifyArchiveIntegrity(at zipURL: URL) throws {
        // Test archive integrity via `/usr/bin/unzip -tqq`.
        try runProcess(
            executable: "/usr/bin/unzip",
            arguments: ["-tqq", zipURL.path]
        )
    }

    @discardableResult
    private func runProcess(executable: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "com.agenttidy.process",
                code: Int(process.terminationStatus),
                userInfo: [
                    NSLocalizedDescriptionKey: stderr.isEmpty
                        ? "\(executable) exited with status \(process.terminationStatus)"
                        : stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                ]
            )
        }

        return stdout
    }
}
