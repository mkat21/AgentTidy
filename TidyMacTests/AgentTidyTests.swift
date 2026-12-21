import Foundation
import XCTest
@testable import TidyMac

final class AgentTidyTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentTidyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Partial Download Filtering

    func testPartialDownloadsAreIgnored() {
        XCTAssertTrue(PathHelpers.isPartialOrIgnoredFile(URL(fileURLWithPath: "/tmp/file.crdownload")))
        XCTAssertTrue(PathHelpers.isPartialOrIgnoredFile(URL(fileURLWithPath: "/tmp/archive.zip.download")))
        XCTAssertTrue(PathHelpers.isPartialOrIgnoredFile(URL(fileURLWithPath: "/tmp/movie.part")))
        XCTAssertTrue(PathHelpers.isPartialOrIgnoredFile(URL(fileURLWithPath: "/tmp/.DS_Store")))
        XCTAssertFalse(PathHelpers.isPartialOrIgnoredFile(URL(fileURLWithPath: "/tmp/Invoice_2026.pdf")))
    }

    // MARK: - Fuzzy Matcher

    func testFuzzyMatcherMatchesCommonMacInstallers() {
        let vsCodeScore = FuzzyMatcher.matchScore(
            appNames: ["Visual Studio Code", "Code"],
            installerName: "VSCode-darwin-universal.dmg",
            volumeName: "Visual Studio Code"
        )
        XCTAssertGreaterThanOrEqual(vsCodeScore, 0.75)

        let slackScore = FuzzyMatcher.matchScore(
            appNames: ["Slack"],
            installerName: "Slack-4.38.125-macOS.dmg",
            volumeName: nil
        )
        XCTAssertGreaterThanOrEqual(slackScore, 0.75)

        let unrelatedScore = FuzzyMatcher.matchScore(
            appNames: ["Spotify"],
            installerName: "Docker-arm64.dmg",
            volumeName: "Docker"
        )
        XCTAssertLessThan(unrelatedScore, 0.50)
    }

    // MARK: - Screenshot Detection

    func testScreenshotFilenameDetection() {
        XCTAssertTrue(SpotlightMetadata.matchesScreenshotFilename("Screenshot 2026-12-01 at 10.15.22 AM.png"))
        XCTAssertTrue(SpotlightMetadata.matchesScreenshotFilename("Screen Shot 2026-11-28 at 09.00.00.png"))
        XCTAssertFalse(SpotlightMetadata.matchesScreenshotFilename("VacationPhoto.png"))
    }

    // MARK: - Rule-Based File Sorter & Undo History

    @MainActor
    func testKeywordRuleSortingAndUndo() throws {
        let downloadsDir = tempRoot.appendingPathComponent("Downloads", isDirectory: true)
        let projectsDir = tempRoot.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let invoiceFile = downloadsDir.appendingPathComponent("ClientA_Invoice_Q4.pdf")
        let partialFile = downloadsDir.appendingPathComponent("ClientA_Draft.pdf.crdownload")
        try Data("invoice-bytes".utf8).write(to: invoiceFile)
        try Data("partial-bytes".utf8).write(to: partialFile)

        let rule = SortingRule(
            name: "Project Keywords",
            isEnabled: true,
            matchType: .keywords,
            pattern: "Invoice, ClientA, Design",
            sourceFolders: [.downloads],
            destinationPath: projectsDir.path + "/<ProjectName>"
        )

        let engine = FileSorterEngine()
        let entries = engine.processFolder(kind: .downloads, folderURL: downloadsDir, rules: [rule])

        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertTrue(entry.newPath.contains("/Projects/Invoice/ClientA_Invoice_Q4.pdf"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.newPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: invoiceFile.path))
        // Partial download must remain untouched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialFile.path))

        // Verify persistent UndoHistoryStore restores the file cleanly.
        let historyFile = tempRoot.appendingPathComponent("undo_history.json")
        let undoStore = UndoHistoryStore(storageURL: historyFile)
        undoStore.record(entry)
        XCTAssertEqual(undoStore.entries.count, 1)

        try undoStore.undoLastAction()
        XCTAssertTrue(FileManager.default.fileExists(atPath: invoiceFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.newPath))

        // Verify JSON reload persistence.
        let reloadedStore = UndoHistoryStore(storageURL: historyFile)
        XCTAssertEqual(reloadedStore.entries.count, 2)
        XCTAssertNil(reloadedStore.latestUndoableEntry)
    }

    func testStrayDesktopCategorizationOlderThan24Hours() throws {
        let desktopDir = tempRoot.appendingPathComponent("Desktop", isDirectory: true)
        let archiveDir = tempRoot.appendingPathComponent("Desktop Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)

        let oldDoc = desktopDir.appendingPathComponent("Notes.pdf")
        try Data("pdf-data".utf8).write(to: oldDoc)

        let futureNow = Date().addingTimeInterval(48 * 3600)

        let strayRule = SortingRule(
            name: "Stray Desktop Cleanup (24h)",
            isEnabled: true,
            matchType: .strayDesktop,
            pattern: "",
            sourceFolders: [.desktop],
            destinationPath: archiveDir.path,
            minimumAgeHours: 24,
            categorizeByFileType: true,
            useDateSubfolder: true
        )

        let engine = FileSorterEngine()
        let entries = engine.processFolder(kind: .desktop, folderURL: desktopDir, rules: [strayRule], now: futureNow)

        XCTAssertEqual(entries.count, 1)
        let moved = try XCTUnwrap(entries.first)
        let expectedMonth = PathHelpers.yearMonthString(from: futureNow)
        XCTAssertTrue(moved.newPath.contains("Desktop Archive/\(expectedMonth)/Documents/Notes.pdf"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.newPath))
    }

    // MARK: - Screenshot Archiver

    func testScreenshotArchiverCreatesVerifiedMonthlyZip() throws {
        let desktopDir = tempRoot.appendingPathComponent("Desktop", isDirectory: true)
        let archiveDir = tempRoot.appendingPathComponent("Screenshots Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)

        let shot = desktopDir.appendingPathComponent("Screenshot 2026-11-15 at 12.00.00 PM.png")
        try Data(repeating: 0x42, count: 4096).write(to: shot)

        let now = Date()
        let threeDaysAgo = now.addingTimeInterval(-72 * 3600)
        try FileManager.default.setAttributes([.creationDate: threeDaysAgo, .modificationDate: threeDaysAgo], ofItemAtPath: shot.path)

        let archiver = ScreenshotArchiver()
        let summary = archiver.archiveOldScreenshots(
            from: [desktopDir],
            archiveDirectory: archiveDir,
            olderThanDays: 1,
            now: now
        )

        XCTAssertTrue(summary.errors.isEmpty, "Unexpected errors: \(summary.errors)")
        XCTAssertEqual(summary.archivedCount, 1)
        XCTAssertEqual(summary.archivesUpdated.count, 1)

        let expectedMonth = PathHelpers.yearMonthString(from: threeDaysAgo)
        let expectedZip = archiveDir.appendingPathComponent("Screenshots-\(expectedMonth).zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedZip.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shot.path))
    }

    // MARK: - Appearance Theme Persistence

    @MainActor
    func testAppearanceThemePersistence() {
        let suiteName = "com.agenttidy.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(userDefaults: defaults)
        XCTAssertEqual(state.appearanceTheme, .liquidGlass)
        XCTAssertEqual(state.accentPalette, .oceanBlue)

        state.appearanceTheme = .midnightObsidian
        state.accentPalette = .irisPurple
        state.glassIntensity = 1.5
        state.layoutDensity = .compact

        XCTAssertEqual(state.glassIntensity, 1.0, accuracy: 0.001)

        let reloaded = AppState(userDefaults: defaults)
        XCTAssertEqual(reloaded.appearanceTheme, .midnightObsidian)
        XCTAssertEqual(reloaded.accentPalette, .irisPurple)
        XCTAssertEqual(reloaded.glassIntensity, 1.0, accuracy: 0.001)
        XCTAssertEqual(reloaded.layoutDensity, .compact)
    }

    // MARK: - Installed App DMG Cleanup (Downloads & Desktop)

    func testFuzzyMatcherRejectsShortTokenFalsePositives() {
        let arcFalseMatch = FuzzyMatcher.matchScore(
            appNames: ["Arc"],
            installerName: "ArchiveUtility-2.0.dmg",
            volumeName: nil
        )
        XCTAssertLessThan(arcFalseMatch, 0.65)

        let arcTrueMatch = FuzzyMatcher.matchScore(
            appNames: ["Arc"],
            installerName: "Arc-1.71.0-universal.dmg",
            volumeName: nil
        )
        XCTAssertGreaterThanOrEqual(arcTrueMatch, 0.90)
    }

    func testDMGCleanupScansAndRemovesFromDownloadsAndDesktop() throws {
        let appsDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        let downloadsDir = tempRoot.appendingPathComponent("Downloads", isDirectory: true)
        let desktopDir = tempRoot.appendingPathComponent("Desktop", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)

        // Create two installed .app bundles in Applications
        let slackApp = appsDir.appendingPathComponent("Slack.app", isDirectory: true)
        let tidyApp = appsDir.appendingPathComponent("TidyMac.app", isDirectory: true)
        try FileManager.default.createDirectory(at: slackApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tidyApp, withIntermediateDirectories: true)

        // Place one installed-app DMG in Downloads, one on Desktop, and one uninstalled-app DMG on Desktop
        let slackDMG = downloadsDir.appendingPathComponent("Slack-4.41.98-macOS.dmg")
        let tidyDMG = desktopDir.appendingPathComponent("TidyMac.dmg")
        let uninstalledDMG = desktopDir.appendingPathComponent("Blender-4.3-arm64.dmg")
        try Data(repeating: 0x11, count: 2048).write(to: slackDMG)
        try Data(repeating: 0x22, count: 1024).write(to: tidyDMG)
        try Data(repeating: 0x33, count: 4096).write(to: uninstalledDMG)

        let monitor = DMGCleanupMonitor()
        let matches = monitor.scanInstalledAppInstallers(
            applicationsURL: appsDir,
            searchLocations: [
                InstallerSearchLocation(kind: .downloads, url: downloadsDir),
                InstallerSearchLocation(kind: .desktop, url: desktopDir)
            ],
            minimumFileSizeMB: 0,
            existingPendingPaths: []
        )

        XCTAssertEqual(matches.count, 2)
        let matchedNames = Set(matches.map(\.installerFileName))
        XCTAssertTrue(matchedNames.contains("Slack-4.41.98-macOS.dmg"))
        XCTAssertTrue(matchedNames.contains("TidyMac.dmg"))
        XCTAssertFalse(matchedNames.contains("Blender-4.3-arm64.dmg"))

        let desktopMatch = try XCTUnwrap(matches.first(where: { $0.installerFileName == "TidyMac.dmg" }))
        XCTAssertEqual(desktopMatch.sourceFolder, .desktop)

        let downloadsMatch = try XCTUnwrap(matches.first(where: { $0.installerFileName == "Slack-4.41.98-macOS.dmg" }))
        XCTAssertEqual(downloadsMatch.sourceFolder, .downloads)

        // Trash both matched installers and verify the uninstalled app's DMG remains untouched
        for match in matches {
            let reclaimed = try monitor.trashInstaller(match, autoEjectMountedImage: false)
            XCTAssertGreaterThan(reclaimed, 0)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: slackDMG.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tidyDMG.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: uninstalledDMG.path))
    }

    func testDMGEdgeCaseMatchingAndDiagnostics() throws {
        // Real-world macOS installer filenames with copy counters and extra edition/arch tokens
        XCTAssertGreaterThanOrEqual(
            FuzzyMatcher.matchScore(appNames: ["TidyMac"], installerName: "TidyMac (1).dmg"),
            0.95
        )
        XCTAssertGreaterThanOrEqual(
            FuzzyMatcher.matchScore(appNames: ["OBS"], installerName: "OBS-Studio-30.2.3-macOS-Apple.dmg"),
            0.75
        )
        XCTAssertGreaterThanOrEqual(
            FuzzyMatcher.matchScore(appNames: ["zoom.us"], installerName: "zoomusInstallerFull.dmg"),
            0.75
        )

        let appsDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        let nestedAppsDir = appsDir.appendingPathComponent("Utilities", isDirectory: true)
        let desktopDir = tempRoot.appendingPathComponent("Desktop", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedAppsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)

        // Nested app bundle with CFBundleIdentifier matching an installer name
        let codeApp = nestedAppsDir.appendingPathComponent("MyEditor.app", isDirectory: true)
        let contentsDir = codeApp.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleDisplayName": "Visual Studio Code",
            "CFBundleIdentifier": "com.microsoft.VSCode"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"))

        let matchedDesktopDMG = desktopDir.appendingPathComponent("VSCode-darwin-arm64 (2).dmg")
        let unmatchedDesktopDMG = desktopDir.appendingPathComponent("RandomUninstalledTool.dmg")
        try Data(repeating: 0x55, count: 2048).write(to: matchedDesktopDMG)
        try Data(repeating: 0x66, count: 2048).write(to: unmatchedDesktopDMG)

        let monitor = DMGCleanupMonitor()
        let report = monitor.scanInstalledAppInstallersDetailed(
            applicationsURL: appsDir,
            searchLocations: [
                InstallerSearchLocation(kind: .desktop, url: desktopDir),
                InstallerSearchLocation(kind: .desktop, url: desktopDir) // Duplicate path should be deduplicated
            ],
            minimumFileSizeMB: 0,
            existingPendingPaths: []
        )

        XCTAssertEqual(report.scannedAppsCount, 1)
        XCTAssertEqual(report.matches.count, 1)
        XCTAssertEqual(report.matches.first?.installerFileName, "VSCode-darwin-arm64 (2).dmg")
        XCTAssertEqual(report.matches.first?.sourceFolder, .desktop)
        XCTAssertEqual(report.diagnostics.count, 2)
        XCTAssertTrue(report.diagnostics.contains(where: { $0.fileName == "RandomUninstalledTool.dmg" && !$0.isMatched }))
    }

    func testStrayDesktopRuleDoesNotHideDMGFilesFromDMGCleanup() throws {
        let desktopDir = tempRoot.appendingPathComponent("Desktop", isDirectory: true)
        let archiveDir = tempRoot.appendingPathComponent("Desktop Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)

        let dmgFile = desktopDir.appendingPathComponent("TidyMac.dmg")
        try Data("dmg-bytes".utf8).write(to: dmgFile)

        let strayRule = SortingRule(
            name: "Stray Desktop Cleanup (24h)",
            isEnabled: true,
            matchType: .strayDesktop,
            pattern: "",
            sourceFolders: [.desktop],
            destinationPath: archiveDir.path,
            minimumAgeHours: 24,
            categorizeByFileType: true,
            useDateSubfolder: true
        )

        let engine = FileSorterEngine()
        let entries = engine.processFolder(
            kind: .desktop,
            folderURL: desktopDir,
            rules: [strayRule],
            now: Date().addingTimeInterval(48 * 3600)
        )

        XCTAssertTrue(entries.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dmgFile.path))
    }
}
