import Foundation

/// Top-level folder categories used when auto-organizing files strictly inside their parent directory.
enum OrganizeCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case screenshots
    case images
    case pdfs
    case documents
    case spreadsheets
    case presentations
    case videos
    case audio
    case archives
    case installers
    case code
    case design
    case fonts
    case aiModels
    case books
    case data
    case other

    var folderName: String {
        switch self {
        case .screenshots: return "Screenshots"
        case .images: return "Images"
        case .pdfs: return "PDFs"
        case .documents: return "Documents"
        case .spreadsheets: return "Spreadsheets"
        case .presentations: return "Presentations"
        case .videos: return "Videos"
        case .audio: return "Audio"
        case .archives: return "Archives"
        case .installers: return "Installers"
        case .code: return "Code"
        case .design: return "Design"
        case .fonts: return "Fonts"
        case .aiModels: return "AI Models"
        case .books: return "Books"
        case .data: return "Data"
        case .other: return "Other"
        }
    }
}

/// Content-based categories used to sort screenshot files into subfolders in the same directory.
enum ScreenshotCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case code
    case terminal
    case errors
    case chat
    case email
    case receipts
    case finance
    case documents
    case web
    case social
    case design
    case maps
    case settings
    case media
    case other

    var folderName: String {
        switch self {
        case .code: return "Code"
        case .terminal: return "Terminal"
        case .errors: return "Errors & Logs"
        case .chat: return "Chats"
        case .email: return "Email"
        case .receipts: return "Receipts"
        case .finance: return "Finance"
        case .documents: return "Documents"
        case .web: return "Web"
        case .social: return "Social"
        case .design: return "Design"
        case .maps: return "Maps & Travel"
        case .settings: return "Settings"
        case .media: return "Photos & Media"
        case .other: return "Other"
        }
    }
}

/// Signals extracted on-device from a screenshot via Vision OCR, image classification,
/// NaturalLanguage tagging, and Spotlight metadata.
struct ScreenshotHints: Equatable, Sendable {
    var isScreenCaptureMetadata: Bool
    var recognizedText: String
    var topLines: [String]
    var imageLabels: [String]
    var keyPhrases: [String]
    var captureDate: Date?

    init(
        isScreenCaptureMetadata: Bool = false,
        recognizedText: String = "",
        topLines: [String] = [],
        imageLabels: [String] = [],
        keyPhrases: [String] = [],
        captureDate: Date? = nil
    ) {
        self.isScreenCaptureMetadata = isScreenCaptureMetadata
        self.recognizedText = recognizedText
        self.topLines = topLines
        self.imageLabels = imageLabels
        self.keyPhrases = keyPhrases
        self.captureDate = captureDate
    }
}

enum OrganizeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case allFiles
    case screenshotsOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .allFiles: return "All Files"
        case .screenshotsOnly: return "Screenshots Only"
        }
    }
}

struct OrganizeOptions: Codable, Equatable, Sendable {
    var renamesScreenshotsByContent: Bool
    var groupsScreenshotsInFolder: Bool
    var includesDateInScreenshotName: Bool

    init(
        renamesScreenshotsByContent: Bool = true,
        groupsScreenshotsInFolder: Bool = true,
        includesDateInScreenshotName: Bool = true
    ) {
        self.renamesScreenshotsByContent = renamesScreenshotsByContent
        self.groupsScreenshotsInFolder = groupsScreenshotsInFolder
        self.includesDateInScreenshotName = includesDateInScreenshotName
    }
}

struct OrganizeMove: Equatable, Identifiable, Sendable {
    var id: UUID
    var sourcePath: String
    var originalFileName: String
    var originalRelativeFolder: String
    var relativeFolder: String
    var newFileName: String
    var destinationPath: String
    var categoryLabel: String
    var isScreenshot: Bool
    var isEnabled: Bool
    var fileSizeBytes: Int64

    var isFolderRenamed: Bool {
        relativeFolder != originalRelativeFolder
    }

    init(
        id: UUID = UUID(),
        sourcePath: String,
        originalFileName: String,
        relativeFolder: String,
        originalRelativeFolder: String? = nil,
        newFileName: String,
        destinationPath: String,
        categoryLabel: String,
        isScreenshot: Bool,
        isEnabled: Bool = true,
        fileSizeBytes: Int64 = 0
    ) {
        self.id = id
        self.sourcePath = sourcePath
        self.originalFileName = originalFileName
        self.originalRelativeFolder = originalRelativeFolder ?? relativeFolder
        self.relativeFolder = relativeFolder
        self.newFileName = newFileName
        self.destinationPath = destinationPath
        self.categoryLabel = categoryLabel
        self.isScreenshot = isScreenshot
        self.isEnabled = isEnabled
        self.fileSizeBytes = fileSizeBytes
    }
}

/// A folder node in the proposed in-place directory hierarchy shown in the organize preview.
struct OrganizeFolderNode: Equatable, Identifiable, Sendable {
    var id: String { relativePath }
    var name: String
    var relativePath: String
    var originalNames: [String]
    var existsOnDisk: Bool
    var hasConflictWithFile: Bool
    var isScreenshotBranch: Bool
    var subfolders: [OrganizeFolderNode]
    var moveIDs: [UUID]
    var totalFileCount: Int
    var enabledFileCount: Int
    var totalBytes: Int64

    var wasRenamed: Bool {
        !originalNames.isEmpty && originalNames != [name]
    }
}

struct OrganizeFolderSummary: Equatable, Sendable {
    var newCount: Int
    var existingCount: Int
    var conflictCount: Int
}

struct OrganizePlan: Equatable, Sendable {
    var directoryPath: String
    var mode: OrganizeMode
    var moves: [OrganizeMove]
    var skippedCount: Int

    var enabledMoves: [OrganizeMove] {
        moves.filter(\.isEnabled)
    }

    var hasRenamedFolders: Bool {
        moves.contains(where: \.isFolderRenamed)
    }

    var distinctDestinationFolders: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for move in enabledMoves where seen.insert(move.relativeFolder.lowercased()).inserted {
            result.append(move.relativeFolder)
        }
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Renames a single folder segment at `oldRelativePath` (for example `"Screenshots"` -> `"Captures"`,
    /// or `"Screenshots/Code"` -> `"Screenshots/Dev"`), updating all moves inside that folder and its
    /// descendants. Returns the resulting relative path, or `nil` if `newName` is invalid.
    @discardableResult
    mutating func renameFolder(at oldRelativePath: String, to newName: String) -> String? {
        guard let cleanName = InPlaceOrganizer.sanitizedFolderComponent(newName) else { return nil }
        let oldParts = oldRelativePath.split(separator: "/").map(String.init)
        guard !oldParts.isEmpty else { return nil }
        let normalizedOld = oldParts.joined(separator: "/")
        let oldLower = normalizedOld.lowercased()

        let parentPath = oldParts.dropLast().joined(separator: "/")
        let candidateNew = parentPath.isEmpty ? cleanName : "\(parentPath)/\(cleanName)"
        let candidateLower = candidateNew.lowercased()
        let isCaseOnlyRename = candidateLower == oldLower

        if candidateNew == normalizedOld {
            return normalizedOld
        }

        // When merging into another already-planned folder whose name differs only by case,
        // adopt the existing folder's casing so macOS APFS does not show split tree nodes.
        var resolvedNew = candidateNew
        if !isCaseOnlyRename, let existingSibling = existingFolderPrefix(matchingLowercased: candidateLower, excludingLowercased: oldLower) {
            resolvedNew = existingSibling
        }

        var updatedAny = false
        for index in moves.indices {
            let current = moves[index].relativeFolder
            let currentLower = current.lowercased()
            let currentParts = current.split(separator: "/").map(String.init)
            if currentLower == oldLower {
                moves[index].relativeFolder = resolvedNew
                recomputeDestinationPath(at: index)
                updatedAny = true
            } else if currentParts.count > oldParts.count,
                      currentParts.prefix(oldParts.count).joined(separator: "/").lowercased() == oldLower {
                let suffix = currentParts.dropFirst(oldParts.count).joined(separator: "/")
                moves[index].relativeFolder = "\(resolvedNew)/\(suffix)"
                recomputeDestinationPath(at: index)
                updatedAny = true
            }
        }

        return updatedAny ? resolvedNew : nil
    }

    /// Restores the folder name segment at `relativePath` back to each move's originally planned name,
    /// leaving edits to parent or child segments intact.
    mutating func resetFolderName(at relativePath: String) {
        let targetParts = relativePath.split(separator: "/").map(String.init)
        guard !targetParts.isEmpty else { return }
        let depth = targetParts.count - 1
        let targetLower = targetParts.joined(separator: "/").lowercased()

        for index in moves.indices {
            let currentLower = moves[index].relativeFolder.lowercased()
            guard currentLower == targetLower || currentLower.hasPrefix(targetLower + "/") else { continue }
            var parts = moves[index].relativeFolder.split(separator: "/").map(String.init)
            let origParts = moves[index].originalRelativeFolder.split(separator: "/").map(String.init)
            if depth < parts.count && depth < origParts.count {
                parts[depth] = origParts[depth]
                moves[index].relativeFolder = parts.joined(separator: "/")
                recomputeDestinationPath(at: index)
            }
        }
    }

    /// Restores every move's destination folder to its originally planned relative folder.
    mutating func resetAllFolderNames() {
        for index in moves.indices where moves[index].isFolderRenamed {
            moves[index].relativeFolder = moves[index].originalRelativeFolder
            recomputeDestinationPath(at: index)
        }
    }

    /// Applies a mapping from `originalRelativeFolder` to a custom relative folder path.
    mutating func applyFolderOverrides(_ overrides: [String: String]) {
        guard !overrides.isEmpty else { return }
        for index in moves.indices {
            guard let custom = overrides[moves[index].originalRelativeFolder],
                  let safe = InPlaceOrganizer.sanitizedRelativeFolder(custom) else {
                continue
            }
            moves[index].relativeFolder = safe
            recomputeDestinationPath(at: index)
        }
    }

    /// Enables or disables all moves directly inside `relativePath` or any nested subfolder.
    mutating func setFolderEnabled(_ relativePath: String, enabled: Bool) {
        let targetLower = relativePath.lowercased()
        for index in moves.indices {
            let currentLower = moves[index].relativeFolder.lowercased()
            if currentLower == targetLower || currentLower.hasPrefix(targetLower + "/") {
                moves[index].isEnabled = enabled
            }
        }
    }

    mutating func recomputeDestinationPath(at index: Int) {
        guard moves.indices.contains(index) else { return }
        let ext = (moves[index].originalFileName as NSString).pathExtension
        let safeName = InPlaceOrganizer.sanitizedFileName(moves[index].newFileName, fallbackExtension: ext)
            ?? moves[index].originalFileName
        let folder = URL(fileURLWithPath: directoryPath, isDirectory: true)
            .appendingPathComponent(moves[index].relativeFolder, isDirectory: true)
        moves[index].destinationPath = folder.appendingPathComponent(safeName, isDirectory: false).standardizedFileURL.path
    }

    /// Builds a sorted, hierarchical representation of the proposed directory structure inside `directoryPath`.
    func directoryTree(fileManager: FileManager = .default) -> [OrganizeFolderNode] {
        final class NodeBuilder {
            var name: String
            var relativePath: String
            var originalNames: Set<String> = []
            var hasScreenshot: Bool = false
            var hasNonScreenshot: Bool = false
            var children: [String: NodeBuilder] = [:]
            var moveIDs: [UUID] = []
            var directBytes: Int64 = 0
            var directEnabledCount: Int = 0

            init(name: String, relativePath: String) {
                self.name = name
                self.relativePath = relativePath
            }
        }

        let rootURL = URL(fileURLWithPath: directoryPath, isDirectory: true).standardizedFileURL
        let root = NodeBuilder(name: "", relativePath: "")

        for move in moves {
            let parts = move.relativeFolder.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            let origParts = move.originalRelativeFolder.split(separator: "/").map(String.init)
            var cursor = root
            var pathSoFar = ""
            for (depth, part) in parts.enumerated() {
                pathSoFar = pathSoFar.isEmpty ? part : "\(pathSoFar)/\(part)"
                let key = part.lowercased()
                let child: NodeBuilder
                if let existing = cursor.children[key] {
                    child = existing
                } else {
                    child = NodeBuilder(name: part, relativePath: pathSoFar)
                    cursor.children[key] = child
                }
                if depth < origParts.count {
                    child.originalNames.insert(origParts[depth])
                }
                if move.isScreenshot {
                    child.hasScreenshot = true
                } else {
                    child.hasNonScreenshot = true
                }
                cursor = child
            }
            cursor.moveIDs.append(move.id)
            cursor.directBytes += move.fileSizeBytes
            if move.isEnabled {
                cursor.directEnabledCount += 1
            }
        }

        func finalize(_ builder: NodeBuilder) -> OrganizeFolderNode {
            let sortedChildren = builder.children.values
                .map { finalize($0) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let totalFiles = builder.moveIDs.count + sortedChildren.reduce(0) { $0 + $1.totalFileCount }
            let enabledFiles = builder.directEnabledCount + sortedChildren.reduce(0) { $0 + $1.enabledFileCount }
            let totalBytes = builder.directBytes + sortedChildren.reduce(0) { $0 + $1.totalBytes }
            let folderURL = rootURL.appendingPathComponent(builder.relativePath, isDirectory: true)
            var isDir: ObjCBool = false
            let exists = fileManager.fileExists(atPath: folderURL.path, isDirectory: &isDir)

            return OrganizeFolderNode(
                name: builder.name,
                relativePath: builder.relativePath,
                originalNames: builder.originalNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                existsOnDisk: exists && isDir.boolValue,
                hasConflictWithFile: exists && !isDir.boolValue,
                isScreenshotBranch: builder.hasScreenshot && !builder.hasNonScreenshot,
                subfolders: sortedChildren,
                moveIDs: builder.moveIDs,
                totalFileCount: totalFiles,
                enabledFileCount: enabledFiles,
                totalBytes: totalBytes
            )
        }

        return root.children.values
            .map { finalize($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Counts new, existing, and conflicting folders among nodes that have at least one enabled file.
    static func summarizeFolders(in nodes: [OrganizeFolderNode]) -> OrganizeFolderSummary {
        var summary = OrganizeFolderSummary(newCount: 0, existingCount: 0, conflictCount: 0)
        func visit(_ list: [OrganizeFolderNode]) {
            for node in list where node.enabledFileCount > 0 {
                if node.hasConflictWithFile {
                    summary.conflictCount += 1
                } else if node.existsOnDisk {
                    summary.existingCount += 1
                } else {
                    summary.newCount += 1
                }
                visit(node.subfolders)
            }
        }
        visit(nodes)
        return summary
    }

    /// Returns names of visible, non-package subdirectories directly inside `directoryPath`
    /// that are not part of the planned destination tree and will remain untouched.
    func untouchedExistingSubfolders(fileManager: FileManager = .default) -> [String] {
        let rootURL = URL(fileURLWithPath: directoryPath, isDirectory: true).standardizedFileURL
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let entries = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else {
            return []
        }

        let plannedTopLevel = Set(moves.compactMap { move in
            move.relativeFolder.split(separator: "/").first.map { String($0).lowercased() }
        })

        return entries.compactMap { url -> String? in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true,
                  values?.isSymbolicLink != true,
                  values?.isPackage != true else {
                return nil
            }
            let name = url.lastPathComponent
            return plannedTopLevel.contains(name.lowercased()) ? nil : name
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func existingFolderPrefix(matchingLowercased targetLower: String, excludingLowercased excludedLower: String) -> String? {
        for move in moves {
            let parts = move.relativeFolder.split(separator: "/").map(String.init)
            var prefix = ""
            for part in parts {
                prefix = prefix.isEmpty ? part : "\(prefix)/\(part)"
                let prefixLower = prefix.lowercased()
                if prefixLower == excludedLower { continue }
                if prefixLower == targetLower {
                    return prefix
                }
            }
        }
        return nil
    }
}

struct OrganizeFailure: Equatable, Identifiable, Sendable {
    var id: String { "\(fileName)|\(reason)" }
    var fileName: String
    var reason: String
}

/// Persisted batch record so an entire Auto Organize / Screenshot Sort run can be undone cleanly,
/// including removing empty folders created during that run.
struct OrganizeBatchRecord: Codable, Equatable, Identifiable, Sendable {
    struct MovedPair: Codable, Equatable, Sendable {
        var sourcePath: String
        var destinationPath: String
        var categoryLabel: String
        var fileSizeBytes: Int64
    }

    var id: UUID
    var date: Date
    var directoryPath: String
    var mode: OrganizeMode
    var moved: [MovedPair]
    var createdDirectories: [String]
    var isUndone: Bool

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        directoryPath: String,
        mode: OrganizeMode,
        moved: [MovedPair],
        createdDirectories: [String],
        isUndone: Bool = false
    ) {
        self.id = id
        self.date = date
        self.directoryPath = directoryPath
        self.mode = mode
        self.moved = moved
        self.createdDirectories = createdDirectories
        self.isUndone = isUndone
    }
}

struct OrganizeExecutionResult: Equatable, Sendable {
    var record: OrganizeBatchRecord?
    var failures: [OrganizeFailure]
}

struct OrganizeUndoResult: Equatable, Sendable {
    var restoredCount: Int
    var failures: [OrganizeFailure]
}
