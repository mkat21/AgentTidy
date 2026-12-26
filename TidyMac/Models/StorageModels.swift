import Foundation
import SwiftUI

/// Disk usage categories designed to surface hidden space hogs such as local
/// LLM weights and developer caches instead of hiding them under "System Data".
enum StorageCategory: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case aiModels
    case applications
    case developer
    case videos
    case images
    case audio
    case documents
    case archives
    case virtualMachines
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .aiModels: return "AI & Local LLMs"
        case .applications: return "Applications"
        case .developer: return "Developer & Caches"
        case .videos: return "Videos"
        case .images: return "Images & Photos"
        case .audio: return "Audio"
        case .documents: return "Documents"
        case .archives: return "Archives & Installers"
        case .virtualMachines: return "VMs & Disk Images"
        case .other: return "Other"
        }
    }

    var color: Color {
        switch self {
        case .aiModels: return Color(red: 0.545, green: 0.361, blue: 0.965)        // #8B5CF6 purple
        case .applications: return Color(red: 0.231, green: 0.510, blue: 0.965)    // #3B82F6 blue
        case .developer: return Color(red: 0.961, green: 0.620, blue: 0.043)       // #F59E0B amber
        case .videos: return Color(red: 0.925, green: 0.286, blue: 0.600)          // #EC4899 pink
        case .images: return Color(red: 0.078, green: 0.722, blue: 0.651)          // #14B8A6 teal
        case .audio: return Color(red: 0.388, green: 0.400, blue: 0.945)           // #6366F1 indigo
        case .documents: return Color(red: 0.063, green: 0.725, blue: 0.506)       // #10B981 emerald
        case .archives: return Color(red: 0.055, green: 0.647, blue: 0.914)        // #0EA5E9 sky
        case .virtualMachines: return Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444 red
        case .other: return Color(red: 0.392, green: 0.455, blue: 0.545)           // #64748B slate
        }
    }

    var symbolName: String {
        switch self {
        case .aiModels: return "cpu"
        case .applications: return "app.badge"
        case .developer: return "hammer"
        case .videos: return "film"
        case .images: return "photo"
        case .audio: return "music.note"
        case .documents: return "doc.text"
        case .archives: return "archivebox"
        case .virtualMachines: return "externaldrive"
        case .other: return "doc"
        }
    }
}

struct StorageSlice: Equatable, Identifiable, Sendable {
    var id: String { category.rawValue }
    var category: StorageCategory
    var bytes: Int64
    var fileCount: Int
    var fraction: Double
}

struct StorageFileEntry: Equatable, Identifiable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var bytes: Int64
    var category: StorageCategory
    var isHidden: Bool
}

struct StorageFolderEntry: Equatable, Identifiable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var totalBytes: Int64
    var directBytes: Int64
    var fileCount: Int
    var isHidden: Bool
    var hasHiddenComponent: Bool
    var isOpaqueBundle: Bool
    var categoryBytes: [StorageCategory: Int64]
    var dominantCategory: StorageCategory
    var childFolderPaths: [String]

    func bytes(for category: StorageCategory?) -> Int64 {
        guard let category else { return totalBytes }
        return categoryBytes[category] ?? 0
    }
}

struct StorageScanProgress: Equatable, Sendable {
    var scannedBytes: Int64
    var scannedFiles: Int
    var scannedFolders: Int
    var currentPath: String
}

struct StorageScanResult: Equatable, Sendable {
    var rootPath: String
    var scannedAt: Date
    var totalBytes: Int64
    var totalFiles: Int
    var totalFolders: Int
    var skippedCount: Int
    var wasCancelled: Bool
    var slices: [StorageSlice]
    var foldersByPath: [String: StorageFolderEntry]
    var largestFiles: [StorageFileEntry]

    func slices(forFolder folderPath: String?) -> [StorageSlice] {
        guard let folderPath, folderPath != rootPath else { return slices }
        guard let folder = foldersByPath[folderPath], folder.totalBytes > 0 else { return [] }
        return StorageScanResult.makeSlices(
            categoryBytes: folder.categoryBytes,
            categoryCounts: [:],
            totalBytes: folder.totalBytes
        )
    }

    /// Surfaces the biggest meaningful folders without duplicating pass-through parents
    /// (where one child holds >= 95% of the size) or internals of opaque bundles like `.app`.
    func significantFolders(
        category: StorageCategory? = nil,
        query: String = "",
        limit: Int = 150
    ) -> [StorageFolderEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bundlePaths = Set(foldersByPath.values.filter(\.isOpaqueBundle).map(\.path))
        var candidates: [(entry: StorageFolderEntry, bytes: Int64)] = []

        for entry in foldersByPath.values {
            guard entry.path != rootPath else { continue }
            let size = entry.bytes(for: category)
            guard size > 0 else { continue }
            if !bundlePaths.isEmpty && isInsideAnyBundle(entry.path, bundlePaths: bundlePaths) {
                continue
            }
            if needle.isEmpty {
                if !entry.isOpaqueBundle && !entry.childFolderPaths.isEmpty {
                    let maxChild = entry.childFolderPaths
                        .compactMap { foldersByPath[$0]?.bytes(for: category) }
                        .max() ?? 0
                    if maxChild > 0 && Double(maxChild) / Double(size) >= 0.95 {
                        continue
                    }
                }
            } else if !entry.path.lowercased().contains(needle) && !entry.name.lowercased().contains(needle) {
                continue
            }
            candidates.append((entry, size))
        }

        candidates.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.entry.path < rhs.entry.path
        }
        return Array(candidates.prefix(limit).map(\.entry))
    }

    func filteredFiles(
        category: StorageCategory? = nil,
        query: String = "",
        limit: Int = 200
    ) -> [StorageFileEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var matches: [StorageFileEntry] = []
        for file in largestFiles {
            if let category, file.category != category { continue }
            if !needle.isEmpty && !file.path.lowercased().contains(needle) && !file.name.lowercased().contains(needle) {
                continue
            }
            matches.append(file)
            if matches.count >= limit { break }
        }
        return matches
    }

    var aiModelFolders: [StorageFolderEntry] {
        significantFolders(category: .aiModels, limit: 10)
    }

    var aiModelBytes: Int64 {
        slices.first(where: { $0.category == .aiModels })?.bytes ?? 0
    }

    /// Updates cached counts immediately after a file or folder is moved to Trash.
    mutating func removing(path: String, fileBytes: Int64? = nil, fileCategory: StorageCategory? = nil) {
        let normalized = InPlaceOrganizer.normalizedPath(URL(fileURLWithPath: path))
        var deltaBytes: Int64 = 0
        var deltaFiles = 0
        var deltaByCategory: [StorageCategory: Int64] = [:]
        let wasFolder = foldersByPath[normalized] != nil

        if let folder = foldersByPath[normalized] {
            deltaBytes = folder.totalBytes
            deltaFiles = folder.fileCount
            deltaByCategory = folder.categoryBytes

            let prefix = normalized + "/"
            for key in foldersByPath.keys.filter({ $0 == normalized || $0.hasPrefix(prefix) }) {
                foldersByPath.removeValue(forKey: key)
            }
            largestFiles.removeAll { $0.path == normalized || $0.path.hasPrefix(prefix) }
            totalFolders = foldersByPath.count
        } else {
            let known = largestFiles.first { $0.path == normalized }
            let bytes = fileBytes ?? known?.bytes ?? 0
            let cat = fileCategory ?? known?.category ?? StorageClassifier.classify(filePath: normalized)
            deltaBytes = bytes
            deltaFiles = (bytes > 0 || known != nil) ? 1 : 0
            if bytes > 0 { deltaByCategory[cat] = bytes }
            largestFiles.removeAll { $0.path == normalized }
        }

        var cursor = URL(fileURLWithPath: normalized).deletingLastPathComponent()
        var isImmediateParent = true
        while true {
            let p = InPlaceOrganizer.normalizedPath(cursor)
            if var ancestor = foldersByPath[p] {
                ancestor.totalBytes = max(0, ancestor.totalBytes - deltaBytes)
                ancestor.fileCount = max(0, ancestor.fileCount - deltaFiles)
                if isImmediateParent {
                    ancestor.childFolderPaths.removeAll { $0 == normalized }
                    if !wasFolder {
                        ancestor.directBytes = max(0, ancestor.directBytes - deltaBytes)
                    }
                }
                for (cat, removed) in deltaByCategory {
                    let updated = max(0, (ancestor.categoryBytes[cat] ?? 0) - removed)
                    if updated == 0 {
                        ancestor.categoryBytes.removeValue(forKey: cat)
                    } else {
                        ancestor.categoryBytes[cat] = updated
                    }
                }
                ancestor.dominantCategory = StorageScanResult.dominantCategory(in: ancestor.categoryBytes)
                foldersByPath[p] = ancestor
            }
            isImmediateParent = false
            if p == rootPath || p == "/" || p.isEmpty { break }
            let next = cursor.deletingLastPathComponent()
            if InPlaceOrganizer.normalizedPath(next) == p { break }
            cursor = next
        }

        totalBytes = max(0, totalBytes - deltaBytes)
        totalFiles = max(0, totalFiles - deltaFiles)
        if let root = foldersByPath[rootPath] {
            var oldCounts: [StorageCategory: Int] = [:]
            for slice in slices { oldCounts[slice.category] = slice.fileCount }
            slices = StorageScanResult.makeSlices(
                categoryBytes: root.categoryBytes,
                categoryCounts: oldCounts,
                totalBytes: totalBytes
            )
        }
    }

    private func isInsideAnyBundle(_ path: String, bundlePaths: Set<String>) -> Bool {
        var cursor = URL(fileURLWithPath: path).deletingLastPathComponent()
        while true {
            let p = InPlaceOrganizer.normalizedPath(cursor)
            if p == rootPath || p == "/" || p.isEmpty { return false }
            if bundlePaths.contains(p) { return true }
            let next = cursor.deletingLastPathComponent()
            if InPlaceOrganizer.normalizedPath(next) == p { return false }
            cursor = next
        }
    }

    static func dominantCategory(in map: [StorageCategory: Int64]) -> StorageCategory {
        guard let best = map.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key.rawValue > rhs.key.rawValue
        }), best.value > 0 else {
            return .other
        }
        return best.key
    }

    static func makeSlices(
        categoryBytes: [StorageCategory: Int64],
        categoryCounts: [StorageCategory: Int],
        totalBytes: Int64
    ) -> [StorageSlice] {
        guard totalBytes > 0 else { return [] }
        return categoryBytes
            .filter { $0.value > 0 }
            .map { pair in
                StorageSlice(
                    category: pair.key,
                    bytes: pair.value,
                    fileCount: categoryCounts[pair.key] ?? 0,
                    fraction: Double(pair.value) / Double(totalBytes)
                )
            }
            .sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.category.rawValue < rhs.category.rawValue
            }
    }
}

struct VolumeSummary: Equatable, Sendable {
    var name: String
    var totalBytes: Int64
    var availableBytes: Int64

    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    var usedFraction: Double { totalBytes > 0 ? min(1, Double(usedBytes) / Double(totalBytes)) : 0 }

    static func read(for path: String) -> VolumeSummary? {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else {
            return nil
        }
        let total64 = Int64(total)
        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
            available = important
        } else if let plain = values.volumeAvailableCapacity, plain >= 0 {
            available = Int64(plain)
        } else {
            available = 0
        }
        return VolumeSummary(
            name: values.volumeName ?? "Macintosh HD",
            totalBytes: total64,
            availableBytes: min(available, total64)
        )
    }
}

enum StorageFormatting {
    static func percentString(_ fraction: Double) -> String {
        guard fraction.isFinite, fraction > 0 else { return "0%" }
        let pct = min(fraction * 100, 100)
        if pct < 0.1 { return "<0.1%" }
        if pct < 10 { return String(format: "%.1f%%", pct) }
        return "\(Int(pct.rounded()))%"
    }
}

// MARK: - Disk cleanup models

enum DiskCleanupCategory: String, CaseIterable, Hashable, Identifiable, Sendable {
    case userCaches
    case homebrewCache
    case userLogs
    case xcodeDerivedData
    case simulatorCaches
    case packageCaches
    case downloadInstallers
    case trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userCaches: return "User App Caches"
        case .homebrewCache: return "Homebrew Cache"
        case .userLogs: return "User Logs"
        case .xcodeDerivedData: return "Xcode DerivedData"
        case .simulatorCaches: return "Simulator Caches"
        case .packageCaches: return "Package Manager Caches"
        case .downloadInstallers: return "Installers in Downloads"
        case .trash: return "Trash"
        }
    }

    var summary: String {
        switch self {
        case .userCaches: return "Temporary files apps rebuild automatically as needed."
        case .homebrewCache: return "Downloaded Homebrew bottles and formula archives."
        case .userLogs: return "Diagnostic and crash logs in ~/Library/Logs."
        case .xcodeDerivedData: return "Intermediate Xcode build products and indexes."
        case .simulatorCaches: return "Cached iOS/macOS simulator runtime data."
        case .packageCaches: return "npm, pip, Yarn, pnpm, Cargo, and Gradle download caches."
        case .downloadInstallers: return ".dmg, .pkg, and .iso installers left in ~/Downloads."
        case .trash: return "Items already in your Trash (empty from Finder)."
        }
    }

    var defaultSelected: Bool {
        switch self {
        case .userCaches, .homebrewCache, .userLogs, .xcodeDerivedData:
            return true
        case .simulatorCaches, .packageCaches, .downloadInstallers, .trash:
            return false
        }
    }
}

struct DiskCleanupEntry: Equatable, Identifiable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var bytes: Int64
    var fileCount: Int
    var modified: Date?
}

struct DiskCleanupGroup: Equatable, Identifiable, Sendable {
    var id: String { category.rawValue }
    var category: DiskCleanupCategory
    var rootPaths: [String]
    var totalBytes: Int64
    var itemCount: Int
    var entries: [DiskCleanupEntry]
    var isSelected: Bool
    var isReadable: Bool
    var errorMessage: String?

    var isTrash: Bool { category == .trash }
}
