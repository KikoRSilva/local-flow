import Foundation
import Testing
@testable import LocalFlowCore

private let sampleRate = 16_000

private func tone(_ seconds: Double) -> [Float] {
    (0..<Int(seconds * Double(sampleRate))).map {
        0.1 * Float(sin(2 * Double.pi * 220 * Double($0) / Double(sampleRate)))
    }
}

private func silence(_ seconds: Double) -> [Float] {
    [Float](repeating: 0, count: Int(seconds * Double(sampleRate)))
}

/// Repeatable uniform noise with the given RMS.
private func noise(_ seconds: Double, rms: Float) -> [Float] {
    var state: UInt64 = 42
    let peak = rms * Float(3).squareRoot()
    return (0..<Int(seconds * Double(sampleRate))).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return peak * (Float(state >> 40) / Float(1 << 23) - 1)
    }
}

/// Feeds the audio in chunks, as the recorder does.
private func cut(_ audio: [Float], chunk: Int = 1_600) -> (cutter: BlockCutter, blocks: [Range<Int>]) {
    var cutter = BlockCutter()
    var blocks: [Range<Int>] = []
    for start in stride(from: 0, to: audio.count, by: chunk) {
        let step = cutter.consuming(Array(audio[start..<min(start + chunk, audio.count)]))
        cutter = step.cutter
        blocks += step.blocks
    }
    return (cutter, blocks)
}

struct BlockCutterTests {
    @Test func shortDictationIsNeverCut() {
        let result = cut(tone(10) + silence(1) + tone(3))
        #expect(result.blocks.isEmpty)
        #expect(result.cutter.nextBlockStart == 0)
    }

    @Test func cutsInMiddleOfPause() throws {
        let result = cut(tone(16) + silence(0.6) + tone(2))
        #expect(result.blocks.count == 1)
        let block = try #require(result.blocks.first)
        #expect(block.lowerBound == 0)
        #expect(abs(block.upperBound - 260_800) <= 320)  // 16.3 s
        #expect(result.cutter.nextBlockStart == block.upperBound)
    }

    @Test func ignoresShortPause() {
        #expect(cut(tone(16) + silence(0.4) + tone(5)).blocks.isEmpty)
    }

    @Test func separateShortPausesDoNotAddUp() {
        #expect(cut(tone(16) + silence(0.4) + tone(0.1) + silence(0.4) + tone(2)).blocks.isEmpty)
    }

    @Test func blocksAreContiguous() throws {
        let blocks = cut(tone(16) + silence(1) + tone(16) + silence(1) + tone(16)).blocks
        try #require(blocks.count == 2)
        #expect(blocks[0].lowerBound == 0)
        #expect(blocks[1].lowerBound == blocks[0].upperBound)
    }

    @Test func constantNoiseIsNeverCut() {
        #expect(cut(noise(60, rms: 0.02)).blocks.isEmpty)
    }

    @Test func quietRoomNoiseCountsAsPause() {
        #expect(cut(tone(16) + noise(1, rms: 0.002) + tone(2)).blocks.count == 1)
    }

    @Test func blocksHoldAtLeastFifteenSeconds() {
        // The pause starts early, so its middle reaches 15 s only after 10 s of silence.
        #expect(cut(tone(10) + silence(9.9) + tone(2)).blocks.isEmpty)
        let blocks = cut(tone(10) + silence(60) + tone(2)).blocks
        #expect(!blocks.isEmpty)
        #expect(blocks.allSatisfy { $0.count >= 15 * sampleRate })
    }

    @Test func chunkSizeDoesNotMatter() {
        // Odd lengths keep the pauses off the frame boundaries.
        let audio = tone(16.0071) + silence(1.0033) + tone(15.503) + silence(0.8) + tone(1)
        let expected = cut(audio, chunk: audio.count).blocks
        #expect(expected.count == 2)
        for chunk in [1, 341, 16_000] {
            #expect(cut(audio, chunk: chunk).blocks == expected)
        }
    }

    @Test func emptyChunkChangesNothing() {
        let step = BlockCutter().consuming([])
        #expect(step.blocks.isEmpty)
        #expect(step.cutter.nextBlockStart == 0)
    }
}
