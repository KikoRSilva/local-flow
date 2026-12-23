import Foundation

package struct PendingWork: Equatable, Sendable {
    package let range: Range<Int>
    package let raw: String
    package let before: String
}

/// The transcribed pieces of one dictation and which of them are cleaned.
package struct PieceList: Sendable {
    /// One cleanup result, covering one or more raw pieces. Its text may be empty.
    private struct Unit: Sendable {
        let range: Range<Int>
        let text: String
    }

    private let pieces: [String]
    /// Sorted by position, never overlapping.
    private let units: [Unit]

    package init() {
        self.init(pieces: [], units: [])
    }

    private init(pieces: [String], units: [Unit]) {
        self.pieces = pieces
        self.units = units
    }

    /// Everything from the first uncleaned piece to the end. When that piece corrects what
    /// was said before it, the cleaned unit before it is included.
    package var pending: PendingWork? {
        guard let first = pieces.indices.first(where: { unit(containing: $0) == nil }) else { return nil }
        let reopened = SelfCorrection.startsWithCorrection(pieces[first]) ? unit(containing: first - 1) : nil
        let start = reopened?.range.lowerBound ?? first
        return PendingWork(
            range: start..<pieces.count,
            raw: Self.joined(Array(pieces[start...])),
            before: text(upTo: start))
    }

    package var rawText: String { Self.joined(pieces) }

    /// Cleaned text where available, raw text elsewhere.
    package var text: String { text(upTo: pieces.count) }

    /// Blank text is not added.
    package func appending(raw: String) -> PieceList {
        let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return piece.isEmpty ? self : PieceList(pieces: pieces + [piece], units: units)
    }

    /// Replaces every unit touching `range`. Pieces of a replaced unit that lie outside
    /// `range` go back to raw. A range that is empty or out of bounds changes nothing.
    package func cleaned(_ range: Range<Int>, as text: String) -> PieceList {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= pieces.count else { return self }
        let unit = Unit(range: range, text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        let kept = units.filter { !$0.range.overlaps(range) }
        return PieceList(
            pieces: pieces,
            units: (kept + [unit]).sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    private func unit(containing index: Int) -> Unit? {
        units.first { $0.range.contains(index) }
    }

    /// `end` must not fall inside a unit.
    private func text(upTo end: Int) -> String {
        Self.joined((0..<end).compactMap { index in
            guard let unit = unit(containing: index) else { return pieces[index] }
            return unit.range.lowerBound == index ? unit.text : nil
        })
    }

    private static func joined(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Recognises spoken corrections such as "não, espera" at the start of a text.
package enum SelfCorrection {
    /// Lowercase words without accents, as `words(of:)` returns them.
    private static let phrases = [
        ["nao", "espera"], ["alias"], ["quer", "dizer"], ["ou", "melhor"],
        ["no", "wait"], ["actually"], ["i", "mean"],
    ]

    /// Ignores case, accents and punctuation; matches whole words only.
    package static func startsWithCorrection(_ text: String) -> Bool {
        let words = words(of: text)
        return phrases.contains { words.starts(with: $0) }
    }

    private static func words(of text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
