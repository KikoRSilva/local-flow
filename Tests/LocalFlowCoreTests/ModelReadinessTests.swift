import Foundation
import Testing
@testable import LocalFlowCore

private struct ReadinessLoadFailure: Error {}

/// Records loads; can hold them until released, deaf to cancellation, or fail the first ones.
private actor ReadinessFakeCleaner: Cleaner {
    private(set) var started: [String] = []
    private(set) var systems: [String?] = []
    private(set) var finished: [String] = []
    private(set) var sawCancellation = false
    private var held: Set<String>
    private var failuresLeft: Int
    private var parked: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    init(holding held: Set<String> = [], failures: Int = 0) {
        self.held = held
        failuresLeft = failures
    }

    func load(model: String, system: String?) async throws {
        started.append(model)
        systems.append(system)
        startWaiters.forEach { $0.resume() }
        startWaiters = []
        if held.contains(model) {
            await withCheckedContinuation { parked[model, default: []].append($0) }
        }
        sawCancellation = sawCancellation || Task.isCancelled
        finished.append(model)
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw ReadinessLoadFailure()
        }
    }

    func clean(model: String, system: String, user: String, timeout: TimeInterval) async throws -> CleanerReply {
        CleanerReply(text: user, tokensPerSecond: nil)
    }

    func release(_ model: String) {
        held.remove(model)
        parked.removeValue(forKey: model)?.forEach { $0.resume() }
    }

    func waitForFirstLoad() async {
        guard started.isEmpty else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct ModelReadinessTests {
    private func soon(_ duration: Duration = .seconds(20)) -> ContinuousClock.Instant { .now + duration }

    @Test func loadSurvivesTimedOutWaiter() async {
        let cleaner = ReadinessFakeCleaner(holding: ["a"])
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "a")
        #expect(await readiness.wait(model: "a", until: soon(.milliseconds(20))) == .timedOut)
        await cleaner.release("a")
        #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        #expect(await cleaner.started == ["a"])
        #expect(await cleaner.sawCancellation == false)
    }

    @Test func preparePassesTheSystemPrompt() async {
        let cleaner = ReadinessFakeCleaner()
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "a", system: "S")
        #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        #expect(await cleaner.systems == ["S"])
    }

    @Test func waitReturnsAtItsDeadline() async {
        let cleaner = ReadinessFakeCleaner(holding: ["a"])
        let readiness = ModelReadiness(cleaner: cleaner)
        let start = ContinuousClock.now
        #expect(await readiness.wait(model: "a", until: start + .milliseconds(100)) == .timedOut)
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(100) && elapsed < .seconds(5))
        await cleaner.release("a")
    }

    @Test func cancelledWaiterReturnsAndLoadContinues() async {
        let cleaner = ReadinessFakeCleaner(holding: ["a"])
        let readiness = ModelReadiness(cleaner: cleaner)
        let deadline = soon()
        // This waiter is also the one that starts the load.
        let waiter = Task { await readiness.wait(model: "a", until: deadline) }
        await cleaner.waitForFirstLoad()
        waiter.cancel()
        #expect(await waiter.value == .timedOut)
        #expect(ContinuousClock.now < deadline)
        await cleaner.release("a")
        #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        #expect(await cleaner.started == ["a"])
        #expect(await cleaner.sawCancellation == false)
    }

    @Test func concurrentPreparesShareOneLoad() async {
        let cleaner = ReadinessFakeCleaner(holding: ["a"])
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "a")
        await cleaner.waitForFirstLoad()
        await readiness.prepare(model: "a")
        await cleaner.release("a")
        #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        #expect(await cleaner.started == ["a"])
    }

    @Test func failedLoadIsOfflineThenRetries() async {
        let cleaner = ReadinessFakeCleaner(failures: 1)
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "a")
        #expect(await readiness.wait(model: "a", until: soon()) == .offline)
        // Waiting again reports the same load; only prepare tries again.
        #expect(await readiness.wait(model: "a", until: soon()) == .offline)
        await readiness.prepare(model: "a")
        #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        #expect(await cleaner.started == ["a", "a"])
    }

    @Test func prepareAfterFinishedLoadChecksAgain() async {
        let cleaner = ReadinessFakeCleaner()
        let readiness = ModelReadiness(cleaner: cleaner)
        for _ in 0..<2 {
            await readiness.prepare(model: "a")
            #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        }
        #expect(await cleaner.started == ["a", "a"])
    }

    @Test func waitStartsAnUnpreparedLoad() async {
        let cleaner = ReadinessFakeCleaner()
        let readiness = ModelReadiness(cleaner: cleaner)
        #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        #expect(await cleaner.started == ["a"])
    }

    @Test func switchingModelLoadsTheNewOne() async {
        let cleaner = ReadinessFakeCleaner(holding: ["a", "b"])
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "a")
        await readiness.prepare(model: "b")
        await cleaner.release("a")
        #expect(await readiness.wait(model: "a", until: soon()) == .ready)
        #expect(await readiness.wait(model: "b", until: soon(.milliseconds(20))) == .timedOut)
        await cleaner.release("b")
        #expect(await readiness.wait(model: "b", until: soon()) == .ready)
        #expect(await cleaner.finished == ["a", "b"])
    }

    @Test func onlyOneLoadIsInFlight() async {
        let cleaner = ReadinessFakeCleaner(holding: ["a"])
        let readiness = ModelReadiness(cleaner: cleaner)
        await readiness.prepare(model: "a")
        await readiness.prepare(model: "b")
        #expect(await readiness.wait(model: "b", until: soon(.milliseconds(50))) == .timedOut)
        #expect(await cleaner.started == ["a"])
        await cleaner.release("a")
        #expect(await readiness.wait(model: "b", until: soon()) == .ready)
        #expect(await cleaner.started == ["a", "b"])
    }
}
