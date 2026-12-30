import Foundation

/// Deterministic text steps that run regardless of the LLM.
package enum TextPostProcessor {
    private static let artifactPattern = try! NSRegularExpression(
        pattern: #"\[[^\]]*\]|\((?:music|silence|applause|laughs?|inaudible|blank_audio)[^)]*\)|\*[^*]+\*"#,
        options: [.caseInsensitive]
    )

    /// Common whisper hallucinations on near-silent input.
    private static let hallucinations: Set<String> = [
        "thank you.", "thanks for watching!", "thank you for watching.", "you", "bye.", ".", "obrigado.",
        "legendas pela comunidade amara.org",
    ]

    package static func stripArtifacts(_ text: String, droppingHallucinations: Bool = true) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let cleaned = artifactPattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return droppingHallucinations && hallucinations.contains(cleaned.lowercased()) ? "" : cleaned
    }

    /// Adds a leading space when inserting right after a word.
    package static func join(_ text: String, after before: String) -> String {
        guard let last = before.last, let first = text.first else { return text }
        let noSpaceAfter: Set<Character> = ["(", "[", "{", "\"", "'", "/", "-", "@", "#"]
        let needsSpace = !last.isWhitespace && !noSpaceAfter.contains(last) && !first.isPunctuation
        return needsSpace ? " " + text : text
    }

    /// The model does not see the text before, so it starts every answer with a capital. Undoes
    /// that in the middle of a sentence, when whisper wrote the same word in lowercase.
    package static func continuing(_ text: String, raw: String, after before: String) -> String {
        guard let last = before.last(where: { $0.isNewline || !$0.isWhitespace }),
              last.isLetter || last.isNumber || last == ",",
              let word = firstWord(of: text), let rawWord = firstWord(of: raw),
              rawWord == word.prefix(1).lowercased() + word.dropFirst()
        else { return text }
        return rawWord + text.dropFirst(word.count)
    }

    private static func firstWord(of text: String) -> String? {
        let word = text.prefix { $0.isLetter || $0.isNumber }
        return word.isEmpty ? nil : String(word)
    }

    package static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}
