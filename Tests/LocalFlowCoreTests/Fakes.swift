import Foundation
@testable import LocalFlowCore

struct FakeFailure: Error {}

/// Holds whoever waits until opened, and ignores cancellation, like whisper or a stuck server.
actor Gate {
    private var isOpen = false
    private var parked: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { parked.append($0) }
    }

    func open() {
        isOpen = true
        parked.forEach { $0.resume() }
        parked = []
    }
}

/// Waits for a condition; unlike a parked continuation, it ends when the test's time limit cancels it.
func eventually(_ condition: () async -> Bool) async throws {
    while await !condition() { try await Task.sleep(for: .milliseconds(1)) }
}

/// Audio whose every sample tells its own position, so fakes can say which part they were given.
struct FakeAudio {
    static let sampleRate = 16_000.0
    enum Part { case speech(Double), pause(Double) }

    let samples: [Float]

    /// Positions are counted from `origin`, to tell two recordings apart.
    init(_ parts: [Part], origin: Int = 0) {
        samples = parts.reduce(into: []) { samples, part in
            let start = origin + samples.count
            switch part {
            case .speech(let seconds): samples += Self.span(from: start, seconds) { 0.1 + Float($0) * 1e-7 }
            case .pause(let seconds): samples += Self.span(from: start, seconds) { Float($0) * 1e-9 }
            }
        }
    }

    private static func span(from start: Int, _ seconds: Double, _ value: (Int) -> Float) -> [Float] {
        (start..<start + Int((seconds * sampleRate).rounded())).map(value)
    }

    static func range(of samples: [Float]) -> Range<Int> {
        guard let first = samples.first else { return 0..<0 }
        let start = first < 0.05 ? (first * 1e9).rounded() : ((first - 0.1) * 1e7).rounded()
        return Int(start)..<Int(start) + samples.count
    }
}

/// Records the range of every call. By default the text names the range it heard.
actor FakeTranscriber: Transcriber {
    /// Call number from 0, and the range heard.
    typealias Reply = @Sendable (Int, Range<Int>) async throws -> Transcription

    private(set) var ranges: [Range<Int>] = []
    private(set) var finished = 0
    private let reply: Reply

    init(reply: @escaping Reply = { _, range in FakeTranscriber.heard(range) }) {
        self.reply = reply
    }

    /// One fixed text per call, in order.
    init(texts: [String]) {
        self.init { call, _ in Transcription(text: texts[call], duration: .milliseconds(1)) }
    }

    static func text(_ range: Range<Int>) -> String { "heard from \(range.lowerBound) to \(range.upperBound)" }
    static func heard(_ range: Range<Int>, took duration: Duration = .milliseconds(1)) -> Transcription {
        Transcription(text: text(range), duration: duration)
    }

    func transcribe(_ samples: [Float], language: String?, prompt: String?) async throws -> Transcription {
        let range = FakeAudio.range(of: samples)
        ranges.append(range)
        defer { finished += 1 }
        return try await reply(ranges.count - 1, range)
    }

    nonisolated func waitForStarted(_ count: Int) async throws {
        try await eventually { await ranges.count >= count }
    }

    nonisolated func waitForFinished(_ count: Int) async throws {
        try await eventually { await finished >= count }
    }
}

/// Records every cleanup. By default the reply is the transcript in `C(...)`.
actor FakeCleaner: Cleaner {
    struct Call {
        let transcript: String
        let system: String
        let user: String
        let timeout: TimeInterval
    }
    /// Call number from 0, and the transcript to clean.
    typealias Reply = @Sendable (Int, String) async throws -> CleanerReply

    private(set) var calls: [Call] = []
    private(set) var loadsFinished = 0
    private(set) var loadCancelled = false
    private(set) var finished = 0
    private let loading: @Sendable () async throws -> Void
    private let reply: Reply

    init(
        reply: @escaping Reply = { _, transcript in FakeCleaner.cleaned(transcript) },
        loading: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.loading = loading
        self.reply = reply
    }

    /// Holds every reply, or only that of one call, until the gate opens.
    init(holding gate: Gate, onlyCall held: Int? = nil) {
        self.init { call, transcript in
            if held == nil || held == call { await gate.pass() }
            return FakeCleaner.cleaned(transcript)
        }
    }

    static func cleaned(_ transcript: String) -> CleanerReply {
        CleanerReply(text: "C(\(transcript))", tokensPerSecond: nil)
    }

    var transcripts: [String] { calls.map(\.transcript) }

    func load(model: String, system: String?) async throws {
        try await loading()
        loadCancelled = loadCancelled || Task.isCancelled
        loadsFinished += 1
    }

    func clean(model: String, system: String, user: String, timeout: TimeInterval) async throws -> CleanerReply {
        let transcript = user.components(separatedBy: "<transcript>").last?
            .replacingOccurrences(of: "</transcript>", with: "") ?? ""
        calls.append(Call(transcript: transcript, system: system, user: user, timeout: timeout))
        defer { finished += 1 }
        return try await reply(calls.count - 1, transcript)
    }

    nonisolated func waitForStarted(_ count: Int) async throws {
        try await eventually { await calls.count >= count }
    }

    nonisolated func waitForFinished(_ count: Int) async throws {
        try await eventually { await finished >= count }
    }
}

/// Recordings and sessions the tests share.
extension DictationSessionTests {
    /// Cut at samples 10_400 and 23_200 by `cutter`; 35_200 samples in all.
    static let threeBlocks = FakeAudio([.speech(0.6), .pause(0.2), .speech(0.6), .pause(0.2), .speech(0.6)])
    static let threeRanges = [0..<10_400, 10_400..<23_200, 23_200..<35_200]
    /// Cut at sample 10_400; 22_400 samples in all.
    static let twoBlocks = FakeAudio([.speech(0.6), .pause(0.2), .speech(0.6)])
    static let short = FakeAudio([.speech(0.4)])
    /// A limit the test runs into, yet long enough for a request to be sent while other suites keep the CPU busy.
    static let reachable = Duration.seconds(3)
    static let cutter = BlockCutter(minBlockSeconds: 0.5, pauseSeconds: 0.1)
    /// Usual time for these recordings: 700 ms.
    static let samples = Array(repeating: SpeedSample(model: "w", audioSeconds: 1, transcribeMs: 700), count: 10)

    func session(
        _ transcriber: FakeTranscriber, _ cleaner: FakeCleaner, level: CleanupLevel = .medium, before: String = "",
        samples: [SpeedSample] = [], cutting: Bool = true, speed: Double? = nil,
        budget: Duration = .seconds(20), slowBudget: Duration = .seconds(20), limit: Duration = .seconds(20),
        readiness: ModelReadiness? = nil
    ) -> DictationSession {
        DictationSession(
            request: SessionRequest(
                language: "pt", whisperModel: "w", dictionary: .empty, level: level, ollamaModel: "m",
                context: TextContext(
                    appName: nil, bundleID: nil, windowTitle: nil, beforeText: before, selectedText: "",
                    afterText: "", isSecureField: false),
                samples: samples, allowCutting: cutting, recentTokensPerSecond: speed),
            transcriber: transcriber, cleaner: cleaner, readiness: readiness ?? ModelReadiness(cleaner: cleaner),
            config: SessionConfig(cutter: Self.cutter, budget: budget, slowBudget: slowBudget, backgroundLimit: limit))
    }

    func heard(_ ranges: Range<Int>...) -> String {
        ranges.map(FakeTranscriber.text).joined(separator: " ")
    }
}
