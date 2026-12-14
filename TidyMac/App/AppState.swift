import AppKit
import Combine
import Foundation

/// Central observable state coordinating watchers, sorting rules, screenshot archiving,
/// DMG cleanup prompts, undo history, and user preferences.
@MainActor
final class AppState: ObservableObject {
    // MARK: - Core Services
    let bookmarkManager: FolderBookmarkManager
    let undoStore: UndoHistoryStore
    let launchAtLoginManager: LaunchAtLoginManager
    let notificationManager: NotificationManager

    private let sorterEngine: FileSorterEngine
    private let screenshotArchiver: ScreenshotArchiver
    private let dmgMonitor: DMGCleanupMonitor
    private var fileWatcher: FileSystemWatcher?
    private var cancellables: Set<AnyCancellable> = []

    // MARK: - Published Runtime State
    @Published var isActive: Bool {
        didSet {
            userDefaults.set(isActive, forKey: Keys.isActive)
            updateMonitoringLifecycle()
        }
    }

    @Published var showDockIcon: Bool {
        didSet {
            userDefaults.set(showDockIcon, forKey: Keys.showDockIcon)
            LaunchAtLoginManager.applyDockIconVisibility(showInDock: showDockIcon)
        }
    }

    @Published var totalBytesReclaimed: Int64 {
        didSet {
            userDefaults.set(totalBytesReclaimed, forKey: Keys.totalBytesReclaimed)
        }
    }

    @Published var rules: [SortingRule] {
        didSet {
            SortingRuleStore.save(rules)
        }
    }

    @Published var pendingDMGCleanups: [PendingDMGCleanup] = []
    @Published var isRunningCleanup: Bool = false
    @Published var lastStatusBanner: String?
    @Published var lastErrorBanner: String?

    // MARK: - Screenshot Archiver Settings
    @Published var screenshotArchivingEnabled: Bool {
        didSet {
            userDefaults.set(screenshotArchivingEnabled, forKey: Keys.screenshotArchivingEnabled)
            configureScreenshotSchedule()
        }
    }

    @Published var screenshotScheduleFrequency: ScreenshotScheduleFrequency {
        didSet {
            userDefaults.set(screenshotScheduleFrequency.rawValue, forKey: Keys.screenshotScheduleFrequency)
            configureScreenshotSchedule()
        }
    }

    @Published var screenshotAgeDays: Int {
        didSet {
            let clamped = min(60, max(1, screenshotAgeDays))
            if clamped != screenshotAgeDays {
                screenshotAgeDays = clamped
                return
            }
            userDefaults.set(screenshotAgeDays, forKey: Keys.screenshotAgeDays)
        }
    }

    @Published var screenshotArchivePath: String {
        didSet {
            userDefaults.set(screenshotArchivePath, forKey: Keys.screenshotArchivePath)
        }
    }

    // MARK: - DMG Cleanup Settings
    @Published var dmgDetectionEnabled: Bool {
        didSet {
            userDefaults.set(dmgDetectionEnabled, forKey: Keys.dmgDetectionEnabled)
        }
    }

    @Published var dmgMinFileSizeMB: Int {
        didSet {
            userDefaults.set(dmgMinFileSizeMB, forKey: Keys.dmgMinFileSizeMB)
        }
    }

    @Published var dmgAutoEjectMountedImages: Bool {
        didSet {
            userDefaults.set(dmgAutoEjectMountedImages, forKey: Keys.dmgAutoEjectMountedImages)
        }
    }

    // MARK: - Appearance & Style Settings
    @Published var appearanceTheme: AppearanceTheme {
        didSet {
            userDefaults.set(appearanceTheme.rawValue, forKey: Keys.appearanceTheme)
        }
    }

    @Published var accentPalette: AccentPalette {
        didSet {
            userDefaults.set(accentPalette.rawValue, forKey: Keys.accentPalette)
        }
    }

    @Published var glassIntensity: Double {
        didSet {
            let clamped = min(1.0, max(0.25, glassIntensity))
            if clamped != glassIntensity {
                glassIntensity = clamped
                return
            }
            userDefaults.set(glassIntensity, forKey: Keys.glassIntensity)
        }
    }

    @Published var layoutDensity: LayoutDensity {
        didSet {
            userDefaults.set(layoutDensity.rawValue, forKey: Keys.layoutDensity)
        }
    }

    private let userDefaults: UserDefaults

    private enum Keys {
        static let isActive = "AgentTidy.isActive"
        static let showDockIcon = "AgentTidy.showDockIcon"
        static let totalBytesReclaimed = "AgentTidy.totalBytesReclaimed"
        static let screenshotArchivingEnabled = "AgentTidy.screenshotArchivingEnabled"
        static let screenshotScheduleFrequency = "AgentTidy.screenshotScheduleFrequency"
        static let screenshotAgeDays = "AgentTidy.screenshotAgeDays"
        static let screenshotArchivePath = "AgentTidy.screenshotArchivePath"
        static let screenshotArchiveBookmark = "AgentTidy.Bookmark.screenshotArchive"
        static let dmgDetectionEnabled = "AgentTidy.dmgDetectionEnabled"
        static let dmgMinFileSizeMB = "AgentTidy.dmgMinFileSizeMB"
        static let dmgAutoEjectMountedImages = "AgentTidy.dmgAutoEjectMountedImages"
        static let appearanceTheme = "AgentTidy.appearanceTheme"
        static let accentPalette = "AgentTidy.accentPalette"
        static let glassIntensity = "AgentTidy.glassIntensity"
        static let layoutDensity = "AgentTidy.layoutDensity"
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        self.bookmarkManager = FolderBookmarkManager(userDefaults: userDefaults)
        self.undoStore = UndoHistoryStore()
        self.launchAtLoginManager = LaunchAtLoginManager()
        self.notificationManager = NotificationManager()
        self.sorterEngine = FileSorterEngine()
        self.screenshotArchiver = ScreenshotArchiver()
        self.dmgMonitor = DMGCleanupMonitor()

        self.isActive = userDefaults.object(forKey: Keys.isActive) as? Bool ?? true
        self.showDockIcon = userDefaults.object(forKey: Keys.showDockIcon) as? Bool ?? false
        self.totalBytesReclaimed = userDefaults.object(forKey: Keys.totalBytesReclaimed) as? Int64 ?? 0
        self.rules = SortingRuleStore.load()

        self.screenshotArchivingEnabled = userDefaults.object(forKey: Keys.screenshotArchivingEnabled) as? Bool ?? true
        if let rawFreq = userDefaults.string(forKey: Keys.screenshotScheduleFrequency),
           let freq = ScreenshotScheduleFrequency(rawValue: rawFreq) {
            self.screenshotScheduleFrequency = freq
        } else {
            self.screenshotScheduleFrequency = .daily
        }
        let savedDays = userDefaults.object(forKey: Keys.screenshotAgeDays) as? Int
        self.screenshotAgeDays = savedDays ?? 1
        self.screenshotArchivePath = userDefaults.string(forKey: Keys.screenshotArchivePath)
            ?? "~/Pictures/Screenshots Archive"

        self.dmgDetectionEnabled = userDefaults.object(forKey: Keys.dmgDetectionEnabled) as? Bool ?? true
        self.dmgMinFileSizeMB = userDefaults.object(forKey: Keys.dmgMinFileSizeMB) as? Int ?? 20
        self.dmgAutoEjectMountedImages = userDefaults.object(forKey: Keys.dmgAutoEjectMountedImages) as? Bool ?? true

        if let rawTheme = userDefaults.string(forKey: Keys.appearanceTheme),
           let theme = AppearanceTheme(rawValue: rawTheme) {
            self.appearanceTheme = theme
        } else {
            self.appearanceTheme = .liquidGlass
        }
        if let rawAccent = userDefaults.string(forKey: Keys.accentPalette),
           let accent = AccentPalette(rawValue: rawAccent) {
            self.accentPalette = accent
        } else {
            self.accentPalette = .oceanBlue
        }
        self.glassIntensity = userDefaults.object(forKey: Keys.glassIntensity) as? Double ?? 0.85
        if let rawDensity = userDefaults.string(forKey: Keys.layoutDensity),
           let density = LayoutDensity(rawValue: rawDensity) {
            self.layoutDensity = density
        } else {
            self.layoutDensity = .comfortable
        }

        // Forward nested ObservableObject changes so views stay reactive.
        undoStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        bookmarkManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        launchAtLoginManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        notificationManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        setupNotifications()
    }

    /// Starts background monitoring, screenshot schedule, and Dock visibility policy.
    func startServices() {
        LaunchAtLoginManager.applyDockIconVisibility(showInDock: showDockIcon)
        notificationManager.configure()
        notificationManager.requestAuthorization()
        dmgMonitor.start(applicationsURL: bookmarkManager.url(for: .applications))
        updateMonitoringLifecycle()
        configureScreenshotSchedule()
    }

    // MARK: - Monitoring Lifecycle

    private func setupNotifications() {
        notificationManager.onMoveToTrashAction = { [weak self] cleanupID in
            self?.trashPendingDMG(id: cleanupID)
        }
        notificationManager.onKeepAction = { [weak self] cleanupID in
            self?.dismissPendingDMG(id: cleanupID)
        }
    }

    func updateMonitoringLifecycle() {
        guard isActive else {
            fileWatcher?.stop()
            return
        }

        if fileWatcher == nil {
            fileWatcher = FileSystemWatcher(debounceInterval: 1.5) { [weak self] kind, folderURL in
                Task { @MainActor [weak self] in
                    self?.handleDirectoryEvent(kind: kind, folderURL: folderURL)
                }
            }
        }

        let watchedFolders: [WatchedFolderKind: URL] = [
            .downloads: bookmarkManager.url(for: .downloads),
            .desktop: bookmarkManager.url(for: .desktop),
            .applications: bookmarkManager.url(for: .applications)
        ]
        fileWatcher?.start(folders: watchedFolders)
    }

    func configureScreenshotSchedule() {
        screenshotArchiver.configureSchedule(
            enabled: isActive && screenshotArchivingEnabled,
            frequency: screenshotScheduleFrequency
        ) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.archiveOldScreenshotsNow(silentIfEmpty: true)
            }
        }
    }

    // MARK: - Event Handling

    private func handleDirectoryEvent(kind: WatchedFolderKind, folderURL: URL) {
        guard isActive else { return }

        switch kind {
        case .downloads, .desktop:
            let rulesSnapshot = rules
            let skipScreenshots = screenshotArchivingEnabled
            let engine = sorterEngine

            Task { [weak self] in
                let entries = await Task.detached(priority: .utility) {
                    engine.processFolder(
                        kind: kind,
                        folderURL: folderURL,
                        rules: rulesSnapshot,
                        skipScreenshots: skipScreenshots
                    )
                }.value
                guard !entries.isEmpty, let self else { return }
                for entry in entries {
                    self.undoStore.record(entry)
                }
                self.lastStatusBanner = "Sorted \(entries.count) file\(entries.count == 1 ? "" : "s") from \(kind.displayName)."
                self.lastErrorBanner = nil
            }

        case .applications:
            guard dmgDetectionEnabled else { return }
            let appsURL = folderURL
            let downloadsURL = bookmarkManager.url(for: .downloads)
            let minSizeMB = dmgMinFileSizeMB
            let existingPaths = Set(pendingDMGCleanups.map(\.installerPath))
            let monitor = dmgMonitor

            Task { [weak self] in
                let matches = await Task.detached(priority: .utility) {
                    monitor.detectNewInstallerMatches(
                        applicationsURL: appsURL,
                        downloadsURL: downloadsURL,
                        minimumFileSizeMB: minSizeMB,
                        existingPendingPaths: existingPaths
                    )
                }.value
                guard !matches.isEmpty, let self else { return }
                self.enqueueDMGCleanups(matches)
            }
        }
    }

    private func enqueueDMGCleanups(_ matches: [PendingDMGCleanup]) {
        for match in matches {
            guard !pendingDMGCleanups.contains(where: { $0.installerPath == match.installerPath }) else {
                continue
            }
            pendingDMGCleanups.insert(match, at: 0)
            notificationManager.postDMGCleanupNotification(for: match)
        }
    }

    // MARK: - User Actions

    /// Runs a full cleanup sweep across Downloads, Desktop, Screenshots, and recent DMG installers.
    func runCleanupNow() async {
        guard !isRunningCleanup else { return }
        isRunningCleanup = true
        lastErrorBanner = nil
        defer { isRunningCleanup = false }

        let downloadsURL = bookmarkManager.url(for: .downloads)
        let desktopURL = bookmarkManager.url(for: .desktop)
        let applicationsURL = bookmarkManager.url(for: .applications)
        let rulesSnapshot = rules
        let skipScreenshots = screenshotArchivingEnabled
        let archiveEnabled = screenshotArchivingEnabled
        let archiveDir = resolvedScreenshotArchiveURL()
        let ageDays = screenshotAgeDays
        let dmgEnabled = dmgDetectionEnabled
        let minSizeMB = dmgMinFileSizeMB
        let existingPendingPaths = Set(pendingDMGCleanups.map(\.installerPath))

        let engine = sorterEngine
        let archiver = screenshotArchiver
        let monitor = dmgMonitor

        let result = await Task.detached(priority: .userInitiated) {
            var moved: [ActivityEntry] = []
            moved.append(contentsOf: engine.processFolder(
                kind: .downloads,
                folderURL: downloadsURL,
                rules: rulesSnapshot,
                skipScreenshots: skipScreenshots
            ))
            moved.append(contentsOf: engine.processFolder(
                kind: .desktop,
                folderURL: desktopURL,
                rules: rulesSnapshot,
                skipScreenshots: skipScreenshots
            ))

            var screenshotSummary: ScreenshotArchiveSummary?
            if archiveEnabled {
                screenshotSummary = archiver.archiveOldScreenshots(
                    from: [desktopURL, downloadsURL],
                    archiveDirectory: archiveDir,
                    olderThanDays: ageDays
                )
            }

            var dmgMatches: [PendingDMGCleanup] = []
            if dmgEnabled {
                dmgMatches = monitor.scanRecentInstalls(
                    applicationsURL: applicationsURL,
                    downloadsURL: downloadsURL,
                    minimumFileSizeMB: minSizeMB,
                    existingPendingPaths: existingPendingPaths
                )
            }

            return (moved, screenshotSummary, dmgMatches)
        }.value

        let (movedEntries, screenshotSummary, dmgMatches) = result

        for entry in movedEntries {
            undoStore.record(entry)
        }

        var archivedCount = 0
        if let summary = screenshotSummary {
            archivedCount = summary.archivedCount
            if summary.archivedCount > 0 {
                recordScreenshotArchiveSummary(summary)
            }
            if let firstError = summary.errors.first {
                lastErrorBanner = firstError
            }
        }

        if !dmgMatches.isEmpty {
            enqueueDMGCleanups(dmgMatches)
        }

        var parts: [String] = []
        if !movedEntries.isEmpty {
            parts.append("sorted \(movedEntries.count) file\(movedEntries.count == 1 ? "" : "s")")
        }
        if archivedCount > 0 {
            parts.append("archived \(archivedCount) screenshot\(archivedCount == 1 ? "" : "s")")
        }
        if !dmgMatches.isEmpty {
            parts.append("found \(dmgMatches.count) installer\(dmgMatches.count == 1 ? "" : "s")")
        }

        if parts.isEmpty {
            lastStatusBanner = "Everything looks tidy — no items needed cleanup."
        } else {
            lastStatusBanner = "Cleanup complete: \(parts.joined(separator: ", "))."
        }
    }

    /// Runs the screenshot archiver on demand from Settings Tab 3 or scheduled triggers.
    @discardableResult
    func archiveOldScreenshotsNow(silentIfEmpty: Bool = false) async -> ScreenshotArchiveSummary {
        let desktopURL = bookmarkManager.url(for: .desktop)
        let downloadsURL = bookmarkManager.url(for: .downloads)
        let archiveDir = resolvedScreenshotArchiveURL()
        let ageDays = screenshotAgeDays
        let archiver = screenshotArchiver

        let summary = await Task.detached(priority: .userInitiated) {
            archiver.archiveOldScreenshots(
                from: [desktopURL, downloadsURL],
                archiveDirectory: archiveDir,
                olderThanDays: ageDays
            )
        }.value

        if summary.archivedCount > 0 {
            recordScreenshotArchiveSummary(summary)
            lastStatusBanner = "Archived \(summary.archivedCount) screenshot\(summary.archivedCount == 1 ? "" : "s") (saved \(PathHelpers.formatBytes(summary.bytesReclaimed)))."
            lastErrorBanner = nil
        } else if !silentIfEmpty {
            lastStatusBanner = "No screenshots older than \(ageDays) day\(ageDays == 1 ? "" : "s") found."
        }

        if let firstError = summary.errors.first {
            lastErrorBanner = firstError
        }

        return summary
    }

    private func recordScreenshotArchiveSummary(_ summary: ScreenshotArchiveSummary) {
        totalBytesReclaimed += summary.bytesReclaimed
        let archivePath = summary.archivesUpdated.last?.path ?? resolvedScreenshotArchiveURL().path
        let entry = ActivityEntry(
            originalPath: "",
            newPath: archivePath,
            timestamp: Date(),
            ruleName: "Screenshot Archiver",
            actionType: .archivedScreenshots,
            fileSizeBytes: summary.originalBytes,
            isUndone: false,
            detail: "Archived \(summary.archivedCount) screenshot\(summary.archivedCount == 1 ? "" : "s") • Saved \(PathHelpers.formatBytes(summary.bytesReclaimed))"
        )
        undoStore.record(entry)
    }

    // MARK: - DMG Cleanup Actions

    func trashPendingDMG(id: UUID) {
        guard let index = pendingDMGCleanups.firstIndex(where: { $0.id == id }) else { return }
        let cleanup = pendingDMGCleanups[index]
        let autoEject = dmgAutoEjectMountedImages
        let monitor = dmgMonitor

        notificationManager.removeNotification(for: id)

        Task { [weak self] in
            do {
                let reclaimed = try await Task.detached(priority: .userInitiated) {
                    try monitor.trashInstaller(cleanup, autoEjectMountedImage: autoEject)
                }.value
                guard let self else { return }
                self.pendingDMGCleanups.removeAll { $0.id == id }
                self.totalBytesReclaimed += reclaimed
                let entry = ActivityEntry(
                    originalPath: cleanup.installerPath,
                    newPath: "",
                    timestamp: Date(),
                    ruleName: "DMG Cleanup (\(cleanup.appName))",
                    actionType: .trashedInstaller,
                    fileSizeBytes: reclaimed,
                    isUndone: false,
                    detail: "Moved \(cleanup.installerFileName) (\(PathHelpers.formatBytes(reclaimed))) to Trash"
                )
                self.undoStore.record(entry)
                self.lastStatusBanner = "Moved \(cleanup.installerFileName) to Trash (\(PathHelpers.formatBytes(reclaimed)) reclaimed)."
                self.lastErrorBanner = nil
            } catch {
                self?.lastErrorBanner = "Could not trash \(cleanup.installerFileName): \(error.localizedDescription)"
            }
        }
    }

    func dismissPendingDMG(id: UUID) {
        guard let cleanup = pendingDMGCleanups.first(where: { $0.id == id }) else { return }
        dmgMonitor.markDismissed(installerPath: cleanup.installerPath)
        pendingDMGCleanups.removeAll { $0.id == id }
        notificationManager.removeNotification(for: id)
    }

    // MARK: - Undo Actions

    func undoEntry(_ entry: ActivityEntry) {
        do {
            try undoStore.undo(entryID: entry.id)
            lastStatusBanner = "Restored \(entry.fileName) to its original folder."
            lastErrorBanner = nil
        } catch {
            lastErrorBanner = error.localizedDescription
        }
    }

    func undoLastAction() {
        do {
            let reverted = try undoStore.undoLastAction()
            lastStatusBanner = "Restored \(reverted.fileName)."
            lastErrorBanner = nil
        } catch {
            lastErrorBanner = error.localizedDescription
        }
    }

    // MARK: - Rule & Folder Management

    func requestFolderAccess(for kind: WatchedFolderKind) {
        _ = bookmarkManager.requestAccess(for: kind)
        updateMonitoringLifecycle()
        if kind == .applications {
            dmgMonitor.start(applicationsURL: bookmarkManager.url(for: .applications))
        }
    }

    func chooseScreenshotArchiveFolder() {
        let current = resolvedScreenshotArchiveURL()
        if let picked = bookmarkManager.pickDirectory(
            title: "Choose Screenshot Archive Folder",
            message: "Select where AgentTidy should store monthly Screenshots-YYYY-MM.zip archives.",
            startingAt: current,
            bookmarkKey: Keys.screenshotArchiveBookmark
        ) {
            screenshotArchivePath = PathHelpers.abbreviatePath(picked)
        }
    }

    func resolvedScreenshotArchiveURL() -> URL {
        let fallback = PathHelpers.expandPath(screenshotArchivePath)
        return bookmarkManager.resolveAuxiliaryURL(
            forKey: Keys.screenshotArchiveBookmark,
            fallback: fallback
        )
    }

    func addRule(_ rule: SortingRule) {
        rules.append(rule)
    }

    func updateRule(_ rule: SortingRule) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[index] = rule
    }

    func deleteRules(at offsets: IndexSet) {
        rules.remove(atOffsets: offsets)
    }

    func moveRules(from source: IndexSet, to destination: Int) {
        rules.move(fromOffsets: source, toOffset: destination)
    }

    func resetDefaultRules() {
        rules = SortingRule.defaultRules
    }
}
