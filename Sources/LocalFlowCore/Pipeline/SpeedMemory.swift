import Foundation

/// What recent dictations say about how fast this Mac is right now.
package struct SpeedMemory: Sendable {
    package static let maxSamples = 500
    /// How long a slow dictation or a measured generation speed stays relevant.
    package static let window: TimeInterval = 10 * 60

    /// Whole-recording transcription times, oldest first.
    package let samples: [SpeedSample]
    private let lastSlow: Date?
    private let lastSpeed: (tokensPerSecond: Double, date: Date)?

    package init() {
        self.init(samples: [], lastSlow: nil, lastSpeed: nil)
    }

    private init(samples: [SpeedSample], lastSlow: Date?, lastSpeed: (tokensPerSecond: Double, date: Date)?) {
        self.samples = samples.suffix(Self.maxSamples)
        self.lastSlow = lastSlow
        self.lastSpeed = lastSpeed
    }

    /// Adds samples from before this launch, as older than anything recorded since.
    package func seeded(with older: [SpeedSample]) -> SpeedMemory {
        SpeedMemory(samples: older + samples, lastSlow: lastSlow, lastSpeed: lastSpeed)
    }

    package func allowCutting(now: Date) -> Bool {
        lastSlow.map { now.timeIntervalSince($0) >= Self.window } ?? true
    }

    package func recentTokensPerSecond(now: Date) -> Double? {
        guard let lastSpeed, now.timeIntervalSince(lastSpeed.date) < Self.window else { return nil }
        return lastSpeed.tokensPerSecond
    }

    package func recording(
        _ result: SessionResult, audioSeconds: Double, model: String, now: Date
    ) -> SpeedMemory {
        // Time spent on several blocks is not comparable with one whole recording.
        let added = result.blocks == 1 && result.hasTypicalTiming
            ? [SpeedSample(model: model, audioSeconds: audioSeconds, transcribeMs: result.transcribeMs)]
            : []
        return SpeedMemory(
            samples: samples + added,
            lastSlow: result.slow ? now : lastSlow,
            lastSpeed: result.tokensPerSecond.map { ($0, now) } ?? lastSpeed)
    }
}
