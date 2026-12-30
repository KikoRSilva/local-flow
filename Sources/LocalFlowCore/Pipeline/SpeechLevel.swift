/// How much of a stretch of 16 kHz audio is loud enough to be speech.
enum SpeechLevel {
    /// A whole recording quieter than this on average holds no speech.
    static let silenceRMS = 0.004
    /// Part of a recording may be much quieter than the rest, such as a trailing last word.
    static let faintRMS = 0.002
    /// Above this it is a voice near the microphone, not breathing or typing.
    static let clearRMS = 0.01
    private static let sampleRate = 16_000.0
    /// 100 ms: short enough that one quiet word is not averaged away by the silence around it.
    private static let frameLength = 1_600

    static func averageRMS(_ samples: [Float]) -> Double { rms(samples[...]) }

    /// Total length of the frames louder than `level`.
    static func seconds(_ samples: [Float], above level: Double) -> Double {
        let voiced = stride(from: 0, to: samples.count, by: frameLength).reduce(0) { total, start in
            let frame = samples[start..<min(start + frameLength, samples.count)]
            return rms(frame) > level ? total + frame.count : total
        }
        return Double(voiced) / sampleRate
    }

    private static func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        let energy = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return (energy / Double(samples.count)).squareRoot()
    }
}
