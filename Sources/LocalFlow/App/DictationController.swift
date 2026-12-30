import AppKit
import AVFoundation
import Foundation
import LocalFlowCore

/// One dictation in progress. Each one keeps its own, so an earlier dictation that is
/// still being processed never mixes with a newer one.
private struct LiveDictation {
    let session: DictationSession
    let request: SessionRequest
    let audio: AsyncStream<[Float]>.Continuation
    /// Passes recorded audio to the session in order; ends once `audio` is finished and drained.
    let feed: Task<Void, Never>
}

/// Orchestrates hotkey → record → dictation session (whisper, optional LLM cleanup) → paste.
@MainActor
final class DictationController {
    enum Status: Equatable {
        case starting
        case needsPermissions(String)
        case downloadingModel(String)
        case loadingModel
        case ready
        case failed(String)

        var title: String {
            switch self {
            case .starting: return "Starting…"
            case .needsPermissions(let what): return "Needs permission: \(what)"
            case .downloadingModel(let name): return "Downloading \(name)…"
            case .loadingModel: return "Loading model…"
            case .ready: return "Ready"
            case .failed(let message): return "Error: \(message)"
            }
        }
    }

    private(set) var settings: Settings
    private(set) var status: Status = .starting { didSet { onChange?() } }
    private(set) var cleanupAvailable = false { didSet { onChange?() } }
    private(set) var lastTranscript: String?
    var onChange: (() -> Void)?

    private let recorder = AudioRecorder()
    private let whisper = WhisperEngine()
    private let cleaner: any Cleaner
    private let readiness: ModelReadiness
    private let panel = StatusPanel()
    private lazy var tap = EventTap { [weak self] type, event in
        self?.handle(type, event) ?? false
    }

    private var state: DictationState = .idle
    private var timer: DispatchWorkItem?
    private var live: LiveDictation?
    private var speed = SpeedMemory()
    /// Dictations released but not finished yet.
    private var processing = 0
    private var modelLoaded = false

    init() {
        settings = SettingsStore.load()
        let ollama = OllamaClient()
        cleaner = ollama
        readiness = ModelReadiness(cleaner: ollama)
        recorder.onLevel = { [weak self] level in
            MainActor.assumeIsolated { self?.panel.model.level = level }
        }
    }

    // MARK: - Lifecycle

    func boot() {
        requestPermissions()
        startTapWhenPermitted()
        Task { await loadModel() }
        Task { await prepareCleanup() }
        Task { await seedSpeed() }
    }

    func shutdown() {
        whisper.shutdown()
    }

    func update(_ newSettings: Settings) {
        let previous = settings
        settings = newSettings
        SettingsStore.save(newSettings)
        onChange?()
        if previous.model != newSettings.model {
            Task { await loadModel() }
        }
        if previous.ollamaModel != newSettings.ollamaModel
            || (previous.cleanup == .off && newSettings.cleanup != .off) {
            Task { await prepareCleanup() }
        }
    }

    func pasteLastTranscript() {
        guard let lastTranscript else { return }
        Paster.paste(lastTranscript)
    }

    private func requestPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            if !granted { Log.app.error("Microphone access denied") }
        }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
    }

    private func startTapWhenPermitted() {
        if tap.start() {
            if case .needsPermissions = status { status = modelLoaded ? .ready : .loadingModel }
            return
        }
        status = .needsPermissions("Accessibility + Input Monitoring")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startTapWhenPermitted() }
    }

    private func loadModel() async {
        let model = settings.model
        modelLoaded = false
        do {
            if !ModelManager.isDownloaded(model) { status = .downloadingModel(model.title) }
            let url = try await ModelManager.ensure(model)
            status = .loadingModel
            try await whisper.load(modelPath: url.path)
            guard model == settings.model else { return } // superseded by a newer choice
            modelLoaded = true
            if tap.isRunning { status = .ready }
            Log.app.info("Loaded \(model.rawValue, privacy: .public)")
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// Loads the cleanup model ahead of use and records whether Ollama is reachable.
    private func prepareCleanup() async {
        guard settings.cleanup != .off else { return }
        let model = settings.ollamaModel
        await readiness.prepare(model: model)
        let state = await readiness.wait(model: model, until: .now + Self.loadWait)
        guard model == settings.ollamaModel else { return } // superseded by a newer choice
        cleanupAvailable = state == .ready
        if state != .ready { Log.pipeline.error("Cleanup model not ready: \(String(describing: state), privacy: .public)") }
    }

    /// Learns this Mac's normal speed from past dictations, off the main thread.
    private func seedSpeed() async {
        let past = await Task.detached(priority: .utility) {
            SpeedJudge.samples(
                from: HistoryStore.recent(limit: SpeedMemory.maxSamples), defaultModel: Settings().model.rawValue)
        }.value
        speed = speed.seeded(with: past)
    }

    // MARK: - Hotkey

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        // Pasting an earlier dictation must not look like a key pressed during this one.
        guard !Paster.isOwnEvent(event) else { return false }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .flagsChanged where settings.hotkey.keyCodes.contains(keyCode):
            let now = ProcessInfo.processInfo.systemUptime
            dispatch(settings.hotkey.isDown(event.flags) ? .hotkeyDown(now) : .hotkeyUp(now))
            return true
        case .keyDown where state.isActive:
            if keyCode == KeyCode.escape {
                dispatch(.escape)
                return true
            }
            if keyCode == KeyCode.space && state.isHolding {
                dispatch(.space)
                return true
            }
            if state.isHolding { dispatch(.otherKey) }
            return false
        default:
            return false
        }
    }

    private func dispatch(_ event: DictationEvent) {
        let transition = DictationMachine.reduce(state, event)
        guard transition.state != state || !transition.effects.isEmpty else { return }
        state = transition.state
        transition.effects.forEach(perform)
    }

    private func perform(_ effect: DictationEffect) {
        switch effect {
        case .start:
            startRecording()
        case .lock:
            cancelTimer()
            Sound.lock.play(enabled: settings.sounds)
            panel.show(.locked)
            schedule(after: DictationMachine.maxDuration) { $0.dispatch(.maxDuration) }
        case .armDoubleTapTimer:
            schedule(after: DictationMachine.doubleTapWindow) { $0.dispatch(.doubleTapTimeout) }
        case .finish:
            cancelTimer()
            let released = Date()
            let recording = recorder.stop()
            Sound.stop.play(enabled: settings.sounds)
            guard let dictation = live else {
                panel.show(.hidden)
                return
            }
            live = nil
            dictation.audio.finish()
            panel.show(.transcribing)
            Task { await process(recording, of: dictation, released: released) }
        case .cancel:
            cancelTimer()
            _ = recorder.stop()
            discardLive()
            panel.show(.hidden)
        }
    }

    private func startRecording() {
        guard modelLoaded else {
            state = .idle
            panel.flash(status.title)
            return
        }
        let dictation = makeDictation(context: AXContextReader.capture())
        live = dictation
        do {
            let microphone = MicrophoneFinder.device(preferHeadset: settings.useHeadsetMicrophone)
            try recorder.start(from: microphone) { [audio = dictation.audio] in audio.yield($0) }
        } catch {
            discardLive()
            state = .idle
            Sound.error.play(enabled: settings.sounds)
            panel.flash(error.localizedDescription)
            return
        }
        if settings.cleanup != .off {
            let request = dictation.request
            Task { [readiness] in
                await readiness.prepare(model: request.ollamaModel, system: request.systemPrompt)
            }
        }
        Sound.start.play(enabled: settings.sounds)
        panel.model.level = 0
        panel.show(.recording)
        schedule(after: DictationMachine.maxDuration) { $0.dispatch(.maxDuration) }
    }

    /// Snapshots the settings, so changing them mid-dictation affects only the next one.
    private func makeDictation(context: TextContext) -> LiveDictation {
        let now = Date()
        let request = SessionRequest(
            language: settings.language, whisperModel: settings.model.rawValue, dictionary: UserDictionary.load(),
            level: settings.cleanup, ollamaModel: settings.ollamaModel, context: context,
            samples: speed.samples, allowCutting: speed.allowCutting(now: now),
            recentTokensPerSecond: speed.recentTokensPerSecond(now: now))
        let session = DictationSession(
            request: request, transcriber: whisper, cleaner: cleaner, readiness: readiness)
        let (stream, audio) = AsyncStream.makeStream(of: [Float].self)
        let feed = Task.detached(priority: .userInitiated) {
            for await samples in stream { await session.ingest(samples) }
        }
        return LiveDictation(session: session, request: request, audio: audio, feed: feed)
    }

    private func discardLive() {
        guard let dictation = live else { return }
        live = nil
        discard(dictation)
    }

    private func discard(_ dictation: LiveDictation) {
        dictation.feed.cancel()
        Task { await dictation.session.cancel() }
    }

    private func schedule(after seconds: TimeInterval, _ action: @escaping (DictationController) -> Void) {
        cancelTimer()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    // MARK: - Pipeline

    private static let minSpeechSeconds = 0.3
    private static let silenceRMS: Float = 0.004
    /// Slightly longer than the load's own 120 s limit, so that its error arrives first.
    private static let loadWait: Duration = .seconds(125)

    private func process(_ recording: [Float], of dictation: LiveDictation, released: Date) async {
        let seconds = Double(recording.count) / AudioRecorder.sampleRate
        guard seconds >= Self.minSpeechSeconds, AudioRecorder.rms(recording) > Self.silenceRMS else {
            discard(dictation)
            flashIfIdle(recording.isEmpty ? "No sound from the microphone" : "No speech detected", seconds: 1.2)
            return
        }

        processing += 1
        defer { processing -= 1 }

        let result: SessionResult
        do {
            await dictation.feed.value
            result = try await dictation.session.finish(recording)
        } catch {
            Log.pipeline.error("Dictation failed: \(error.localizedDescription, privacy: .public)")
            Sound.error.play(enabled: settings.sounds)
            flashIfIdle(error.localizedDescription)
            return
        }
        speed = speed.recording(
            result, audioSeconds: seconds, model: dictation.request.whisperModel, now: Date())
        updateAvailability(result.outcome)
        guard !result.text.isEmpty else {
            flashIfIdle("No speech detected", seconds: 1.2)
            return
        }

        let finalText = deliver(result, request: dictation.request)
        // Text spoken into a password field must not be stored.
        guard !dictation.request.context.isSecureField else { return }
        record(result, finalText: finalText, request: dictation.request, seconds: seconds, released: released)
    }

    private func updateAvailability(_ outcome: CleanupOutcome) {
        switch outcome {
        case .done: cleanupAvailable = true
        case .offline: cleanupAvailable = false
        case .short, .slow, .timedOut, .rejected, .off: break
        }
    }

    /// Pastes the text once and returns it as pasted.
    private func deliver(_ result: SessionResult, request: SessionRequest) -> String {
        let context = request.context
        let finalText = TextPostProcessor.join(request.dictionary.apply(to: result.text), after: context.beforeText)
        if context.isSecureField {
            flashIfIdle("Secure field: not pasting")
        } else {
            Paster.paste(finalText)
            switch result.outcome {
            case .slow, .timedOut, .rejected, .offline: flashIfIdle("Pasted without cleanup", seconds: 1.5)
            case .done, .short, .off: hideIfIdle()
            }
        }
        lastTranscript = finalText.trimmingCharacters(in: .whitespaces)
        return finalText
    }

    /// A dictation that finishes while a newer one is recording must not take over its pill.
    private func flashIfIdle(_ message: String, seconds: TimeInterval = 2.5) {
        guard live == nil else { return }
        panel.flash(message, seconds: seconds)
    }

    /// Keeps "Transcribing" up while another released dictation is still being processed.
    private func hideIfIdle() {
        guard live == nil else { return }
        panel.show(processing > 1 ? .transcribing : .hidden)
    }

    private func record(
        _ result: SessionResult, finalText: String, request: SessionRequest, seconds: Double, released: Date
    ) {
        let entry = HistoryEntry(
            date: released, app: request.context.appName, bundleID: request.context.bundleID,
            rawText: result.rawText, finalText: finalText, audioSeconds: seconds,
            transcribeMs: result.transcribeMs, cleanupMs: result.cleanupMs,
            totalMs: Int(Date().timeIntervalSince(released) * 1000),
            whisperModel: request.whisperModel, blocks: result.blocks, loadWaitMs: result.loadWaitMs,
            tokensPerSecond: result.tokensPerSecond, slow: result.slow, cleanupOutcome: result.outcome)
        Log.pipeline.info(
            "Dictation \(seconds, format: .fixed(precision: 1))s audio, \(result.blocks) blocks → whisper \(entry.transcribeMs)ms, cleanup \(entry.cleanupMs ?? 0)ms (\(result.outcome.rawValue, privacy: .public)), total \(entry.totalMs)ms")
        HistoryStore.append(entry)
    }
}
