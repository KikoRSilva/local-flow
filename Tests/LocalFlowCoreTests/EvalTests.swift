import Foundation
import Testing
@testable import LocalFlowCore

@Suite struct EvalTests {
    // MARK: - Word error rate

    @Test func caseAndPunctuationAreIgnored() {
        let result = EvalScoring.wordErrors(reference: "Olá, na quarta-feira?", hypothesis: "olá na Quarta feira")
        #expect(result == WordErrors(errors: 0, referenceWords: 4))
        #expect(EvalScoring.words("Don't") == EvalScoring.words("don’t"))
    }

    @Test func accentsCount() {
        #expect(EvalScoring.wordErrors(reference: "está cá", hypothesis: "esta cá").errors == 1)
        // The same accent, composed or not, is the same letter.
        #expect(EvalScoring.wordErrors(reference: "est\u{E1}", hypothesis: "esta\u{301}").errors == 0)
    }

    @Test(arguments: [
        ("a b c", "a x c", 1), ("a b c", "a c", 1), ("a b c", "a b b c", 1),
        ("a b c", "", 3), ("a b c", "x y a b c", 2), ("cada uma", "Kadoma", 2),
    ])
    func countsEdits(reference: String, hypothesis: String, errors: Int) {
        #expect(EvalScoring.wordErrors(reference: reference, hypothesis: hypothesis).errors == errors)
    }

    @Test func rateIsOverTheWholeSet() {
        let total = [WordErrors(errors: 1, referenceWords: 1), WordErrors(errors: 0, referenceWords: 9)]
            .reduce(.zero, +)
        #expect(total.rate == 0.1)
        #expect(WordErrors.zero.rate == 0)
    }

    // MARK: - Content checks

    @Test(arguments: [
        "Começa às 4.", "Começa ÀS 16h.", "às 16h00", "às 16:00", "às 4h da tarde", "às quatro da tarde",
    ])
    func alternativesAccepted(_ text: String) {
        #expect(EvalScoring.contains("às quatro|às 4|às 16", in: text))
    }

    @Test(arguments: ["às 45", "às 14h", "as quatro", "quatro", ""])
    func wholeWordsOnly(_ text: String) {
        #expect(!EvalScoring.contains("às quatro|às 4|às 16", in: text))
    }

    @Test func failedChecksNamesEachFailure() {
        let checked = clip(mustContain: ["quinta", "sala"], mustNotContain: ["terça|3ª"])
        #expect(EvalScoring.failedChecks(checked, text: "Quinta-feira, na sala.").isEmpty)
        #expect(EvalScoring.failedChecks(checked, text: "Terça, na sala.").count == 2)
    }

    // MARK: - Pass rule

    @Test func passesAtExactlyOnePointWorse() {
        let hundred = Array(repeating: "a", count: 100)
        func verdict(wrong: Int) -> EvalVerdict {
            let hypothesis = (Array(repeating: "x", count: wrong) + hundred.dropFirst(wrong)).joined(separator: " ")
            let reference = hundred.joined(separator: " ")
            return EvalVerdict(comparisons: [comparison(
                clip(reference: reference), uncut: run(raw: reference), cut: run(raw: hypothesis, blocks: 2))])
        }
        #expect(verdict(wrong: 1).passed)
        #expect(!verdict(wrong: 2).passed)
    }

    @Test func errorRateUsesRawTextNotCleanedText() {
        let verdict = EvalVerdict(comparisons: [comparison(
            clip(reference: "a b"), uncut: run(raw: "a b", text: "z"), cut: run(raw: "a b", text: "z", blocks: 2))])
        #expect(verdict.passed && verdict.cutErrors.errors == 0)
    }

    @Test func losingACheckFails() {
        let checked = clip(mustNotContain: ["terça"])
        let verdict = EvalVerdict(comparisons: [comparison(
            checked, uncut: run(text: "quinta"), cut: run(text: "terça quinta", blocks: 2))])
        #expect(!verdict.passed && verdict.problems.count == 1)
    }

    @Test func checkFailingWithoutCuttingIsReportedNotCompared() {
        let checked = clip(mustNotContain: ["terça"])
        let verdict = EvalVerdict(comparisons: [comparison(
            checked, uncut: run(text: "terça"), cut: run(text: "terça", blocks: 2))])
        #expect(verdict.passed && verdict.notCompared.count == 1)
    }

    @Test(arguments: [CleanupOutcome.offline, .timedOut, .slow, .off])
    func missingCleanupIsNotAPass(_ outcome: CleanupOutcome) {
        let cutFailed = comparison(clip(), uncut: run(), cut: run(blocks: 2, outcome: outcome))
        let uncutFailed = comparison(clip(), uncut: run(outcome: outcome), cut: run(blocks: 2))
        #expect(!EvalVerdict(comparisons: [cutFailed]).passed)
        #expect(!EvalVerdict(comparisons: [uncutFailed]).passed)
    }

    @Test func rejectedOnlyWhenCutIsNotAPass() {
        let cutRejected = comparison(clip(), uncut: run(), cut: run(blocks: 2, outcome: .rejected))
        let bothRejected = comparison(clip(), uncut: run(outcome: .rejected), cut: run(blocks: 2, outcome: .rejected))
        #expect(!EvalVerdict(comparisons: [cutRejected]).passed)
        #expect(EvalVerdict(comparisons: [bothRejected]).passed)
    }

    @Test func cleanupThatDropsTextOnlyWhenCutIsNotAPass() {
        let raw = Array(repeating: "palavra", count: 40).joined(separator: " ")
        let shortened = Array(repeating: "palavra", count: 20).joined(separator: " ")
        let long = clip(reference: raw)
        let lost = comparison(long, uncut: run(raw: raw, text: raw), cut: run(raw: raw, text: shortened, blocks: 2))
        let sameInBoth = comparison(
            long, uncut: run(raw: raw, text: shortened), cut: run(raw: raw, text: shortened, blocks: 2))
        #expect(!EvalVerdict(comparisons: [lost]).passed)
        #expect(EvalVerdict(comparisons: [sameInBoth]).passed)
    }

    @Test func everyClipMeantToBeCutMustBeCut() {
        let meant = clip(mustBeCut: true)
        let other = comparison(clip(), uncut: run(), cut: run(blocks: 2))
        #expect(!EvalVerdict(comparisons: [other, comparison(meant, uncut: run(), cut: run())]).passed)
        #expect(EvalVerdict(comparisons: [other, comparison(meant, uncut: run(), cut: run(blocks: 2))]).passed)
    }

    @Test func nothingComparedIsNotAPass() {
        #expect(!EvalVerdict(comparisons: []).passed)
        // No clip was cut, so the two flows were the same.
        #expect(!EvalVerdict(comparisons: [comparison(clip(), uncut: run(), cut: run())]).passed)
    }

    // MARK: - Manifest

    @Test func manifestMatchesThePlan() throws {
        let clips = try EvalClip.load(from: Self.manifest)
        #expect(clips.count == 12)
        #expect(clips.filter { $0.voice == "Joana" }.count == 8)
        #expect(clips.filter { !$0.mustNotContain.isEmpty }.count >= 4)
        #expect(clips.filter { $0.mustBeCut == true }.count == 7)
    }

    @Test func manifestReferencesAndChecksMatchTheScripts() throws {
        for clip in try EvalClip.load(from: Self.manifest) {
            let spoken = clip.script.replacingOccurrences(of: #"\[\[[^\]]*\]\]"#, with: " ", options: .regularExpression)
            #expect(EvalScoring.words(spoken) == EvalScoring.words(clip.reference), "\(clip.id)")
            // The verbatim text holds both the slip and its correction, so every check must find something.
            for check in clip.mustContain + clip.mustNotContain {
                #expect(EvalScoring.contains(check, in: clip.reference), "\(clip.id): \(check)")
            }
        }
    }

    @Test(arguments: ["[]", #"[{"id":"../x","voice":"v","script":"s","reference":"r","mustContain":[],"mustNotContain":[]}]"#])
    func badManifestIsRejected(_ json: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: EvalManifestError.self) { try EvalClip.load(from: url) }
    }

    // MARK: - Helpers

    private static let manifest = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Eval/manifest.json")

    private func clip(
        reference: String = "a", mustContain: [String] = [], mustNotContain: [String] = [], mustBeCut: Bool? = nil
    ) -> EvalClip {
        EvalClip(id: "c", voice: "v", script: reference, reference: reference,
                 mustContain: mustContain, mustNotContain: mustNotContain, mustBeCut: mustBeCut)
    }

    private func run(
        raw: String = "a", text: String = "a", blocks: Int = 1, outcome: CleanupOutcome = .done
    ) -> EvalRun {
        EvalRun(rawText: raw, text: text, blocks: blocks, waitMs: 1, outcome: outcome)
    }

    private func comparison(_ clip: EvalClip, uncut: EvalRun, cut: EvalRun) -> EvalComparison {
        EvalComparison(clip: clip, uncut: uncut, cut: cut)
    }
}
