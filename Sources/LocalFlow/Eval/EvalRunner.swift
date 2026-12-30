import Foundation
import LocalFlowCore

enum EvalError: LocalizedError {
    case modelMissing(String)
    case cleanupUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .modelMissing(let name): return "Whisper model \(name) is not downloaded. Open LocalFlow once to get it."
        case .cleanupUnavailable(let name): return "Ollama could not load \(name)"
        }
    }
}

/// Runs every clip through the dictation session with cutting off, then on, and compares quality.
/// Uses the app's default settings, never the user's own, and stores nothing.
struct EvalRunner {
    private static let chunkSeconds = 0.1
    private static let loadLimit: Duration = .seconds(120)
    /// Generous limits, so a slow GPU cannot distort the quality result.
    private static let config = SessionConfig(
        budget: .seconds(60), slowBudget: .seconds(60), backgroundLimit: .seconds(120))

    private let settings = Settings()
    private let whisper: WhisperEngine
    private let cleaner = OllamaClient()
    private let readiness: ModelReadiness

    private init(whisper: WhisperEngine) {
        self.whisper = whisper
        readiness = ModelReadiness(cleaner: cleaner)
    }

    /// The process exit code: 0 on pass, 1 on fail or error.
    static func run(manifest: URL) async -> Int32 {
        let whisper = WhisperEngine()
        // The caller exits the process next, and ggml aborts if the context is still alive then.
        defer { whisper.shutdown() }
        do {
            return try await EvalRunner(whisper: whisper).evaluate(manifest) ? 0 : 1
        } catch {
            FileHandle.standardError.write(Data("Evaluation stopped: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private func evaluate(_ manifest: URL) async throws -> Bool {
        let directory = manifest.deletingLastPathComponent().appendingPathComponent("clips", isDirectory: true)
        let clips = try EvalClip.load(from: manifest).map { clip in
            (clip, try EvalAudio.samples(from: directory.appendingPathComponent("\(clip.id).wav")))
        }
        try await loadModels()

        var comparisons: [EvalComparison] = []
        for (clip, samples) in clips {
            let comparison = EvalComparison(
                clip: clip,
                uncut: try await dictate(samples, cutting: false),
                cut: try await dictate(samples, cutting: true))
            EvalReport.show(comparison, seconds: Double(samples.count) / AudioRecorder.sampleRate)
            comparisons += [comparison]
        }
        let verdict = EvalVerdict(comparisons: comparisons)
        EvalReport.show(verdict)
        return verdict.passed
    }

    private func loadModels() async throws {
        guard ModelManager.isDownloaded(settings.model) else { throw EvalError.modelMissing(settings.model.rawValue) }
        try await whisper.load(modelPath: ModelManager.localURL(for: settings.model).path)
        // The first call compiles GPU code; keep that out of the first clip's wait.
        _ = try await whisper.transcribe([Float](repeating: 0, count: Int(AudioRecorder.sampleRate)), language: "en", prompt: nil)
        try await waitForCleanup()
    }

    private func waitForCleanup() async throws {
        await readiness.prepare(model: settings.ollamaModel)
        guard await readiness.wait(model: settings.ollamaModel, until: .now + Self.loadLimit) == .ready else {
            throw EvalError.cleanupUnavailable(settings.ollamaModel)
        }
    }

    /// One dictation, heard at normal speed as the microphone would deliver it.
    private func dictate(_ samples: [Float], cutting: Bool) async throws -> EvalRun {
        let request = request(cutting: cutting)
        await readiness.prepare(model: request.ollamaModel, system: request.systemPrompt)
        let session = DictationSession(
            request: request, transcriber: whisper, cleaner: cleaner,
            readiness: readiness, config: Self.config)

        let chunk = Int(Self.chunkSeconds * AudioRecorder.sampleRate)
        let started = ContinuousClock.now
        for start in stride(from: 0, to: samples.count, by: chunk) {
            let end = min(start + chunk, samples.count)
            // Deadlines count from the start, so late wake-ups do not add up.
            try await Task.sleep(until: started + .seconds(Double(end) / AudioRecorder.sampleRate), tolerance: .milliseconds(5))
            await session.ingest(Array(samples[start..<end]))
        }

        let released = ContinuousClock.now
        let result = try await session.finish(samples)
        return EvalRun(
            rawText: result.rawText, text: result.text, blocks: result.blocks,
            waitMs: Int((ContinuousClock.now - released) / .milliseconds(1)), outcome: result.outcome)
    }

    private func request(cutting: Bool) -> SessionRequest {
        SessionRequest(
            language: settings.language, whisperModel: settings.model.rawValue, dictionary: .empty,
            level: settings.cleanup, ollamaModel: settings.ollamaModel, context: .empty,
            samples: [], allowCutting: cutting, recentTokensPerSecond: nil)
    }
}
