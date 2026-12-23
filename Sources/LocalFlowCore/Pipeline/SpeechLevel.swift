/// How much of a stretch of 16 kHz audio is loud enough to be speech.
enum SpeechLevel {
    static let silenceRMS = 0.004
    private static let sampleRate = 16_000.0
    /// 100 ms: short enough that one quiet word is not averaged away by the silence around it.
    private static let frameLength = 1_600

    static func averageRMS(_ samples: [Float]) -> Double { rms(samples[...]) }

    /// Total length of the frames above the silence level.
    static func voicedSeconds(_ samples: [Float]) -> Double {
        let voiced = stride(from: 0, to: samples.count, by: frameLength).reduce(0) { total, start in
            let frame = samples[start..<min(start + frameLength, samples.count)]
            return rms(frame) > silenceRMS ? total + frame.count : total
        }
        return Double(voiced) / sampleRate
    }

    private static func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        let energy = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return (energy / Double(samples.count)).squareRoot()
    }
}
