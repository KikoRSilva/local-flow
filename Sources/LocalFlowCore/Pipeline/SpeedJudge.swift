/// Decides whether the GPU is unusually slow, from past transcription times.
package enum SpeedJudge {
    private static let minimumSamples = 10
    private static let sampleWindow = 50
    private static let normalPercentile = 0.25
    private static let slowFactor = 2.0
    private static let charactersPerToken = 4.0
    /// Upper limits, in seconds, of the audio-length bands; longer audio shares one last band.
    private static let bandLimits: [Double] = [5, 15, 30, 60]

    /// Whole-recording transcriptions, in the order given. Entries that name no model used `defaultModel`.
    package static func samples(from history: [HistoryEntry], defaultModel: String) -> [SpeedSample] {
        history.filter { ($0.blocks ?? 1) <= 1 }.map {
            SpeedSample(
                model: $0.whisperModel ?? defaultModel, audioSeconds: $0.audioSeconds, transcribeMs: $0.transcribeMs)
        }
    }

    /// Usual time for this model and audio length; nil until there are enough samples.
    /// `samples` must be oldest first.
    package static func normalMs(model: String, audioSeconds: Double, samples: [SpeedSample]) -> Double? {
        let wanted = band(of: audioSeconds)
        let times = samples
            .filter { $0.model == model && band(of: $0.audioSeconds) == wanted }
            .suffix(sampleWindow)
            .map(\.transcribeMs)
            .sorted()
        guard times.count >= minimumSamples else { return nil }
        let rank = Int((Double(times.count) * normalPercentile).rounded(.up))
        return Double(times[rank - 1])
    }

    package static func isSlow(
        model: String, audioSeconds: Double, transcribeMs: Int, samples: [SpeedSample]
    ) -> Bool {
        guard let normal = normalMs(model: model, audioSeconds: audioSeconds, samples: samples) else { return false }
        return Double(transcribeMs) > slowFactor * normal
    }

    /// Infinite when the speed is not positive.
    package static func estimatedCleanupSeconds(characters: Int, tokensPerSecond: Double) -> Double {
        guard tokensPerSecond > 0 else { return .infinity }
        return Double(characters) / charactersPerToken / tokensPerSecond
    }

    private static func band(of audioSeconds: Double) -> Int {
        bandLimits.firstIndex { audioSeconds < $0 } ?? bandLimits.count
    }
}
