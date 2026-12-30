import Foundation

package enum AppPaths {
    package static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("LocalFlow", isDirectory: true)
    }

    package static var dictionary: URL { support.appendingPathComponent("dictionary.json") }
    package static var history: URL { support.appendingPathComponent("history.jsonl") }
}

/// User vocabulary, replacements and snippets, stored as a JSON file.
package struct UserDictionary: Codable, Sendable {
    /// Spellings to bias whisper and the formatter towards.
    package let words: [String]
    /// Spoken phrase → replacement, applied after formatting.
    package let replacements: [String: String]
    /// Trigger phrase → expansion text.
    package let snippets: [String: String]

    package init(words: [String], replacements: [String: String], snippets: [String: String]) {
        self.words = words
        self.replacements = replacements
        self.snippets = snippets
    }

    package static let empty = UserDictionary(words: [], replacements: [:], snippets: [:])

    package static let example = UserDictionary(
        words: ["LocalFlow", "whisper.cpp", "Ollama"],
        replacements: ["local flow": "LocalFlow"],
        snippets: ["my email signature": "Best regards,\nYour Name"]
    )

    package static func load() -> UserDictionary {
        let url = AppPaths.dictionary
        guard let data = try? Data(contentsOf: url) else {
            try? save(example)
            return example
        }
        do {
            return try JSONDecoder().decode(UserDictionary.self, from: data)
        } catch {
            Log.app.error("dictionary.json is invalid: \(error.localizedDescription, privacy: .public)")
            return .empty
        }
    }

    package static func save(_ dictionary: UserDictionary) throws {
        try FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(dictionary).write(to: AppPaths.dictionary, options: .atomic)
    }

    /// Whisper initial prompt; vocabulary in a natural sentence biases spelling.
    package var whisperPrompt: String? {
        words.isEmpty ? nil : "Vocabulary: \(words.joined(separator: ", "))."
    }

    /// Applies replacements and snippets on word boundaries, longest phrase first.
    package func apply(to text: String) -> String {
        let rules = replacements.merging(snippets) { _, snippet in snippet }
            .sorted { $0.key.count > $1.key.count }
        return rules.reduce(text) { result, rule in
            let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: rule.key)
                + #"(?![\p{L}\p{N}])"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return result
            }
            let range = NSRange(result.startIndex..., in: result)
            return regex.stringByReplacingMatches(
                in: result, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: rule.value))
        }
    }
}

package struct HistoryEntry: Codable, Sendable {
    package let date: Date
    package let app: String?
    package let bundleID: String?
    package let rawText: String
    package let finalText: String
    package let audioSeconds: Double
    package let transcribeMs: Int
    package let cleanupMs: Int?
    /// Release to paste.
    package let totalMs: Int
    // Added in V2; absent in older entries.
    package let whisperModel: String?
    package let blocks: Int?
    package let loadWaitMs: Int?
    package let tokensPerSecond: Double?
    package let slow: Bool?
    package let cleanupOutcome: CleanupOutcome?

    package init(
        date: Date, app: String?, bundleID: String?, rawText: String, finalText: String,
        audioSeconds: Double, transcribeMs: Int, cleanupMs: Int?, totalMs: Int,
        whisperModel: String? = nil, blocks: Int? = nil, loadWaitMs: Int? = nil,
        tokensPerSecond: Double? = nil, slow: Bool? = nil, cleanupOutcome: CleanupOutcome? = nil
    ) {
        self.date = date
        self.app = app
        self.bundleID = bundleID
        self.rawText = rawText
        self.finalText = finalText
        self.audioSeconds = audioSeconds
        self.transcribeMs = transcribeMs
        self.cleanupMs = cleanupMs
        self.totalMs = totalMs
        self.whisperModel = whisperModel
        self.blocks = blocks
        self.loadWaitMs = loadWaitMs
        self.tokensPerSecond = tokensPerSecond
        self.slow = slow
        self.cleanupOutcome = cleanupOutcome
    }
}

/// Why the pasted text was, or was not, cleaned.
package enum CleanupOutcome: String, Codable, Sendable {
    case done, short, slow, timedOut, rejected, offline, off
}

package enum HistoryStore {
    /// The last `limit` entries, oldest first. Unreadable lines are skipped and logged.
    package static func recent(limit: Int, from url: URL = AppPaths.history) -> [HistoryEntry] {
        guard limit > 0, let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = data.split(separator: UInt8(ascii: "\n")).compactMap { line -> HistoryEntry? in
            do {
                return try decoder.decode(HistoryEntry.self, from: Data(line))
            } catch {
                Log.app.error("Skipping unreadable history line: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        return Array(entries.suffix(limit))
    }

    package static func append(_ entry: HistoryEntry, to url: URL = AppPaths.history) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let line = try encoder.encode(entry) + Data("\n".utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: url)
            }
        } catch {
            Log.app.error("Could not write history: \(error.localizedDescription, privacy: .public)")
        }
    }
}
