import Testing
@testable import LocalFlowCore

@Suite struct SpeechLevelTests {
    private func audio(_ parts: (level: Float, seconds: Double)...) -> [Float] {
        parts.flatMap { part in Array(repeating: part.level, count: Int(part.seconds * 16_000)) }
    }

    private func voicedSeconds(_ samples: [Float]) -> Double {
        SpeechLevel.seconds(samples, above: SpeechLevel.silenceRMS)
    }

    @Test func quietWordInLongSilenceIsSound() {
        let samples = audio((0.0005, 10), (0.01, 0.4), (0.0005, 10))
        #expect(SpeechLevel.averageRMS(samples) < SpeechLevel.silenceRMS)
        #expect(voicedSeconds(samples) >= 0.3)
    }

    @Test func silenceHasNoVoicedTime() {
        #expect(voicedSeconds(audio((0.003, 5))) == 0)
        #expect(voicedSeconds([]) == 0)
        #expect(SpeechLevel.averageRMS([]) == 0)
    }

    @Test func clickIsShorterThanAWord() {
        let voiced = voicedSeconds(audio((0, 1), (0.1, 0.05), (0, 1)))
        #expect(voiced > 0 && voiced < 0.3)
    }

    @Test func lastPartialFrameCounts() {
        #expect(abs(voicedSeconds(audio((0.1, 0.25))) - 0.25) < 0.001)
    }
}
