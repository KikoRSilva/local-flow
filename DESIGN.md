# LocalFlow — architecture

Push-to-talk dictation where every step runs on the Mac.

```
hotkey (CGEventTap) → mic (AVCaptureSession, 16 kHz mono) → whisper.cpp (Metal)
    → optional cleanup (Ollama on localhost) → replacements/snippets → paste (pasteboard + Cmd+V)
```

Dictations over 15 s that contain pauses are transcribed and cleaned in blocks while the user is still speaking, so only the last part is left to do at release. The text is still pasted once, at the end.

| Stage | Implementation | Source |
|---|---|---|
| Hotkey | Session CGEventTap on `flagsChanged`; fn (63/179), Right Option, or Right Command. The hotkey's own events are swallowed. | `Hotkey/` |
| Gestures | Pure reducer: hold ≥500 ms = push-to-talk; tap then press again within 500 ms = hands-free lock; fn+space locks too; Esc cancels; another key while holding cancels (the hotkey was used as a modifier); 20 min cap. | `Hotkey/DictationMachine.swift` |
| Audio | AVCaptureSession → 16 kHz mono Float32 in memory. No AEC/NS/AGC. RMS drives the level meter. With a Bluetooth headset as the system microphone, the Mac's own is used instead (unless the lid is closed or the menu says otherwise): the headset's sends silence for about 0.75 s after opening. AVAudioEngine is not used because it delivers nothing when pointed at a microphone other than the default. | `Audio/` |
| Silence gate | Recordings shorter than 0.3 s or with average RMS below a threshold are dropped before inference (avoids "Thank you." hallucinations). A block of a longer dictation is judged on its loudest 100 ms instead, so that one quiet word in a long pause is kept, and a clearly spoken "Obrigado." is not taken for a hallucination. | `Pipeline/SpeechLevel.swift`, `Pipeline/DictationSession.swift` |
| ASR | whisper.cpp static libs, Metal + flash attention, greedy decoding. Timestamps only for audio over 30 s: without them whisper loses the sentence that falls on a 30 s boundary. Dictionary words go in as `initial_prompt`. Input is padded to ≥1.1 s. | `ASR/` |
| Context | At dictation start: frontmost app, window title, and up to 100 characters before the caret, via Accessibility. That text only decides the spacing and the first capital; the model never gets it. Sets `AXManualAccessibility` so Electron/Chromium apps expose text. Password fields are detected: nothing is pasted into them or saved to history. | `Context/` |
| Session | One per dictation: cuts, transcribes, cleans and joins. See below. | `Pipeline/` |
| Cleanup | Ollama `/api/chat`, temperature 0, `think:false` for reasoning models. The prompt combines the editing level (light/medium/heavy), a style for the app category (email, work chat, personal chat, developer, other) and dictionary spellings. Output is rejected (raw text pasted instead) when empty, cut off at the token limit, or much longer than the input. A capital the model adds in the middle of a sentence is undone. Words it adds after the last ones said, to finish a sentence that was cut, are dropped. | `Cleanup/` |
| Post-process | Strips whisper artifacts (`[BLANK_AUDIO]`, `(music)`…), applies replacements and snippets on Unicode word boundaries (longest first), and adds a leading space when continuing a word. | `Cleanup/TextPostProcessor.swift`, `Store/Stores.swift` |
| Insert | Pasteboard item marked `org.nspasteboard.ConcealedType`/`TransientType` so clipboard managers ignore it, then Cmd+V with the layout-correct V key code, then the previous clipboard is restored after 500 ms unless it changed. | `Insert/Paster.swift` |
| UI | Menu-bar app (no Dock icon). Non-activating, click-through `NSPanel` at screen-saver level on all Spaces showing level bars / transcribing state. | `App/AppDelegate.swift`, `UI/` |
| Storage | `~/Library/Application Support/LocalFlow/`: `Models/`, `dictionary.json`, `history.jsonl`. Settings in UserDefaults. | `Store/` |

`Pipeline/`, `Cleanup/`, `Context/` (except the Accessibility reader), `Store/` (except settings) and the scoring in `Eval/` live in the `LocalFlowCore` target, which has the tests. Everything else is in `LocalFlow`. Run the tests with `./scripts/test.sh`: a bare `swift test` does not always find the Swift Testing macros in the Command Line Tools.

## Pipeline

**Blocks.** A block closes at the first pause of at least 0.6 s once it holds 15 s of audio, and is cut in the middle of the pause. Without such a pause nothing is cut, and the dictation makes one whisper call and one cleanup, as short ones do. If a block fails to transcribe, the whole recording is transcribed at release.

**Phrases next to a cut.** Self-corrections ("não, espera", "aliás", "quer dizer", "ou melhor", "no wait", "actually", "I mean") and spoken line breaks ("novo parágrafo", "nova linha" and the English ones) act on the text on both sides. When one is right before or after a cut, both blocks are cleaned together. Other wordings are not recognised. A pause in the middle of a sentence can leave a full stop there.

**Budget.** All cleanup after release shares 6 s, counted from the last transcription and including any wait for the model to load. Pieces not cleaned by then are pasted raw, and the pill says so.

**Slow GPU.** macOS can throttle the GPU without reporting it, so a dictation is judged by its first transcription: more than twice the usual time for that model and length means slow. Transcriptions that shared the GPU with a cleanup or a model load do not count. Usual is the 25th percentile of the last 50 uncut dictations of similar length, with at least 10 needed. When slow, the session stops working ahead, the budget drops to 2.5 s, and cleanup is skipped if it is unlikely to fit. Dictations in the next 10 minutes are not cut.

**Model ready.** Starting to record asks Ollama to load the model. Nothing in a dictation cancels that request, because Ollama abandons a load when its client disconnects.

**No surrounding text.** Cleanup requests hold only the app name and the transcript, not the text around the caret or the earlier blocks. `qwen3.5` often repeats such text in its answer, which got the cleanup rejected or could paste text twice. Measured on 22 invented cases: clearly longer answers in 4 with 500 characters of text before, in 3 with 100, in none without; with 40 characters it still repeated a few words. Text after the caret (2 of 7) and selected text (1 of 7) did the same. The rule about that text stays in the instructions because without it 4 of the 22 answers changed, two of them in wording.

**Instructions read ahead.** The same request carries the system prompt, so the model reads it while the user speaks. `qwen3.5` has recurrent state and cannot resume from any shared prefix, only from a checkpoint, which llama.cpp saves 4 tokens before the end of a prompt. With only a system message that checkpoint falls 2 tokens past the part the cleanup shares, and everything is read again. An empty assistant message after it moves the checkpoint into the shared part. In 10 of 10 runs on Ollama 0.40.25, the cleanup then read about 71 tokens instead of 415; the same held when the model had to be loaded first (3 of 3).

- The system prompt must be identical in both requests: use `SessionRequest.systemPrompt`.
- `num_predict` must be at least 1. With 0, Ollama never answers.
- An Ollama or model update could stop this working. Nothing breaks, but cleanup reads everything again. Check the token count of `prompt eval time` in `~/.ollama/logs/server.log`; `prompt_eval_count` always reports the full prompt.

**Checking quality.** `./scripts/make-eval-clips.sh`, then `LocalFlow --eval Eval/manifest.json` on the release binary. It plays 12 invented clips, in synthetic voices, through the cut and uncut flows, and fails if cutting adds more than 1 percentage point of word errors, loses a self-correction, or makes cleanup drop text. Both flows use the new pipeline with generous time limits, so it says nothing about timeouts or about versions before it. Run it after changing the block lengths, the whisper settings or the cleanup prompt.

## Notes

- **Globe key:** macOS may still open the emoji picker on fn. Set *System Settings → Keyboard → Press 🌐 key to → Do Nothing*, or use Right Option.
- **Latency:** normal speed on an M4 Max is about 0.7 s for whisper on audio under 30 s, and about 58 tokens/s for `qwen3.5`. The model rewrites the whole text, so cleanup is most of the wait.
- **Ideas:** command mode (selected text + spoken instruction → LLM → replace), streaming partial transcripts, Core ML encoder, per-app style overrides, edit-learning for the dictionary.
