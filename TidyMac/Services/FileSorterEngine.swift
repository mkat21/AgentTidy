import Foundation

/// Outcome of evaluating a single rule against a file.
struct RuleMatchResult: Equatable, Sendable {
    let rule: SortingRule
    let destinationDirectory: URL
    let matchedToken: String?
}

/// Evaluates user-defined sorting rules and moves matched files safely with full undo logging.
final class FileSorterEngine: @unchecked Sendable {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Evaluates enabled rules in order and returns the first match for `fileURL` inside `sourceFolder`.
    func evaluate(
        fileURL: URL,
        in sourceFolder: WatchedFolderKind,
        rules: [SortingRule],
        skipScreenshots: Bool = true,
        now: Date = Date()
    ) -> RuleMatchResult? {
        guard !PathHelpers.isPartialOrIgnoredFile(fileURL) else {
            return nil
        }

        // Skip directories (including Desktop Archive folders and .app bundles).
        let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isAliasFileKey])
        if values?.isDirectory == true || values?.isPackage == true {
            return nil
        }

        let isScreenshot = SpotlightMetadata.isScreenshot(url: fileURL)
        let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg"]
        let isInstaller = installerExtensions.contains(fileURL.pathExtension.lowercased())

        for rule in rules where rule.isEnabled {
            guard rule.sourceFolders.contains(sourceFolder) else { continue }

            // Avoid competing with the Screenshot Archiver or DMG Cleanup on stray Desktop sweeps.
            if skipScreenshots && isScreenshot && rule.matchType == .strayDesktop {
                continue
            }
            if isInstaller && rule.matchType == .strayDesktop {
                continue
            }

            if rule.minimumAgeHours > 0 {
                let ageHours = PathHelpers.fileAgeHours(at: fileURL, now: now)
                guard ageHours >= Double(rule.minimumAgeHours) else { continue }
            }

            guard let matchedToken = match(fileURL: fileURL, against: rule) else {
                continue
            }

            let destinationDir = resolveDestinationDirectory(
                for: fileURL,
                rule: rule,
                matchedToken: matchedToken,
                now: now
            )

            // Guard against moving a file into the same directory it is already in.
            if destinationDir.standardizedFileURL == fileURL.deletingLastPathComponent().standardizedFileURL {
                continue
            }

            return RuleMatchResult(
                rule: rule,
                destinationDirectory: destinationDir,
                matchedToken: matchedToken
            )
        }

        return nil
    }

    /// Scans a watched directory and moves all matching files according to `rules`.
    /// Returns activity entries for every successful move.
    func processFolder(
        kind: WatchedFolderKind,
        folderURL: URL,
        rules: [SortingRule],
        skipScreenshots: Bool = true,
        now: Date = Date()
    ) -> [ActivityEntry] {
        guard kind == .downloads || kind == .desktop else { return [] }
        guard let items = try? fileManager.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isPackageKey,
                .fileSizeKey,
                .creationDateKey,
                .contentModificationDateKey,
                .addedToDirectoryDateKey
            ],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else {
            return []
        }

        var movedEntries: [ActivityEntry] = []

        for fileURL in items {
            guard let matchResult = evaluate(
                fileURL: fileURL,
                in: kind,
                rules: rules,
                skipScreenshots: skipScreenshots,
                now: now
            ) else {
                continue
            }

            if let entry = moveFile(fileURL, using: matchResult) {
                movedEntries.append(entry)
            }
        }

        return movedEntries
    }

    // MARK: - Rule Matching

    private func match(fileURL: URL, against rule: SortingRule) -> String? {
        let fileName = fileURL.lastPathComponent
        let fileExtension = fileURL.pathExtension.lowercased()

        switch rule.matchType {
        case .keywords:
            for token in rule.tokens {
                if fileName.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    return token
                }
            }
            return nil

        case .regex:
            let pattern = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else { return nil }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return nil
            }
            let range = NSRange(fileName.startIndex..<fileName.endIndex, in: fileName)
            if regex.firstMatch(in: fileName, options: [], range: range) != nil {
                return pattern
            }
            return nil

        case .fileExtensions:
            let allowed = Set(rule.tokens.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
            if allowed.contains(fileExtension) {
                return fileExtension
            }
            return nil

        case .sourceMetadata:
            let sources = SpotlightMetadata.whereFroms(url: fileURL)
            guard !sources.isEmpty else { return nil }
            let joined = sources.joined(separator: " ")
            for token in rule.tokens {
                if joined.range(of: token, options: [.caseInsensitive]) != nil {
                    return token
                }
            }
            return nil

        case .strayDesktop:
            // Matches any eligible regular file on Desktop once minimum age check passes.
            return FileCategory.categorize(url: fileURL).rawValue
        }
    }

    // MARK: - Destination Path Resolution

    func resolveDestinationDirectory(
        for fileURL: URL,
        rule: SortingRule,
        matchedToken: String?,
        now: Date = Date()
    ) -> URL {
        let projectName = sanitizePathComponent(matchedToken ?? rule.name)
        let yearMonth = PathHelpers.yearMonthString(from: now)
        let category = FileCategory.categorize(url: fileURL).rawValue

        let rawPath = rule.destinationPath
            .replacingOccurrences(of: "<ProjectName>", with: projectName)
            .replacingOccurrences(of: "<YYYY-MM>", with: yearMonth)
            .replacingOccurrences(of: "<Category>", with: category)

        var destination = PathHelpers.expandPath(rawPath)

        if rule.useDateSubfolder && !rule.destinationPath.contains("<YYYY-MM>") {
            destination = destination.appendingPathComponent(yearMonth, isDirectory: true)
        }

        if rule.categorizeByFileType && !rule.destinationPath.contains("<Category>") {
            destination = destination.appendingPathComponent(category, isDirectory: true)
        }

        // Prevent empty raw paths from writing to root.
        if rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            destination = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents/AgentTidy", isDirectory: true)
        }

        return destination.standardizedFileURL
    }

    // MARK: - Safe File Move

    private func moveFile(_ fileURL: URL, using match: RuleMatchResult) -> ActivityEntry? {
        do {
            if !fileManager.fileExists(atPath: match.destinationDirectory.path) {
                try fileManager.createDirectory(
                    at: match.destinationDirectory,
                    withIntermediateDirectories: true
                )
            }

            let targetURL = PathHelpers.uniqueDestinationURL(
                for: fileURL.lastPathComponent,
                in: match.destinationDirectory,
                fileManager: fileManager
            )

            let size = PathHelpers.fileSize(at: fileURL)
            try fileManager.moveItem(at: fileURL, to: targetURL)

            return ActivityEntry(
                originalPath: fileURL.path,
                newPath: targetURL.path,
                timestamp: Date(),
                ruleName: match.rule.name,
                actionType: .movedFile,
                fileSizeBytes: size,
                isUndone: false,
                detail: "Moved to \(PathHelpers.abbreviatePath(match.destinationDirectory))"
            )
        } catch {
            return nil
        }
    }

    private func sanitizePathComponent(_ input: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = input
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "General" : cleaned
    }
}

/// Persists `SortingRule` collections to JSON in Application Support.
enum SortingRuleStore {
    static var defaultURL: URL {
        PathHelpers.appSupportDirectory.appendingPathComponent("rules.json")
    }

    static func load(from url: URL = defaultURL) -> [SortingRule] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            let defaults = SortingRule.defaultRules
            save(defaults, to: url)
            return defaults
        }
        do {
            let data = try Data(contentsOf: url)
            let rules = try JSONDecoder().decode([SortingRule].self, from: data)
            return rules.isEmpty ? SortingRule.defaultRules : rules
        } catch {
            return SortingRule.defaultRules
        }
    }

    static func save(_ rules: [SortingRule], to url: URL = defaultURL) {
        do {
            let parent = url.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(rules)
            try data.write(to: url, options: [.atomic])
        } catch {
            // Non-fatal persistence failure.
        }
    }
}
