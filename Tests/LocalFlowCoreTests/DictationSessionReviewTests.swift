import Foundation
import Testing
@testable import LocalFlowCore

/// What cutting must not break, compared with handling the dictation in one go.
extension DictationSessionTests {
    @Test(arguments: [
        ["marca para terça, não, espera", "quarta às dez"],
        ["primeiro ponto aqui, novo parágrafo", "segundo ponto aqui"],
        ["primeiro ponto aqui", "nova linha, segundo ponto aqui"],
    ])
    func phraseThatNeedsBothSidesIsCleanedTogether(texts: [String]) async throws {
        let cleaner = FakeCleaner()
        let session = session(FakeTranscriber(texts: texts), cleaner)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForFinished(1)
        _ = try await session.finish(Self.twoBlocks.samples)
        #expect(await cleaner.transcripts.last == texts.joined(separator: " "))
    }

    @Test func quietEndingAfterACutIsTranscribed() async throws {
        // Too short to be cut again: the cutter takes it for a pause.
        let audio = FakeAudio([.speech(0.6), .pause(0.2)]).samples + tone(rms: 0.0035, seconds: 0.3)
        let whisper = FakeTranscriber(texts: ["um dois três", "quatro"])
        let session = session(whisper, FakeCleaner(), level: .off)
        await session.ingest(audio)
        #expect(try await session.finish(audio).text == "um dois três quatro")
    }

    @Test func thanksHeardInFaintNoiseIsDropped() async throws {
        let audio = FakeAudio([.speech(0.6), .pause(0.4)]).samples + tone(rms: 0.006, seconds: 0.4)
        let whisper = FakeTranscriber(texts: ["um dois três", "Obrigado."])
        let session = session(whisper, FakeCleaner(), level: .off)
        await session.ingest(audio)
        #expect(try await session.finish(audio).text == "um dois três")
    }

    @Test func speedIsNotJudgedDuringAnotherCleanup() async throws {
        let gate = Gate()
        let cleaner = FakeCleaner(holding: gate, onlyCall: 0)
        let readiness = ModelReadiness(cleaner: cleaner)
        let first = session(FakeTranscriber(), cleaner, readiness: readiness)
        async let firstResult = first.finish(Self.short.samples)
        try await cleaner.waitForStarted(1)
        let second = session(slowWhisper(), cleaner, samples: Self.samples, readiness: readiness)
        let result = try await second.finish(Self.short.samples)
        #expect(!result.slow && result.blocks == 1)
        await gate.open()
        _ = try await firstResult
        let third = session(slowWhisper(), cleaner, samples: Self.samples, readiness: readiness)
        #expect(try await third.finish(Self.short.samples).slow)
    }

    @Test func speedIsNotJudgedWhileTheModelLoads() async throws {
        let gate = Gate()
        let cleaner = FakeCleaner(loading: { await gate.pass() })
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "m")
        let session = session(slowWhisper(), cleaner, samples: Self.samples, budget: .milliseconds(100), readiness: readiness)
        #expect(try await session.finish(Self.short.samples).slow == false)
        await gate.open()
    }

    @Test func ollamaStartedWhileSpeakingIsUsed() async throws {
        let ollama = StartsLate()
        let cleaner = FakeCleaner(loading: { try await ollama.connect() })
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "m")
        #expect(await readiness.wait(model: "m", until: .now + .seconds(20)) == .offline)
        await ollama.start()
        let session = session(FakeTranscriber(), cleaner, readiness: readiness)
        #expect(try await session.finish(Self.short.samples).outcome == .done)
    }

    @Test func earlierTextRepeatedByTheModelIsRemoved() async throws {
        let texts = ["um dois três quatro cinco seis", "sete oito nove dez"]
        let cleaner = FakeCleaner { call, transcript in
            CleanerReply(
                text: call == 0 ? "Um, dois, três, quatro, cinco, seis." : "Três, quatro, cinco, seis. Sete, oito, nove, dez.",
                tokensPerSecond: nil)
        }
        let session = session(FakeTranscriber(texts: texts), cleaner)
        await session.ingest(Self.twoBlocks.samples)
        try await cleaner.waitForFinished(1)
        let result = try await session.finish(Self.twoBlocks.samples)
        #expect(result.text == "Um, dois, três, quatro, cinco, seis. Sete, oito, nove, dez.")
        #expect(result.outcome == .done)
    }

    private func tone(rms: Double, seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { Float(rms * 2.0.squareRoot() * sin(Double($0) * 0.9)) }
    }

    private func slowWhisper() -> FakeTranscriber {
        FakeTranscriber { _, range in FakeTranscriber.heard(range, took: .milliseconds(1_401)) }
    }
}

private actor StartsLate {
    private var isRunning = false
    func start() { isRunning = true }
    func connect() throws { if !isRunning { throw FakeFailure() } }
}
