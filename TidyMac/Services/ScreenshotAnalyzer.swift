import Foundation
import ImageIO
import NaturalLanguage
import Vision

/// On-device screenshot analyzer using macOS Vision (OCR / Live Text and image classification),
/// NaturalLanguage (`NLTagger`), and Spotlight metadata. Nothing leaves the Mac.
enum ScreenshotAnalyzer {
    private static let lock = NSLock()
    private static var cache: [String: (modified: TimeInterval, hints: ScreenshotHints)] = [:]

    /// Returns cached or freshly computed hints for a screenshot at `url`.
    static func analyzeCached(_ url: URL) -> ScreenshotHints {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = url.standardizedFileURL.path

        lock.lock()
        if let entry = cache[key], entry.modified == modified {
            lock.unlock()
            return entry.hints
        }
        lock.unlock()

        let hints = analyze(url)
        lock.lock()
        if cache.count > 400 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = (modified, hints)
        lock.unlock()
        return hints
    }

    static func analyze(_ url: URL) -> ScreenshotHints {
        let isCapture = SpotlightMetadata.isScreenCapture(url: url)
            || ScreenshotClassifier.isScreenshotFileName(url.lastPathComponent)
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let captureDate = values?.creationDate ?? values?.contentModificationDate

        guard let cgImage = loadScaledImage(at: url, maxPixelSize: 1600) else {
            return ScreenshotHints(isScreenCaptureMetadata: isCapture, captureDate: captureDate)
        }

        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true

        let classifyRequest = VNClassifyImageRequest()

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([textRequest, classifyRequest])
        } catch {
            NSLog("AgentTidy: screenshot analysis failed for %@: %@", url.lastPathComponent, error.localizedDescription)
        }

        let observations = (textRequest.results ?? []).sorted { lhs, rhs in
            let yDiff = lhs.boundingBox.midY - rhs.boundingBox.midY
            if abs(yDiff) > 0.015 {
                return yDiff > 0
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        var allLines: [String] = []
        var weightedLines: [(text: String, score: Double)] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.35 else {
                continue
            }
            let line = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            allLines.append(line)

            let midY = Double(observation.boundingBox.midY)
            // Skip the very top macOS menu bar strip when scoring title candidates.
            if midY > 0.96 && line.count < 40 {
                continue
            }
            let heightScore = Double(observation.boundingBox.height) * 40.0
            let positionScore = midY * 2.0
            let lengthBonus = (line.count >= 6 && line.count <= 60) ? 1.5 : 0.0
            weightedLines.append((line, heightScore + positionScore + lengthBonus))
        }

        let topLines = weightedLines
            .sorted { $0.score > $1.score }
            .prefix(8)
            .map(\.text)

        let fullText = allLines.joined(separator: "\n")

        let imageLabels = (classifyRequest.results ?? [])
            .filter { $0.confidence >= 0.15 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(10)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }

        let keyPhrases = extractKeyPhrases(from: fullText)

        return ScreenshotHints(
            isScreenCaptureMetadata: isCapture,
            recognizedText: fullText,
            topLines: Array(topLines),
            imageLabels: Array(imageLabels),
            keyPhrases: keyPhrases,
            captureDate: captureDate
        )
    }

    private static func loadScaledImage(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumb
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func extractKeyPhrases(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let sample = String(text.prefix(1500))
        let tagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
        tagger.string = sample

        var entities: [String] = []
        var nouns: [String] = []
        var seen = Set<String>()

        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        tagger.enumerateTags(
            in: sample.startIndex..<sample.endIndex,
            unit: .word,
            scheme: .nameTypeOrLexicalClass,
            options: options
        ) { tag, range in
            guard let tag else { return true }
            let token = String(sample[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard token.count >= 2 else { return true }
            let key = token.lowercased()
            if seen.contains(key) { return true }

            switch tag {
            case .organizationName, .personalName, .placeName:
                seen.insert(key)
                entities.append(token)
            case .noun:
                seen.insert(key)
                nouns.append(token)
            default:
                break
            }
            return (entities.count + nouns.count) < 20
        }
        return entities + nouns
    }
}

/// Identifies screenshots, classifies them by content, and builds readable,
/// filesystem-safe filenames from recognized text and image labels.
enum ScreenshotClassifier {
    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "webp", "gif", "bmp"
    ]

    private static let namePrefixes: [String] = [
        "screenshot",
        "screen shot",
        "cleanshot",
        "shottr",
        "snagit",
        "capture d'écran",
        "capture d’écran",
        "capture d'ecran",
        "capture d’ecran",
        "bildschirmfoto",
        "captura de pantalla",
        "schermata",
        "schermafbeelding",
        "skärmavbild",
        "skjermbilde",
        "skærmbillede",
        "zrzut ekranu",
        "снимок экрана",
        "スクリーンショット",
        "截屏",
        "截圖",
        "스크린샷"
    ]

    static func isScreenshotFileName(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard imageExtensions.contains(ext) else { return false }
        let stem = (fileName as NSString).deletingPathExtension
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        for prefix in namePrefixes {
            if stem == prefix { return true }
            if stem.hasPrefix(prefix) {
                let next = stem[stem.index(stem.startIndex, offsetBy: prefix.count)]
                if next == " " || next == "_" || next == "-" || next == "." || next.isNumber {
                    return true
                }
            }
        }
        return false
    }

    static func extractDateString(fromFileName fileName: String) -> String? {
        let stem = (fileName as NSString).deletingPathExtension
        let separated = #"(19|20)\d{2}[-._](0[1-9]|1[0-2])[-._](0[1-9]|[12]\d|3[01])"#
        if let range = stem.range(of: separated, options: .regularExpression) {
            return String(stem[range])
                .replacingOccurrences(of: ".", with: "-")
                .replacingOccurrences(of: "_", with: "-")
        }
        let compact = #"(?<!\d)((19|20)\d{2})(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])(?!\d)"#
        if let range = stem.range(of: compact, options: .regularExpression) {
            let digits = String(stem[range])
            return "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.dropFirst(6).prefix(2))"
        }
        return nil
    }

    static func classify(fileName: String, hints: ScreenshotHints) -> ScreenshotCategory {
        let text = hints.recognizedText.lowercased()
        let labels = hints.imageLabels.map { $0.lowercased() }
        let labelText = labels.joined(separator: " ")

        var scores: [ScreenshotCategory: Int] = [:]

        func score(_ category: ScreenshotCategory, in haystack: String, keywords: [(String, Int)]) {
            guard !haystack.isEmpty else { return }
            for (word, weight) in keywords where haystack.contains(word) {
                scores[category, default: 0] += weight
            }
        }

        score(.errors, in: text, keywords: [
            ("traceback (most recent call last)", 6), ("fatal error:", 5), ("segmentation fault", 5),
            ("nullpointerexception", 5), ("unhandled exception", 5), ("syntaxerror", 4),
            ("typeerror", 4), ("referenceerror", 4), ("assertion failed", 4), ("stack trace", 4),
            ("exit code", 3), ("build failed", 4), ("compilation failed", 4), ("404 not found", 3),
            ("500 internal server error", 4), ("permission denied", 3), ("error:", 2),
            ("exception", 2), ("panic:", 4)
        ])

        score(.terminal, in: text, keywords: [
            ("zsh", 3), ("bash", 2), ("brew install", 4), ("npm install", 4), ("npm run", 3),
            ("pip install", 4), ("git status", 4), ("git commit", 4), ("git push", 4),
            ("docker run", 4), ("docker compose", 4), ("kubectl", 4), ("ssh ", 2), ("curl ", 3),
            ("swift test", 4), ("swift build", 4), ("cargo build", 4), ("sudo ", 3),
            ("last login:", 5), ("iterm", 3), ("terminal", 2), ("$ ", 1), ("% ", 1)
        ])

        score(.code, in: text, keywords: [
            ("func ", 3), ("import foundation", 4), ("import swiftui", 4), ("import appkit", 4),
            ("import react", 4), ("function ", 3), ("const ", 2), ("return ", 2), ("class ", 2),
            ("struct ", 3), ("enum ", 2), ("def ", 3), ("async ", 2), ("await ", 2),
            ("public static", 3), ("private var", 3), ("console.log", 4), ("pull request", 3),
            ("github", 2), ("vscode", 3), ("xcode", 3), ("git diff", 3), ("commit ", 2),
            ("package.swift", 4), ("package.json", 3), ("->", 1), ("==", 1), ("=>", 1)
        ])

        score(.receipts, in: text, keywords: [
            ("invoice #", 5), ("invoice number", 5), ("invoice", 3), ("receipt", 4),
            ("order confirmation", 5), ("order #", 4), ("order total", 5), ("subtotal", 4),
            ("grand total", 4), ("amount paid", 5), ("payment received", 5),
            ("thank you for your order", 5), ("billing address", 4), ("shipping address", 3),
            ("sales tax", 3), ("gst", 2), ("vat", 2), ("due date", 2), ("bill to", 4),
            ("qty", 2), ("paid", 1)
        ])

        score(.finance, in: text, keywords: [
            ("account balance", 5), ("available balance", 5), ("bank statement", 5),
            ("routing number", 4), ("account number", 3), ("wire transfer", 4),
            ("credit card", 3), ("debit card", 3), ("portfolio", 4), ("market cap", 4),
            ("dividend", 4), ("net worth", 4), ("checking", 2), ("savings", 2),
            ("transaction id", 3), ("upi", 3), ("stock", 2), ("ticker", 3),
            ("crypto", 3), ("bitcoin", 3), ("nasdaq", 3)
        ])

        score(.email, in: text, keywords: [
            ("reply all", 5), ("forward", 2), ("inbox", 3), ("subject:", 4), ("from:", 2),
            ("to:", 1), ("cc:", 2), ("unsubscribe", 3), ("best regards", 3), ("kind regards", 3),
            ("sent from my", 4), ("gmail", 3), ("outlook", 3), ("compose", 2)
        ])

        score(.chat, in: text, keywords: [
            ("type a message", 5), ("send a message", 4), ("message #", 4),
            ("direct messages", 4), ("slack", 4), ("discord", 4), ("whatsapp", 4),
            ("telegram", 4), ("imessage", 4), ("delivered", 2), ("is typing", 4),
            ("channels", 2), ("threads", 2), ("replied to", 3), ("today at ", 2),
            ("yesterday at ", 2)
        ])

        score(.social, in: text, keywords: [
            ("repost", 3), ("retweet", 4), ("followers", 3), ("following", 2), ("likes", 2),
            ("comments", 2), ("subscribe", 2), ("instagram", 4), ("linkedin", 4), ("reddit", 4),
            ("r/", 2), ("upvote", 4), ("youtube", 3), ("tiktok", 4)
        ])

        score(.design, in: text, keywords: [
            ("figma", 5), ("sketch", 3), ("photoshop", 4), ("illustrator", 4), ("artboard", 4),
            ("auto layout", 5), ("prototype", 3), ("color palette", 4), ("layers", 2),
            ("opacity", 2), ("typography", 3), ("wireframe", 4), ("canva", 4), ("blender", 4)
        ])

        score(.maps, in: text, keywords: [
            ("boarding pass", 6), ("flight ", 3), ("departure", 3), ("arrival", 3), ("gate ", 2),
            ("seat ", 2), ("itinerary", 4), ("hotel reservation", 5), ("check-in", 2),
            ("directions", 3), ("google maps", 4), ("apple maps", 4), ("eta ", 2),
            (" miles", 2), (" km", 1), ("pnr", 4)
        ])

        score(.settings, in: text, keywords: [
            ("system settings", 5), ("system preferences", 5), ("privacy & security", 5),
            ("full disk access", 5), ("wi-fi", 2), ("bluetooth", 2), ("appearance", 2),
            ("notifications", 2), ("accessibility", 3), ("login items", 4),
            ("software update", 4), ("preferences", 2), ("about this mac", 5)
        ])

        score(.web, in: text, keywords: [
            ("https://", 3), ("http://", 2), ("www.", 2), (".com/", 2),
            ("accept all cookies", 3), ("sign in", 2), ("search or enter website", 4),
            ("wikipedia", 4), ("documentation", 2), ("stackoverflow", 4), ("stack overflow", 4)
        ])

        score(.documents, in: text, keywords: [
            ("table of contents", 4), ("chapter ", 3), ("abstract", 2), ("summary", 2),
            ("agenda", 3), ("meeting notes", 5), ("notion", 3), ("google docs", 4),
            ("resume", 3), ("curriculum vitae", 4), ("agreement", 3), ("contract", 3),
            ("certificate", 4), ("spreadsheet", 3), ("slide ", 2)
        ])

        score(.documents, in: labelText, keywords: [
            ("document", 3), ("text", 2), ("paper", 2), ("page", 2), ("receipt", 4)
        ])
        score(.maps, in: labelText, keywords: [("map", 4), ("cartography", 4)])
        score(.design, in: labelText, keywords: [
            ("chart", 2), ("graph", 2), ("illustration", 3), ("artwork", 3), ("logo", 2), ("drawing", 3)
        ])
        score(.media, in: labelText, keywords: [
            ("portrait", 4), ("person", 2), ("people", 2), ("landscape", 4), ("outdoor", 3),
            ("nature", 3), ("mountain", 4), ("beach", 4), ("food", 4), ("animal", 4),
            ("dog", 4), ("cat", 4), ("car", 3), ("building", 3), ("architecture", 3),
            ("sunset", 4), ("flower", 3)
        ])
        score(.web, in: labelText, keywords: [
            ("web_page", 4), ("web page", 4), ("webpage", 4), ("browser", 4)
        ])
        score(.code, in: labelText, keywords: [("source code", 5)])

        let loweredName = fileName.lowercased()
        if loweredName.contains("receipt") || loweredName.contains("invoice") {
            scores[.receipts, default: 0] += 3
        } else if loweredName.contains("error") || loweredName.contains("crash") {
            scores[.errors, default: 0] += 3
        } else if loweredName.contains("code") {
            scores[.code, default: 0] += 2
        }

        let wordCount = text.split { !$0.isLetter && !$0.isNumber }.count
        if scores.isEmpty || (scores.values.max() ?? 0) < 3 {
            if wordCount >= 40 {
                scores[.documents, default: 0] += 3
            } else if wordCount >= 12 {
                scores[.web, default: 0] += 2
            } else if !labels.isEmpty && (scores[.media] ?? 0) >= 2 {
                return .media
            }
        }

        guard let best = scores.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key.rawValue > rhs.key.rawValue
        }), best.value >= 2 else {
            return .other
        }
        return best.key
    }

    private static let ignoredLines: Set<String> = [
        "file", "edit", "view", "insert", "format", "arrange", "go", "tools",
        "window", "help", "history", "bookmarks", "profiles", "tab", "shell",
        "debug", "navigate", "editor", "product", "find", "selection", "run",
        "terminal", "finder", "safari", "chrome", "google chrome", "firefox",
        "arc", "brave", "messages", "mail", "notes", "preview", "cancel", "ok",
        "close", "save", "done", "next", "back", "skip", "continue", "submit",
        "search", "search...", "sign in", "log in", "login", "sign up", "menu",
        "home", "settings", "share", "copy", "paste", "delete", "remove", "new",
        "open", "today", "yesterday", "loading", "loading...", "mon", "tue",
        "wed", "thu", "fri", "sat", "sun", "am", "pm"
    ]

    private static let ignoredImageLabels: Set<String> = [
        "structure", "material", "object", "screenshot", "screen", "display",
        "electronics", "technology", "font", "line", "pattern", "rectangle",
        "text", "document", "number", "symbol", "sign", "graphics", "design",
        "computer", "software", "desktop", "monitor", "web page", "website",
        "white", "black", "blue", "gray", "grey"
    ]

    static func suggestFileName(
        for originalFileName: String,
        category: ScreenshotCategory,
        hints: ScreenshotHints,
        includeDate: Bool,
        fallbackDate: Date? = nil,
        calendar: Calendar = .current
    ) -> String {
        let ext = (originalFileName as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : ".\(ext.lowercased())"

        let datePrefix: String?
        if includeDate {
            if let extracted = extractDateString(fromFileName: originalFileName) {
                datePrefix = extracted
            } else if let date = hints.captureDate ?? fallbackDate {
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                datePrefix = String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
            } else {
                datePrefix = nil
            }
        } else {
            datePrefix = nil
        }

        let title = bestContentTitle(from: hints, category: category)
        let combined = datePrefix.map { "\($0) \(title)" } ?? title
        let cleaned = InPlaceOrganizer.sanitizedStem(combined, maxLength: 64)
        let finalStem = cleaned.isEmpty ? (datePrefix ?? category.folderName) : cleaned
        return finalStem + suffix
    }

    private static func bestContentTitle(from hints: ScreenshotHints, category: ScreenshotCategory) -> String {
        let candidateLines = hints.topLines + hints.recognizedText.components(separatedBy: .newlines).prefix(20)
        for raw in candidateLines {
            if let cleaned = cleanTitleCandidate(raw) {
                return cleaned
            }
        }

        var phraseWords: [String] = []
        var seen = Set<String>()
        for phrase in hints.keyPhrases {
            let trimmed = cleanFragment(phrase)
            guard !trimmed.isEmpty, !ignoredLines.contains(trimmed.lowercased()) else { continue }
            for word in trimmed.split(separator: " ").map(String.init) {
                let key = word.lowercased()
                guard word.count >= 2, !seen.contains(key), !isNoiseToken(word) else { continue }
                seen.insert(key)
                phraseWords.append(word)
                if phraseWords.count >= 5 { break }
            }
            if phraseWords.count >= 5 { break }
        }
        if phraseWords.count >= 2 {
            return formatTitleWords(phraseWords)
        }

        var usefulLabels: [String] = []
        for label in hints.imageLabels {
            let normalized = label
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !normalized.isEmpty, !ignoredImageLabels.contains(normalized) else { continue }
            if !usefulLabels.contains(normalized) {
                usefulLabels.append(normalized)
            }
            if usefulLabels.count >= 2 { break }
        }
        if !usefulLabels.isEmpty {
            return usefulLabels.map(\.capitalized).joined(separator: " ")
        }

        if let single = phraseWords.first {
            return formatTitleWords([single])
        }

        return "\(category.folderName) Screenshot"
    }

    private static func cleanTitleCandidate(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return nil }
        let lowered = trimmed.lowercased()
        if ignoredLines.contains(lowered) { return nil }
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("www.") {
            return nil
        }
        if lowered.contains("file edit") || lowered.contains("edit view") || lowered.contains("window help") {
            return nil
        }
        let tokens = cleanFragment(trimmed).split(separator: " ").map(String.init).filter { !isNoiseToken($0) }
        guard !tokens.isEmpty else { return nil }
        guard tokens.contains(where: { $0.filter(\.isLetter).count >= 3 }) else { return nil }
        let joined = tokens.joined()
        guard !joined.isEmpty, Double(joined.filter(\.isLetter).count) / Double(joined.count) >= 0.45 else {
            return nil
        }
        let chosen = Array(tokens.prefix(6))
        if chosen.count == 1 && ignoredLines.contains(chosen[0].lowercased()) {
            return nil
        }
        let result = formatTitleWords(chosen)
        return result.count >= 3 ? result : nil
    }

    private static func cleanFragment(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        var lastWasSpace = true
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "-" {
                output.append(ch)
                lastWasSpace = false
            } else if ch == "'" || ch == "’" {
                continue
            } else if !lastWasSpace {
                output.append(" ")
                lastWasSpace = true
            }
        }
        return output.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }

    private static func isNoiseToken(_ token: String) -> Bool {
        let stripped = token.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if stripped.isEmpty { return true }
        let lower = stripped.lowercased()
        if lower == "am" || lower == "pm" || lower == "utc" || lower == "gmt" { return true }
        if stripped.count == 1, let first = stripped.first, !first.isNumber, lower != "x" { return true }
        if stripped.allSatisfy(\.isNumber) && stripped.count <= 2 { return true }
        return false
    }

    private static func formatTitleWords(_ words: [String]) -> String {
        let formatted = words.map { word -> String in
            let hasUpper = word.contains(where: \.isUppercase)
            let hasLower = word.contains(where: \.isLowercase)
            if hasUpper && (hasLower || word.count <= 5) {
                return word
            }
            if let first = word.first {
                return first.uppercased() + word.dropFirst().lowercased()
            }
            return word
        }
        var joined = formatted.joined(separator: " ")
        if joined.count > 52 {
            let prefix = String(joined.prefix(52))
            if let lastSpace = prefix.lastIndex(of: " "),
               prefix.distance(from: prefix.startIndex, to: lastSpace) >= 16 {
                joined = String(prefix[..<lastSpace])
            } else {
                joined = prefix
            }
        }
        return joined.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }
}
