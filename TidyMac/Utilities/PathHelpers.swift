import Foundation

/// File path, sizing, and formatting helpers used across AgentTidy.
enum PathHelpers {
    /// Expands a leading `~` to the current user's home directory and returns a standardized file URL.
    static func expandPath(_ rawPath: String) -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    /// Replaces the user's home directory prefix with `~` for compact UI display.
    static func abbreviatePath(_ url: URL) -> String {
        abbreviatePath(url.path)
    }

    static func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home {
            return "~"
        }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    /// Returns a collision-safe destination URL inside `directory` by appending ` (2)`, ` (3)`, etc. if needed.
    static func uniqueDestinationURL(for fileName: String, in directory: URL, fileManager: FileManager = .default) -> URL {
        let candidate = directory.appendingPathComponent(fileName)
        guard fileManager.fileExists(atPath: candidate.path) else {
            return candidate
        }

        let baseName = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension

        var counter = 2
        while counter < 10_000 {
            let suffixedName = ext.isEmpty ? "\(baseName) (\(counter))" : "\(baseName) (\(counter)).\(ext)"
            let nextCandidate = directory.appendingPathComponent(suffixedName)
            if !fileManager.fileExists(atPath: nextCandidate.path) {
                return nextCandidate
            }
            counter += 1
        }

        let fallback = ext.isEmpty ? "\(baseName)-\(UUID().uuidString.prefix(8))" : "\(baseName)-\(UUID().uuidString.prefix(8)).\(ext)"
        return directory.appendingPathComponent(fallback)
    }

    /// Computes file size in bytes (for regular files or recursive size for packages/directories).
    static func fileSize(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return 0
        }
        if values.isRegularFile == true {
            return Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0)
        }
        if values.isDirectory == true {
            var total: Int64 = 0
            if let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let itemURL as URL in enumerator {
                    if let itemValues = try? itemURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                       itemValues.isRegularFile == true {
                        total += Int64(itemValues.fileSize ?? 0)
                    }
                }
            }
            return total
        }
        return 0
    }

    /// Human-readable disk size formatting (e.g., "245 MB").
    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, bytes))
    }

    /// Formats a date as `YYYY-MM`.
    static func yearMonthString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: date)
    }

    /// Application Support directory for AgentTidy JSON stores (`~/Library/Application Support/AgentTidy`).
    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("AgentTidy", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// File age in hours based on the more recent of creation date or content modification date (or added-to-directory date).
    static func fileAgeHours(at url: URL, now: Date = Date()) -> Double {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .contentModificationDateKey, .creationDateKey]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return 0
        }
        let referenceDate = values.addedToDirectoryDate
            ?? values.contentModificationDate
            ?? values.creationDate
            ?? now
        return max(0, now.timeIntervalSince(referenceDate) / 3600.0)
    }

    /// Returns true if the URL represents a partial or in-progress browser/system download.
    static func isPartialOrIgnoredFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.isEmpty || name.hasPrefix(".") {
            return true
        }
        let lower = name.lowercased()
        let partialExtensions: Set<String> = [
            "crdownload",
            "download",
            "part",
            "tmp",
            "temp",
            "opdownload",
            "filepart",
            "partial",
            "bc!"
        ]
        if partialExtensions.contains(url.pathExtension.lowercased()) {
            return true
        }
        if lower.hasSuffix(".crdownload") || lower.hasSuffix(".download") || lower.hasSuffix(".part") {
            return true
        }
        return false
    }
}
