import Foundation
import LocalFlowCore

/// Prints evaluation results to standard output.
enum EvalReport {
    static func show(_ comparison: EvalComparison, seconds: Double) {
        let clip = comparison.clip
        print("\n== \(clip.id) (\(String(format: "%.1f", seconds)) s)")
        show("cutting off", comparison.uncut, clip: clip)
        show("cutting on", comparison.cut, clip: clip)
        // Output may be piped to a file; a full run takes many minutes.
        fflush(stdout)
    }

    static func show(_ verdict: EvalVerdict) {
        print("\n== Overall")
        print("Word error rate, cutting off: \(percent(verdict.uncutErrors))")
        print("Word error rate, cutting on:  \(percent(verdict.cutErrors))")
        verdict.notCompared.forEach { print("Not compared, fails without cutting too: \($0)") }
        verdict.problems.forEach { print("Problem: \($0)") }
        let unchecked = verdict.notCompared.isEmpty ? "" : ", except \(verdict.notCompared.count) checks not compared"
        print(verdict.passed ? "PASS\(unchecked)" : "FAIL")
        fflush(stdout)
    }

    private static func show(_ label: String, _ run: EvalRun, clip: EvalClip) {
        let errors = EvalScoring.wordErrors(reference: clip.reference, hypothesis: run.rawText)
        print("-- \(label): blocks \(run.blocks), WER \(percent(errors)), wait \(run.waitMs) ms, cleanup \(run.outcome.rawValue)")
        print("   raw:     \(run.rawText)")
        print("   cleaned: \(run.text)")
        EvalScoring.failedChecks(clip, text: run.text).forEach { print("   check failed: \($0)") }
    }

    private static func percent(_ errors: WordErrors) -> String {
        String(format: "%.2f%% (%d/%d)", errors.rate * 100, errors.errors, errors.referenceWords)
    }
}
