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
    let organizeBatchStore: OrganizeBatchStore
    let storageModel: StorageScanModel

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
    @Published var lastDMGScanReport: DMGScanReport?
    @Published var isRunningCleanup: Bool = false
    @Published var lastStatusBanner: String?
    @Published var lastErrorBanner: String?
    private var hasStartedServices: Bool = false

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

    @Published var dmgScanDownloads: Bool {
        didSet {
            userDefaults.set(dmgScanDownloads, forKey: Keys.dmgScanDownloads)
        }
    }

    @Published var dmgScanDesktop: Bool {
        didSet {
            userDefaults.set(dmgScanDesktop, forKey: Keys.dmgScanDesktop)
        }
    }

    @Published var dmgAutoTrashOnCleanup: Bool {
        didSet {
            userDefaults.set(dmgAutoTrashOnCleanup, forKey: Keys.dmgAutoTrashOnCleanup)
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

    @Published var selectedSettingsTab: SettingsTab = .folders

    @Published var screenshotAutoSortByCategory: Bool {
        didSet { userDefaults.set(screenshotAutoSortByCategory, forKey: Keys.screenshotAutoSortByCategory) }
    }

    @Published var screenshotRenameByContent: Bool {
        didSet { userDefaults.set(screenshotRenameByContent, forKey: Keys.screenshotRenameByContent) }
    }

    @Published var screenshotGroupInSubfolder: Bool {
        didSet { userDefaults.set(screenshotGroupInSubfolder, forKey: Keys.screenshotGroupInSubfolder) }
    }

    @Published var screenshotIncludeDateInName: Bool {
        didSet { userDefaults.set(screenshotIncludeDateInName, forKey: Keys.screenshotIncludeDateInName) }
    }

    @Published var organizeShowPreview: Bool {
        didSet { userDefaults.set(organizeShowPreview, forKey: Keys.organizeShowPreview) }
    }

    var organizeOptions: OrganizeOptions {
        OrganizeOptions(
            renamesScreenshotsByContent: screenshotRenameByContent,
            groupsScreenshotsInFolder: screenshotGroupInSubfolder,
            includesDateInScreenshotName: screenshotIncludeDateInName
        )
    }

    @Published private(set) var activeOrganizeKey: String?

    static func organizeKey(for directory: URL, mode: OrganizeMode) -> String {
        "\(InPlaceOrganizer.normalizedPath(directory))|\(mode.rawValue)"
    }

    func isOrganizing(_ directory: URL, mode: OrganizeMode) -> Bool {
        activeOrganizeKey == Self.organizeKey(for: directory, mode: mode)
    }

    var documentsFolderURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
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
        static let screenshotAutoSortByCategory = "AgentTidy.screenshotAutoSortByCategory"
        static let screenshotRenameByContent = "AgentTidy.screenshotRenameByContent"
        static let screenshotGroupInSubfolder = "AgentTidy.screenshotGroupInSubfolder"
        static let screenshotIncludeDateInName = "AgentTidy.screenshotIncludeDateInName"
        static let organizeShowPreview = "AgentTidy.organizeShowPreview"
        static let dmgDetectionEnabled = "AgentTidy.dmgDetectionEnabled"
        static let dmgMinFileSizeMB = "AgentTidy.dmgMinFileSizeMB"
        static let dmgAutoEjectMountedImages = "AgentTidy.dmgAutoEjectMountedImages"
        static let dmgScanDownloads = "AgentTidy.dmgScanDownloads"
        static let dmgScanDesktop = "AgentTidy.dmgScanDesktop"
        static let dmgAutoTrashOnCleanup = "AgentTidy.dmgAutoTrashOnCleanup"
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
        self.organizeBatchStore = OrganizeBatchStore()
        self.storageModel = StorageScanModel()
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
        self.screenshotAutoSortByCategory = userDefaults.object(forKey: Keys.screenshotAutoSortByCategory) as? Bool ?? true
        self.screenshotRenameByContent = userDefaults.object(forKey: Keys.screenshotRenameByContent) as? Bool ?? true
        self.screenshotGroupInSubfolder = userDefaults.object(forKey: Keys.screenshotGroupInSubfolder) as? Bool ?? true
        self.screenshotIncludeDateInName = userDefaults.object(forKey: Keys.screenshotIncludeDateInName) as? Bool ?? true
        self.organizeShowPreview = userDefaults.object(forKey: Keys.organizeShowPreview) as? Bool ?? true

        self.dmgDetectionEnabled = userDefaults.object(forKey: Keys.dmgDetectionEnabled) as? Bool ?? true
        let migratedKey = "AgentTidy.migratedDMGMinSizeToZero_v2"
        if !userDefaults.bool(forKey: migratedKey) {
            userDefaults.set(true, forKey: migratedKey)
            if let existingMin = userDefaults.object(forKey: Keys.dmgMinFileSizeMB) as? Int, existingMin == 20 {
                userDefaults.set(0, forKey: Keys.dmgMinFileSizeMB)
            }
        }
        self.dmgMinFileSizeMB = userDefaults.object(forKey: Keys.dmgMinFileSizeMB) as? Int ?? 0
        self.dmgAutoEjectMountedImages = userDefaults.object(forKey: Keys.dmgAutoEjectMountedImages) as? Bool ?? true
        self.dmgScanDownloads = userDefaults.object(forKey: Keys.dmgScanDownloads) as? Bool ?? true
        self.dmgScanDesktop = userDefaults.object(forKey: Keys.dmgScanDesktop) as? Bool ?? true
        self.dmgAutoTrashOnCleanup = userDefaults.object(forKey: Keys.dmgAutoTrashOnCleanup) as? Bool ?? true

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
        organizeBatchStore.objectWillChange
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

    /// Starts background monitoring, screenshot schedule, initial installed-app DMG scan, and Dock visibility policy.
    func startServices() {
        if !hasStartedServices {
            hasStartedServices = true
            LaunchAtLoginManager.applyDockIconVisibility(showInDock: showDockIcon)
            notificationManager.configure()
            notificationManager.requestAuthorization()
            dmgMonitor.start(applicationsURL: bookmarkManager.url(for: .applications))
            updateMonitoringLifecycle()
            configureScreenshotSchedule()
        }

        if dmgDetectionEnabled {
            Task { [weak self] in
                await self?.refreshPendingInstalledAppDMGs(notify: false)
            }
        }
    }

    /// Active directories (`~/Downloads` and/or `~/Desktop`) scanned for `.dmg`/`.pkg` installers.
    func activeDMGSearchLocations() -> [InstallerSearchLocation] {
        var locations: [InstallerSearchLocation] = []
        if dmgScanDownloads {
            locations.append(InstallerSearchLocation(kind: .downloads, url: bookmarkManager.url(for: .downloads)))
            locations.append(InstallerSearchLocation(kind: .downloads, url: WatchedFolderKind.downloads.defaultURL))
        }
        if dmgScanDesktop {
            locations.append(InstallerSearchLocation(kind: .desktop, url: bookmarkManager.url(for: .desktop)))
            locations.append(InstallerSearchLocation(kind: .desktop, url: WatchedFolderKind.desktop.defaultURL))
        }
        return locations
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
            let skipScreenshots = screenshotArchivingEnabled || screenshotAutoSortByCategory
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
                guard let self else { return }
                if !entries.isEmpty {
                    for entry in entries {
                        self.undoStore.record(entry)
                    }
                    self.lastStatusBanner = "Sorted \(entries.count) file\(entries.count == 1 ? "" : "s") from \(kind.displayName)."
                    self.lastErrorBanner = nil
                }
                if self.dmgDetectionEnabled {
                    await self.refreshPendingInstalledAppDMGs(notify: false)
                }
            }

        case .applications:
            guard dmgDetectionEnabled else { return }
            let appsURL = folderURL
            let searchLocations = activeDMGSearchLocations()
            guard !searchLocations.isEmpty else { return }
            let minSizeMB = dmgMinFileSizeMB
            let existingPaths = Set(pendingDMGCleanups.map(\.installerPath))
            let monitor = dmgMonitor

            Task { [weak self] in
                let matches = await Task.detached(priority: .utility) {
                    monitor.detectNewInstallerMatches(
                        applicationsURL: appsURL,
                        searchLocations: searchLocations,
                        minimumFileSizeMB: minSizeMB,
                        existingPendingPaths: existingPaths
                    )
                }.value
                guard !matches.isEmpty, let self else { return }
                self.enqueueDMGCleanups(matches, notify: true)
            }
        }
    }

    private func enqueueDMGCleanups(_ matches: [PendingDMGCleanup], notify: Bool = true) {
        for match in matches {
            guard !pendingDMGCleanups.contains(where: { $0.installerPath == match.installerPath }) else {
                continue
            }
            pendingDMGCleanups.insert(match, at: 0)
            if notify {
                notificationManager.postDMGCleanupNotification(for: match)
            }
        }
    }

    // MARK: - User Actions

    /// Scans Downloads & Desktop for `.dmg`/`.pkg` installers of already-installed apps and populates pending prompts.
    func refreshPendingInstalledAppDMGs(notify: Bool = false) async {
        guard dmgDetectionEnabled else { return }
        let searchLocations = activeDMGSearchLocations()
        guard !searchLocations.isEmpty else { return }

        let appsURL = bookmarkManager.url(for: .applications)
        let minSizeMB = dmgMinFileSizeMB
        let existingPaths = Set(pendingDMGCleanups.map(\.installerPath))
        let monitor = dmgMonitor

        let report = await Task.detached(priority: .utility) {
            monitor.scanInstalledAppInstallersDetailed(
                applicationsURL: appsURL,
                searchLocations: searchLocations,
                minimumFileSizeMB: minSizeMB,
                existingPendingPaths: existingPaths,
                includeDismissed: false
            )
        }.value

        lastDMGScanReport = report
        // Drop any stale pending entries whose files were already removed externally.
        pendingDMGCleanups.removeAll { !FileManager.default.fileExists(atPath: $0.installerPath) }
        if !report.matches.isEmpty {
            enqueueDMGCleanups(report.matches, notify: notify)
        }
        if let firstDirError = report.directoryErrors.first {
            lastErrorBanner = firstDirError
        }
    }

    /// Runs a full cleanup sweep across installed-app DMG installers (Downloads & Desktop),
    /// file sorting rules, and monthly screenshot archiving.
    func runCleanupNow() async {
        guard !isRunningCleanup else { return }
        isRunningCleanup = true
        lastErrorBanner = nil
        defer { isRunningCleanup = false }

        let downloadsURL = bookmarkManager.url(for: .downloads)
        let desktopURL = bookmarkManager.url(for: .desktop)
        let applicationsURL = bookmarkManager.url(for: .applications)
        let searchLocations = activeDMGSearchLocations()
        let rulesSnapshot = rules
        let autoSortScreenshots = screenshotAutoSortByCategory
        let currentOrganizeOptions = organizeOptions
        let skipScreenshots = screenshotArchivingEnabled || autoSortScreenshots
        let archiveEnabled = screenshotArchivingEnabled
        let archiveDir = resolvedScreenshotArchiveURL()
        let ageDays = screenshotAgeDays
        let dmgEnabled = dmgDetectionEnabled
        let minSizeMB = dmgMinFileSizeMB
        let autoTrashDMGs = dmgAutoTrashOnCleanup
        let autoEject = dmgAutoEjectMountedImages
        let currentPending = pendingDMGCleanups

        let engine = sorterEngine
        let archiver = screenshotArchiver
        let monitor = dmgMonitor

        struct CleanupBatchResult: Sendable {
            let scanReport: DMGScanReport?
            let trashedDMGs: [(PendingDMGCleanup, Int64)]
            let queuedDMGs: [PendingDMGCleanup]
            let dmgError: String?
            let movedEntries: [ActivityEntry]
            let screenshotBatches: [OrganizeBatchRecord]
            let screenshotSummary: ScreenshotArchiveSummary?
        }

        let result = await Task.detached(priority: .userInitiated) {
            var scanReport: DMGScanReport?
            var trashedDMGs: [(PendingDMGCleanup, Int64)] = []
            var queuedDMGs: [PendingDMGCleanup] = []
            var dmgError: String?

            // 1. Scan & clean installed-app .dmg/.pkg installers from Downloads & Desktop first
            //    so Desktop .dmg files are trashed instead of moved into Desktop Archive.
            if dmgEnabled && !searchLocations.isEmpty {
                let existingPaths = Set(currentPending.map(\.installerPath))
                let report = monitor.scanInstalledAppInstallersDetailed(
                    applicationsURL: applicationsURL,
                    searchLocations: searchLocations,
                    minimumFileSizeMB: minSizeMB,
                    existingPendingPaths: existingPaths,
                    includeDismissed: false
                )
                scanReport = report
                if let dirErr = report.directoryErrors.first {
                    dmgError = dirErr
                }

                if autoTrashDMGs {
                    let allToTrash = currentPending + report.matches
                    for item in allToTrash {
                        do {
                            let reclaimed = try monitor.trashInstaller(item, autoEjectMountedImage: autoEject)
                            trashedDMGs.append((item, reclaimed))
                        } catch {
                            dmgError = "Could not trash \(item.installerFileName): \(error.localizedDescription)"
                            queuedDMGs.append(item)
                        }
                    }
                } else {
                    queuedDMGs = report.matches
                }
            }

            // 2. Run sorting rules across Downloads & Desktop.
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

            // 3. Sort screenshots by content right inside Desktop & Downloads when enabled.
            var screenshotBatches: [OrganizeBatchRecord] = []
            if autoSortScreenshots {
                for dir in [desktopURL, downloadsURL] {
                    if let plan = try? InPlaceOrganizer.plan(in: dir, mode: .screenshotsOnly, options: currentOrganizeOptions),
                       !plan.moves.isEmpty {
                        let exec = InPlaceOrganizer.execute(plan)
                        if let record = exec.record {
                            screenshotBatches.append(record)
                        }
                    }
                }
            }

            // 4. Run optional monthly screenshot zip archiver if enabled.
            var screenshotSummary: ScreenshotArchiveSummary?
            if archiveEnabled {
                screenshotSummary = archiver.archiveOldScreenshots(
                    from: [desktopURL, downloadsURL],
                    archiveDirectory: archiveDir,
                    olderThanDays: ageDays
                )
            }

            return CleanupBatchResult(
                scanReport: scanReport,
                trashedDMGs: trashedDMGs,
                queuedDMGs: queuedDMGs,
                dmgError: dmgError,
                movedEntries: moved,
                screenshotBatches: screenshotBatches,
                screenshotSummary: screenshotSummary
            )
        }.value

        if let scanReport = result.scanReport {
            lastDMGScanReport = scanReport
        }

        var totalDMGBytes: Int64 = 0
        for (cleanup, reclaimed) in result.trashedDMGs {
            notificationManager.removeNotification(for: cleanup.id)
            pendingDMGCleanups.removeAll { $0.id == cleanup.id || $0.installerPath == cleanup.installerPath }
            totalBytesReclaimed += reclaimed
            totalDMGBytes += reclaimed
            undoStore.record(ActivityEntry(
                originalPath: cleanup.installerPath,
                newPath: "",
                timestamp: Date(),
                ruleName: "DMG Cleanup (\(cleanup.appName))",
                actionType: .trashedInstaller,
                fileSizeBytes: reclaimed,
                isUndone: false,
                detail: "Removed \(cleanup.installerFileName) from \(cleanup.sourceFolderLabel) (\(PathHelpers.formatBytes(reclaimed)))"
            ))
        }

        if !result.queuedDMGs.isEmpty {
            enqueueDMGCleanups(result.queuedDMGs, notify: false)
        }

        if let dmgError = result.dmgError {
            lastErrorBanner = dmgError
        }

        for entry in result.movedEntries {
            undoStore.record(entry)
        }

        var sortedScreenshotCount = 0
        for batch in result.screenshotBatches {
            recordOrganizeBatch(batch)
            sortedScreenshotCount += batch.moved.count
        }

        var archivedCount = 0
        if let summary = result.screenshotSummary {
            archivedCount = summary.archivedCount
            if summary.archivedCount > 0 {
                recordScreenshotArchiveSummary(summary)
            }
            if let firstError = summary.errors.first {
                lastErrorBanner = firstError
            }
        }

        var parts: [String] = []
        if !result.trashedDMGs.isEmpty {
            let count = result.trashedDMGs.count
            parts.append("removed \(count) installer\(count == 1 ? "" : "s") (\(PathHelpers.formatBytes(totalDMGBytes)))")
        }
        if !result.movedEntries.isEmpty {
            let count = result.movedEntries.count
            parts.append("sorted \(count) file\(count == 1 ? "" : "s")")
        }
        if sortedScreenshotCount > 0 {
            parts.append("sorted \(sortedScreenshotCount) screenshot\(sortedScreenshotCount == 1 ? "" : "s")")
        }
        if archivedCount > 0 {
            parts.append("archived \(archivedCount) screenshot\(archivedCount == 1 ? "" : "s")")
        }
        if !autoTrashDMGs && !result.queuedDMGs.isEmpty {
            let count = result.queuedDMGs.count
            parts.append("found \(count) installer\(count == 1 ? "" : "s")")
        }

        if parts.isEmpty {
            lastStatusBanner = "Everything looks tidy — no items needed cleanup."
        } else {
            lastStatusBanner = "Cleanup complete: \(parts.joined(separator: ", "))."
        }
    }

    /// Scans Downloads & Desktop for installers of installed apps and either removes them to Trash
    /// (when `dmgAutoTrashOnCleanup` is enabled) or queues them in the popover.
    func cleanInstalledAppDMGsNow() async -> (removedCount: Int, reclaimedBytes: Int64, queuedCount: Int, error: String?) {
        let searchLocations = activeDMGSearchLocations()
        guard dmgDetectionEnabled, !searchLocations.isEmpty else {
            return (0, 0, 0, nil)
        }

        let appsURL = bookmarkManager.url(for: .applications)
        let minSizeMB = dmgMinFileSizeMB
        let autoTrash = dmgAutoTrashOnCleanup
        let autoEject = dmgAutoEjectMountedImages
        let currentPending = pendingDMGCleanups
        let monitor = dmgMonitor

        struct DMGScanResult: Sendable {
            let report: DMGScanReport
            let trashed: [(PendingDMGCleanup, Int64)]
            let queued: [PendingDMGCleanup]
            let error: String?
        }

        let scanResult = await Task.detached(priority: .userInitiated) {
            let existingPaths = Set(currentPending.map(\.installerPath))
            let report = monitor.scanInstalledAppInstallersDetailed(
                applicationsURL: appsURL,
                searchLocations: searchLocations,
                minimumFileSizeMB: minSizeMB,
                existingPendingPaths: existingPaths,
                includeDismissed: true
            )

            var firstError: String? = report.directoryErrors.first

            if autoTrash {
                var trashed: [(PendingDMGCleanup, Int64)] = []
                var remaining: [PendingDMGCleanup] = []
                for item in currentPending + report.matches {
                    do {
                        let reclaimed = try monitor.trashInstaller(item, autoEjectMountedImage: autoEject)
                        trashed.append((item, reclaimed))
                    } catch {
                        if firstError == nil {
                            firstError = "Could not trash \(item.installerFileName): \(error.localizedDescription)"
                        }
                        remaining.append(item)
                    }
                }
                return DMGScanResult(report: report, trashed: trashed, queued: remaining, error: firstError)
            } else {
                return DMGScanResult(report: report, trashed: [], queued: report.matches, error: firstError)
            }
        }.value

        lastDMGScanReport = scanResult.report

        var totalBytes: Int64 = 0
        for (cleanup, reclaimed) in scanResult.trashed {
            notificationManager.removeNotification(for: cleanup.id)
            pendingDMGCleanups.removeAll { $0.id == cleanup.id || $0.installerPath == cleanup.installerPath }
            totalBytesReclaimed += reclaimed
            totalBytes += reclaimed
            undoStore.record(ActivityEntry(
                originalPath: cleanup.installerPath,
                newPath: "",
                timestamp: Date(),
                ruleName: "DMG Cleanup (\(cleanup.appName))",
                actionType: .trashedInstaller,
                fileSizeBytes: reclaimed,
                isUndone: false,
                detail: "Removed \(cleanup.installerFileName) from \(cleanup.sourceFolderLabel) (\(PathHelpers.formatBytes(reclaimed)))"
            ))
        }

        if !scanResult.queued.isEmpty {
            enqueueDMGCleanups(scanResult.queued, notify: false)
        }

        if let error = scanResult.error {
            lastErrorBanner = error
        } else if !scanResult.trashed.isEmpty {
            lastStatusBanner = "Removed \(scanResult.trashed.count) installed-app installer\(scanResult.trashed.count == 1 ? "" : "s") (\(PathHelpers.formatBytes(totalBytes)) reclaimed)."
            lastErrorBanner = nil
        }

        // Refresh diagnostics after trashing so removed files disappear from the inspector list.
        if !scanResult.trashed.isEmpty {
            await refreshPendingInstalledAppDMGs(notify: false)
        }

        return (scanResult.trashed.count, totalBytes, scanResult.queued.count, scanResult.error)
    }

    /// Manually moves any discovered installer from the Scan Inspector straight to Trash.
    func trashDiagnosticInstaller(_ diagnostic: ScannedInstallerDiagnostic) {
        let autoEject = dmgAutoEjectMountedImages
        let monitor = dmgMonitor
        let path = diagnostic.filePath
        let size = diagnostic.fileSizeBytes
        let fileName = diagnostic.fileName
        let folderName = diagnostic.sourceFolder.displayName

        Task { [weak self] in
            do {
                let reclaimed = try await Task.detached(priority: .userInitiated) {
                    try monitor.trashInstallerFile(
                        atPath: path,
                        explicitVolumePath: nil,
                        fallbackSize: size,
                        autoEjectMountedImage: autoEject
                    )
                }.value
                guard let self else { return }
                self.pendingDMGCleanups.removeAll { $0.installerPath == path }
                self.totalBytesReclaimed += reclaimed
                self.undoStore.record(ActivityEntry(
                    originalPath: path,
                    newPath: "",
                    timestamp: Date(),
                    ruleName: "DMG Cleanup (Manual)",
                    actionType: .trashedInstaller,
                    fileSizeBytes: reclaimed,
                    isUndone: false,
                    detail: "Removed \(fileName) from \(folderName) (\(PathHelpers.formatBytes(reclaimed)))"
                ))
                self.lastStatusBanner = "Moved \(fileName) from \(folderName) to Trash (\(PathHelpers.formatBytes(reclaimed)) reclaimed)."
                self.lastErrorBanner = nil
                await self.refreshPendingInstalledAppDMGs(notify: false)
            } catch {
                self?.lastErrorBanner = "Could not trash \(fileName): \(error.localizedDescription)"
            }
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
                    detail: "Removed \(cleanup.installerFileName) from \(cleanup.sourceFolderLabel) (\(PathHelpers.formatBytes(reclaimed)))"
                )
                self.undoStore.record(entry)
                self.lastStatusBanner = "Moved \(cleanup.installerFileName) from \(cleanup.sourceFolderLabel) to Trash (\(PathHelpers.formatBytes(reclaimed)) reclaimed)."
                self.lastErrorBanner = nil
            } catch {
                self?.lastErrorBanner = "Could not trash \(cleanup.installerFileName): \(error.localizedDescription)"
            }
        }
    }

    /// Moves all currently pending `.dmg`/`.pkg` installers (from both Downloads and Desktop) to Trash.
    func trashAllPendingDMGs() {
        let items = pendingDMGCleanups
        guard !items.isEmpty else { return }
        let autoEject = dmgAutoEjectMountedImages
        let monitor = dmgMonitor

        for item in items {
            notificationManager.removeNotification(for: item.id)
        }

        Task { [weak self] in
            var removed: [(PendingDMGCleanup, Int64)] = []
            var firstError: String?

            let outcome = await Task.detached(priority: .userInitiated) { () -> ([(PendingDMGCleanup, Int64)], String?) in
                var trashed: [(PendingDMGCleanup, Int64)] = []
                var err: String?
                for item in items {
                    do {
                        let bytes = try monitor.trashInstaller(item, autoEjectMountedImage: autoEject)
                        trashed.append((item, bytes))
                    } catch {
                        if err == nil {
                            err = "Could not trash \(item.installerFileName): \(error.localizedDescription)"
                        }
                    }
                }
                return (trashed, err)
            }.value

            removed = outcome.0
            firstError = outcome.1

            guard let self else { return }
            var totalBytes: Int64 = 0
            for (cleanup, reclaimed) in removed {
                self.pendingDMGCleanups.removeAll { $0.id == cleanup.id }
                self.totalBytesReclaimed += reclaimed
                totalBytes += reclaimed
                self.undoStore.record(ActivityEntry(
                    originalPath: cleanup.installerPath,
                    newPath: "",
                    timestamp: Date(),
                    ruleName: "DMG Cleanup (\(cleanup.appName))",
                    actionType: .trashedInstaller,
                    fileSizeBytes: reclaimed,
                    isUndone: false,
                    detail: "Removed \(cleanup.installerFileName) from \(cleanup.sourceFolderLabel) (\(PathHelpers.formatBytes(reclaimed)))"
                ))
            }

            if let firstError {
                self.lastErrorBanner = firstError
            } else if !removed.isEmpty {
                self.lastStatusBanner = "Moved \(removed.count) installer\(removed.count == 1 ? "" : "s") to Trash (\(PathHelpers.formatBytes(totalBytes)) reclaimed)."
                self.lastErrorBanner = nil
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
        if dmgDetectionEnabled {
            Task { [weak self] in
                await self?.refreshPendingInstalledAppDMGs(notify: false)
            }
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

    // MARK: - In-Place Organizer & Storage Actions

    /// Opens the interactive preview window (or runs immediately when previews are disabled)
    /// to sort loose files or screenshots strictly inside `directory`.
    func organizeFolder(_ directory: URL, mode: OrganizeMode) {
        guard InPlaceOrganizer.isSafeToOrganize(directory) else {
            presentInfoAlert(
                title: "This folder cannot be auto-organized",
                message: "“\(directory.lastPathComponent)” is a protected system or top-level folder. Choose Desktop, Downloads, Documents, or a subfolder inside them.",
                style: .warning
            )
            return
        }

        if organizeShowPreview {
            OrganizePreviewPresenter.shared.present(directory: directory, initialMode: mode, appState: self)
            return
        }

        let key = Self.organizeKey(for: directory, mode: mode)
        guard activeOrganizeKey == nil else { return }
        activeOrganizeKey = key

        let options = organizeOptions
        Task { [weak self] in
            defer {
                if self?.activeOrganizeKey == key {
                    self?.activeOrganizeKey = nil
                }
            }
            do {
                let plan = try await Task.detached(priority: .userInitiated) {
                    try InPlaceOrganizer.plan(in: directory, mode: mode, options: options)
                }.value
                guard let self else { return }
                if plan.moves.isEmpty {
                    let message = mode == .screenshotsOnly
                        ? "No screenshot files were found directly inside “\(directory.lastPathComponent)”."
                        : "No loose files needed organizing in “\(directory.lastPathComponent)”."
                    self.lastStatusBanner = message
                    self.presentInfoAlert(title: "Already tidy", message: message, style: .informational)
                    return
                }
                self.applyOrganizePlan(plan)
            } catch {
                guard let self else { return }
                self.lastErrorBanner = "Could not read \(directory.lastPathComponent): \(error.localizedDescription)"
                self.presentInfoAlert(
                    title: "Could not organize “\(directory.lastPathComponent)”",
                    message: error.localizedDescription,
                    style: .warning
                )
            }
        }
    }

    func chooseFolderAndOrganize(mode: OrganizeMode) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = mode == .screenshotsOnly
            ? "Choose a folder whose screenshots should be sorted into subfolders inside it."
            : "Choose a folder to auto-organize into category subfolders inside it."
        panel.prompt = "Choose"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            organizeFolder(url, mode: mode)
        }
    }

    func applyOrganizePlan(_ plan: OrganizePlan) {
        let result = InPlaceOrganizer.execute(plan)
        if let record = result.record {
            recordOrganizeBatch(record)
        }

        let movedCount = result.record?.moved.count ?? 0
        let folderCount = plan.distinctDestinationFolders.count
        let folderURL = URL(fileURLWithPath: plan.directoryPath, isDirectory: true)

        if result.failures.isEmpty {
            lastStatusBanner = "Organized \(movedCount) file\(movedCount == 1 ? "" : "s") into \(folderCount) folder\(folderCount == 1 ? "" : "s") in \(folderURL.lastPathComponent)."
            lastErrorBanner = nil
        } else {
            lastErrorBanner = "Organized \(movedCount) file\(movedCount == 1 ? "" : "s") with \(result.failures.count) skipped."
        }

        Task { @MainActor [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            if result.failures.isEmpty {
                alert.alertStyle = .informational
                alert.messageText = "Organized \(movedCount) file\(movedCount == 1 ? "" : "s")"
                alert.informativeText = "Moved into \(folderCount) folder\(folderCount == 1 ? "" : "s") inside “\(folderURL.lastPathComponent)”."
            } else {
                alert.alertStyle = .warning
                let details = result.failures.prefix(8).map { "• \($0.fileName): \($0.reason)" }.joined(separator: "\n")
                let extra = result.failures.count > 8 ? "\n…and \(result.failures.count - 8) more." : ""
                alert.messageText = "Organized \(movedCount) file\(movedCount == 1 ? "" : "s") with \(result.failures.count) skipped"
                alert.informativeText = "\(details)\(extra)"
            }
            alert.addButton(withTitle: "Done")
            alert.addButton(withTitle: "Show in Finder")
            if result.record != nil {
                alert.addButton(withTitle: "Undo")
            }
            let response = alert.runModal()
            if response == .alertSecondButtonReturn {
                NSWorkspace.shared.open(folderURL)
            } else if response == .alertThirdButtonReturn, let record = result.record {
                self?.undoOrganizeBatch(record)
            }
        }
    }

    func undoOrganizeBatch(_ record: OrganizeBatchRecord) {
        let result = InPlaceOrganizer.undo(record)
        if result.failures.isEmpty || result.restoredCount > 0 {
            organizeBatchStore.markUndone(id: record.id)
        }
        if result.failures.isEmpty {
            let msg = "Restored \(result.restoredCount) file\(result.restoredCount == 1 ? "" : "s") to their original locations."
            lastStatusBanner = msg
            lastErrorBanner = nil
            presentInfoAlert(title: "Undo complete", message: "\(msg) Empty folders created by AgentTidy were removed.", style: .informational)
        } else {
            let details = result.failures.prefix(8).map { "• \($0.fileName): \($0.reason)" }.joined(separator: "\n")
            lastErrorBanner = "Undo restored \(result.restoredCount) file\(result.restoredCount == 1 ? "" : "s") with \(result.failures.count) issue\(result.failures.count == 1 ? "" : "s")."
            presentInfoAlert(title: "Undo finished with issues", message: "Restored \(result.restoredCount) file\(result.restoredCount == 1 ? "" : "s").\n\n\(details)", style: .warning)
        }
    }

    func recordDiskCleanupReclaimed(bytes: Int64, label: String, detail: String, path: String) {
        totalBytesReclaimed += max(0, bytes)
        undoStore.record(ActivityEntry(
            originalPath: path,
            newPath: "",
            timestamp: Date(),
            ruleName: label,
            actionType: .cleanedDisk,
            fileSizeBytes: bytes,
            isUndone: false,
            detail: detail
        ))
        lastStatusBanner = detail
    }

    private func recordOrganizeBatch(_ record: OrganizeBatchRecord) {
        organizeBatchStore.append(record)
        for pair in record.moved {
            let destFolder = URL(fileURLWithPath: pair.destinationPath).deletingLastPathComponent()
            undoStore.record(ActivityEntry(
                originalPath: pair.sourcePath,
                newPath: pair.destinationPath,
                timestamp: record.date,
                ruleName: pair.categoryLabel,
                actionType: .movedFile,
                fileSizeBytes: pair.fileSizeBytes,
                isUndone: false,
                detail: "Moved to \(PathHelpers.abbreviatePath(destFolder))"
            ))
        }
    }

    private func presentInfoAlert(title: String, message: String, style: NSAlert.Style) {
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.alertStyle = style
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}
