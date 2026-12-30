import Foundation
import Testing
@testable import LocalFlowCore

@Suite(.timeLimit(.minutes(1))) struct DictationSessionTests {
    // MARK: - Transcribing

    @Test func shortDictationMakesOneCallEach() async throws {
        let (whisper, cleaner) = (FakeTranscriber(), FakeCleaner())
        let session = session(whisper, cleaner)
        await session.ingest(Self.short.samples)
        let result = try await session.finish(Self.short.samples)
        #expect(await whisper.ranges == [0..<6_400])
        #expect(await cleaner.transcripts == [heard(0..<6_400)])
        #expect(result.text == "C(\(heard(0..<6_400)))" && result.rawText == heard(0..<6_400))
        #expect(result.blocks == 1 && result.outcome == .done && !result.slow && result.cleanupMs != nil)
    }

    @Test func longDictationWorksAhead() async throws {
        let (whisper, cleaner) = (FakeTranscriber(), FakeCleaner())
        let session = session(whisper, cleaner)
        await session.ingest(Self.threeBlocks.samples)
        try await whisper.waitForFinished(2)
        try await cleaner.waitForStarted(1)
        #expect(await whisper.ranges == Array(Self.threeRanges.prefix(2)))
        let result = try await session.finish(Self.threeBlocks.samples)
        #expect(await whisper.ranges == Self.threeRanges)
        #expect(result.blocks == 3 && result.transcribeMs == 3 && result.outcome == .done)
    }

    @Test func releaseDuringBlockLosesNothing() async throws {
        let gate = Gate()
        let whisper = FakeTranscriber { _, range in
            await gate.pass()
            return FakeTranscriber.heard(range)
        }
        let session = session(whisper, FakeCleaner(), level: .off)
        await session.ingest(Self.threeBlocks.samples)
        try await whisper.waitForStarted(1)
        async let result = session.finish(Self.threeBlocks.samples)
        await gate.open()
        #expect(try await result.text == Self.threeRanges.map(FakeTranscriber.text).joined(separator: " "))
        #expect(await whisper.ranges == Self.threeRanges)
    }

    @Test func unIngestedAudioIsIncluded() async throws {
        let whisper = FakeTranscriber()
        let session = session(whisper, FakeCleaner())
        await session.ingest(Array(Self.twoBlocks.samples.prefix(13_000)))
        _ = try await session.finish(Self.twoBlocks.samples)
        #expect(await whisper.ranges == [0..<10_400, 10_400..<22_400])
    }

    @Test func silentBlockAddsNothing() async throws {
        // Cut at 10_400 and 18_480: the middle block is all silence.
        let audio = FakeAudio([.speech(0.6), .pause(1.5), .speech(0.6)]).samples
        let whisper = FakeTranscriber()
        let session = session(whisper, FakeCleaner())
        await session.ingest(audio)
        _ = try await session.finish(audio)
        #expect(await whisper.ranges == [0..<10_400, 18_480..<43_200])
    }

    @Test func hallucinationInNearlySilentPieceIsDropped() async throws {
        // The middle block holds only a click.
        let audio = FakeAudio([.speech(0.6), .pause(0.2), .speech(0.1), .pause(0.6), .speech(0.6)]).samples
        let whisper = FakeTranscriber(texts: ["one two three", "Thank you.", "four five"])
        let session = session(whisper, FakeCleaner(), level: .off)
        await session.ingest(audio)
        let result = try await session.finish(audio)
        #expect(result.text == "one two three four five" && result.blocks == 3)
    }

    @Test func spokenThanksInItsOwnPieceIsKept() async throws {
        let whisper = FakeTranscriber(texts: ["manda-me isso amanhã", "Obrigado."])
        let session = session(whisper, FakeCleaner(), level: .off)
        await session.ingest(Self.twoBlocks.samples)
        #expect(try await session.finish(Self.twoBlocks.samples).text == "manda-me isso amanhã Obrigado.")
    }

    @Test func wholeRecordingKeepsTheHallucinationFilter() async throws {
        let session = session(FakeTranscriber(texts: ["Obrigado."]), FakeCleaner(), level: .off)
        #expect(try await session.finish(Self.short.samples).text.isEmpty)
    }

    @Test(arguments: [1, 2]) func blockFailureRetranscribesWhole(failing: Int) async throws {
        let whisper = FakeTranscriber { call, range in
            if call == failing { throw FakeFailure() }
            return FakeTranscriber.heard(range)
        }
        let cleaner = FakeCleaner()
        let session = session(whisper, cleaner)
        await session.ingest(Self.threeBlocks.samples)
        let result = try await session.finish(Self.threeBlocks.samples)
        #expect(await whisper.ranges == Self.threeRanges.prefix(failing + 1) + [0..<35_200])
        #expect(result.rawText == heard(0..<35_200) && result.text == "C(\(heard(0..<35_200)))")
        #expect(result.blocks > 1 && result.outcome == .done)
    }

    @Test func cleanupOfDiscardedPiecesIsIgnored() async throws {
        let (cleanupGate, whisperGate) = (Gate(), Gate())
        let whisper = FakeTranscriber { call, range in
            if call == 1 { await whisperGate.pass(); throw FakeFailure() }
            return FakeTranscriber.heard(range)
        }
        let cleaner = FakeCleaner(holding: cleanupGate, onlyCall: 0)
        let session = session(whisper, cleaner)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForStarted(1)
        async let result = session.finish(Self.twoBlocks.samples)
        await whisperGate.open()
        #expect(try await result.text == "C(\(heard(0..<22_400)))")
        await cleanupGate.open()
    }

    @Test func failingTwiceThrows() async throws {
        let whisper = FakeTranscriber { _, _ in throw FakeFailure() }
        let long = session(whisper, FakeCleaner())
        await long.ingest(Self.twoBlocks.samples)
        await #expect(throws: FakeFailure.self) { try await long.finish(Self.twoBlocks.samples) }
        #expect(await whisper.ranges == [0..<10_400, 0..<22_400])

        let short = session(whisper, FakeCleaner())
        await #expect(throws: FakeFailure.self) { try await short.finish(Self.short.samples) }
        #expect(await whisper.ranges.count == 3)  // the whole recording had already failed
    }

    @Test func cuttingDisabledMakesOneTranscription() async throws {
        let whisper = FakeTranscriber()
        let session = session(whisper, FakeCleaner(), cutting: false)
        await session.ingest(Self.threeBlocks.samples)
        let result = try await session.finish(Self.threeBlocks.samples)
        #expect(await whisper.ranges == [0..<35_200])
        #expect(result.blocks == 1)
    }

    @Test func blocksIsOneOnlyForASingleWholeTranscription() async throws {
        let audio = FakeAudio([.speech(0.6), .pause(0.4)]).samples
        let cut = session(FakeTranscriber(), FakeCleaner())
        await cut.ingest(audio)
        #expect(try await cut.finish(audio).blocks == 2)

        let silent = session(FakeTranscriber(), FakeCleaner())
        let result = try await silent.finish(FakeAudio([.pause(0.4)]).samples)
        #expect(result.blocks == 0 && result.text.isEmpty && result.cleanupMs == nil)
    }

    @Test func lateIngestDoesNothing() async throws {
        let whisper = FakeTranscriber()
        let finished = session(whisper, FakeCleaner())
        _ = try await finished.finish(Self.short.samples)
        await finished.ingest(Self.threeBlocks.samples)
        let cancelled = session(whisper, FakeCleaner())
        await cancelled.cancel()
        await cancelled.ingest(Self.threeBlocks.samples)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await whisper.ranges == [0..<6_400])
    }

    // MARK: - Slow GPU

    @Test func slowFirstBlockStopsWorkingAhead() async throws {
        let whisper = FakeTranscriber { _, range in FakeTranscriber.heard(range, took: .milliseconds(1_401)) }
        let cleaner = FakeCleaner()
        let session = session(whisper, cleaner, samples: Self.samples)
        await session.ingest(Self.threeBlocks.samples)
        let result = try await session.finish(Self.threeBlocks.samples)
        // The second block was already cut, so it joins the remainder.
        #expect(await whisper.ranges == [0..<10_400, 10_400..<35_200])
        #expect(await cleaner.transcripts == [heard(0..<10_400, 10_400..<35_200)])
        #expect(result.slow && result.blocks == 2 && result.transcribeMs == 2_802 && result.outcome == .done)
    }

    @Test func speedIsJudgedOnFirstTranscribedPieceOnly() async throws {
        // The first block is silent; only the second transcription is slow.
        let audio = FakeAudio([.pause(1.1), .speech(0.6), .pause(0.2), .speech(0.6)]).samples
        for slowCall in [0, 1] {
            let whisper = FakeTranscriber { call, range in
                FakeTranscriber.heard(range, took: .milliseconds(call == slowCall ? 5_000 : 700))
            }
            let session = session(whisper, FakeCleaner(), samples: Self.samples)
            await session.ingest(audio)
            #expect(try await session.finish(audio).slow == (slowCall == 0))
            #expect(await whisper.ranges.first?.lowerBound != 0)
        }
    }

    @Test(arguments: [(1.0, CleanupOutcome.slow), (1_000, .done), (nil, .done)] as [(Double?, CleanupOutcome)])
    func slowAndTooLongSkipsCleanup(speed: Double?, expected: CleanupOutcome) async throws {
        let whisper = FakeTranscriber { _, range in FakeTranscriber.heard(range, took: .seconds(9)) }
        let cleaner = FakeCleaner()
        // About 5 tokens to write.
        let session = session(whisper, cleaner, samples: Self.samples, speed: speed, slowBudget: .seconds(3))
        let result = try await session.finish(Self.short.samples)
        #expect(result.outcome == expected)
        #expect(await cleaner.calls.count == (expected == .slow ? 0 : 1))
        #expect((result.text == result.rawText) == (expected == .slow))
        #expect((result.cleanupMs == nil) == (expected == .slow))
        if let call = await cleaner.calls.first { #expect(call.timeout <= 3) }
    }

    // MARK: - Cleanup

    @Test func offAndShortSkipCleanup() async throws {
        let cleaner = FakeCleaner()
        let off = session(FakeTranscriber(), cleaner, level: .off)
        await off.ingest(Self.twoBlocks.samples)
        let raw = try await off.finish(Self.twoBlocks.samples)
        #expect(raw.outcome == .off && raw.blocks == 2 && raw.cleanupMs == nil)

        let short = session(FakeTranscriber(texts: ["olá", "Ana"]), cleaner)
        await short.ingest(Self.twoBlocks.samples)
        let result = try await short.finish(Self.twoBlocks.samples)
        #expect(result.outcome == .short && result.text == "olá Ana")
        #expect(await cleaner.calls.isEmpty)
    }

    @Test func correctionAcrossBlocksIsCleanedTogether() async throws {
        let gate = Gate()
        let whisper = FakeTranscriber(texts: ["marca para terça", "não, espera, quarta"])
        let cleaner = FakeCleaner { call, _ in
            if call == 0 { await gate.pass() }
            return CleanerReply(text: call == 0 ? "Marca para terça." : "Marca para quarta.", tokensPerSecond: 40)
        }
        let session = session(whisper, cleaner)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForStarted(1)
        async let result = session.finish(Self.twoBlocks.samples)
        try await whisper.waitForFinished(2)
        await gate.open()
        #expect(try await result.text == "Marca para quarta.")
        #expect(try await result.outcome == .done)
        #expect(try await result.tokensPerSecond == 40)
        #expect(await cleaner.transcripts == ["marca para terça", "marca para terça não, espera, quarta"])
    }

    @Test func lateBackgroundReplyDoesNotReplaceMergedText() async throws {
        let gate = Gate()
        let whisper = FakeTranscriber(texts: ["marca para terça", "não, espera, quarta", "de manhã cedo"])
        let cleaner = FakeCleaner(holding: gate, onlyCall: 0)
        let session = session(whisper, cleaner, limit: Self.reachable)
        await session.ingest(Array(Self.threeBlocks.samples.prefix(12_000)))
        try await cleaner.waitForStarted(1)
        await session.ingest(Array(Self.threeBlocks.samples.dropFirst(12_000)))
        try await cleaner.waitForStarted(2)  // the first one hit its limit, though it is still running
        await gate.open()
        try await cleaner.waitForFinished(2)
        let result = try await session.finish(Self.threeBlocks.samples)
        #expect(result.text == "C(marca para terça não, espera, quarta) C(de manhã cedo)")
        #expect(result.outcome == .done)
    }

    @Test(arguments: [true, false]) func failedBackgroundCleanupJoinsFinalRequest(byTimeout: Bool) async throws {
        let gate = Gate()
        let cleaner = FakeCleaner { call, transcript in
            if call == 0 {
                guard byTimeout else { throw FakeFailure() }
                await gate.pass()
            }
            return FakeCleaner.cleaned(transcript)
        }
        let session = session(FakeTranscriber(), cleaner, limit: Self.reachable)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForStarted(1)
        let result = try await session.finish(Self.twoBlocks.samples)
        #expect(await cleaner.transcripts == [heard(0..<10_400), heard(0..<10_400, 10_400..<22_400)])
        #expect(result.text == "C(\(heard(0..<10_400, 10_400..<22_400)))" && result.outcome == .done)
        await gate.open()
    }

    @Test func budgetTimeoutReturnsRawFromStuckCleaner() async throws {
        let gate = Gate()  // ignores cancellation
        let cleaner = FakeCleaner(holding: gate)
        let session = session(FakeTranscriber(), cleaner, budget: Self.reachable)
        let result = try await session.finish(Self.short.samples)
        #expect(result.outcome == .timedOut && result.text == result.rawText)
        #expect(try #require(result.cleanupMs) < 20_000)
        await gate.open()
    }

    @Test func budgetIsShared() async throws {
        let gate = Gate()
        let cleaner = FakeCleaner(holding: gate)
        let session = session(FakeTranscriber(), cleaner, budget: .milliseconds(200))
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForStarted(1)
        let released = ContinuousClock.now
        let result = try await session.finish(Self.twoBlocks.samples)
        // Well under the 20 s that a cleanup may take while the user speaks.
        #expect(ContinuousClock.now - released < .seconds(5))
        #expect(result.outcome == .timedOut && result.text == result.rawText)
        #expect(await cleaner.calls.count == 1)  // nothing was left for a second request
        await gate.open()
    }

    @Test func finalCleanupGetsWhatRemainsOfTheBudget() async throws {
        let gate = Gate()
        let whisper = FakeTranscriber()
        let cleaner = FakeCleaner(holding: gate, onlyCall: 0)
        let session = session(whisper, cleaner, budget: .seconds(10))
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForStarted(1)
        async let result = session.finish(Self.twoBlocks.samples)
        try await whisper.waitForFinished(2)
        try await Task.sleep(for: .seconds(1))
        await gate.open()
        #expect(try await result.outcome == .done)
        #expect(try #require(try await result.cleanupMs) >= 1_000)
        let timeout = try #require(await cleaner.calls.last?.timeout)
        #expect(timeout > 0 && timeout < 9.9)
    }

    @Test func partlyCleanedKeepsCleanedPieces() async throws {
        let gate = Gate()
        let cleaner = FakeCleaner(holding: gate, onlyCall: 1)
        let session = session(FakeTranscriber(), cleaner, budget: Self.reachable)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForFinished(1)
        let result = try await session.finish(Self.twoBlocks.samples)
        #expect(result.text == "C(\(heard(0..<10_400))) \(heard(10_400..<22_400))")
        #expect(result.outcome == .timedOut)
        await gate.open()
    }

    @Test func ollamaQuittingMidwayPastesRaw() async throws {
        let cleaner = FakeCleaner { call, transcript in
            if call > 0 { throw FakeFailure() }
            return FakeCleaner.cleaned(transcript)
        }
        let session = session(FakeTranscriber(), cleaner)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForFinished(1)
        let result = try await session.finish(Self.twoBlocks.samples)
        #expect(result.text == "C(\(heard(0..<10_400))) \(heard(10_400..<22_400))")
        #expect(result.outcome == .offline)
    }

    @Test func unloadedModelTimesOutAndKeepsLoading() async throws {
        let gate = Gate()
        let cleaner = FakeCleaner(loading: { await gate.pass() })
        let session = session(FakeTranscriber(), cleaner, budget: Self.reachable)
        let result = try await session.finish(Self.short.samples)
        #expect(result.outcome == .timedOut && result.cleanupMs == nil && result.loadWaitMs > 0)
        await gate.open()
        try await eventually { await cleaner.loadsFinished == 1 }
        #expect(await cleaner.calls.isEmpty)
        #expect(await cleaner.loadCancelled == false)
    }

    @Test func rejectedPieceUsesRawForThatPieceOnly() async throws {
        let cleaner = FakeCleaner { call, transcript in
            call == 0 ? CleanerReply(text: " ", tokensPerSecond: nil) : FakeCleaner.cleaned(transcript)
        }
        let session = session(FakeTranscriber(), cleaner)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForFinished(1)
        let result = try await session.finish(Self.twoBlocks.samples)
        #expect(result.text == "\(heard(0..<10_400)) C(\(heard(10_400..<22_400)))")
        #expect(result.outcome == .rejected)
    }

    @Test(arguments: [OllamaError.truncated, .emptyResponse])
    func unusableReplyIsRejectedNotOffline(error: OllamaError) async throws {
        let session = session(FakeTranscriber(), FakeCleaner { _, _ in throw error })
        let result = try await session.finish(Self.short.samples)
        #expect(result.outcome == .rejected && result.text == result.rawText)
    }

    @Test func cleanupUsesThePromptReadAhead() async throws {
        let cleaner = FakeCleaner()
        let request = SessionRequest(
            language: "pt", whisperModel: "w", dictionary: .empty, level: .medium, ollamaModel: "m",
            context: .empty, samples: [], allowCutting: true, recentTokensPerSecond: nil)
        let session = DictationSession(
            request: request, transcriber: FakeTranscriber(), cleaner: cleaner, readiness: ModelReadiness(cleaner: cleaner))
        _ = try await session.finish(Self.short.samples)
        #expect(await cleaner.calls.map(\.system) == [request.systemPrompt])
    }

    /// Given nearby text, the model repeats it in its answer.
    @Test func modelNeverSeesTextOutsideTheTranscript() async throws {
        let cleaner = FakeCleaner()
        let session = session(FakeTranscriber(), cleaner, before: "Texto que já lá estava.")
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForFinished(1)
        _ = try await session.finish(Self.twoBlocks.samples)
        #expect(await cleaner.calls.map(\.user) == [
            "<transcript>\(heard(0..<10_400))</transcript>", "<transcript>\(heard(10_400..<22_400))</transcript>",
        ])
    }

    @Test func cleanedTextContinuesTheSentenceBeforeIt() async throws {
        let cleaner = FakeCleaner { call, _ in
            CleanerReply(text: call == 0 ? "Que combina mais" : "Com o chão.", tokensPerSecond: nil)
        }
        let transcriber = FakeTranscriber(texts: ["que combina mais", "com o chão"])
        let session = session(transcriber, cleaner, before: "Pinta de azul,")
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForFinished(1)
        let result = try await session.finish(Self.twoBlocks.samples)
        #expect(result.text == "que combina mais com o chão.")
    }

    // MARK: - Cancelling and mixing

    @Test(arguments: [false, true]) func cancelStopsWork(whileFinishing: Bool) async throws {
        let gate = Gate()  // whisper ignores cancellation
        let whisper = FakeTranscriber { _, range in
            await gate.pass()
            return FakeTranscriber.heard(range)
        }
        let cleaner = FakeCleaner()
        let session = session(whisper, cleaner)
        await session.ingest(Self.threeBlocks.samples)
        try await whisper.waitForStarted(1)
        let finishing = whileFinishing ? Task { try await session.finish(Self.threeBlocks.samples) } : nil
        try await Task.sleep(for: .milliseconds(whileFinishing ? 50 : 0))
        await session.cancel()
        if let finishing { await #expect(throws: CancellationError.self) { try await finishing.value } }
        await #expect(throws: CancellationError.self) { try await session.finish(Self.threeBlocks.samples) }
        await gate.open()
        try await whisper.waitForFinished(1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await whisper.ranges.count == 1)
        #expect(await cleaner.calls.isEmpty)
    }

    @Test func twoSessionsDoNotMix() async throws {
        let (whisper, cleaner) = (FakeTranscriber(), FakeCleaner())
        let other = FakeAudio([.speech(0.6), .pause(0.2), .speech(0.6)], origin: 1_000_000).samples
        let (first, second) = (session(whisper, cleaner), session(whisper, cleaner))
        await first.ingest(Self.twoBlocks.samples)
        async let firstResult = first.finish(Self.twoBlocks.samples)
        await second.ingest(other)
        async let secondResult = second.finish(other)
        #expect(try await firstResult.rawText == heard(0..<10_400, 10_400..<22_400))
        #expect(try await secondResult.rawText == heard(1_000_000..<1_010_400, 1_010_400..<1_022_400))
        #expect(try await uncleaned(firstResult.text) == firstResult.rawText)
        #expect(try await uncleaned(secondResult.text) == secondResult.rawText)
    }

    /// Undoes `FakeCleaner.cleaned`.
    private func uncleaned(_ text: String) -> String {
        text.replacingOccurrences(of: "C(", with: "").replacingOccurrences(of: ")", with: "")
    }
}
