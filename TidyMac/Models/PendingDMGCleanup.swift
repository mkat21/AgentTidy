import Foundation

/// Represents a detected `.dmg` or `.pkg` installer matched to an installed `.app`.
struct PendingDMGCleanup: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let appName: String
    let appBundlePath: String
    let installerPath: String
    let installerSizeBytes: Int64
    let sourceFolder: WatchedFolderKind
    let mountedVolumePath: String?
    let matchScore: Double
    let detectedAt: Date

    init(
        id: UUID = UUID(),
        appName: String,
        appBundlePath: String,
        installerPath: String,
        installerSizeBytes: Int64,
        sourceFolder: WatchedFolderKind = .downloads,
        mountedVolumePath: String? = nil,
        matchScore: Double,
        detectedAt: Date = Date()
    ) {
        self.id = id
        self.appName = appName
        self.appBundlePath = appBundlePath
        self.installerPath = installerPath
        self.installerSizeBytes = installerSizeBytes
        self.sourceFolder = sourceFolder
        self.mountedVolumePath = mountedVolumePath
        self.matchScore = matchScore
        self.detectedAt = detectedAt
    }

    var installerFileName: String {
        URL(fileURLWithPath: installerPath).lastPathComponent
    }

    var formattedSize: String {
        PathHelpers.formatBytes(installerSizeBytes)
    }

    var sourceFolderLabel: String {
        sourceFolder.displayName
    }

    var notificationBody: String {
        "Installed \(appName). Move \(installerFileName) (\(formattedSize)) from \(sourceFolderLabel) to Trash?"
    }
}

/// Frequency options for scheduled screenshot archiving.
enum ScreenshotScheduleFrequency: String, CaseIterable, Codable, Identifiable, Sendable {
    case daily
    case weekly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .daily: return "Daily"
        case .weekly: return "Weekly"
        }
    }

    var intervalSeconds: TimeInterval {
        switch self {
        case .daily: return 24 * 60 * 60
        case .weekly: return 7 * 24 * 60 * 60
        }
    }
}
