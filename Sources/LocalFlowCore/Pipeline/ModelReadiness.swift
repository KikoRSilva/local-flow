/// Owns the single in-flight load of the cleanup model, and knows when that model is at work.
package actor ModelReadiness {
    package enum State: Equatable, Sendable { case ready, timedOut, offline }

    private struct Load {
        let task: Task<State, Never>
        let isFinished: Bool
    }

    /// Compare two of these to learn whether the model used the GPU in between.
    package struct GPUUse: Equatable, Sendable {
        fileprivate(set) var running = 0
        fileprivate(set) var started = 0

        package var isBusy: Bool { running > 0 }
    }

    package private(set) var gpuUse = GPUUse()

    private let cleaner: any Cleaner
    /// The latest load of each model. Finished ones only tell `wait` how they ended.
    private var loads: [String: Load] = [:]
    private var lastStarted: Task<State, Never>?

    package init(cleaner: any Cleaner) {
        self.cleaner = cleaner
    }

    /// Starts loading `model`, or joins the load already under way. A finished load is
    /// never reused, because the server may have unloaded the model since.
    /// `system` is the prompt later cleanups will use, read ahead to save time.
    package func prepare(model: String, system: String? = nil) {
        if let load = loads[model], !load.isFinished { return }
        _ = startLoad(of: model, system: system)
    }

    /// Runs `work`, which uses the model, and counts it until it really ends.
    package func tracking<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
        gpuUse.running += 1
        gpuUse.started += 1
        defer { gpuUse.running -= 1 }
        return try await work()
    }

    /// Waits for the latest load of `model`, starting one if there has been none.
    /// Returns `.timedOut` at the deadline, or at once if the caller is cancelled; the load goes on.
    package func wait(model: String, until deadline: ContinuousClock.Instant) async -> State {
        let load = loads[model]?.task ?? startLoad(of: model, system: nil)
        // A task group would wait for the load even after the deadline, so race through a stream.
        let (results, continuation) = AsyncStream.makeStream(of: State.self)
        Task { continuation.yield(await load.value) }
        let timer = Task {
            // Throws only when cancelled below, after the race is decided.
            try? await Task.sleep(until: deadline, clock: .continuous)
            continuation.yield(.timedOut)
        }
        defer { timer.cancel() }
        for await state in results { return state }
        return .timedOut
    }

    /// Unstructured, so no caller's cancellation reaches the load. Loads run one at a time.
    private func startLoad(of model: String, system: String?) -> Task<State, Never> {
        let previous = lastStarted
        let task = Task { () -> State in
            _ = await previous?.value
            let state = await runLoad(of: model, system: system)
            if let load = loads[model] {
                loads[model] = Load(task: load.task, isFinished: true)
            }
            return state
        }
        loads[model] = Load(task: task, isFinished: false)
        lastStarted = task
        return task
    }

    private func runLoad(of model: String, system: String?) async -> State {
        do {
            try await tracking { [cleaner] in try await cleaner.load(model: model, system: system) }
            return .ready
        } catch {
            Log.app.error("Could not load the cleanup model: \(error.localizedDescription, privacy: .public)")
            return .offline
        }
    }
}
