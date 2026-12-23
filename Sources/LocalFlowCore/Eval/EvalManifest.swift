import Foundation

package enum EvalManifestError: LocalizedError {
    case empty
    case invalidID(String)
    case duplicateIDs
    case emptyReference(String)

    package var errorDescription: String? {
        switch self {
        case .empty: return "The manifest has no clips"
        case .invalidID(let id): return "Clip id '\(id)' may only hold letters, digits and hyphens"
        case .duplicateIDs: return "Two clips share the same id"
        case .emptyReference(let id): return "Clip '\(id)' has no reference text"
        }
    }
}

/// One clip of the quality check. `scripts/make-eval-clips.sh` renders `script` with `voice`.
package struct EvalClip: Decodable, Sendable {
    package let id: String
    package let voice: String
    /// Text for `say`; may hold `[[slnc 800]]` pauses.
    package let script: String
    /// The exact words spoken, slips included.
    package let reference: String
    /// Phrases the cleaned text must, or must not, hold. Each may list alternatives: "às quatro|às 4".
    package let mustContain: [String]
    package let mustNotContain: [String]
    /// Long enough, and with pauses, so that a run without a cut would test nothing.
    package let mustBeCut: Bool?

    package init(
        id: String, voice: String, script: String, reference: String,
        mustContain: [String], mustNotContain: [String], mustBeCut: Bool? = nil
    ) {
        self.id = id
        self.voice = voice
        self.script = script
        self.reference = reference
        self.mustContain = mustContain
        self.mustNotContain = mustNotContain
        self.mustBeCut = mustBeCut
    }

    package static func load(from url: URL) throws -> [EvalClip] {
        let clips = try JSONDecoder().decode([EvalClip].self, from: Data(contentsOf: url))
        guard !clips.isEmpty else { throw EvalManifestError.empty }
        guard Set(clips.map(\.id)).count == clips.count else { throw EvalManifestError.duplicateIDs }
        for clip in clips {
            // The id becomes a file name.
            guard clip.id.wholeMatch(of: /[A-Za-z0-9-]+/) != nil else { throw EvalManifestError.invalidID(clip.id) }
            guard !EvalScoring.words(clip.reference).isEmpty else { throw EvalManifestError.emptyReference(clip.id) }
        }
        return clips
    }
}
