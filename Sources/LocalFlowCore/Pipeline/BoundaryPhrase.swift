import Foundation

/// Recognises phrases such as "não, espera" or "novo parágrafo" next to a cut. They act on the
/// text on both sides, so the model has to see both sides at once.
package enum BoundaryPhrase {
    /// Lowercase words without accents, as `words(of:)` returns them.
    private static let phrases = [
        // Self-corrections
        ["nao", "espera"], ["alias"], ["quer", "dizer"], ["ou", "melhor"],
        ["no", "wait"], ["actually"], ["i", "mean"],
        // Line breaks, which would be lost at the edge of a cleaned text
        ["novo", "paragrafo"], ["nova", "linha"], ["new", "paragraph"], ["new", "line"],
    ]

    /// Ignores case, accents and punctuation; matches whole words only.
    package static func links(_ before: String, _ after: String) -> Bool {
        let (ending, beginning) = (words(of: before).reversed(), words(of: after))
        return phrases.contains { beginning.starts(with: $0) || ending.starts(with: $0.reversed()) }
    }

    private static func words(of text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
