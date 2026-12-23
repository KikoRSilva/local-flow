/// Finds where a long recording can be split at pauses.
///
/// Holds only running totals, never audio, so each call costs time proportional to the new samples.
package struct BlockCutter: Sendable {
    private static let sampleRate = 16_000.0
    private static let frameLength = 320  // 20 ms

    private let minBlockSamples: Int
    private let pauseSamples: Int
    private let silenceRMS: Double

    /// Where the block still being recorded begins, as an index into the whole recording.
    package private(set) var nextBlockStart = 0

    private var frameEnergy = 0.0
    private var frameFill = 0
    /// End of the last complete frame.
    private var analysed = 0
    /// Start of the current silent run, never before `nextBlockStart`.
    private var silenceStart: Int?

    package init(minBlockSeconds: Double = 15, pauseSeconds: Double = 0.6, silenceRMS: Float = 0.004) {
        minBlockSamples = Int((minBlockSeconds * Self.sampleRate).rounded())
        pauseSamples = Int((pauseSeconds * Self.sampleRate).rounded())
        self.silenceRMS = Double(silenceRMS)
    }

    /// Takes the next samples of the recording and returns the blocks they close.
    /// Ranges index the whole recording at 16 kHz.
    package func consuming(_ samples: [Float]) -> (cutter: BlockCutter, blocks: [Range<Int>]) {
        var next = self
        var blocks: [Range<Int>] = []
        for sample in samples {
            next.frameEnergy += Double(sample) * Double(sample)
            next.frameFill += 1
            if next.frameFill == Self.frameLength, let block = next.closeFrame() {
                blocks.append(block)
            }
        }
        return (next, blocks)
    }

    /// Classifies the frame just filled, and cuts if the pause is now long enough.
    private mutating func closeFrame() -> Range<Int>? {
        let isSilent = (frameEnergy / Double(Self.frameLength)).squareRoot() <= silenceRMS
        let frameStart = analysed
        analysed += Self.frameLength
        frameEnergy = 0
        frameFill = 0

        guard isSilent else {
            silenceStart = nil
            return nil
        }
        let start = silenceStart ?? frameStart
        silenceStart = start

        // Measure the block up to the cut, so no block is ever shorter than the minimum.
        let cut = start + (analysed - start) / 2
        guard analysed - start >= pauseSamples, cut - nextBlockStart >= minBlockSamples else { return nil }

        let block = nextBlockStart..<cut
        nextBlockStart = cut
        silenceStart = cut
        return block
    }
}
