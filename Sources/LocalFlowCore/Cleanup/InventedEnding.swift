import Foundation

/// When a transcript stops in the middle of a sentence, as before a cut, the model sometimes
/// finishes the sentence with words nobody said.
enum InventedEnding {
    /// The last words said must all be found in the output. Fewer could match by coincidence.
    private static let anchorLength = 3

    private struct Word {
        let text: String
        let range: Range<String.Index>
    }

    /// Drops what follows the last words of `transcript` in `output`, unless it was said as well.
    static func removing(from output: String, transcript: String) -> String {
        let (said, written) = (words(of: transcript), words(of: output))
        let saidText = said.map(\.text)
        let writtenText = written.map(\.text)
        guard let lastSaid = said.last, said.count >= anchorLength,
              let anchor = lastIndex(of: Array(saidText.suffix(anchorLength)), in: writtenText)
        else { return output }

        let end = anchor + anchorLength
        let added = Array(writtenText[end...])
        guard !added.isEmpty, lastIndex(of: added, in: saidText) == nil else { return output }
        return String(output[..<written[end - 1].range.upperBound] + transcript[lastSaid.range.upperBound...])
    }

    private static func lastIndex(of part: [String], in whole: [String]) -> Int? {
        guard part.count <= whole.count else { return nil }
        return (0...(whole.count - part.count)).last { whole[$0..<($0 + part.count)].elementsEqual(part) }
    }

    /// Lowercased runs of letters and digits, and where each one is.
    private static func words(of text: String) -> [Word] {
        text.split { !$0.isLetter && !$0.isNumber }
            .map { Word(text: $0.lowercased(), range: $0.startIndex..<$0.endIndex) }
    }
}
