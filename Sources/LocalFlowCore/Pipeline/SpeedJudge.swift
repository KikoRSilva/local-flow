/// Decides whether the GPU is unusually slow, from past transcription times.
package enum SpeedJudge {
    package static func samples(from history: [HistoryEntry], defaultModel: String) -> [SpeedSample] { fatalError("not implemented") }
    package static func normalMs(model: String, audioSeconds: Double, samples: [SpeedSample]) -> Double? { fatalError("not implemented") }
    package static func isSlow(model: String, audioSeconds: Double, transcribeMs: Int, samples: [SpeedSample]) -> Bool { fatalError("not implemented") }
    package static func estimatedCleanupSeconds(characters: Int, tokensPerSecond: Double) -> Double { fatalError("not implemented") }
}
