# Dictation Speed Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Shorten the wait after releasing the hotkey by keeping the cleanup model ready and processing long dictations while the user speaks, with a safe fallback on a slow GPU.

**Architecture:** Logic that needs no microphone, GPU or UI moves to a new `LocalFlowCore` library with tests. One `DictationSession` actor per dictation owns its blocks and results, calling whisper and Ollama through protocols. `DictationController` keeps the hotkey, recording, pasting and pill.

**Tech Stack:** Swift 6.2, Swift Testing, whisper.cpp v1.9.5, Ollama HTTP API. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-23-dictation-speed-design.md`

## Global Constraints

- macOS 26, Command Line Tools only (no Xcode project).
- Everything stays on the Mac. No new text or audio is stored.
- Do not change the whisper model, cleanup model or cleanup prompt wording.
- Text is pasted once, at the end.
- Blocks: at least 15 s of audio, cut at a pause of at least 0.6 s, in the middle of the pause.
- Cleanup budget: 6 s normally, 2.5 s when slow, one per dictation, starting when the last transcription finishes and including model-load wait. Cleanup while speaking: 20 s limit. Model load: 120 s, never cancelled.
- Slow: more than 2x normal. Normal: 25th percentile of the last 50 samples for the same model and band (under 5, 15, 30, 60 s, beyond). Fewer than 10 samples: never slow. A slow dictation disables cutting for 10 minutes.
- Pill text, exactly: `Pasted without cleanup`.
- Return new values instead of mutating inputs; functions under 50 lines; files under 400.
- Work on branch `feat/dictation-speed`. Do not push.

## Review Focus

1. Releasing the key while a block is still being transcribed: no words lost or duplicated. (Task 5)
2. A long silent pause to think: nothing invented, such as "Thank you.", appears in the text. (Task 5)
3. A noisy room with no detectable pause: works as one recording, exactly like today. (Task 2)
4. Ollama quits halfway through a dictation: raw text arrives within the budget. (Task 5)
5. Starting a new dictation while the last one is still being cleaned: both arrive complete, never mixed. (Task 5)

## File Structure

```
Sources/LocalFlowCore/
  Cleanup/   CleanupPrompt, OllamaClient, TextPostProcessor   (moved)
  Context/   AppCategory (moved), TextContext (split from AXContextReader)
  Store/     Stores (moved)
  Pipeline/  PipelineTypes, BlockCutter, PieceList, SpeedJudge, ModelReadiness, DictationSession
Sources/LocalFlow/          everything else, plus Eval/EvalRunner.swift
Tests/LocalFlowCoreTests/   one test file per Pipeline file, plus HistoryTests
scripts/make-eval-clips.sh, Eval/manifest.json
```

Declarations used across targets take the `package` access level. Tests use `@testable import LocalFlowCore`.

---

### Task 1: Core library, tests and history fields

**Files:**
- Modify: `Package.swift`, `.gitignore` (add `Eval/clips/`), `Sources/LocalFlow/Context/AXContextReader.swift`
- Move: files marked "moved" above, with `git mv`
- Test: `Tests/LocalFlowCoreTests/HistoryTests.swift`

**Interfaces:**
- Produces: `enum CleanupOutcome: String, Codable, Sendable { case done, short, slow, timedOut, rejected, offline, off }`
- Produces: `HistoryEntry` with extra optional properties `whisperModel: String?`, `blocks: Int?`, `loadWaitMs: Int?`, `tokensPerSecond: Double?`, `slow: Bool?`, `cleanupOutcome: CleanupOutcome?`
- Produces: `HistoryStore.recent(limit: Int, from url: URL = AppPaths.history) -> [HistoryEntry]`, oldest first, skipping unreadable lines

`totalMs` already means release to paste, so the spec's "time from release to paste" needs no extra field.

- [ ] **Step 1:** Create the branch. Add the `LocalFlowCore` target and `LocalFlowCoreTests`; make `LocalFlow` depend on the library. Move the files and split out `TextContext`. Run `./scripts/build-whisper.sh`, then `swift build`. Expected: builds with no behaviour change.
- [ ] **Step 2: Write failing tests**

```swift
@Test func oldEntryStillLoads() throws {
    // one line holding only the nine v1 fields, cleanupMs absent
    let entry = try #require(HistoryStore.recent(limit: 10, from: v1File).first)
    #expect(entry.whisperModel == nil && entry.cleanupOutcome == nil)
}
@Test func newFieldsRoundTrip() throws   // write then read: all six new fields equal
@Test func recentSkipsBrokenLinesAndKeepsOrder() // lines A, "{broken", B, C; limit 2 -> [B, C]
```

- [ ] **Step 3:** Run `./scripts/test.sh`. Expected: FAIL, missing members.
- [ ] **Step 4:** Implement. Dates stay ISO 8601.
- [ ] **Step 5:** Run `./scripts/test.sh`. Expected: PASS. Commit `refactor: extract LocalFlowCore with tests and richer history`.

### Task 2: Block cutter

**Files:** Create `Pipeline/BlockCutter.swift`; test `BlockCutterTests.swift`

**Interfaces:**
- Produces: `struct BlockCutter: Sendable`, `init(minBlockSeconds: Double = 15, pauseSeconds: Double = 0.6, silenceRMS: Float = 0.004)`
- Produces: `func consuming(_ samples: [Float]) -> (cutter: BlockCutter, blocks: [Range<Int>])`; ranges index the whole recording at 16 kHz
- Produces: `var nextBlockStart: Int`

Analyse 20 ms frames, carrying partial frames between calls. Cut when the current silent run is at least 0.6 s and the block holds at least 15 s; the cut is the midpoint of the run so far.

- [ ] **Step 1: Write failing tests** (tone amplitude 0.1; silence is zeros)

```swift
@Test func shortDictationIsNeverCut()        // 10 s tone, 1 s silence, 3 s tone -> []
@Test func cutsInMiddleOfPause()             // 16 s tone, 0.6 s silence, 2 s tone -> one block, end within 320 samples of 16.3 s
@Test func ignoresShortPause()               // 16 s tone, 0.4 s silence, 5 s tone -> []
@Test func blocksAreContiguous()             // three 16 s tones separated by 1 s silence -> blocks[1].lowerBound == blocks[0].upperBound
@Test func constantNoiseIsNeverCut()         // 60 s of noise at RMS 0.02 -> []
@Test func chunkSizeDoesNotMatter()          // same audio in chunks of 1, 341 and 16_000 samples -> equal blocks
```

- [ ] **Step 2:** Run `./scripts/test.sh --filter BlockCutter`. Expected: FAIL. Implement. Run again. Expected: PASS.
- [ ] **Step 3:** Commit `feat: cut long recordings into blocks at pauses`.

### Task 3: Pieces and self-corrections

**Files:** Create `Pipeline/PieceList.swift`; test `PieceListTests.swift`

**Interfaces:**
- Produces: `struct PieceList: Sendable`, with
  - `func appending(raw: String) -> PieceList` (blank text is not added)
  - `var pending: PendingWork?`, where `PendingWork` has `range: Range<Int>`, `raw: String`, `before: String`
  - `func cleaned(_ range: Range<Int>, as text: String) -> PieceList`
  - `var rawText: String`, `var text: String` (cleaned where available, raw elsewhere, joined with one space)
- Produces: `enum SelfCorrection { static func startsWithCorrection(_ text: String) -> Bool }`

`pending` runs from the first uncleaned piece to the end. If that first piece starts with a correction, it extends back over the whole cleaned unit before it. `before` is the text preceding the range.

- [ ] **Step 1: Write failing tests**

```swift
@Test(arguments: ["Não, espera, quarta-feira", "não espera", "Aliás, quero", "quer dizer, às quatro",
                  "Ou melhor, amanhã", "No, wait, Wednesday", "actually Friday", "I mean the other"])
func detectsCorrection(_ s: String) { #expect(SelfCorrection.startsWithCorrection(s)) }
@Test(arguments: ["Não mexas nisso", "Esperamos por ti", "No problem", "Actual numbers", ""])
func ignoresOthers(_ s: String) { #expect(!SelfCorrection.startsWithCorrection(s)) }

@Test func correctionReopensPreviousUnit() {
    let p = PieceList().appending(raw: "marca terça").cleaned(0..<1, as: "Marca terça.")
        .appending(raw: "não, espera, quarta")
    #expect(p.pending?.range == 0..<2)
    #expect(p.pending?.raw == "marca terça não, espera, quarta")
    #expect(p.cleaned(0..<2, as: "Marca quarta.").text == "Marca quarta.")
}
@Test func pendingMergesAllUncleaned()   // A cleaned, B and C raw -> range 1..<3, before == cleaned A
@Test func uncleanedFallsBackToRaw()     // A cleaned, B raw -> "A-clean B-raw"
@Test func firstPieceCorrectionHasNothingToReopen() // only piece -> range 0..<1
```

- [ ] **Step 2:** Run `./scripts/test.sh --filter PieceList`. Expected: FAIL. Implement. Expected: PASS.
- [ ] **Step 3:** Commit `feat: track dictation pieces and spoken corrections`.

### Task 4: Speed judgement and model readiness

**Files:** Create `Pipeline/PipelineTypes.swift`, `Pipeline/SpeedJudge.swift`, `Pipeline/ModelReadiness.swift`; modify `Cleanup/OllamaClient.swift`; tests `SpeedJudgeTests.swift`, `ModelReadinessTests.swift`

**Interfaces:**
- Produces:

```swift
package protocol Transcriber: Sendable {
    func transcribe(_ samples: [Float], language: String?, prompt: String?) async throws -> String
}
package struct CleanerReply: Sendable { let text: String; let tokensPerSecond: Double? }
package protocol Cleaner: Sendable {
    func load(model: String) async throws                    // 120 s timeout
    func clean(model: String, system: String, user: String, timeout: TimeInterval) async throws -> CleanerReply
}
package struct SpeedSample: Sendable { let model: String; let audioSeconds: Double; let transcribeMs: Int }
package enum SpeedJudge {
    static func samples(from history: [HistoryEntry], defaultModel: String) -> [SpeedSample] // skips blocks > 1
    static func normalMs(model: String, audioSeconds: Double, samples: [SpeedSample]) -> Double?
    static func isSlow(model: String, audioSeconds: Double, transcribeMs: Int, samples: [SpeedSample]) -> Bool
    static func estimatedCleanupSeconds(characters: Int, tokensPerSecond: Double) -> Double   // 4 characters per token
}
package actor ModelReadiness {
    enum State: Equatable { case ready, timedOut, offline }
    init(cleaner: any Cleaner)
    func prepare(model: String)                              // starts or joins the one load for that model
    func wait(model: String, until: ContinuousClock.Instant) async -> State
}
```

- `OllamaClient` conforms to `Cleaner`. `load` posts `/api/chat` with empty `messages` and `keep_alive: "30m"`. `clean` reads `eval_count` and `eval_duration` (nanoseconds) for the speed.
- The load runs in its own unstructured `Task`, so cancelling a waiter cannot cancel it. A finished load is forgotten, so the next `prepare` checks again.

- [ ] **Step 1: Write failing tests**

```swift
@Test func fewerThanTenSamplesIsNeverSlow()       // 9 samples of 700 ms, 9000 ms -> false
@Test func moreThanTwiceNormalIsSlow()            // 10 x 700 ms: 1401 -> true, 1400 -> false
@Test func occasionalSlowSpellsDoNotShiftNormal() // 40 x 700 ms + 10 x 4000 ms -> normal 700
@Test func slowerMacLearnsItsOwnPace()            // 10 x 3000 ms, now 3200 -> false
@Test func bandsAndModelsAreSeparate()            // samples at 10 s, or another model -> nil at 20 s
@Test func usesOnlyLastFifty()                    // 50 x 3000 then 50 x 700 -> 700
@Test func estimate()                             // 400 characters at 10 tok/s -> 10.0

@Test func loadSurvivesTimedOutWaiter() async     // load 200 ms, wait 20 ms -> .timedOut; later load completed, never cancelled
@Test func concurrentPreparesShareOneLoad() async // two prepares -> one load call
@Test func failedLoadIsOfflineThenRetries() async // first load throws -> .offline; prepare again -> .ready
@Test func switchingModelLoadsTheNewOne() async   // prepare a, prepare b -> wait(b) ready after b's own load
```

- [ ] **Step 2:** Run `./scripts/test.sh`. Expected: FAIL. Implement. Expected: PASS.
- [ ] **Step 3:** Check against the real server: `ollama stop qwen3.5:latest`, call `load`, then `ollama ps` lists the model.
- [ ] **Step 4:** Commit `feat: judge speed and keep the cleanup model ready`.

### Task 5: Dictation session

**Files:** Create `Pipeline/DictationSession.swift`; test `DictationSessionTests.swift` with fakes in `Fakes.swift`

**Interfaces:**
- Consumes: everything from Tasks 1 to 4
- Produces:

```swift
package struct SessionConfig: Sendable {   // defaults are the Global Constraints values
    var cutter = BlockCutter(); var budget: Duration = .seconds(6); var slowBudget: Duration = .milliseconds(2500)
    var backgroundLimit: Duration = .seconds(20)
}
package struct SessionRequest: Sendable {  // snapshot of settings at recording start
    let language: String?; let whisperModel: String; let dictionary: UserDictionary; let level: CleanupLevel
    let ollamaModel: String; let context: TextContext; let samples: [SpeedSample]
    let allowCutting: Bool; let recentTokensPerSecond: Double?
}
package struct SessionResult: Sendable {
    let rawText: String; let text: String; let transcribeMs: Int; let cleanupMs: Int?; let loadWaitMs: Int
    let blocks: Int; let tokensPerSecond: Double?; let slow: Bool; let outcome: CleanupOutcome
}
package actor DictationSession {
    init(request: SessionRequest, transcriber: any Transcriber, cleaner: any Cleaner,
         readiness: ModelReadiness, config: SessionConfig = .init())
    func ingest(_ samples: [Float])                      // in order, while recording
    func finish(_ recording: [Float]) async throws -> SessionResult   // empty text means no speech
    func cancel()
}
```

**Behaviour the tests pin down:**
- `init` does not load the model; the controller calls `readiness.prepare`.
- Two chains: transcriptions run in order; cleanups run in order, one at a time. A later transcription does not wait for a cleanup.
- `finish` stops cutting and takes the remainder as `recording[nextBlockStart...]`, so audio not yet ingested is never lost.
- Skip a block or remainder shorter than 0.3 s or with RMS at or below 0.004. Apply `stripArtifacts` to each piece.
- If any block transcription throws, transcribe the whole `recording` and discard the pieces. If that throws too, `finish` throws.
- Judge speed only on the first transcription. If slow, stop cutting and start no background cleanup.
- After the last transcription, the budget starts: let a running cleanup finish, then send one request for `pending`. When slow, first apply the estimate; if it exceeds 2.5 s, skip.
- Fewer than 3 words in total: `.short`, no cleanup. Level off: `.off`, but still cut and transcribe while speaking.
- Outcome is `.done` only if every piece was cleaned; otherwise the reason the last attempt failed.

- [ ] **Step 1: Write failing tests** (fakes record calls, with settable delays, replies and errors; use small cutters and millisecond budgets)

```swift
@Test func shortDictationMakesOneCallEach() async throws     // 1 transcription, 1 cleanup, blocks == 1
@Test func longDictationWorksAhead() async throws            // 3 blocks: before finish, 2 transcriptions have run
@Test func releaseDuringBlockLosesNothing() async throws     // fake returns "[start-end]"; ranges cover the recording once
@Test func unIngestedAudioIsIncluded() async throws          // finish gets 1 s more than was ingested -> present
@Test func correctionAcrossBlocksIsCleanedTogether() async throws // cleanup input contains both raw texts; first result replaced
@Test func silentBlockAddsNothing() async throws             // silent middle block -> transcriber not called for it
@Test func silentPieceHallucinationIsDropped() async throws  // piece "Thank you." -> absent from the text
@Test func blockFailureRetranscribesWhole() async throws     // second call throws -> last call covers the whole recording
@Test func slowFirstBlockStopsWorkingAhead() async throws    // at most 2 transcriptions, 1 cleanup, slow == true
@Test func cuttingDisabledMakesOneTranscription() async throws
@Test func slowAndTooLongSkipsCleanup() async throws         // outcome .slow, 0 cleanup calls, raw text
@Test func budgetTimeoutReturnsRaw() async throws            // cleanup 500 ms, budget 50 ms -> .timedOut, back in < 200 ms
@Test func budgetIsShared() async throws                     // running and final cleanup both hang -> back within one budget
@Test func partlyCleanedKeepsCleanedPieces() async throws    // block 1 cleaned, final times out -> cleaned 1 + raw 2
@Test func ollamaQuittingMidwayPastesRaw() async throws      // cleaner throws after the first block -> .offline
@Test func rejectedPieceUsesRawForThatPieceOnly() async throws
@Test func cancelStopsWork() async                           // no transcription starts after cancel; load not cancelled
@Test func twoSessionsDoNotMix() async throws                // interleaved sessions sharing fakes -> each has only its text
```

- [ ] **Step 2:** Run `./scripts/test.sh --filter DictationSession`. Expected: FAIL.
- [ ] **Step 3:** Implement. Keep each function under 50 lines; if the file passes 300 lines, move the cleanup chain to `CleanupChain.swift`.
- [ ] **Step 4:** Run `./scripts/test.sh` 20 times in a loop. Expected: PASS every time, no timing flakes.
- [ ] **Step 5:** Commit `feat: process long dictations while the user speaks`.

### Task 6: Wire into the app

**Files:** Modify `Audio/AudioRecorder.swift`, `App/DictationController.swift`, `ASR/WhisperEngine.swift`; create `Sources/LocalFlow/App/SpeedMemory.swift`

**Interfaces:**
- Consumes: `DictationSession`, `ModelReadiness`, `SpeedJudge`, `HistoryStore.recent`
- Produces: `AudioRecorder.start(onSamples: @escaping @Sendable ([Float]) -> Void) throws`
- Produces: `struct SpeedMemory` with `samples`, `allowCutting(now: Date) -> Bool`, `recentTokensPerSecond(now: Date) -> Double?` (ignored after 10 minutes) and `recording(_ result: SessionResult, audioSeconds: Double, model: String, now: Date) -> SpeedMemory`

- [ ] **Step 1:** Make `WhisperEngine` conform to `Transcriber`. Feed recorder samples to the session through one `AsyncStream`, so order is kept.
- [ ] **Step 2:** At recording start: read the context, call `readiness.prepare` if cleanup is on, and create the session with a snapshot of the settings. Seed `SpeedMemory` once at launch from `HistoryStore.recent(limit: 500)`.
- [ ] **Step 3:** On finish: silence gate on the whole recording as today, `session.finish`, dictionary replacements, `join`, paste once, append history with the new fields. On cancel: `session.cancel()`.
- [ ] **Step 4:** For outcomes `.slow`, `.timedOut`, `.rejected` and `.offline`, flash `Pasted without cleanup` for 1.5 s after pasting. Set `cleanupAvailable` to false only for `.offline`, true for `.done`.
- [ ] **Step 5:** Replace `warmUpCleanup` with `readiness.prepare` plus a wait. Delete `OllamaClient.warmUp` and the old pipeline code.
- [ ] **Step 6:** Run `./scripts/test.sh && swift build -c release`. Expected: PASS, no new warnings. Commit `feat: use the new dictation pipeline`.

### Task 7: Quality check, old flow against new

**Files:** Create `scripts/make-eval-clips.sh`, `Eval/manifest.json`, `Sources/LocalFlow/Eval/EvalRunner.swift`; modify `main.swift`

**Interfaces:**
- Produces: `LocalFlow --eval <manifest>`; exits 0 on pass, 1 on fail, without starting the UI
- Manifest entry: `{ "id", "voice", "script", "reference", "mustContain": [], "mustNotContain": [] }`; `script` may hold `[[slnc 800]]` pauses

- [ ] **Step 1:** Write 12 invented clips: 8 Portuguese (voice Joana), 4 English; 5 under 15 s, 7 between 30 and 70 s; at least 4 self-corrections, 2 of them straddling a likely cut. The script renders them with `say` as 16 kHz mono WAV into `Eval/clips/`.
- [ ] **Step 2:** For each clip, run the session with cutting off, then on, feeding audio in real time. Use a 60 s budget and no speed samples, so a slow GPU cannot distort the quality result. Print both texts, both word error rates and both waits.
- [ ] **Step 3:** Pass when overall word error rate with cutting is at most 1 percentage point worse, and every `mustContain` / `mustNotContain` check that passes with cutting off also passes with it on.
- [ ] **Step 4:** Run it. If it fails, tune only the 15 s and 0.6 s values, update the spec with the chosen values and rerun. If no values pass, stop and report.
- [ ] **Step 5:** Commit `test: compare transcription quality with and without blocks`.

### Task 8: Prompt re-reading experiment, docs and hand-over

**Files:** Modify `DESIGN.md`, `README.md`; possibly `OllamaClient.swift` and `ModelReadiness.swift`

- [ ] **Step 1:** Outside the repo, send a load request carrying the real system prompt, then a cleanup with the same system prompt. Repeat 10 times with different transcripts, and read `prompt eval time = … / N tokens` in the Ollama server log.
- [ ] **Step 2:** If N drops by at least half in 8 of 10 runs, add `system: String?` to `load` and `prepare`, with a test that it is passed through. Otherwise change nothing. Record the result in `DESIGN.md` either way.
- [ ] **Step 3:** Update the pipeline and latency sections of `DESIGN.md`, and the history fields in `README.md`.
- [ ] **Step 4:** Run `./scripts/test.sh`, then `./scripts/bundle.sh` without `INSTALL=1`. Expected: `build/LocalFlow.app` exists.
- [ ] **Step 5:** Commit `docs: describe the new pipeline`. Ask the user before replacing the installed app, then check together: a short dictation, a long one with pauses, Esc midway, and one after `ollama stop qwen3.5:latest`, which must leave the model loaded.

The spec's final check, a week of real use on a Mac that cools properly, happens after this plan.
