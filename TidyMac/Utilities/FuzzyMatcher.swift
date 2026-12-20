import Foundation

/// Fuzzy token matching utility for correlating installed `.app` bundles with `.dmg`/`.pkg` installers.
enum FuzzyMatcher {
    /// Common noise tokens found in macOS installer filenames that should not penalize matching.
    private static let noiseTokens: Set<String> = [
        "mac", "macos", "osx", "darwin", "apple", "universal", "universal2",
        "arm64", "aarch64", "x64", "x86", "x86_64", "intel", "silicon",
        "installer", "install", "setup", "release", "stable", "beta", "rc",
        "dmg", "pkg", "mpkg", "app", "desktop", "client", "latest", "build",
        "signed", "notarized", "en", "us"
    ]

    /// Normalizes a bundle or installer name into meaningful lowercase alphanumeric tokens.
    static func tokenize(_ input: String) -> [String] {
        // Strip file extensions like .app, .dmg, .pkg
        var cleaned = input
        for suffix in [".app", ".dmg", ".pkg", ".mpkg", ".zip"] {
            if cleaned.lowercased().hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count))
            }
        }

        // Insert spaces before camelCase transitions (e.g., "VisualStudioCode" -> "Visual Studio Code")
        let camelSplit = cleaned.replacingOccurrences(
            of: #"([a-z0-9])([A-Z])"#,
            with: "$1 $2",
            options: .regularExpression
        )

        // Split on non-alphanumeric delimiters
        let rawTokens = camelSplit
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        // Remove pure version tokens (e.g., "1", "23", "v2", "v14") and platform noise
        let filtered = rawTokens.filter { token in
            if noiseTokens.contains(token) {
                return false
            }
            if token.range(of: #"^v?\d+$"#, options: .regularExpression) != nil {
                return false
            }
            return true
        }

        return filtered.isEmpty ? rawTokens : filtered
    }

    /// Computes a similarity score in `[0.0, 1.0]` between an installed app's names and an installer filename / volume name.
    static func matchScore(appNames: [String], installerName: String, volumeName: String? = nil) -> Double {
        let candidateStrings = [installerName, volumeName].compactMap { $0 }.filter { !$0.isEmpty }
        var bestScore = 0.0

        for appName in appNames where !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let appTokens = tokenize(appName)
            let appJoined = appTokens.joined()
            let appAcronym = appTokens.compactMap { $0.first.map(String.init) }.joined()

            for candidate in candidateStrings {
                let candTokens = tokenize(candidate)
                let candJoined = candTokens.joined()

                guard !appJoined.isEmpty && !candJoined.isEmpty else { continue }

                // Exact normalized match
                if appJoined == candJoined {
                    bestScore = max(bestScore, 1.0)
                    continue
                }

                // Strong containment — guard against short-string false positives (e.g., "arc" inside "archiveutility")
                let minLen = min(appJoined.count, candJoined.count)
                let maxLen = max(appJoined.count, candJoined.count)
                let lengthRatio = Double(minLen) / Double(maxLen)
                if minLen >= 4 && lengthRatio >= 0.45 && (candJoined.contains(appJoined) || appJoined.contains(candJoined)) {
                    bestScore = max(bestScore, 0.72 + 0.25 * lengthRatio)
                }

                // Acronym match (e.g., "Visual Studio Code" -> "vsc" in "VSCode-darwin-universal")
                if appAcronym.count >= 3 && candJoined.contains(appAcronym) && candJoined.count <= appAcronym.count + 6 {
                    bestScore = max(bestScore, 0.80)
                }

                // Token overlap (Jaccard + weighted recall of app tokens)
                let appSet = Set(appTokens)
                let candSet = Set(candTokens)
                var matchedCount = 0.0

                for aTok in appSet {
                    if candSet.contains(aTok) {
                        matchedCount += 1.0
                    } else if aTok.count >= 4,
                              candSet.contains(where: { ($0.hasPrefix(aTok) || aTok.hasPrefix($0)) && min($0.count, aTok.count) >= 4 }) {
                        matchedCount += 0.75
                    } else if aTok.count >= 4,
                              let bestEdit = candSet.map({ normalizedLevenshteinSimilarity(aTok, $0) }).max(),
                              bestEdit >= 0.80 {
                        matchedCount += bestEdit
                    }
                }

                let recall = matchedCount / Double(max(1, appSet.count))
                let precision = matchedCount / Double(max(1, candSet.count))
                let f1 = (recall + precision) > 0 ? (2.0 * recall * precision / (recall + precision)) : 0.0

                // Direct whole-string Levenshtein fallback
                let editSim = normalizedLevenshteinSimilarity(appJoined, candJoined)

                bestScore = max(bestScore, f1, editSim * 0.90)
            }
        }

        return min(1.0, max(0.0, bestScore))
    }

    /// Normalized Levenshtein similarity in `[0.0, 1.0]`.
    static func normalizedLevenshteinSimilarity(_ lhs: String, _ rhs: String) -> Double {
        if lhs == rhs { return 1.0 }
        let a = Array(lhs)
        let b = Array(rhs)
        let maxLen = max(a.count, b.count)
        guard maxLen > 0 else { return 1.0 }

        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + cost
                )
            }
            swap(&previous, &current)
        }

        let distance = previous[b.count]
        return 1.0 - (Double(distance) / Double(maxLen))
    }
}
