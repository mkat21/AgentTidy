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
    var relativeFolder: String
    var newFileName: String
    var destinationPath: String
    var categoryLabel: String
    var isScreenshot: Bool
    var isEnabled: Bool
    var fileSizeBytes: Int64

    init(
        id: UUID = UUID(),
        sourcePath: String,
        originalFileName: String,
        relativeFolder: String,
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
        self.relativeFolder = relativeFolder
        self.newFileName = newFileName
        self.destinationPath = destinationPath
        self.categoryLabel = categoryLabel
        self.isScreenshot = isScreenshot
        self.isEnabled = isEnabled
        self.fileSizeBytes = fileSizeBytes
    }
}

struct OrganizePlan: Equatable, Sendable {
    var directoryPath: String
    var mode: OrganizeMode
    var moves: [OrganizeMove]
    var skippedCount: Int

    var enabledMoves: [OrganizeMove] {
        moves.filter(\.isEnabled)
    }

    var distinctDestinationFolders: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for move in enabledMoves where seen.insert(move.relativeFolder).inserted {
            result.append(move.relativeFolder)
        }
        return result.sorted()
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
