import Foundation
import Testing
@testable import LocalFlowCore

@Suite struct SpeedJudgeTests {
    private func samples(_ count: Int, ms: Int, model: String = "m", seconds: Double = 20) -> [SpeedSample] {
        Array(repeating: SpeedSample(model: model, audioSeconds: seconds, transcribeMs: ms), count: count)
    }

    private func entry(model: String?, blocks: Int?, ms: Int) -> HistoryEntry {
        HistoryEntry(
            date: Date(timeIntervalSince1970: 0), app: nil, bundleID: nil, rawText: "", finalText: "",
            audioSeconds: 20, transcribeMs: ms, cleanupMs: nil, totalMs: ms, whisperModel: model, blocks: blocks)
    }

    @Test func fewerThanTenSamplesIsNeverSlow() {
        let few = samples(9, ms: 700)
        #expect(SpeedJudge.normalMs(model: "m", audioSeconds: 20, samples: few) == nil)
        #expect(!SpeedJudge.isSlow(model: "m", audioSeconds: 20, transcribeMs: 9000, samples: few))
    }

    @Test func moreThanTwiceNormalIsSlow() {
        let ten = samples(10, ms: 700)
        #expect(SpeedJudge.isSlow(model: "m", audioSeconds: 20, transcribeMs: 1401, samples: ten))
        #expect(!SpeedJudge.isSlow(model: "m", audioSeconds: 20, transcribeMs: 1400, samples: ten))
    }

    @Test func occasionalSlowSpellsDoNotShiftNormal() {
        let mixed = samples(40, ms: 700) + samples(10, ms: 4000)
        #expect(SpeedJudge.normalMs(model: "m", audioSeconds: 20, samples: mixed) == 700)
    }

    @Test func normalIsTheTwentyFifthPercentile() {
        let mixed = samples(8, ms: 3000) + samples(2, ms: 500) + samples(2, ms: 700)
        #expect(SpeedJudge.normalMs(model: "m", audioSeconds: 20, samples: mixed) == 700)
    }

    @Test func slowerMacLearnsItsOwnPace() {
        #expect(!SpeedJudge.isSlow(
            model: "m", audioSeconds: 20, transcribeMs: 3200, samples: samples(10, ms: 3000)))
    }

    @Test func bandsAndModelsAreSeparate() {
        let others = samples(10, ms: 700, seconds: 10) + samples(10, ms: 700, model: "other")
        #expect(SpeedJudge.normalMs(model: "m", audioSeconds: 20, samples: others) == nil)
    }

    @Test(arguments: [(4.9, 5.0), (14.9, 15.0), (29.9, 30.0), (59.9, 60.0)])
    func bandLimitsBelongToTheLongerBand(below: Double, limit: Double) {
        let short = samples(10, ms: 700, seconds: below)
        #expect(SpeedJudge.normalMs(model: "m", audioSeconds: below, samples: short) == 700)
        #expect(SpeedJudge.normalMs(model: "m", audioSeconds: limit, samples: short) == nil)
    }

    @Test func usesOnlyLastFifty() {
        // The other band's samples in between must not use up the fifty.
        let history = samples(50, ms: 3000) + samples(50, ms: 700) + samples(50, ms: 100, seconds: 2)
        #expect(SpeedJudge.normalMs(model: "m", audioSeconds: 20, samples: history) == 700)
    }

    @Test func estimate() {
        #expect(SpeedJudge.estimatedCleanupSeconds(characters: 400, tokensPerSecond: 10) == 10)
        #expect(SpeedJudge.estimatedCleanupSeconds(characters: 400, tokensPerSecond: 0) == .infinity)
    }

    @Test func historyBecomesSamples() {
        let result = SpeedJudge.samples(
            from: [entry(model: nil, blocks: nil, ms: 1), entry(model: "x", blocks: 1, ms: 2),
                   entry(model: "x", blocks: 2, ms: 3)],
            defaultModel: "default")
        #expect(result.map(\.model) == ["default", "x"])
        #expect(result.map(\.transcribeMs) == [1, 2])
        #expect(result.map(\.audioSeconds) == [20, 20])
    }
}
