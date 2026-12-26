import AppKit
import Foundation
import XCTest
@testable import TidyMac

final class OrganizerAndStorageTests: XCTestCase {
    private var tempRoot: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        tempRoot = fm.temporaryDirectory
            .appendingPathComponent("TidyMacOrgStorage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? fm.removeItem(at: tempRoot)
        }
    }

    @discardableResult
    private func makeFile(_ relativePath: String, data: Data = Data("x".utf8)) -> URL {
        let url = tempRoot.appendingPathComponent(relativePath)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        return url
    }

    // MARK: - In-place organizer

    func testProtectedDirectoriesAreRejected() {
        let home = URL(fileURLWithPath: "/Users/alice")
        XCTAssertFalse(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/"), homeDirectory: home))
        XCTAssertFalse(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/System"), homeDirectory: home))
        XCTAssertFalse(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/Applications"), homeDirectory: home))
        XCTAssertFalse(InPlaceOrganizer.isSafeToOrganize(home, homeDirectory: home))
        XCTAssertFalse(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/Users/alice/Library"), homeDirectory: home))
        XCTAssertFalse(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/Users/alice/.Trash"), homeDirectory: home))

        XCTAssertTrue(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/Users/alice/Desktop"), homeDirectory: home))
        XCTAssertTrue(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/Users/alice/Downloads"), homeDirectory: home))
        XCTAssertTrue(InPlaceOrganizer.isSafeToOrganize(URL(fileURLWithPath: "/Users/alice/Documents"), homeDirectory: home))
    }

    func testAllFilesOrganizeStaysInParentDirectoryAndUndoesCleanly() throws {
        makeFile("report.pdf")
        makeFile("notes.md")
        makeFile("archive.zip")
        makeFile("App.dmg")
        makeFile("llama.gguf")
        makeFile("index.ts")
        makeFile("photo.jpg")
        makeFile("partial.crdownload")
        makeFile(".hidden")
        makeFile("ExistingFolder/keep.txt")

        let plan = try InPlaceOrganizer.plan(in: tempRoot, mode: .allFiles, inspectScreenshot: { _ in nil })
        XCTAssertEqual(plan.moves.count, 7)
        for move in plan.moves {
            XCTAssertTrue(move.destinationPath.hasPrefix(tempRoot.standardizedFileURL.path + "/"))
        }

        let exec = InPlaceOrganizer.execute(plan)
        XCTAssertTrue(exec.failures.isEmpty)
        let record = try XCTUnwrap(exec.record)
        XCTAssertEqual(record.moved.count, 7)

        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("PDFs/report.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("Code/index.ts").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("AI Models/llama.gguf").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("partial.crdownload").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent(".hidden").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("ExistingFolder/keep.txt").path))

        let undo = InPlaceOrganizer.undo(record)
        XCTAssertEqual(undo.restoredCount, 7)
        XCTAssertTrue(undo.failures.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("report.pdf").path))
        XCTAssertFalse(fm.fileExists(atPath: tempRoot.appendingPathComponent("PDFs").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("ExistingFolder/keep.txt").path))
    }

    func testScreenshotClassificationAndContentNamingAndCollisions() throws {
        makeFile("Screenshot 2026-12-25 at 10.00.00 AM.png")
        makeFile("Screenshot 2026-12-25 at 10.01.00 AM.png")
        makeFile("keep.pdf")

        let plan = try InPlaceOrganizer.plan(
            in: tempRoot,
            mode: .screenshotsOnly,
            options: OrganizeOptions(renamesScreenshotsByContent: true, groupsScreenshotsInFolder: true, includesDateInScreenshotName: true),
            inspectScreenshot: { _ in
                ScreenshotHints(
                    isScreenCaptureMetadata: true,
                    recognizedText: "File Edit View\nAcme Invoice #42\nSubtotal $10\nAmount Paid $10",
                    topLines: ["File Edit View", "Acme Invoice #42"]
                )
            }
        )

        XCTAssertEqual(plan.moves.count, 2)
        XCTAssertEqual(plan.skippedCount, 1)

        let exec = InPlaceOrganizer.execute(plan)
        XCTAssertTrue(exec.failures.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("keep.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("Screenshots/Receipts/2026-12-25 Acme Invoice.png").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("Screenshots/Receipts/2026-12-25 Acme Invoice (2).png").path))
    }

    func testVisionAnalyzerReadsSyntheticReceiptPNG() throws {
        let shotURL = tempRoot.appendingPathComponent("Screenshot 2026-12-25 at 09.00.00 AM.png")
        let image = NSImage(size: NSSize(width: 640, height: 320), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Acme Cloud Invoice" as NSString).draw(
                at: NSPoint(x: 40, y: 230),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 32), .foregroundColor: NSColor.black]
            )
            ("Invoice #9042\nSubtotal $40.00\nAmount Paid $40.00" as NSString).draw(
                at: NSPoint(x: 40, y: 90),
                withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black]
            )
            return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: shotURL)

        let hints = ScreenshotAnalyzer.analyze(shotURL)
        XCTAssertTrue(hints.isScreenCaptureMetadata)
        let category = ScreenshotClassifier.classify(fileName: shotURL.lastPathComponent, hints: hints)
        XCTAssertEqual(category, .receipts)
    }

    func testSanitizedFileNameRejectsTraversalAndDoesNotNestScreenshots() throws {
        XCTAssertEqual(InPlaceOrganizer.sanitizedFileName("../../etc/passwd", fallbackExtension: "png"), "passwd.png")
        XCTAssertNil(InPlaceOrganizer.sanitizedFileName("   ", fallbackExtension: "png"))

        let shots = tempRoot.appendingPathComponent("Screenshots", isDirectory: true)
        try fm.createDirectory(at: shots, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: shots.appendingPathComponent("Screenshot 2026-01-01.png"))

        let plan = try InPlaceOrganizer.plan(
            in: shots,
            mode: .screenshotsOnly,
            options: OrganizeOptions(renamesScreenshotsByContent: false, groupsScreenshotsInFolder: true, includesDateInScreenshotName: false),
            inspectScreenshot: { _ in ScreenshotHints(recognizedText: "git status\nzsh\nlast login:") }
        )
        XCTAssertEqual(plan.moves.first?.relativeFolder, "Terminal")
    }

    func testSanitizedFolderAndRelativeFolderRejectsUnsafeNames() {
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent(""))
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent("   "))
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent("."))
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent(".."))
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent(".hidden"))
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent("a/../b"))
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent("sub/folder"))
        XCTAssertNil(InPlaceOrganizer.sanitizedFolderComponent("sub\\folder"))
        XCTAssertEqual(InPlaceOrganizer.sanitizedFolderComponent("My:Folder*Name"), "My Folder Name")
        XCTAssertEqual(InPlaceOrganizer.sanitizedFolderComponent("  Errors & Logs  "), "Errors & Logs")

        XCTAssertNil(InPlaceOrganizer.sanitizedRelativeFolder(""))
        XCTAssertNil(InPlaceOrganizer.sanitizedRelativeFolder("/etc/passwd"))
        XCTAssertNil(InPlaceOrganizer.sanitizedRelativeFolder("a/../b"))
        XCTAssertNil(InPlaceOrganizer.sanitizedRelativeFolder("../outside"))
        XCTAssertNil(InPlaceOrganizer.sanitizedRelativeFolder("Screenshots/.secret"))
        XCTAssertEqual(InPlaceOrganizer.sanitizedRelativeFolder("Screenshots/Code"), "Screenshots/Code")
        XCTAssertEqual(InPlaceOrganizer.sanitizedRelativeFolder("My:Shots/Sub*Dir"), "My Shots/Sub Dir")
    }

    func testRenameFolderUpdatesNestedMovesMergesCollisionsAndPreservesExistingOnUndo() throws {
        // Pre-create PDFs so Undo must leave it alone after merging renamed folders into it.
        let existingPDFs = tempRoot.appendingPathComponent("PDFs", isDirectory: true)
        try fm.createDirectory(at: existingPDFs, withIntermediateDirectories: true)

        makeFile("report.pdf")
        makeFile("notes.md")
        makeFile("Screenshot 2026-12-25 at 10.00.00 AM.png")
        makeFile("Screenshot 2026-12-25 at 10.01.00 AM.png")

        var plan = try InPlaceOrganizer.plan(
            in: tempRoot,
            mode: .allFiles,
            options: OrganizeOptions(renamesScreenshotsByContent: false, groupsScreenshotsInFolder: true, includesDateInScreenshotName: false),
            inspectScreenshot: { url in
                if url.lastPathComponent.contains("10.00.00") {
                    return ScreenshotHints(isScreenCaptureMetadata: true, recognizedText: "func main() { print(1) }\nstruct App {}")
                }
                return ScreenshotHints(isScreenCaptureMetadata: true, recognizedText: "Acme Invoice #42\nSubtotal $10\nAmount Paid $10")
            }
        )

        // Invalid renames are rejected without mutating the plan.
        XCTAssertNil(plan.renameFolder(at: "Screenshots", to: ".."))
        XCTAssertNil(plan.renameFolder(at: "Screenshots", to: ".hidden"))
        XCTAssertNil(plan.renameFolder(at: "Screenshots", to: "bad/name"))

        // Rename parent folder "Screenshots" -> "Captures" and verify nested subfolders update.
        XCTAssertEqual(plan.renameFolder(at: "Screenshots", to: "Captures"), "Captures")
        let shotMoves = plan.moves.filter(\.isScreenshot)
        XCTAssertEqual(Set(shotMoves.map(\.relativeFolder)), Set(["Captures/Code", "Captures/Receipts"]))
        for move in shotMoves {
            XCTAssertTrue(move.destinationPath.contains("/Captures/"))
        }

        // Force a filename collision across two folders, then merge "Documents" into "pdfs" (case-insensitive -> "PDFs").
        if let docIdx = plan.moves.firstIndex(where: { $0.originalFileName == "notes.md" }) {
            plan.moves[docIdx].newFileName = "report.pdf"
            plan.recomputeDestinationPath(at: docIdx)
        }
        XCTAssertEqual(plan.renameFolder(at: "Documents", to: "pdfs"), "PDFs")
        XCTAssertEqual(plan.distinctDestinationFolders, ["Captures/Code", "Captures/Receipts", "PDFs"])

        // Resetting a single merged folder restores "Documents" while keeping "Captures".
        var resetCopy = plan
        resetCopy.resetFolderName(at: "PDFs")
        XCTAssertTrue(resetCopy.moves.contains { $0.originalFileName == "notes.md" && $0.relativeFolder == "Documents" })
        XCTAssertTrue(resetCopy.moves.contains { $0.originalFileName == "report.pdf" && $0.relativeFolder == "PDFs" })
        XCTAssertTrue(resetCopy.moves.contains { $0.isScreenshot && $0.relativeFolder.hasPrefix("Captures/") })

        // Execute merged plan and verify both colliding files survive with " (2)" numbering.
        let exec = InPlaceOrganizer.execute(plan)
        XCTAssertTrue(exec.failures.isEmpty)
        let record = try XCTUnwrap(exec.record)
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("PDFs/report.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("PDFs/report (2).pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("Captures/Code/Screenshot 2026-12-25 at 10.00.00 AM.png").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("Captures/Receipts/Screenshot 2026-12-25 at 10.01.00 AM.png").path))
        XCTAssertFalse(record.createdDirectories.contains(InPlaceOrganizer.normalizedPath(existingPDFs)))

        // Undo restores all files, removes newly created Captures tree, and keeps pre-existing PDFs.
        let undo = InPlaceOrganizer.undo(record)
        XCTAssertEqual(undo.restoredCount, 4)
        XCTAssertTrue(undo.failures.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: existingPDFs.path))
        XCTAssertFalse(fm.fileExists(atPath: tempRoot.appendingPathComponent("Captures").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("notes.md").path))
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("report.pdf").path))
    }

    func testDirectoryTreeBuildsHierarchyAndFlagsExistingFoldersAndConflicts() throws {
        try fm.createDirectory(at: tempRoot.appendingPathComponent("PDFs", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: tempRoot.appendingPathComponent("Work", isDirectory: true), withIntermediateDirectories: true)
        // Regular file with the same name as the planned "Images" folder.
        makeFile("Images", data: Data("not a folder".utf8))
        makeFile("report.pdf")
        makeFile("photo.jpg")
        makeFile("Screenshot 2026-12-25 at 10.00.00 AM.png")

        var plan = try InPlaceOrganizer.plan(
            in: tempRoot,
            mode: .allFiles,
            options: OrganizeOptions(renamesScreenshotsByContent: false, groupsScreenshotsInFolder: true, includesDateInScreenshotName: false),
            inspectScreenshot: { _ in
                ScreenshotHints(isScreenCaptureMetadata: true, recognizedText: "import Foundation\nfunc main() {}\nstruct App {}")
            }
        )
        plan.setFolderEnabled("PDFs", enabled: false)

        let tree = plan.directoryTree()
        let byName = Dictionary(uniqueKeysWithValues: tree.map { ($0.name, $0) })

        let pdfs = try XCTUnwrap(byName["PDFs"])
        XCTAssertTrue(pdfs.existsOnDisk)
        XCTAssertFalse(pdfs.hasConflictWithFile)
        XCTAssertEqual(pdfs.totalFileCount, 1)
        XCTAssertEqual(pdfs.enabledFileCount, 0)

        let images = try XCTUnwrap(byName["Images"])
        XCTAssertFalse(images.existsOnDisk)
        XCTAssertTrue(images.hasConflictWithFile)

        let shots = try XCTUnwrap(byName["Screenshots"])
        XCTAssertFalse(shots.existsOnDisk)
        XCTAssertTrue(shots.isScreenshotBranch)
        XCTAssertEqual(shots.totalFileCount, 1)
        XCTAssertEqual(shots.enabledFileCount, 1)
        XCTAssertEqual(shots.subfolders.map(\.name), ["Code"])
        XCTAssertEqual(shots.subfolders.first?.relativePath, "Screenshots/Code")

        let other = try XCTUnwrap(byName["Other"])
        XCTAssertEqual(other.totalFileCount, 1)

        // PDFs is disabled so it is excluded from enabled summary; Images is a conflict;
        // Other, Screenshots, and Screenshots/Code are 3 new enabled folders.
        let summary = OrganizePlan.summarizeFolders(in: tree)
        XCTAssertEqual(summary, OrganizeFolderSummary(newCount: 3, existingCount: 0, conflictCount: 1))
        XCTAssertEqual(plan.untouchedExistingSubfolders(), ["Work"])

        // Executing a tampered plan with a traversal relativeFolder fails cleanly instead of escaping root.
        var unsafePlan = OrganizePlan(directoryPath: tempRoot.path, mode: .allFiles, moves: [
            OrganizeMove(
                sourcePath: tempRoot.appendingPathComponent("report.pdf").path,
                originalFileName: "report.pdf",
                relativeFolder: "../Outside",
                newFileName: "report.pdf",
                destinationPath: tempRoot.deletingLastPathComponent().appendingPathComponent("Outside/report.pdf").path,
                categoryLabel: "PDFs",
                isScreenshot: false
            )
        ], skippedCount: 0)
        unsafePlan.moves[0].isEnabled = true
        let unsafeExec = InPlaceOrganizer.execute(unsafePlan)
        XCTAssertNil(unsafeExec.record)
        XCTAssertEqual(unsafeExec.failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: tempRoot.appendingPathComponent("report.pdf").path))
    }

    // MARK: - Disk storage & cleanup

    func testStorageClassifierHighlightsLocalLLMsBeforeDeveloperCaches() {
        XCTAssertEqual(StorageClassifier.classify(filePath: "/Users/alice/.ollama/models/blobs/sha256-abc"), .aiModels)
        XCTAssertEqual(StorageClassifier.classify(filePath: "/Users/alice/.cache/huggingface/hub/models--qwen/model.safetensors"), .aiModels)
        XCTAssertEqual(StorageClassifier.classify(filePath: "/Users/alice/.lmstudio/models/qwen.gguf"), .aiModels)
        XCTAssertEqual(StorageClassifier.classify(filePath: "/Users/alice/weights/model.gguf"), .aiModels)
        XCTAssertEqual(StorageClassifier.classify(filePath: "/Users/alice/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"), .virtualMachines)
        XCTAssertEqual(StorageClassifier.classify(filePath: "/Users/alice/app/index.ts"), .developer)
        XCTAssertEqual(StorageClassifier.classify(filePath: "/Users/alice/Movies/clip.mov"), .videos)
    }

    func testStorageScannerSurfacesHiddenLLMsAndDedupesPassThroughParents() throws {
        makeFile(".ollama/models/blobs/sha256-llama", data: Data(repeating: 0x41, count: 60_000))
        makeFile("Movies/clip.mp4", data: Data(repeating: 0x42, count: 20_000))
        makeFile("MyApp.app/Contents/MacOS/MyApp", data: Data(repeating: 0x43, count: 10_000))
        try fm.createSymbolicLink(
            at: tempRoot.appendingPathComponent("LinkToApp"),
            withDestinationURL: tempRoot.appendingPathComponent("MyApp.app")
        )

        var result = StorageScanner.scan(root: tempRoot, includeHidden: true)
        XCTAssertEqual(result.slices.first?.category, .aiModels)
        XCTAssertEqual(result.totalFiles, 3)

        let top = result.significantFolders()
        XCTAssertEqual(top.first?.name, "blobs")
        XCTAssertTrue(top.first?.hasHiddenComponent == true)
        XCTAssertFalse(top.contains { $0.name == ".ollama" })
        XCTAssertTrue(top.contains { $0.name == "MyApp.app" && $0.isOpaqueBundle })

        let visibleOnly = StorageScanner.scan(root: tempRoot, includeHidden: false)
        XCTAssertEqual(visibleOnly.aiModelBytes, 0)

        let before = result.totalBytes
        let ollamaPath = tempRoot.appendingPathComponent(".ollama").path
        let ollamaBytes = result.foldersByPath[InPlaceOrganizer.normalizedPath(URL(fileURLWithPath: ollamaPath))]?.totalBytes ?? 0
        result.removing(path: ollamaPath)
        XCTAssertEqual(result.totalBytes, before - ollamaBytes)
        XCTAssertEqual(result.aiModelBytes, 0)
    }

    func testDiskCleanupScannerDeduplicatesAndExcludesPersonalAndLLMFiles() {
        makeFile("Library/Caches/com.example.app/cache.dat", data: Data(repeating: 1, count: 10_000))
        makeFile("Library/Caches/Homebrew/pkg.tar.gz", data: Data(repeating: 2, count: 20_000))
        makeFile("Library/Caches/pip/wheel.whl", data: Data(repeating: 3, count: 15_000))
        makeFile("Downloads/App.dmg", data: Data(repeating: 4, count: 25_000))
        makeFile("Downloads/keep.pdf", data: Data(repeating: 5, count: 30_000))
        makeFile(".ollama/models/blobs/sha256-model", data: Data(repeating: 6, count: 80_000))

        let groups = DiskCleanupScanner.scan(homeDirectory: tempRoot)
        let byCat = Dictionary(uniqueKeysWithValues: groups.map { ($0.category, $0) })

        XCTAssertEqual(byCat[.userCaches]?.entries.map(\.name), ["com.example.app"])
        XCTAssertEqual(byCat[.downloadInstallers]?.entries.map(\.name), ["App.dmg"])
        XCTAssertEqual(byCat[.downloadInstallers]?.isSelected, false)
        XCTAssertEqual(byCat[.homebrewCache]?.isSelected, true)

        let allPaths = groups.flatMap { $0.entries.map(\.path) }
        XCTAssertFalse(allPaths.contains { $0.contains("keep.pdf") || $0.contains(".ollama") })
    }
}
