import CoreServices
import Foundation

/// Reads macOS Spotlight (`MDItem`) metadata attributes safely.
enum SpotlightMetadata {
    /// Checks `kMDItemIsScreenCapture == 1` via Spotlight metadata.
    static func isScreenCapture(url: URL) -> Bool {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else {
            return false
        }
        let screenCaptureKey = "kMDItemIsScreenCapture" as CFString
        guard let rawValue = MDItemCopyAttribute(item, screenCaptureKey) else {
            return false
        }
        if let number = rawValue as? NSNumber {
            return number.boolValue || number.intValue == 1
        }
        if let boolVal = rawValue as? Bool {
            return boolVal
        }
        return false
    }

    /// Returns URLs from `kMDItemWhereFroms` (source URLs / referrer URLs including UTM parameters).
    static func whereFroms(url: URL) -> [String] {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else {
            return []
        }
        guard let rawValue = MDItemCopyAttribute(item, kMDItemWhereFroms) else {
            return []
        }
        if let strings = rawValue as? [String] {
            return strings
        }
        if let array = rawValue as? [Any] {
            return array.compactMap { $0 as? String }
        }
        return []
    }

    /// Detects whether a file is a macOS screenshot via Spotlight metadata OR standard screenshot filename patterns.
    static func isScreenshot(url: URL) -> Bool {
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "webp"]
        guard imageExtensions.contains(url.pathExtension.lowercased()) else {
            return false
        }
        if isScreenCapture(url: url) {
            return true
        }
        return matchesScreenshotFilename(url.lastPathComponent)
    }

    /// Matches default macOS screenshot naming patterns (`Screenshot YYYY-MM-DD...` or `Screen Shot YYYY-MM-DD...`).
    static func matchesScreenshotFilename(_ fileName: String) -> Bool {
        let pattern = #"^(?:Screen\s?Shot|Screenshot)\s+\d{4}-\d{2}-\d{2}\b"#
        return fileName.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
