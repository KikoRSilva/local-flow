/// What one flow produced for one clip.
package struct EvalRun: Sendable {
    package let rawText: String
    package let text: String
    package let blocks: Int
    /// Release to final text.
    package let waitMs: Int
    package let outcome: CleanupOutcome

    package init(rawText: String, text: String, blocks: Int, waitMs: Int, outcome: CleanupOutcome) {
        self.rawText = rawText
        self.text = text
        self.blocks = blocks
        self.waitMs = waitMs
        self.outcome = outcome
    }
}

/// The same clip through both flows.
package struct EvalComparison: Sendable {
    package let clip: EvalClip
    package let uncut: EvalRun
    package let cut: EvalRun

    package init(clip: EvalClip, uncut: EvalRun, cut: EvalRun) {
        self.clip = clip
        self.uncut = uncut
        self.cut = cut
    }
}

/// Whether cutting keeps the quality: overall word error rate at most one percentage point
/// worse, and no content check lost.
package struct EvalVerdict: Sendable {
    package let uncutErrors: WordErrors
    package let cutErrors: WordErrors
    /// Reasons to fail; empty means pass.
    package let problems: [String]
    /// Checks that already fail without cutting, so they say nothing about cutting.
    package let notCompared: [String]

    package var passed: Bool { problems.isEmpty }

    package init(comparisons: [EvalComparison]) {
        let uncut = Self.errors(comparisons, \.uncut)
        let cut = Self.errors(comparisons, \.cut)
        uncutErrors = uncut
        cutErrors = cut
        problems = Self.invalidRuns(comparisons)
            // Whole numbers, so that exactly one point worse still passes.
            + ((cut.errors - uncut.errors) * 100 > uncut.referenceWords
                ? ["word error rate is more than 1 percentage point worse with cutting"] : [])
            + comparisons.flatMap { item in
                let before = Set(EvalScoring.failedChecks(item.clip, text: item.uncut.text))
                return EvalScoring.failedChecks(item.clip, text: item.cut.text)
                    .filter { !before.contains($0) }
                    .map { "\(item.clip.id): \($0) with cutting only" }
            }
        notCompared = comparisons.flatMap { item in
            EvalScoring.failedChecks(item.clip, text: item.uncut.text).map { "\(item.clip.id): \($0)" }
        }
    }

    private static func errors(_ comparisons: [EvalComparison], _ run: KeyPath<EvalComparison, EvalRun>) -> WordErrors {
        comparisons
            .map { EvalScoring.wordErrors(reference: $0.clip.reference, hypothesis: $0[keyPath: run].rawText) }
            .reduce(.zero, +)
    }

    /// Runs that would make the comparison meaningless, such as Ollama being offline.
    private static func invalidRuns(_ comparisons: [EvalComparison]) -> [String] {
        let neverCut = !comparisons.contains { $0.cut.blocks > 1 }
        return (neverCut ? ["no clip was cut, so nothing was compared"] : [])
            + comparisons.flatMap { item in
                [("without", item.uncut), ("with", item.cut)]
                    .filter { [.offline, .timedOut, .slow, .off].contains($0.1.outcome) }
                    .map { "\(item.clip.id): cleanup did not run \($0.0) cutting (\($0.1.outcome.rawValue))" }
            }
    }
}
