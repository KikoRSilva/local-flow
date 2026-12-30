import Foundation

/// Speech to text. The app uses whisper.cpp; tests use fakes.
package protocol Transcriber: Sendable {
    func transcribe(_ samples: [Float], language: String?, prompt: String?) async throws -> Transcription
}

package struct Transcription: Sendable {
    package let text: String
    /// Time spent transcribing, without time queued behind other work.
    package let duration: Duration

    package init(text: String, duration: Duration) {
        self.text = text
        self.duration = duration
    }
}

/// The language model that cleans up transcripts. The app uses Ollama; tests use fakes.
package protocol Cleaner: Sendable {
    /// Loads the model into memory. May take many seconds; must not be cancelled by a dictation.
    /// With `system`, also reads that prompt, so later cleanups using it start sooner.
    func load(model: String, system: String?) async throws
    func clean(model: String, system: String, user: String, timeout: TimeInterval) async throws -> CleanerReply
}

/// One cleanup reply, with the generation speed when known.
package struct CleanerReply: Sendable {
    package let text: String
    package let tokensPerSecond: Double?

    package init(
        text: String,
        tokensPerSecond: Double?
    ) {
        self.text = text
        self.tokensPerSecond = tokensPerSecond
    }
}

/// How long one whole-recording transcription took.
package struct SpeedSample: Sendable {
    package let model: String
    package let audioSeconds: Double
    package let transcribeMs: Int

    package init(
        model: String,
        audioSeconds: Double,
        transcribeMs: Int
    ) {
        self.model = model
        self.audioSeconds = audioSeconds
        self.transcribeMs = transcribeMs
    }
}

/// Limits for one dictation.
package struct SessionConfig: Sendable {
    package let cutter: BlockCutter
    package let budget: Duration
    package let slowBudget: Duration
    package let backgroundLimit: Duration

    package init(
        cutter: BlockCutter = BlockCutter(),
        budget: Duration = .seconds(6),
        slowBudget: Duration = .milliseconds(2500),
        backgroundLimit: Duration = .seconds(20)
    ) {
        self.cutter = cutter
        self.budget = budget
        self.slowBudget = slowBudget
        self.backgroundLimit = backgroundLimit
    }
}

/// Snapshot of settings and context taken when recording starts.
package struct SessionRequest: Sendable {
    package let language: String?
    package let whisperModel: String
    package let dictionary: UserDictionary
    package let level: CleanupLevel
    package let ollamaModel: String
    package let context: TextContext
    package let samples: [SpeedSample]
    package let allowCutting: Bool
    package let recentTokensPerSecond: Double?

    package init(
        language: String?,
        whisperModel: String,
        dictionary: UserDictionary,
        level: CleanupLevel,
        ollamaModel: String,
        context: TextContext,
        samples: [SpeedSample],
        allowCutting: Bool,
        recentTokensPerSecond: Double?
    ) {
        self.language = language
        self.whisperModel = whisperModel
        self.dictionary = dictionary
        self.level = level
        self.ollamaModel = ollamaModel
        self.context = context
        self.samples = samples
        self.allowCutting = allowCutting
        self.recentTokensPerSecond = recentTokensPerSecond
    }
}

/// Outcome of one dictation, before dictionary replacements. Empty `text` means no speech.
package struct SessionResult: Sendable {
    package let rawText: String
    package let text: String
    package let transcribeMs: Int
    package let cleanupMs: Int?
    package let loadWaitMs: Int
    package let blocks: Int
    package let tokensPerSecond: Double?
    package let slow: Bool
    package let outcome: CleanupOutcome
    /// False when transcribing shared the GPU with a cleanup or a model load, so `transcribeMs`
    /// does not tell how fast this Mac is.
    package let hasTypicalTiming: Bool

    package init(
        rawText: String,
        text: String,
        transcribeMs: Int,
        cleanupMs: Int?,
        loadWaitMs: Int,
        blocks: Int,
        tokensPerSecond: Double?,
        slow: Bool,
        outcome: CleanupOutcome,
        hasTypicalTiming: Bool = true
    ) {
        self.rawText = rawText
        self.text = text
        self.transcribeMs = transcribeMs
        self.cleanupMs = cleanupMs
        self.loadWaitMs = loadWaitMs
        self.blocks = blocks
        self.tokensPerSecond = tokensPerSecond
        self.slow = slow
        self.outcome = outcome
        self.hasTypicalTiming = hasTypicalTiming
    }
}
