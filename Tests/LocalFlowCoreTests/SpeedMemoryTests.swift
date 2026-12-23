import Foundation
import Testing
@testable import LocalFlowCore

@Suite struct SpeedMemoryTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func result(
        transcribeMs: Int = 700, blocks: Int = 1, tokensPerSecond: Double? = nil, slow: Bool = false
    ) -> SessionResult {
        SessionResult(
            rawText: "a", text: "A", transcribeMs: transcribeMs, cleanupMs: nil, loadWaitMs: 0,
            blocks: blocks, tokensPerSecond: tokensPerSecond, slow: slow, outcome: .done)
    }

    private func recording(_ result: SessionResult, in memory: SpeedMemory = SpeedMemory(), after seconds: Double = 0)
        -> SpeedMemory {
        memory.recording(result, audioSeconds: 12, model: "m", now: start.addingTimeInterval(seconds))
    }

    @Test func emptyMemoryAllowsCuttingAndKnowsNoSpeed() {
        let memory = SpeedMemory()
        #expect(memory.samples.isEmpty && memory.allowCutting(now: start))
        #expect(memory.recentTokensPerSecond(now: start) == nil)
    }

    @Test func slowResultStopsCuttingForTenMinutes() {
        let memory = recording(result(slow: true))
        #expect(!memory.allowCutting(now: start))
        #expect(!memory.allowCutting(now: start.addingTimeInterval(599)))
        #expect(memory.allowCutting(now: start.addingTimeInterval(600)))
    }

    @Test func normalResultDoesNotEndTheTenMinutes() {
        let memory = recording(result(), in: recording(result(slow: true)), after: 60)
        #expect(!memory.allowCutting(now: start.addingTimeInterval(599)))
        #expect(memory.allowCutting(now: start.addingTimeInterval(600)))
    }

    @Test func anotherSlowResultRestartsTheTenMinutes() {
        let memory = recording(result(slow: true), in: recording(result(slow: true)), after: 300)
        #expect(!memory.allowCutting(now: start.addingTimeInterval(899)))
        #expect(memory.allowCutting(now: start.addingTimeInterval(900)))
    }

    @Test func generationSpeedExpiresAfterTenMinutes() {
        let memory = recording(result(tokensPerSecond: 58))
        #expect(memory.recentTokensPerSecond(now: start.addingTimeInterval(599)) == 58)
        #expect(memory.recentTokensPerSecond(now: start.addingTimeInterval(600)) == nil)
    }

    @Test func resultWithoutSpeedKeepsTheLastOne() {
        let memory = recording(result(), in: recording(result(tokensPerSecond: 58)), after: 60)
        #expect(memory.recentTokensPerSecond(now: start.addingTimeInterval(599)) == 58)
        #expect(memory.recentTokensPerSecond(now: start.addingTimeInterval(600)) == nil)
    }

    @Test func wholeRecordingAddsASampleEvenWhenSlow() throws {
        let sample = try #require(recording(result(transcribeMs: 4000, slow: true)).samples.first)
        #expect(sample.model == "m" && sample.audioSeconds == 12 && sample.transcribeMs == 4000)
    }

    @Test func onlyOneBlockResultsAddSamples() {
        #expect(recording(result(blocks: 2)).samples.isEmpty)
        #expect(recording(result(transcribeMs: 0, blocks: 0)).samples.isEmpty)
    }

    @Test func seedingKeepsNewerSamplesLastAndSlowness() {
        let old = [1, 2].map { SpeedSample(model: "m", audioSeconds: 10, transcribeMs: $0) }
        let memory = recording(result(transcribeMs: 3, slow: true)).seeded(with: old)
        #expect(memory.samples.map(\.transcribeMs) == [1, 2, 3])
        #expect(!memory.allowCutting(now: start))
    }

    @Test func oldestSamplesAreDroppedAtTheLimit() {
        let old = (0..<SpeedMemory.maxSamples).map { SpeedSample(model: "m", audioSeconds: 10, transcribeMs: $0) }
        let memory = recording(result(transcribeMs: 9999), in: SpeedMemory().seeded(with: old))
        #expect(memory.samples.count == SpeedMemory.maxSamples)
        #expect(memory.samples.first?.transcribeMs == 1 && memory.samples.last?.transcribeMs == 9999)
    }
}
