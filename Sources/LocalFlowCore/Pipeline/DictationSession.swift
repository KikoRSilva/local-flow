import Foundation

package enum DictationSessionError: Error { case alreadyFinished }

/// One dictation: owns its blocks, transcripts and cleanup results.
///
/// Two chains run side by side, each one call at a time: blocks are transcribed in order, and
/// transcribed text is cleaned in order. Every `await` lets other calls change the state, so the
/// state is checked again after each one.
package actor DictationSession {
    private enum Phase { case recording, finishing, cancelled }

    private struct Block {
        let range: Range<Int>
        let samples: [Float]
    }

    private static let sampleRate = 16_000.0
    private static let minPieceSeconds = 0.3
    /// A clear voice for this long is a word rather than a click.
    private static let minClearSeconds = 0.3
    private static let minCleanupWords = 3

    private let request: SessionRequest
    private let transcriber: any Transcriber
    private let config: SessionConfig
    private let chain: CleanupChain
    private let readiness: ModelReadiness

    private var phase = Phase.recording
    /// Whether to cut, transcribe and clean before the key is released.
    private var worksAhead: Bool
    private var finishing: Task<Void, Never>?
    private var finished: AsyncThrowingStream<SessionResult, any Error>.Continuation?

    // Transcribing
    private var cutter: BlockCutter
    /// Audio of the block still being recorded.
    private var openBlock: [Float] = []
    private var waiting: [Block] = []
    private var transcribing: Task<Void, Never>?
    private var blocksTaken = 0
    /// End of the last block taken from `waiting`. The audio after it is handled at release.
    private var takenUpTo = 0
    private var blockFailed = false
    private var hasTranscribed = false
    /// Nil until a transcription has been judged.
    private var slow: Bool?
    /// Whether no transcription shared the GPU with a cleanup or a model load.
    private var hasTypicalTiming = true
    private var transcribeTime = Duration.zero

    // Cleaning
    private var pieces = PieceList()
    /// Changes when all pieces are discarded, so that results for the old ones are ignored.
    private var generation = 0
    private var rejected: [Range<Int>] = []
    private var background: Task<Void, Never>?
    private var lastFailure: CleanupOutcome?
    private var cleanupTime: Duration?
    private var loadWait = Duration.zero
    private var tokensPerSecond: Double?

    package init(
        request: SessionRequest, transcriber: any Transcriber, cleaner: any Cleaner,
        readiness: ModelReadiness, config: SessionConfig = SessionConfig()
    ) {
        self.request = request
        self.transcriber = transcriber
        self.config = config
        self.readiness = readiness
        chain = CleanupChain(request: request, cleaner: cleaner, readiness: readiness)
        cutter = config.cutter
        worksAhead = request.allowCutting
    }

    /// Audio in recording order, while the user speaks. Ignored after `finish` or `cancel`.
    package func ingest(_ samples: [Float]) {
        guard phase == .recording, worksAhead else { return }
        let (next, ranges) = cutter.consuming(samples)
        cutter = next
        openBlock += samples
        for range in ranges {
            waiting.append(Block(range: range, samples: Array(openBlock.prefix(range.count))))
            openBlock.removeFirst(range.count)
        }
        if transcribing == nil, !waiting.isEmpty {
            transcribing = Task { await transcribeWaiting() }
        }
    }

    /// Ends the dictation; `recording` is everything recorded. Throws `CancellationError` as soon
    /// as the session is cancelled, even if whisper is still busy.
    package func finish(_ recording: [Float]) async throws -> SessionResult {
        guard phase != .cancelled else { throw CancellationError() }
        guard phase == .recording else { throw DictationSessionError.alreadyFinished }
        phase = .finishing
        openBlock = []

        let (results, continuation) = AsyncThrowingStream.makeStream(of: SessionResult.self)
        finished = continuation
        finishing = Task {
            do {
                continuation.yield(try await complete(recording))
            } catch {
                continuation.finish(throwing: error)
            }
        }
        for try await result in results { return result }
        // The stream ends without a result only when the caller itself is cancelled.
        cancel()
        throw CancellationError()
    }

    package func cancel() {
        phase = .cancelled
        stopWorkingAhead()
        transcribing?.cancel()
        background?.cancel()
        finishing?.cancel()
        finished?.finish(throwing: CancellationError())
    }

    private func complete(_ recording: [Float]) async throws -> SessionResult {
        await transcribing?.value
        try checkNotCancelled()
        try await transcribeRest(of: recording)

        let limit = slow == true ? config.slowBudget : config.budget
        let outcome = await cleanUp(until: .now + limit)
        try checkNotCancelled()
        return SessionResult(
            rawText: pieces.rawText, text: pieces.text, transcribeMs: Self.milliseconds(transcribeTime),
            cleanupMs: cleanupTime.map(Self.milliseconds), loadWaitMs: Self.milliseconds(loadWait),
            blocks: blockCount, tokensPerSecond: tokensPerSecond, slow: slow ?? false, outcome: outcome,
            hasTypicalTiming: hasTypicalTiming)
    }

    private func checkNotCancelled() throws {
        if phase == .cancelled { throw CancellationError() }
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration / .milliseconds(1))
    }
}

// MARK: - Transcribing

extension DictationSession {
    /// The parts the recording was split into, silent ones and the remainder included, or 0 if
    /// nothing was transcribed. So 1 always means a single call that heard the whole recording,
    /// whose time says how fast this Mac normally is.
    private var blockCount: Int {
        hasTranscribed ? blocksTaken + 1 : 0
    }

    private func transcribeWaiting() async {
        while let block = waiting.first {
            waiting.removeFirst()
            blocksTaken += 1
            takenUpTo = block.range.upperBound
            do {
                try await transcribePiece(block.samples, isWhole: false)
            } catch {
                guard phase != .cancelled else { break }
                Log.pipeline.error("Block failed, will transcribe the whole recording: \(error.localizedDescription, privacy: .public)")
                blockFailed = true
                discardPieces()
            }
        }
        transcribing = nil
    }

    private func transcribeRest(of recording: [Float]) async throws {
        if !blockFailed {
            do {
                return try await transcribePiece(Array(recording.dropFirst(takenUpTo)), isWhole: blocksTaken == 0)
            } catch {
                try checkNotCancelled()
                // Without cuts, that call already was the whole recording.
                guard blocksTaken > 0 else { throw error }
                Log.pipeline.error("Remainder failed, transcribing the whole recording: \(error.localizedDescription, privacy: .public)")
                discardPieces()
            }
        }
        try await transcribePiece(recording, isWhole: true)
    }

    /// A part of a recording may be mostly pause, so its loudest moments decide whether it holds
    /// speech, and a "thank you" that was clearly said is kept.
    private func transcribePiece(_ samples: [Float], isWhole: Bool) async throws {
        guard Double(samples.count) >= Self.minPieceSeconds * Self.sampleRate else { return }
        let hasSound = isWhole
            ? SpeechLevel.averageRMS(samples) > SpeechLevel.silenceRMS
            : SpeechLevel.seconds(samples, above: SpeechLevel.faintRMS) > 0
        guard hasSound else { return }
        let gpuBefore = await readiness.gpuUse
        try checkNotCancelled()
        let result = try await transcriber.transcribe(
            samples, language: request.language, prompt: request.dictionary.whisperPrompt)
        try checkNotCancelled()

        hasTranscribed = true
        transcribeTime += result.duration
        let gpuAfter = await readiness.gpuUse
        try checkNotCancelled()
        let sharedGPU = gpuBefore.isBusy || gpuAfter != gpuBefore
        hasTypicalTiming = hasTypicalTiming && !sharedGPU
        if slow == nil, !sharedGPU { judgeSpeed(samples: samples.count, duration: result.duration) }
        let isClearSpeech = SpeechLevel.seconds(samples, above: SpeechLevel.clearRMS) >= Self.minClearSeconds
        pieces = pieces.appending(raw: TextPostProcessor.stripArtifacts(
            result.text, droppingHallucinations: isWhole || !isClearSpeech))
        cleanInBackground()
    }

    /// Only the first transcription that had the GPU to itself counts.
    private func judgeSpeed(samples: Int, duration: Duration) {
        let isSlow = SpeedJudge.isSlow(
            model: request.whisperModel, audioSeconds: Double(samples) / Self.sampleRate,
            transcribeMs: Self.milliseconds(duration), samples: request.samples)
        slow = isSlow
        if isSlow { stopWorkingAhead() }
    }

    /// Blocks still waiting become part of the remainder.
    private func stopWorkingAhead() {
        worksAhead = false
        waiting = []
        openBlock = []
    }

    private func discardPieces() {
        stopWorkingAhead()
        background?.cancel()
        pieces = PieceList()
        rejected = []
        lastFailure = nil
        generation += 1
    }
}

// MARK: - Cleaning

extension DictationSession {
    private var isLongEnough: Bool {
        TextPostProcessor.wordCount(pieces.rawText) >= Self.minCleanupWords
    }

    /// Cleans what is uncleaned so far, unless a cleanup is already running.
    private func cleanInBackground() {
        guard phase == .recording, worksAhead, background == nil, request.level != .off, isLongEnough,
              let work = pieces.pending
        else { return }
        let deadline = ContinuousClock.now + config.backgroundLimit
        background = Task {
            await clean(work, until: deadline)
            background = nil
            // After a failure, try again only together with newer text.
            if pieces.pending?.range != work.range { cleanInBackground() }
        }
    }

    /// Spends one budget on the cleanup already running and then on everything still uncleaned.
    private func cleanUp(until deadline: ContinuousClock.Instant) async -> CleanupOutcome {
        await finishBackground(by: deadline)
        guard request.level != .off else { return .off }
        guard isLongEnough else { return .short }
        if let work = pieces.pending, phase != .cancelled {
            if slow == true, isTooLongForSlowBudget(work) { return .slow }
            guard ContinuousClock.now < deadline else { return .timedOut }
            await clean(work, until: deadline)
        }
        guard pieces.pending == nil else { return lastFailure ?? .timedOut }
        return rejected.isEmpty ? .done : .rejected
    }

    private func finishBackground(by deadline: ContinuousClock.Instant) async {
        guard let background else { return }
        let timer = Task {
            // Throws only when the cleanup ended first.
            guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
            background.cancel()
        }
        await background.value
        timer.cancel()
    }

    private func isTooLongForSlowBudget(_ work: PendingWork) -> Bool {
        guard let speed = request.recentTokensPerSecond else { return false }
        let estimate = SpeedJudge.estimatedCleanupSeconds(characters: work.raw.count, tokensPerSecond: speed)
        return estimate > config.slowBudget / .seconds(1)
    }

    private func clean(_ work: PendingWork, until deadline: ContinuousClock.Instant) async {
        let startedIn = generation
        let attempt = await chain.run(work, until: deadline)
        loadWait += attempt.loadWait
        if let time = attempt.cleanupTime { cleanupTime = (cleanupTime ?? .zero) + time }
        tokensPerSecond = attempt.tokensPerSecond ?? tokensPerSecond

        guard generation == startedIn else { return }
        switch attempt.result {
        case .cleaned(let text):
            pieces = pieces.cleaned(work.range, as: text)
            rejected = rejected.filter { !$0.overlaps(work.range) }
        case .rejected:
            pieces = pieces.cleaned(work.range, as: work.raw)
            rejected = rejected.filter { !$0.overlaps(work.range) } + [work.range]
        case .failed(let reason):
            lastFailure = reason
        }
    }
}
