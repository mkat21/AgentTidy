import Foundation

/// Plans, executes, and undoes in-place folder organization.
///
/// Files are always moved strictly into subfolders created inside the target
/// parent directory. Existing subfolders, hidden files, symbolic links, packages,
/// and in-progress downloads are left untouched, and existing files are never overwritten.
enum InPlaceOrganizer {
    private static let protectedRoots: Set<String> = [
        "/", "/System", "/Library", "/Applications", "/Users", "/usr", "/bin",
        "/sbin", "/etc", "/var", "/private", "/Volumes", "/cores", "/dev", "/opt"
    ]

    static func isSafeToOrganize(_ directory: URL, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let path = normalizedPath(directory)
        let home = normalizedPath(homeDirectory)
        guard !path.isEmpty, path != home else { return false }
        if protectedRoots.contains(path) { return false }
        if path.hasPrefix("/System/") || path.hasPrefix("/Library/") || path.hasPrefix("/Applications/")
            || path.hasPrefix("/usr/") || path.hasPrefix("/private/") || path.hasPrefix("/bin/")
            || path.hasPrefix("/sbin/") || path.hasPrefix("/etc/") || path.hasPrefix("/dev/") {
            return false
        }
        let userLibrary = home + "/Library"
        if path == userLibrary || path.hasPrefix(userLibrary + "/") { return false }
        let trash = home + "/.Trash"
        if path == trash || path.hasPrefix(trash + "/") { return false }
        return true
    }

    static func category(forFileName fileName: String, isScreenshot: Bool = false) -> OrganizeCategory {
        if isScreenshot { return .screenshots }
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf":
            return .pdfs
        case "doc", "docx", "odt", "rtf", "txt", "md", "markdown", "pages", "tex", "org", "wpd":
            return .documents
        case "xls", "xlsx", "ods", "numbers", "csv", "tsv":
            return .spreadsheets
        case "ppt", "pptx", "odp", "key":
            return .presentations
        case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "tif", "bmp", "svg",
             "ico", "icns", "avif", "jxl", "raw", "cr2", "nef", "arw", "dng":
            return .images
        case "mp4", "mov", "mkv", "avi", "webm", "m4v", "wmv", "flv", "mts", "mpg", "mpeg", "3gp":
            return .videos
        case "mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "wma", "aiff", "aif", "alac", "mid", "midi":
            return .audio
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "cab", "lz4", "xip":
            return .archives
        case "dmg", "pkg", "mpkg", "iso", "deb", "rpm", "appimage", "msi", "exe":
            return .installers
        case "swift", "py", "js", "mjs", "cjs", "ts", "tsx", "jsx", "rs", "go", "c", "cc", "cpp",
             "cxx", "h", "hpp", "m", "mm", "java", "kt", "kts", "rb", "php", "sh", "bash", "zsh",
             "fish", "html", "htm", "css", "scss", "sass", "less", "sql", "r", "lua", "pl", "dart",
             "scala", "ex", "exs", "hs", "zig", "vue", "svelte", "dockerfile", "makefile", "gradle",
             "plist", "entitlements", "xcconfig", "pbxproj", "ipynb", "patch", "diff":
            return .code
        case "json", "yaml", "yml", "toml", "xml", "ini", "cfg", "conf", "env", "parquet",
             "sqlite", "sqlite3", "db", "ndjson", "jsonl", "avro":
            return .data
        case "psd", "psb", "ai", "eps", "sketch", "fig", "xd", "xcf", "afdesign", "afphoto",
             "blend", "obj", "fbx", "stl", "glb", "gltf", "usdz", "indd", "cdr":
            return .design
        case "ttf", "otf", "woff", "woff2", "ttc", "dfont":
            return .fonts
        case "gguf", "ggml", "safetensors", "ckpt", "pt", "pth", "onnx", "mlmodel", "mlx", "exl2", "awq", "gptq":
            return .aiModels
        case "epub", "mobi", "azw", "azw3", "fb2", "cbr", "cbz", "djvu":
            return .books
        default:
            return .other
        }
    }

    static func sanitizedStem(_ raw: String, maxLength: Int = 80) -> String {
        let disallowed = CharacterSet(charactersIn: "/:\\*?\"<>|\u{0000}\r\n\t")
        var result = ""
        result.reserveCapacity(min(raw.count, maxLength))
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            if disallowed.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace {
                    result.append(" ")
                    lastWasSpace = true
                }
            } else {
                result.append(Character(scalar))
                lastWasSpace = false
            }
        }
        var trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if trimmed.count > maxLength {
            trimmed = String(trimmed.prefix(maxLength)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        }
        return (trimmed == "." || trimmed == "..") ? "" : trimmed
    }

    static func sanitizedFileName(_ raw: String, fallbackExtension: String) -> String? {
        let baseComponent = (raw as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseComponent.isEmpty else { return nil }
        let ext = (baseComponent as NSString).pathExtension
        let stemPart = ext.isEmpty ? baseComponent : (baseComponent as NSString).deletingPathExtension
        let stem = sanitizedStem(stemPart, maxLength: 100)
        guard !stem.isEmpty else { return nil }
        let cleanExt = sanitizedStem(ext.isEmpty ? fallbackExtension : ext, maxLength: 16)
        return cleanExt.isEmpty ? stem : "\(stem).\(cleanExt.lowercased())"
    }

    /// Sanitizes a single destination folder name, rejecting empty names, path separators,
    /// dot segments (`.` / `..`), and leading-dot hidden folder names.
    static func sanitizedFolderComponent(_ raw: String, maxLength: Int = 64) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("."),
              !trimmed.contains("/"),
              !trimmed.contains("\\") else {
            return nil
        }
        let cleaned = sanitizedStem(trimmed, maxLength: maxLength)
        guard !cleaned.isEmpty, !cleaned.hasPrefix(".") else { return nil }
        return cleaned
    }

    /// Sanitizes a relative folder path (e.g. `"Screenshots/Receipts"`), rejecting absolute
    /// paths, empty paths, traversal segments, and hidden segments.
    static func sanitizedRelativeFolder(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else { return nil }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        guard !segments.isEmpty else { return nil }
        var cleaned: [String] = []
        cleaned.reserveCapacity(segments.count)
        for segment in segments {
            guard let safe = sanitizedFolderComponent(String(segment)) else { return nil }
            cleaned.append(safe)
        }
        return cleaned.joined(separator: "/")
    }

    static func candidateFiles(in directory: URL, fileManager: FileManager = .default) throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey]
        let entries = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )
        return entries.filter { url in
            guard !PathHelpers.isPartialOrIgnoredFile(url) else { return false }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true || values?.isDirectory == true || values?.isPackage == true {
                return false
            }
            return values?.isRegularFile == true
        }.sorted {
            $0.lastPathComponent.compare($1.lastPathComponent, options: [.caseInsensitive, .numeric]) == .orderedAscending
        }
    }

    static func plan(
        in directory: URL,
        mode: OrganizeMode,
        options: OrganizeOptions = OrganizeOptions(),
        isScreenshotMetadata: (URL) -> Bool = { SpotlightMetadata.isScreenCapture(url: $0) },
        inspectScreenshot: (URL) -> ScreenshotHints? = { ScreenshotAnalyzer.analyzeCached($0) },
        calendar: Calendar = .current,
        fileManager: FileManager = .default
    ) throws -> OrganizePlan {
        let rootURL = directory.standardizedFileURL
        let rootPath = normalizedPath(rootURL)
        let files = try candidateFiles(in: rootURL, fileManager: fileManager)
        let alreadyInScreenshotsFolder = rootURL.lastPathComponent.lowercased() == "screenshots"

        var reservedPaths = Set<String>()
        var moves: [OrganizeMove] = []
        var skipped = 0

        for url in files {
            let originalName = url.lastPathComponent
            let ext = url.pathExtension.lowercased()
            let looksLikeImage = ScreenshotClassifier.imageExtensions.contains(ext)
            let isScreenshot = looksLikeImage && (
                ScreenshotClassifier.isScreenshotFileName(originalName) || isScreenshotMetadata(url)
            )

            if mode == .screenshotsOnly && !isScreenshot {
                skipped += 1
                continue
            }

            let relativeFolder: String
            let categoryLabel: String
            let desiredName: String

            if isScreenshot {
                let hints = inspectScreenshot(url) ?? ScreenshotHints(isScreenCaptureMetadata: true)
                let shotCategory = ScreenshotClassifier.classify(fileName: originalName, hints: hints)
                if options.groupsScreenshotsInFolder && !alreadyInScreenshotsFolder {
                    relativeFolder = "Screenshots/\(shotCategory.folderName)"
                } else {
                    relativeFolder = shotCategory.folderName
                }
                categoryLabel = "Screenshot · \(shotCategory.folderName)"
                if options.renamesScreenshotsByContent {
                    let fallbackDate = (try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]))
                        .flatMap { $0.creationDate ?? $0.contentModificationDate }
                    desiredName = ScreenshotClassifier.suggestFileName(
                        for: originalName,
                        category: shotCategory,
                        hints: hints,
                        includeDate: options.includesDateInScreenshotName,
                        fallbackDate: fallbackDate,
                        calendar: calendar
                    )
                } else {
                    desiredName = originalName
                }
            } else {
                let fileCategory = category(forFileName: originalName, isScreenshot: false)
                relativeFolder = fileCategory.folderName
                categoryLabel = fileCategory.folderName
                desiredName = originalName
            }

            let targetFolder = rootURL.appendingPathComponent(relativeFolder, isDirectory: true)
            let uniqueName = uniqueFileName(
                desiredName,
                in: targetFolder,
                reservedLowercasedPaths: &reservedPaths,
                fileManager: fileManager
            )
            let destinationURL = targetFolder.appendingPathComponent(uniqueName, isDirectory: false).standardizedFileURL
            let sourcePath = url.standardizedFileURL.path
            let destinationPath = destinationURL.path

            guard destinationPath.hasPrefix(rootPath + "/"), destinationPath != sourcePath else {
                skipped += 1
                continue
            }

            moves.append(OrganizeMove(
                sourcePath: sourcePath,
                originalFileName: originalName,
                relativeFolder: relativeFolder,
                newFileName: uniqueName,
                destinationPath: destinationPath,
                categoryLabel: categoryLabel,
                isScreenshot: isScreenshot,
                isEnabled: true,
                fileSizeBytes: PathHelpers.fileSize(at: url)
            ))
        }

        return OrganizePlan(directoryPath: rootPath, mode: mode, moves: moves, skippedCount: skipped)
    }

    static func execute(
        _ plan: OrganizePlan,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> OrganizeExecutionResult {
        let rootURL = URL(fileURLWithPath: plan.directoryPath, isDirectory: true).standardizedFileURL
        let rootPath = normalizedPath(rootURL)

        var movedPairs: [OrganizeBatchRecord.MovedPair] = []
        var createdDirectories: [String] = []
        var createdSet = Set<String>()
        var failures: [OrganizeFailure] = []
        var reserved = Set<String>()

        for move in plan.moves where move.isEnabled {
            let sourceURL = URL(fileURLWithPath: move.sourcePath).standardizedFileURL
            guard normalizedPath(sourceURL.deletingLastPathComponent()) == rootPath else {
                failures.append(OrganizeFailure(
                    fileName: move.originalFileName,
                    reason: "File is no longer directly inside “\(rootURL.lastPathComponent)”."
                ))
                continue
            }
            guard fileManager.fileExists(atPath: sourceURL.path) else {
                failures.append(OrganizeFailure(fileName: move.originalFileName, reason: "The file could not be found."))
                continue
            }

            guard let safeRelativeFolder = sanitizedRelativeFolder(move.relativeFolder) else {
                failures.append(OrganizeFailure(
                    fileName: move.originalFileName,
                    reason: "Destination folder name “\(move.relativeFolder)” is not valid."
                ))
                continue
            }

            let targetFolder = rootURL.appendingPathComponent(safeRelativeFolder, isDirectory: true).standardizedFileURL
            let targetFolderPath = normalizedPath(targetFolder)
            guard targetFolderPath.hasPrefix(rootPath + "/") else {
                failures.append(OrganizeFailure(
                    fileName: move.originalFileName,
                    reason: "Destination folder lies outside “\(rootURL.lastPathComponent)”."
                ))
                continue
            }

            var missingAncestors: [URL] = []
            var cursor = targetFolder
            while normalizedPath(cursor) != rootPath && normalizedPath(cursor).hasPrefix(rootPath + "/") {
                if !fileManager.fileExists(atPath: cursor.path) {
                    missingAncestors.append(cursor)
                    cursor = cursor.deletingLastPathComponent()
                } else {
                    break
                }
            }
            var folderError: Error?
            for dir in missingAncestors.reversed() {
                do {
                    try fileManager.createDirectory(at: dir, withIntermediateDirectories: false)
                    let p = normalizedPath(dir)
                    if createdSet.insert(p).inserted {
                        createdDirectories.append(p)
                    }
                } catch {
                    folderError = error
                    break
                }
            }
            if let folderError {
                failures.append(OrganizeFailure(
                    fileName: move.originalFileName,
                    reason: "Could not create folder “\(safeRelativeFolder)”: \(folderError.localizedDescription)"
                ))
                continue
            }

            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: targetFolder.path, isDirectory: &isDir), isDir.boolValue else {
                failures.append(OrganizeFailure(
                    fileName: move.originalFileName,
                    reason: "A file named “\(targetFolder.lastPathComponent)” already exists in this folder."
                ))
                continue
            }

            let safeName = sanitizedFileName(move.newFileName, fallbackExtension: sourceURL.pathExtension) ?? move.originalFileName
            let finalName = uniqueFileName(
                safeName,
                in: targetFolder,
                reservedLowercasedPaths: &reserved,
                fileManager: fileManager
            )
            let destinationURL = targetFolder.appendingPathComponent(finalName, isDirectory: false).standardizedFileURL
            guard destinationURL.path.hasPrefix(rootPath + "/") else {
                failures.append(OrganizeFailure(fileName: move.originalFileName, reason: "Destination lies outside parent folder."))
                continue
            }

            do {
                let size = move.fileSizeBytes > 0 ? move.fileSizeBytes : PathHelpers.fileSize(at: sourceURL)
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                movedPairs.append(OrganizeBatchRecord.MovedPair(
                    sourcePath: sourceURL.path,
                    destinationPath: destinationURL.path,
                    categoryLabel: move.categoryLabel,
                    fileSizeBytes: size
                ))
            } catch {
                failures.append(OrganizeFailure(fileName: move.originalFileName, reason: error.localizedDescription))
            }
        }

        let record: OrganizeBatchRecord? = movedPairs.isEmpty ? nil : OrganizeBatchRecord(
            date: now,
            directoryPath: rootPath,
            mode: plan.mode,
            moved: movedPairs,
            createdDirectories: createdDirectories,
            isUndone: false
        )
        return OrganizeExecutionResult(record: record, failures: failures)
    }

    static func undo(_ record: OrganizeBatchRecord, fileManager: FileManager = .default) -> OrganizeUndoResult {
        var restored = 0
        var failures: [OrganizeFailure] = []

        for pair in record.moved.reversed() {
            let source = URL(fileURLWithPath: pair.sourcePath)
            let destination = URL(fileURLWithPath: pair.destinationPath)
            let name = destination.lastPathComponent

            guard fileManager.fileExists(atPath: destination.path) else {
                failures.append(OrganizeFailure(fileName: name, reason: "The file is no longer where it was moved."))
                continue
            }
            if fileManager.fileExists(atPath: source.path) {
                failures.append(OrganizeFailure(
                    fileName: name,
                    reason: "Another item named “\(source.lastPathComponent)” already exists in the original folder."
                ))
                continue
            }
            do {
                try fileManager.moveItem(at: destination, to: source)
                restored += 1
            } catch {
                failures.append(OrganizeFailure(fileName: name, reason: error.localizedDescription))
            }
        }

        for dirPath in record.createdDirectories.sorted(by: { $0.count > $1.count }) {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: dirPath) else { continue }
            if contents.filter({ $0 != ".DS_Store" }).isEmpty {
                for junk in contents {
                    try? fileManager.removeItem(atPath: (dirPath as NSString).appendingPathComponent(junk))
                }
                try? fileManager.removeItem(atPath: dirPath)
            }
        }

        return OrganizeUndoResult(restoredCount: restored, failures: failures)
    }

    static func normalizedPath(_ url: URL) -> String {
        let p = url.standardizedFileURL.path
        return (p.count > 1 && p.hasSuffix("/")) ? String(p.dropLast()) : p
    }

    private static func uniqueFileName(
        _ desired: String,
        in folder: URL,
        reservedLowercasedPaths: inout Set<String>,
        fileManager: FileManager
    ) -> String {
        let ext = (desired as NSString).pathExtension
        let stem = ext.isEmpty ? desired : (desired as NSString).deletingPathExtension

        func isTaken(_ candidate: String) -> Bool {
            let full = folder.appendingPathComponent(candidate, isDirectory: false).standardizedFileURL.path
            return reservedLowercasedPaths.contains(full.lowercased()) || fileManager.fileExists(atPath: full)
        }

        var candidate = desired
        var counter = 2
        while isTaken(candidate) {
            candidate = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            counter += 1
        }
        let chosen = folder.appendingPathComponent(candidate, isDirectory: false).standardizedFileURL.path.lowercased()
        reservedLowercasedPaths.insert(chosen)
        return candidate
    }
}

/// Persists recent organize batches in `organize_batches.json` for one-click batch Undo.
@MainActor
final class OrganizeBatchStore: ObservableObject {
    @Published private(set) var records: [OrganizeBatchRecord] = []

    private let fileURL: URL
    private let fileManager: FileManager
    private let maxEntries: Int

    init(
        storageURL: URL = PathHelpers.appSupportDirectory.appendingPathComponent("organize_batches.json"),
        maxEntries: Int = 20,
        fileManager: FileManager = .default
    ) {
        self.fileURL = storageURL
        self.maxEntries = max(maxEntries, 1)
        self.fileManager = fileManager
        load()
    }

    func append(_ record: OrganizeBatchRecord) {
        records.insert(record, at: 0)
        if records.count > maxEntries {
            records = Array(records.prefix(maxEntries))
        }
        save()
    }

    func markUndone(id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].isUndone = true
        save()
    }

    func latestUndoable(for directoryPath: String) -> OrganizeBatchRecord? {
        let normalized = InPlaceOrganizer.normalizedPath(URL(fileURLWithPath: directoryPath))
        return records.first { !$0.isUndone && $0.directoryPath == normalized }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            records = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode([OrganizeBatchRecord].self, from: data)) ?? []
    }

    private func save() {
        let dir = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(records) {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }
}
