import Foundation

/// Path- and extension-aware classifier prioritizing local LLMs & AI weights ahead of generic caches.
enum StorageClassifier {
    private static let aiPathMarkers: [String] = [
        "/.ollama/", "/.lmstudio/", "/lm-studio/models/", "/lm studio/models/",
        "/huggingface/", "/.cache/huggingface/", "/llama.cpp/models/", "/llamacpp/models/",
        "/gpt4all/", "/comfyui/models/", "/stable-diffusion", "/diffusionbee/",
        "/draw things/", "/jan/models/", "/mlx-models/", "/models/llm/",
        "/local-llm/", "/localllm/", "/local_llm/", "/ollama/models/", "/ollama/blobs/",
        "/koboldcpp/", "/text-generation-webui/models/", "/oobabooga/models/",
        "/vllm/", "/pytorch_models/", "/modelscope/", "/gguf/"
    ]

    private static let aiExtensions: Set<String> = [
        "gguf", "ggml", "safetensors", "ckpt", "pt", "pth", "onnx",
        "mlmodel", "mlpackage", "mlx", "exl2", "awq", "gptq", "tflite"
    ]

    private static let vmPathMarkers: [String] = [
        ".utm/", ".vmwarevm/", ".pvm/", "/virtualbox vms/",
        "/com.docker.docker/", "/.orbstack/", "/.colima/", "/.lima/"
    ]

    private static let vmExtensions: Set<String> = [
        "vmdk", "vdi", "qcow2", "qcow", "hdd", "vhdx", "vhd", "ova", "ovf"
    ]

    private static let developerPathMarkers: [String] = [
        "/deriveddata/", "/node_modules/", "/.venv/", "/venv/", "/__pycache__/",
        "/target/debug/", "/target/release/", "/.cargo/", "/.gradle/", "/.m2/",
        "/.npm/", "/.pnpm-store/", "/.yarn/", "/library/caches/", "/library/developer/",
        "/.cache/", "/library/logs/", "/pods/", "/.git/objects/", "/.rustup/",
        "/.nvm/", "/.pyenv/", "/.rbenv/", "/homebrew/", "/cellar/",
        "/.local/share/virtualenvs/", "/.conda/", "/miniconda", "/anaconda"
    ]

    private static let developerExtensions: Set<String> = [
        "swift", "py", "js", "mjs", "cjs", "ts", "tsx", "jsx", "rs", "go",
        "c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm", "java", "kt", "rb",
        "php", "sh", "bash", "zsh", "html", "css", "scss", "sql", "json",
        "yaml", "yml", "toml", "xml", "o", "a", "dylib", "so", "class",
        "pyc", "whl", "jar", "rlib", "swiftmodule", "swiftdoc", "dsym",
        "map", "wasm", "ipynb", "log"
    ]

    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "mkv", "avi", "webm", "m4v", "wmv", "flv", "mts", "mpg", "mpeg", "3gp", "prores", "braw", "r3d"
    ]

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "tif",
        "bmp", "svg", "raw", "cr2", "nef", "arw", "dng", "psd", "psb", "ai",
        "sketch", "fig", "xcf", "ico", "icns", "avif", "jxl"
    ]

    private static let audioExtensions: Set<String> = [
        "mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "wma", "aiff", "aif", "alac", "mid", "midi"
    ]

    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "markdown",
        "rtf", "pages", "numbers", "key", "odt", "ods", "odp", "csv", "tsv",
        "epub", "mobi", "tex", "org", "parquet", "sqlite", "sqlite3", "db"
    ]

    private static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst",
        "dmg", "pkg", "mpkg", "iso", "deb", "rpm", "xip", "cab", "lz4"
    ]

    static let opaqueBundleExtensions: Set<String> = [
        "app", "photoslibrary", "aplibrary", "fcpbundle", "logicx", "band",
        "utm", "vmwarevm", "pvm", "framework", "xcarchive", "playground"
    ]

    static func classify(filePath: String, fileName: String? = nil) -> StorageCategory {
        let loweredPath = filePath.lowercased()
        let name = (fileName ?? (filePath as NSString).lastPathComponent).lowercased()
        let ext = (name as NSString).pathExtension.lowercased()

        // 1. AI & Local LLMs first so ~/.cache/huggingface & ~/.ollama stand out.
        if aiExtensions.contains(ext) { return .aiModels }
        for marker in aiPathMarkers where loweredPath.contains(marker) { return .aiModels }
        if ext == "bin" && (loweredPath.contains("/models/") || loweredPath.contains("llm") || loweredPath.contains("checkpoint") || loweredPath.contains("ggml")) {
            return .aiModels
        }
        if name.hasPrefix("sha256-") && loweredPath.contains("ollama") { return .aiModels }

        // 2. Virtual machines & Docker disk images.
        if vmExtensions.contains(ext) || name == "docker.raw" || name == "disk.img" { return .virtualMachines }
        for marker in vmPathMarkers where loweredPath.contains(marker) { return .virtualMachines }
        if (ext == "raw" || ext == "img") && (loweredPath.contains("docker") || loweredPath.contains("virtual") || loweredPath.contains("qemu")) {
            return .virtualMachines
        }

        // 3. Applications.
        if loweredPath.contains(".app/") || ext == "app" || ext == "appex" || ext == "prefpane" || loweredPath.hasPrefix("/applications/") {
            return .applications
        }

        // 4. Developer & Caches.
        for marker in developerPathMarkers where loweredPath.contains(marker) { return .developer }

        // 5. Media, documents, archives, code.
        if videoExtensions.contains(ext) { return .videos }
        if imageExtensions.contains(ext) { return .images }
        if audioExtensions.contains(ext) { return .audio }
        if documentExtensions.contains(ext) { return .documents }
        if archiveExtensions.contains(ext) { return .archives }
        if developerExtensions.contains(ext) { return .developer }

        return .other
    }
}

/// Iteratively scans a directory tree (including hidden dot-folders like `~/.ollama`
/// and `~/.cache/huggingface` when requested), skipping symlinks and macOS duplicate APFS mounts.
enum StorageScanner {
    private static let skippedSystemPaths: Set<String> = [
        "/dev", "/net", "/home", "/Volumes",
        "/System/Volumes/Data", "/System/Volumes/VM", "/System/Volumes/Preboot",
        "/System/Volumes/Update", "/System/Volumes/xarts", "/System/Volumes/iSCPreboot",
        "/System/Volumes/Hardware", "/System/Volumes/Recovery"
    ]

    static func scan(
        root: URL,
        includeHidden: Bool = true,
        maxLargestFiles: Int = 300,
        now: Date = Date(),
        shouldCancel: () -> Bool = { false },
        onProgress: ((StorageScanProgress) -> Void)? = nil,
        fileManager: FileManager = .default
    ) -> StorageScanResult {
        let rootURL = root.standardizedFileURL
        let rootPath = InPlaceOrganizer.normalizedPath(rootURL)
        let rootName = rootPath == "/" ? "/" : rootURL.lastPathComponent

        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey,
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey
        ]
        let keySet = Set(keys)

        struct Frame {
            var url: URL
            var path: String
            var name: String
            var isHidden: Bool
            var hasHiddenComponent: Bool
            var isOpaqueBundle: Bool
            var parentIndex: Int?
        }

        var frames: [Frame] = [
            Frame(
                url: rootURL,
                path: rootPath,
                name: rootName,
                isHidden: rootName.hasPrefix("."),
                hasHiddenComponent: false,
                isOpaqueBundle: StorageClassifier.opaqueBundleExtensions.contains(rootURL.pathExtension.lowercased()),
                parentIndex: nil
            )
        ]
        var totalBytes: [Int64] = [0]
        var directBytes: [Int64] = [0]
        var fileCounts: [Int] = [0]
        var categoryBytes: [[StorageCategory: Int64]] = [[:]]
        var childPaths: [[String]] = [[]]

        var globalCategoryBytes: [StorageCategory: Int64] = [:]
        var globalCategoryCounts: [StorageCategory: Int] = [:]
        var topFiles: [StorageFileEntry] = []
        topFiles.reserveCapacity(maxLargestFiles + 1)

        var scannedBytes: Int64 = 0
        var scannedFiles = 0
        var skippedCount = 0
        var wasCancelled = false
        var lastProgressTick = 0

        var cursor = 0
        while cursor < frames.count {
            if shouldCancel() {
                wasCancelled = true
                break
            }
            let frame = frames[cursor]

            if let onProgress, cursor - lastProgressTick >= 80 || cursor == 0 {
                lastProgressTick = cursor
                onProgress(StorageScanProgress(
                    scannedBytes: scannedBytes,
                    scannedFiles: scannedFiles,
                    scannedFolders: frames.count,
                    currentPath: frame.path
                ))
            }

            let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(at: frame.url, includingPropertiesForKeys: keys, options: options)
            } catch {
                skippedCount += 1
                cursor += 1
                continue
            }

            for child in children {
                let name = child.lastPathComponent
                let childIsHidden = name.hasPrefix(".")
                if !includeHidden && childIsHidden { continue }
                let childPath = frame.path == "/" ? "/\(name)" : "\(frame.path)/\(name)"
                if rootPath == "/" && skippedSystemPaths.contains(childPath) { continue }

                guard let values = try? child.resourceValues(forKeys: keySet) else {
                    skippedCount += 1
                    continue
                }
                if values.isSymbolicLink == true { continue }

                if values.isDirectory == true {
                    let isBundle = StorageClassifier.opaqueBundleExtensions.contains(child.pathExtension.lowercased())
                    frames.append(Frame(
                        url: child,
                        path: childPath,
                        name: name,
                        isHidden: childIsHidden,
                        hasHiddenComponent: frame.hasHiddenComponent || childIsHidden,
                        isOpaqueBundle: isBundle,
                        parentIndex: cursor
                    ))
                    totalBytes.append(0)
                    directBytes.append(0)
                    fileCounts.append(0)
                    categoryBytes.append([:])
                    childPaths.append([])
                    childPaths[cursor].append(childPath)
                } else {
                    let bytes = allocatedByteSize(values)
                    let cat = StorageClassifier.classify(filePath: childPath, fileName: name)
                    directBytes[cursor] += bytes
                    totalBytes[cursor] += bytes
                    fileCounts[cursor] += 1
                    categoryBytes[cursor][cat, default: 0] += bytes

                    scannedBytes += bytes
                    scannedFiles += 1
                    globalCategoryBytes[cat, default: 0] += bytes
                    globalCategoryCounts[cat, default: 0] += 1

                    if bytes > 0 && (topFiles.count < maxLargestFiles || bytes > (topFiles.last?.bytes ?? 0)) {
                        insertTopFile(
                            StorageFileEntry(
                                path: childPath,
                                name: name,
                                bytes: bytes,
                                category: cat,
                                isHidden: frame.hasHiddenComponent || childIsHidden
                            ),
                            into: &topFiles,
                            limit: maxLargestFiles
                        )
                    }
                }
            }
            cursor += 1
        }

        // BFS order guarantees parentIndex < index, so reverse loop rolls up cleanly.
        for index in stride(from: frames.count - 1, through: 1, by: -1) {
            guard let parent = frames[index].parentIndex else { continue }
            totalBytes[parent] += totalBytes[index]
            fileCounts[parent] += fileCounts[index]
            for (cat, bytes) in categoryBytes[index] {
                categoryBytes[parent][cat, default: 0] += bytes
            }
        }

        var foldersByPath: [String: StorageFolderEntry] = [:]
        foldersByPath.reserveCapacity(frames.count)
        for index in 0..<frames.count {
            let f = frames[index]
            if index != 0 && totalBytes[index] == 0 && fileCounts[index] == 0 { continue }
            foldersByPath[f.path] = StorageFolderEntry(
                path: f.path,
                name: f.name,
                totalBytes: totalBytes[index],
                directBytes: directBytes[index],
                fileCount: fileCounts[index],
                isHidden: f.isHidden,
                hasHiddenComponent: f.hasHiddenComponent,
                isOpaqueBundle: f.isOpaqueBundle,
                categoryBytes: categoryBytes[index],
                dominantCategory: StorageScanResult.dominantCategory(in: categoryBytes[index]),
                childFolderPaths: childPaths[index]
            )
        }

        let slices = StorageScanResult.makeSlices(
            categoryBytes: globalCategoryBytes,
            categoryCounts: globalCategoryCounts,
            totalBytes: scannedBytes
        )
        return StorageScanResult(
            rootPath: rootPath,
            scannedAt: now,
            totalBytes: scannedBytes,
            totalFiles: scannedFiles,
            totalFolders: foldersByPath.count,
            skippedCount: skippedCount,
            wasCancelled: wasCancelled,
            slices: slices,
            foldersByPath: foldersByPath,
            largestFiles: topFiles
        )
    }

    static func sizeOfItem(at url: URL, fileManager: FileManager = .default) -> (bytes: Int64, fileCount: Int) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        let keySet = Set(keys)
        guard let rootValues = try? url.resourceValues(forKeys: keySet), rootValues.isSymbolicLink != true else {
            return (0, 0)
        }
        if rootValues.isDirectory != true {
            return (allocatedByteSize(rootValues), 1)
        }
        var total: Int64 = 0
        var count = 0
        var stack: [URL] = [url]
        while let current = stack.popLast() {
            guard let children = try? fileManager.contentsOfDirectory(at: current, includingPropertiesForKeys: keys, options: []) else {
                continue
            }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: keySet), values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    stack.append(child)
                } else {
                    total += allocatedByteSize(values)
                    count += 1
                }
            }
        }
        return (total, count)
    }

    static func allocatedByteSize(_ values: URLResourceValues) -> Int64 {
        let raw = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
        return Int64(max(0, raw))
    }

    private static func insertTopFile(_ entry: StorageFileEntry, into list: inout [StorageFileEntry], limit: Int) {
        var low = 0
        var high = list.count
        while low < high {
            let mid = (low + high) / 2
            if list[mid].bytes > entry.bytes {
                low = mid + 1
            } else {
                high = mid
            }
        }
        list.insert(entry, at: low)
        if list.count > limit { list.removeLast() }
    }
}

/// Inspects standard reclaimable cache, log, and installer directories without
/// double-counting overlapping locations or touching personal/LLM model folders.
enum DiskCleanupScanner {
    private static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]

    static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        shouldCancel: () -> Bool = { false },
        fileManager: FileManager = .default
    ) -> [DiskCleanupGroup] {
        let home = InPlaceOrganizer.normalizedPath(homeDirectory)

        let homebrew = "\(home)/Library/Caches/Homebrew"
        let pipMac = "\(home)/Library/Caches/pip"
        let yarnMac = "\(home)/Library/Caches/Yarn"
        let pnpmMac = "\(home)/Library/Caches/pnpm"
        let packageRoots = [
            pipMac, yarnMac, pnpmMac,
            "\(home)/.npm/_cacache", "\(home)/.cache/pip", "\(home)/.cache/yarn",
            "\(home)/.gradle/caches", "\(home)/.cargo/registry/cache"
        ]
        let excludedFromUserCaches: Set<String> = [
            homebrew, pipMac, yarnMac, pnpmMac,
            "\(home)/Library/Caches/CloudKit",
            "\(home)/Library/Caches/com.apple.nsurlsessiond"
        ]

        var groups: [DiskCleanupGroup] = []
        if shouldCancel() { return groups }

        groups.append(scanChildren(category: .userCaches, roots: ["\(home)/Library/Caches"], excluding: excludedFromUserCaches, shouldCancel: shouldCancel, fileManager: fileManager))
        groups.append(scanChildren(category: .homebrewCache, roots: [homebrew], excluding: [], shouldCancel: shouldCancel, fileManager: fileManager))
        groups.append(scanChildren(category: .userLogs, roots: ["\(home)/Library/Logs"], excluding: [], shouldCancel: shouldCancel, fileManager: fileManager))
        groups.append(scanChildren(category: .xcodeDerivedData, roots: ["\(home)/Library/Developer/Xcode/DerivedData"], excluding: [], shouldCancel: shouldCancel, fileManager: fileManager))
        groups.append(scanChildren(category: .simulatorCaches, roots: ["\(home)/Library/Developer/CoreSimulator/Caches"], excluding: [], shouldCancel: shouldCancel, fileManager: fileManager))
        groups.append(scanChildren(category: .packageCaches, roots: packageRoots, excluding: [], shouldCancel: shouldCancel, fileManager: fileManager))
        groups.append(scanInstallers(downloadsPath: "\(home)/Downloads", fileManager: fileManager))
        groups.append(scanChildren(category: .trash, roots: ["\(home)/.Trash"], excluding: [], shouldCancel: shouldCancel, fileManager: fileManager))

        return groups.sorted { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            return lhs.category.title < rhs.category.title
        }
    }

    private static func scanChildren(
        category: DiskCleanupCategory,
        roots: [String],
        excluding: Set<String>,
        shouldCancel: () -> Bool,
        fileManager: FileManager
    ) -> DiskCleanupGroup {
        var entries: [DiskCleanupEntry] = []
        var totalBytes: Int64 = 0
        var anyReadable = false
        var anyExists = false
        var lastError: String?

        for root in roots {
            if shouldCancel() { break }
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
            anyExists = true
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            do {
                let children = try fileManager.contentsOfDirectory(
                    at: rootURL,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: []
                )
                anyReadable = true
                for child in children {
                    if shouldCancel() { break }
                    let name = child.lastPathComponent
                    if name == ".DS_Store" || name == ".localized" { continue }
                    let path = InPlaceOrganizer.normalizedPath(child)
                    if excluding.contains(path) { continue }
                    let measured = StorageScanner.sizeOfItem(at: child, fileManager: fileManager)
                    let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    entries.append(DiskCleanupEntry(
                        path: path,
                        name: name,
                        bytes: measured.bytes,
                        fileCount: max(1, measured.fileCount),
                        modified: modified
                    ))
                    totalBytes += measured.bytes
                }
            } catch {
                lastError = error.localizedDescription
            }
        }

        entries.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name < rhs.name
        }

        let readable = anyReadable || !anyExists
        return DiskCleanupGroup(
            category: category,
            rootPaths: roots,
            totalBytes: totalBytes,
            itemCount: entries.count,
            entries: entries,
            isSelected: category.defaultSelected && totalBytes > 0 && readable && category != .trash,
            isReadable: readable,
            errorMessage: readable ? nil : lastError
        )
    }

    private static func scanInstallers(downloadsPath: String, fileManager: FileManager) -> DiskCleanupGroup {
        let rootURL = URL(fileURLWithPath: downloadsPath, isDirectory: true)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: downloadsPath, isDirectory: &isDir), isDir.boolValue else {
            return DiskCleanupGroup(
                category: .downloadInstallers,
                rootPaths: [downloadsPath],
                totalBytes: 0,
                itemCount: 0,
                entries: [],
                isSelected: false,
                isReadable: true,
                errorMessage: nil
            )
        }
        var entries: [DiskCleanupEntry] = []
        var totalBytes: Int64 = 0
        do {
            let children = try fileManager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
            for child in children {
                let values = try? child.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
                guard values?.isRegularFile == true else { continue }
                guard installerExtensions.contains(child.pathExtension.lowercased()) else { continue }
                let measured = StorageScanner.sizeOfItem(at: child, fileManager: fileManager)
                entries.append(DiskCleanupEntry(
                    path: InPlaceOrganizer.normalizedPath(child),
                    name: child.lastPathComponent,
                    bytes: measured.bytes,
                    fileCount: 1,
                    modified: values?.contentModificationDate
                ))
                totalBytes += measured.bytes
            }
        } catch {
            return DiskCleanupGroup(
                category: .downloadInstallers,
                rootPaths: [downloadsPath],
                totalBytes: 0,
                itemCount: 0,
                entries: [],
                isSelected: false,
                isReadable: false,
                errorMessage: error.localizedDescription
            )
        }
        entries.sort { $0.bytes > $1.bytes }
        return DiskCleanupGroup(
            category: .downloadInstallers,
            rootPaths: [downloadsPath],
            totalBytes: totalBytes,
            itemCount: entries.count,
            entries: entries,
            isSelected: false,
            isReadable: true,
            errorMessage: nil
        )
    }
}

/// Thread-safe cooperative cancellation token for background scans.
final class ScanCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

/// Observable state backing the Storage & Cleanup tab (retained across tab switches).
@MainActor
final class StorageScanModel: ObservableObject {
    enum SubTab: String, CaseIterable, Identifiable {
        case storage = "Storage Map"
        case cleanup = "Disk Cleanup"
        var id: String { rawValue }
    }

    enum ExplorerMode: String, CaseIterable, Identifiable {
        case folders = "Largest Folders"
        case files = "Largest Files"
        case browse = "Browse"
        var id: String { rawValue }
    }

    @Published var activeTab: SubTab = .storage
    @Published var explorerMode: ExplorerMode = .folders
    @Published var targetPath: String = NSHomeDirectory()
    @Published var includeHidden: Bool = true
    @Published var selectedCategory: StorageCategory?
    @Published var hoveredCategory: StorageCategory?
    @Published var searchQuery: String = ""
    @Published var browsePath: String?

    @Published var scanResult: StorageScanResult?
    @Published var isScanning: Bool = false
    @Published var scanStatusText: String = "Choose a folder and click Scan. Hidden folders like ~/.ollama and ~/.cache are included by default."

    @Published var cleanupGroups: [DiskCleanupGroup] = []
    @Published var selectedCleanupCategory: DiskCleanupCategory?
    @Published var hasScannedCleanup: Bool = false
    @Published var isScanningCleanup: Bool = false
    @Published var lastCleanupMessage: String?

    private var scanFlag: ScanCancelFlag?
    private var cleanupFlag: ScanCancelFlag?

    func startStorageScan() {
        scanFlag?.cancel()
        let flag = ScanCancelFlag()
        scanFlag = flag
        isScanning = true
        scanStatusText = "Starting scan…"

        let root = URL(fileURLWithPath: targetPath, isDirectory: true)
        let hidden = includeHidden

        Task.detached(priority: .userInitiated) { [weak self] in
            var lastTick: TimeInterval = 0
            let result = StorageScanner.scan(
                root: root,
                includeHidden: hidden,
                shouldCancel: { flag.isCancelled },
                onProgress: { progress in
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now - lastTick >= 0.15 else { return }
                    lastTick = now
                    let text = "Scanned \(PathHelpers.formatBytes(progress.scannedBytes)) (\(progress.scannedFiles) files) — \(PathHelpers.abbreviatePath(progress.currentPath))"
                    Task { @MainActor [weak self] in
                        guard let self, self.scanFlag === flag else { return }
                        self.scanStatusText = text
                    }
                }
            )
            await MainActor.run { [weak self] in
                guard let self, self.scanFlag === flag else { return }
                self.isScanning = false
                self.scanResult = result
                self.browsePath = result.rootPath
                self.selectedCategory = nil
                self.hoveredCategory = nil
            }
        }
    }

    func cancelStorageScan() {
        scanFlag?.cancel()
        scanStatusText = "Stopping scan…"
    }

    func inspectDirectory(_ path: String) {
        activeTab = .storage
        targetPath = InPlaceOrganizer.normalizedPath(URL(fileURLWithPath: path))
        browsePath = nil
        selectedCategory = nil
        searchQuery = ""
        explorerMode = .folders
        startStorageScan()
    }

    func startCleanupScan() {
        cleanupFlag?.cancel()
        let flag = ScanCancelFlag()
        cleanupFlag = flag
        isScanningCleanup = true
        lastCleanupMessage = nil

        let home = FileManager.default.homeDirectoryForCurrentUser
        Task.detached(priority: .userInitiated) { [weak self] in
            let groups = DiskCleanupScanner.scan(homeDirectory: home, shouldCancel: { flag.isCancelled })
            await MainActor.run { [weak self] in
                guard let self, self.cleanupFlag === flag else { return }
                self.isScanningCleanup = false
                self.hasScannedCleanup = true
                self.cleanupGroups = groups
                if self.selectedCleanupCategory == nil {
                    self.selectedCleanupCategory = groups.first(where: { $0.totalBytes > 0 })?.category ?? groups.first?.category
                }
            }
        }
    }

    func toggleCleanupGroup(_ category: DiskCleanupCategory, isSelected: Bool) {
        guard let index = cleanupGroups.firstIndex(where: { $0.category == category }) else { return }
        cleanupGroups[index].isSelected = isSelected
    }
}
