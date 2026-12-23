import Foundation

/// How one cleanup went and what it cost.
struct CleanupAttempt: Sendable {
    enum Result: Sendable {
        case cleaned(String)
        /// The model answered, but its text is not usable.
        case rejected
        case failed(CleanupOutcome)
    }

    let result: Result
    let loadWait: Duration
    /// Nil if no request was sent.
    let cleanupTime: Duration?
    let tokensPerSecond: Double?
}

/// Sends the cleanup requests of one dictation. Keeps no state; the session applies the results.
struct CleanupChain: Sendable {
    /// Same limit as the text read around the caret.
    private static let contextLimit = 500

    let request: SessionRequest
    let cleaner: any Cleaner
    let readiness: ModelReadiness

    /// Returns by `deadline`, or at once if the calling task is cancelled, even when the cleaner
    /// ignores both. A reply arriving after that goes nowhere.
    func run(_ work: PendingWork, until deadline: ContinuousClock.Instant) async -> CleanupAttempt {
        let started = ContinuousClock.now
        let state = await waitForModel(until: deadline)
        let ready = ContinuousClock.now
        guard state == .ready, ready < deadline, !Task.isCancelled else {
            return CleanupAttempt(
                result: .failed(state == .offline ? .offline : .timedOut),
                loadWait: ready - started, cleanupTime: nil, tokensPerSecond: nil)
        }

        let reply = await reply(to: work, timeout: deadline - ready, until: deadline)
        return CleanupAttempt(
            result: Self.judge(reply, work: work, before: context(before: work.before).beforeText),
            loadWait: ready - started,
            cleanupTime: ContinuousClock.now - ready,
            tokensPerSecond: try? reply.get().tokensPerSecond)
    }

    /// Ollama may have been started since the load at the beginning of the dictation, so try again once.
    private func waitForModel(until deadline: ContinuousClock.Instant) async -> ModelReadiness.State {
        let state = await readiness.wait(model: request.ollamaModel, until: deadline)
        guard state == .offline, !Task.isCancelled else { return state }
        await readiness.prepare(model: request.ollamaModel, system: request.systemPrompt)
        return await readiness.wait(model: request.ollamaModel, until: deadline)
    }

    private func reply(
        to work: PendingWork, timeout: Duration, until deadline: ContinuousClock.Instant
    ) async -> Result<CleanerReply, any Error> {
        // A task group would wait for a cleaner that ignores cancellation, so race through a stream.
        let (replies, continuation) = AsyncStream.makeStream(of: Result<CleanerReply, any Error>.self)
        let call = Task {
            do {
                continuation.yield(.success(try await clean(work, timeout: timeout)))
            } catch {
                continuation.yield(.failure(error))
            }
        }
        let timer = Task {
            // Throws only when cancelled below, after the race is decided.
            try? await Task.sleep(until: deadline, clock: .continuous)
            continuation.yield(.failure(CancellationError()))
        }
        defer {
            call.cancel()
            timer.cancel()
        }
        for await reply in replies { return reply }
        return .failure(CancellationError())
    }

    private func clean(_ work: PendingWork, timeout: Duration) async throws -> CleanerReply {
        try await readiness.tracking {
            try await cleaner.clean(
                model: request.ollamaModel,
                system: request.systemPrompt,
                user: CleanupPrompt.user(transcript: work.raw, context: context(before: work.before)),
                timeout: timeout / .seconds(1))
        }
    }

    /// The caret context as it will be once the earlier pieces are pasted.
    private func context(before pieces: String) -> TextContext {
        let context = request.context
        let before = context.beforeText + TextPostProcessor.join(pieces, after: context.beforeText)
        return TextContext(
            appName: context.appName, bundleID: context.bundleID, windowTitle: context.windowTitle,
            beforeText: String(before.suffix(Self.contextLimit)), selectedText: context.selectedText,
            afterText: context.afterText, isSecureField: context.isSecureField)
    }

    private static func judge(
        _ reply: Result<CleanerReply, any Error>, work: PendingWork, before: String
    ) -> CleanupAttempt.Result {
        switch reply {
        case .success(let reply):
            if let text = CleanupPrompt.sanitize(output: reply.text, transcript: work.raw, before: before) {
                return .cleaned(text)
            }
            Log.pipeline.warning("Cleanup output rejected; using raw transcript")
            return .rejected
        case .failure(let error as OllamaError) where error.isUnusableReply:
            Log.pipeline.warning("\(error.localizedDescription, privacy: .public); using raw transcript")
            return .rejected
        case .failure(let error):
            Log.pipeline.error("Cleanup failed: \(error.localizedDescription, privacy: .public)")
            let timedOut = error is CancellationError || (error as? URLError)?.code == .timedOut
            return .failed(timedOut ? .timedOut : .offline)
        }
    }
}
