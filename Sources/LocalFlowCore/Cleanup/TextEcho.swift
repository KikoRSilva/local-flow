import Foundation

/// Models sometimes repeat the text before the cursor ahead of the cleaned transcript. Pasted,
/// it would appear twice.
enum TextEcho {
    /// Shorter matches are too likely to be a coincidence.
    private static let minWords = 4

    private struct Word {
        let text: String
        let end: String.Index
    }

    /// Drops the start of `output` when it repeats the end of `before`, unless the user said
    /// those words again.
    static func removing(_ before: String, from output: String, transcript: String) -> String {
        let (earlier, written) = (words(of: before).map(\.text), words(of: output))
        let longest = min(earlier.count, written.count)
        guard longest >= minWords else { return output }

        let writtenText = written.map(\.text)
        guard !words(of: transcript).map(\.text).starts(with: writtenText.prefix(minWords)),
              let count = (minWords...longest).last(where: { earlier.suffix($0) == writtenText.prefix($0) })
        else { return output }
        // The punctuation that closed the repeated text goes with it.
        return String(output[written[count - 1].end...].drop { $0.isWhitespace || ".,;:!?…".contains($0) })
    }

    /// Lowercased runs of letters and digits, and where each one ends.
    private static func words(of text: String) -> [Word] {
        text.split { !$0.isLetter && !$0.isNumber }.map { Word(text: $0.lowercased(), end: $0.endIndex) }
    }
}
