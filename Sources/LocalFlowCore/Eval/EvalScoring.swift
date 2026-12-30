import Foundation

/// Word-level mistakes against a reference. Add them up to score a whole set.
package struct WordErrors: Equatable, Sendable {
    package let errors: Int
    package let referenceWords: Int

    package init(errors: Int, referenceWords: Int) {
        self.errors = errors
        self.referenceWords = referenceWords
    }

    package static let zero = WordErrors(errors: 0, referenceWords: 0)

    package var rate: Double { referenceWords == 0 ? 0 : Double(errors) / Double(referenceWords) }

    package static func + (a: WordErrors, b: WordErrors) -> WordErrors {
        WordErrors(errors: a.errors + b.errors, referenceWords: a.referenceWords + b.referenceWords)
    }
}

package enum EvalScoring {
    /// Lowercased words without punctuation. Accents are kept; hyphens separate words, apostrophes do not.
    package static func words(_ text: String) -> [String] {
        text.lowercased()
            .filter { !"'’‘".contains($0) }
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// Substitutions, insertions and deletions needed to turn the reference into the hypothesis.
    package static func wordErrors(reference: String, hypothesis: String) -> WordErrors {
        let expected = words(reference)
        let actual = words(hypothesis)
        let lastRow = expected.enumerated().reduce(Array(0...actual.count)) { previous, item in
            actual.indices.reduce(into: [item.offset + 1]) { row, column in
                let substitution = previous[column] + (actual[column] == item.element ? 0 : 1)
                row.append(min(substitution, previous[column + 1] + 1, row[column] + 1))
            }
        }
        return WordErrors(errors: lastRow[actual.count], referenceWords: expected.count)
    }

    /// Whether the text holds any of the `|`-separated phrases, as whole words.
    package static func contains(_ alternatives: String, in text: String) -> Bool {
        let haystack = tokens(text)
        return alternatives.split(separator: "|").map { tokens(String($0)) }.contains { phrase in
            guard !phrase.isEmpty, phrase.count <= haystack.count else { return false }
            return (0...(haystack.count - phrase.count)).contains { start in
                haystack[start..<(start + phrase.count)].elementsEqual(phrase)
            }
        }
    }

    /// Descriptions of the clip's checks that the cleaned text does not meet.
    package static func failedChecks(_ clip: EvalClip, text: String) -> [String] {
        clip.mustContain.filter { !contains($0, in: text) }.map { "missing \"\($0)\"" }
            + clip.mustNotContain.filter { contains($0, in: text) }.map { "still has \"\($0)\"" }
    }

    /// Words, with digits split from letters so that "16h", "16h00" and "16:00" all start with "16".
    private static func tokens(_ text: String) -> [String] {
        words(text.replacing(/(\d)(\p{L})/) { "\($0.output.1) \($0.output.2)" })
            .flatMap { $0.replacing(/(\p{L})(\d)/) { "\($0.output.1) \($0.output.2)" }.split(separator: " ") }
            .map(String.init)
    }
}
