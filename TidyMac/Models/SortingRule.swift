import Foundation

/// How a sorting rule evaluates candidate files.
enum RuleMatchType: String, CaseIterable, Codable, Identifiable, Sendable {
    case keywords
    case regex
    case fileExtensions
    case sourceMetadata
    case strayDesktop

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .keywords: return "Filename Keywords"
        case .regex: return "Regular Expression"
        case .fileExtensions: return "File Extensions"
        case .sourceMetadata: return "Source / UTM Metadata"
        case .strayDesktop: return "Stray Desktop Files"
        }
    }

    var patternPlaceholder: String {
        switch self {
        case .keywords: return "e.g. Invoice, ClientA, Design"
        case .regex: return "e.g. ^INV-\\d{4}.*\\.pdf$"
        case .fileExtensions: return "e.g. pdf, docx, xlsx"
        case .sourceMetadata: return "e.g. utm_source=figma, github.com"
        case .strayDesktop: return "Matches any non-screenshot file on Desktop"
        }
    }

    var helpText: String {
        switch self {
        case .keywords:
            return "Comma-separated keywords matched case-insensitively against the filename. Use <ProjectName> in the destination path to route into a subfolder matching the matched keyword."
        case .regex:
            return "Case-insensitive regular expression tested against the filename."
        case .fileExtensions:
            return "Comma-separated file extensions (without leading dots)."
        case .sourceMetadata:
            return "Comma-separated terms matched against macOS kMDItemWhereFroms download URLs and UTM query parameters."
        case .strayDesktop:
            return "Organizes stray Desktop files older than the configured age into categorized subfolders or Desktop Archive/YYYY-MM."
        }
    }
}

/// High-level categories used when organizing stray Desktop files.
enum FileCategory: String, CaseIterable, Codable, Sendable {
    case documents = "Documents"
    case images = "Images"
    case installers = "Installers"
    case archives = "Archives"
    case media = "Media"
    case other = "Other"

    static func categorize(url: URL) -> FileCategory {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf", "doc", "docx", "txt", "rtf", "md", "markdown", "pages",
             "xls", "xlsx", "csv", "numbers", "ppt", "pptx", "key", "epub":
            return .documents
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff",
             "tif", "bmp", "svg", "psd", "ai", "raw", "dng", "ico":
            return .images
        case "dmg", "pkg", "mpkg", "iso", "app":
            return .installers
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst":
            return .archives
        case "mp4", "mov", "mkv", "avi", "webm", "mp3", "m4a", "wav", "flac", "aac":
            return .media
        default:
            return .other
        }
    }
}

/// A configurable automation rule for routing files into destination folders.
struct SortingRule: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var isEnabled: Bool
    var matchType: RuleMatchType
    var pattern: String
    var sourceFolders: [WatchedFolderKind]
    var destinationPath: String
    var minimumAgeHours: Int
    var categorizeByFileType: Bool
    var useDateSubfolder: Bool

    init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        matchType: RuleMatchType,
        pattern: String,
        sourceFolders: [WatchedFolderKind] = [.downloads, .desktop],
        destinationPath: String,
        minimumAgeHours: Int = 0,
        categorizeByFileType: Bool = false,
        useDateSubfolder: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.matchType = matchType
        self.pattern = pattern
        self.sourceFolders = sourceFolders
        self.destinationPath = destinationPath
        self.minimumAgeHours = minimumAgeHours
        self.categorizeByFileType = categorizeByFileType
        self.useDateSubfolder = useDateSubfolder
    }

    /// Comma-separated trimmed tokens derived from `pattern`.
    var tokens: [String] {
        pattern
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Built-in default rules installed on first launch.
    static var defaultRules: [SortingRule] {
        [
            SortingRule(
                name: "Project Keywords Router",
                isEnabled: true,
                matchType: .keywords,
                pattern: "Invoice, ClientA, Design",
                sourceFolders: [.downloads, .desktop],
                destinationPath: "~/Documents/Projects/<ProjectName>",
                minimumAgeHours: 0,
                categorizeByFileType: false,
                useDateSubfolder: false
            ),
            SortingRule(
                name: "Stray Desktop Cleanup (24h)",
                isEnabled: true,
                matchType: .strayDesktop,
                pattern: "",
                sourceFolders: [.desktop],
                destinationPath: "~/Desktop/Desktop Archive",
                minimumAgeHours: 24,
                categorizeByFileType: true,
                useDateSubfolder: true
            ),
            SortingRule(
                name: "Design Assets by Source Metadata",
                isEnabled: false,
                matchType: .sourceMetadata,
                pattern: "figma.com, utm_source=dribbble, unsplash.com",
                sourceFolders: [.downloads],
                destinationPath: "~/Documents/Projects/Design",
                minimumAgeHours: 0,
                categorizeByFileType: false,
                useDateSubfolder: false
            ),
            SortingRule(
                name: "Archives & Spreadsheets",
                isEnabled: false,
                matchType: .fileExtensions,
                pattern: "csv, xlsx, numbers",
                sourceFolders: [.downloads],
                destinationPath: "~/Documents/Spreadsheets",
                minimumAgeHours: 0,
                categorizeByFileType: false,
                useDateSubfolder: false
            )
        ]
    }
}
