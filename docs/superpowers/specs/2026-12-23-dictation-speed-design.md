# Dictation speed: design

Status: approved 2026-12-23. First of three V2 projects (speed, then vocabulary, then interface).

## Intent

Cut the wait between releasing the hotkey and seeing the text, without making the transcript or the AI cleanup worse. Everything stays on the Mac.

Most dictation goes to AI tools, which tolerate small word errors. That does not lower the bar here: cleanup quality must hold.

## What we know today

Measured on an M4 Max from about 300 real dictations (timings only) and the Ollama logs:

- Median wait is 3.5 s; one in ten exceeds 8.5 s. Median audio length is about 15 s, 90th percentile 36 s.
- Whisper normally takes about 0.7 s for audio under 30 s. Cleanup is most of the wait, and grows with text length because the model rewrites everything (about 58 tokens/s, plus about 82 ms and 1.95 ms per prompt token).
- About 16% of dictations hit the 6 s cleanup timeout and paste raw text. Ollama unloads the model after 30 idle minutes. When the request that triggers the reload times out, Ollama logs `client connection closed before llama-server finished loading, aborting load`, so the next dictation can fail the same way.
- In 485 of 499 comparable requests, Ollama re-read the entire prompt, including the unchanged system prompt: about 0.6 s each. The model (`qwen3.5`) has recurrent state, so ordinary prefix reuse does not apply.
- In about 18% of dictations whisper took more than twice its normal time. On the test Mac we observed the GPU being thermally throttled with the fans at 0 rpm. The hardware question is separate, but the app must behave well on a slow GPU.
- `ProcessInfo.thermalState` reported nominal during throttling, so it cannot be used to detect this.

## Goals

On a Mac running at normal speed, measured from hotkey release to paste:

| Dictation | Current flow, estimated | Target |
|---|---|---|
| Under 20 s | 2.1 to 2.7 s | no slower than today |
| About 45 s, with pauses | 4.5 s | 2.5 s or less |

These estimates combine a throwaway prototype (four invented sentences, synthetic voice) with normal speeds from the logs, corrected for the prompt re-reading above. They must be confirmed on real use.

Also:

- A dictation never cancels a model load.
- On a slow GPU, do no more GPU work than today, except one extra whisper call in the dictation where slowness is first noticed, and never wait the full 6 s for a cleanup that is unlikely to finish.

## Non-goals

- Vocabulary learning, new visuals, settings window: later projects.
- Changing the whisper model, cleanup model or cleanup prompt wording.
- Pasting text progressively. Text is still pasted once, at the end.
- Skipping AI cleanup for certain apps. Possible later as an option.

## Anti-goals

- Faster but visibly worse text, especially words broken at a cut or lost self-corrections.
- Fast on a cool Mac and worse than today on a hot one.

## Approaches considered

- **A. Keep the model ready.** Simple, removes most timeouts, but long dictations stay slow.
- **B. Work while the user speaks (includes A). Chosen.** Best for long dictations while keeping cleanup. Costs complexity, and cuts can hurt accuracy.
- **C. No AI cleanup when the destination is an AI tool.** Fastest, but leaves hesitations and repetitions in the text.

The prototype changed B: cutting at every pause added a transcription error ("cada uma" became "Kadoma") and, on a throttled GPU, doubled the wait (about 15 s to 31 s). Hence larger blocks, long dictations only, and a fallback.

## Behaviour

### 1. Model ready

- When recording starts, and cleanup is on, ask Ollama to load the model. This request has its own long timeout (120 s) and is never cancelled by Esc, by the end of a dictation, or by a cleanup timeout.
- Only one load is in flight at a time. Later dictations join it.
- A cleanup request is sent only once the load has finished. If it has not finished within the cleanup budget (section 3), paste raw text and let the load continue.
- If Ollama is not running, behave as today: paste raw and show cleanup as offline.
- Keep the 30-minute `keep_alive`; the model takes several GB, and loading at hotkey press covers the idle case.
- **Experiment, keep only if it measurably helps:** have the load request also carry the real system prompt, so the later cleanup need not re-read it. Verify using the processed-token count in the Ollama logs, not `prompt_eval_count`, which reports the full prompt either way. **Result: kept.** With an empty assistant message added, the cleanup read about 71 tokens instead of 415 in 10 of 10 runs. Details in `DESIGN.md`.

### 2. Work while speaking, long dictations only

- Close a block at the first pause of at least 0.6 s once the block holds at least 15 s of audio. No pause means no cut. Dictations that never reach this run exactly as today.
- Each audio sample belongs to exactly one block; cut in the middle of the pause.
- 15 s is chosen because whisper processes audio in 30 s windows, so large blocks add little work over transcribing in one go.
- When a block closes, transcribe it, then clean it. Cleaning gets the text already cleaned (or the original text before the caret, for the first block) as preceding context, within the existing 500-character limit.
- If a block starts with a spoken self-correction ("não, espera", "aliás", "quer dizer", "ou melhor", "no wait", "actually", "I mean"), clean it together with the previous block's raw text and replace that block's result. (Added after review: also when the phrase ends the previous block, and for spoken line breaks.)
- On release: transcribe the remaining audio, discard cleanup that has not started, and clean everything still uncleaned in one request. Then join, apply dictionary replacements to the whole text, and paste once.
- A cleanup already running at release may finish; it shares the single cleanup budget with the final request. If the budget runs out, use whatever pieces are cleaned and raw text for the rest.
- A cleanup that runs while the user is still speaking has a 20 s limit. If it fails, its text joins the final request.
- The existing output checks apply to each cleaned piece. If one is rejected, use the raw text for that piece only.
- The "three words or fewer" and secure-field rules, silence gate and artefact stripping apply to the whole dictation as today. A silent block contributes nothing.
- Esc or any cancel discards all blocks and pastes nothing. Results from a cancelled or older dictation must never reach a newer one.
- If a block fails to transcribe, fall back to transcribing the whole recording at release. Keep the full audio in memory until the dictation ends.

### 3. Slow GPU

- Judge speed by comparing a transcription's time with normal for the same model and audio-length band (under 5, 15, 30, 60 s, and beyond). More than twice normal means slow.
- Normal is the 25th percentile of the last 50 dictations in that band, slow ones included, so a slower Mac learns its own pace and occasional slow spells do not distort it. With fewer than 10 samples, never judge slow.
- Seed this from the existing `history.jsonl`, assuming the default model for entries that do not record one. Whole-dictation times are the samples; dictations cut into blocks do not add any.
- Ignore any transcription that overlapped one of our own cleanups, since the two compete for the GPU. The first block never overlaps, so it is always a valid reading.
- If the first block is slow, stop working ahead for that dictation: no cleanup while speaking and no more blocks. The remainder is handled at release. If the previous dictation, less than 10 minutes ago, was slow, do not cut at all.
- Cleanup budget: 6 s normally, 2.5 s when slow. One budget per dictation, starting when the last transcription finishes (as today's timeout does), and including any wait for the model to load.
- When slow, estimate cleanup time from the last measured generation speed. If it exceeds the budget, skip cleanup straight away.
- Whenever cleanup was expected but raw text was pasted, the pill briefly says "Pasted without cleanup".

### 4. Measurements

Add optional fields to each `history.jsonl` entry; old entries must still load:

- number of blocks
- whisper model used
- time spent waiting for the model to load
- generation speed in tokens/s
- whether the dictation was considered slow
- cleanup outcome: done, skipped as short, skipped as slow, timed out, rejected, offline, off

`transcribeMs` and `cleanupMs` keep meaning total time spent on each. `totalMs` keeps meaning release to paste. No new text or audio is stored, and nothing leaves the Mac.

## Structure

`DictationController` is already about 300 lines. Put the new parts in separate units:

- block cutting: pure function of audio levels, no I/O
- model readiness: owns the single load request
- speed judgement: pure function of timings
- the dictation session: owns blocks and results for one dictation, with whisper and Ollama behind protocols so it can be tested with fakes

Whisper stays on its one serial queue. The repo has no test target yet; add one using Swift Testing, which the installed Command Line Tools include.

## Done when

- Unit tests cover block cutting, self-correction merging, slow detection, budgets, cancellation, late results, a load outliving a timed-out cleanup, learning normal speed, and old history entries.
- A fixed set of at least 10 recorded clips in Portuguese and English, short and long, some with self-corrections, goes through the old and new flows. Word error rate over the set is no more than 1 percentage point worse, and no self-correction handled before is lost. Synthetic voice is acceptable for the automated set.
- With the model unloaded, a dictation leaves it loaded even if that dictation pasted raw.
- With an artificially slowed whisper, the first affected dictation makes at most one whisper call more than today, and following ones within 10 minutes make none. Model-load requests are not counted.
- A Mac that is consistently slower than the M4 Max is not permanently judged slow.
- After a week of real use, history shows the goals above on non-slow dictations. This check needs a Mac that cools properly.

## Left to the builder

Type names, file layout, how pauses are detected (starting from the existing level calculation), and where learned speeds are stored. The 0.6 s and 15 s values may be tuned against the clip set.
