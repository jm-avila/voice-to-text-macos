# VoiceToText

A native macOS menu bar app in Swift and SwiftUI: press ⌃. to record, ⌃. again to
transcribe with OpenAI or a local Whisper model and paste at the cursor. It replaces the Hammerspoon + bash
version one folder up (`../SPEC.md`) and shares its files.

## Layout

- `Sources/VoiceToText/` the app.
  - `Dictation.swift` the one state machine. A private `Phase` enum (idle, priming, starting, recording, transcribing) holds each state's data, so stray flags can't disagree; `state` is what the person sees (priming, the unseen early mic, shows as idle). `allows(_:)` is the one table of what each state permits; entry points check it and `vtt status` lists it as `actions`. A notice shows only when back to idle. Cancel while transcribing stops waiting and keeps it for Retry; `retryable` says what Retry resends (the recording or a dropped file). Hotkey, menu, and CLI all go through it.
  - `Recorder.swift` the mic (`AudioRecording`), `Microphones.swift` the input devices (Core Audio) and the saved choice, `SystemHooks.swift` hotkey, permissions, ⌘V.
  - `StatusItem.swift` the menu bar icon (level + timer, dots, ✓/✕, failure dot; click to dictate, file drop; always visible) and menu, `HUD.swift` the floating pill, `SettingsView.swift` the one Settings window.
  - `VoiceControl.swift` voice command mode (optional, off by default): `VoiceControl` (on/off, status, the speech model, the idle mic), `VoiceEar` (audio in, utterances out), `ListeningRecorder` (wraps the dictation's recorder: the listener closes its mic before the recorder opens, hears the recorder's audio for the stop phrase, and reopens after). A heard command goes to `Dictation.hear`, which checks `allows(_:)`.
  - `App.swift` wires `Services` (live, or `testing()` with the fakes in `Fakes.swift`).
  - `Agent/` the `vtt` CLI, its socket, and the MCP server. Commands live in `Agent/AgentCommands.swift`.
- `Sources/VoiceToTextKit/` logic with no AppKit: transcript cleanup, `history.md` format, the OpenAI request, the local whisper-cli transcriber (`LocalWhisper.swift`), the resident `whisper-server` (`WhisperServer.swift`), streaming while you talk (`Streaming.swift`: `SpeechChunker`, `StreamingTranscription`, `WAV`), Parakeet through FluidAudio (`Parakeet.swift`), settings, and voice commands: phrases, matching and trimming (`VoiceCommands.swift`: `VoicePhrases`, `VoiceMatcher`, `VoiceLocales`), the level-only utterance detector (`VoiceActivity.swift`), Apple's on-device speech for a clip (`PhraseRecognizer.swift`). Tests in `Tests/VoiceToTextKitTests/`.
- `Package.swift` a Swift package. There is no Xcode project.
- `build.sh` builds, signs (ad hoc), installs `~/Applications/VoiceToText.app`, and links `~/.local/bin/vtt`.
- `tools/draw_icon.swift` the icon, drawn in code. `build.sh` turns it into `Resources/AppIcon.icns`.
- `docs/` the brief and the user stories (S-001…S-021).

## Files

- Store: `~/Library/Application Support/voice-to-text/` (the bash tool's folder): `history.md`, `settings.json`, `last-recording.m4a`.
- `history.md` keeps the bash tool's format (`## yyyy-MM-dd HH:mm:ss`, blank line, text). Both tools read and append it.
- The OpenAI key: env `OPENAI_API_KEY`, else Keychain through `/usr/bin/security` (account `agent-secrets`, service `OPENAI_API_KEY`).
- The local model: `models/ggml-large-v3-turbo.bin` and `models/ggml-silero-v5.1.2.bin` in the real store, even with `APP_STORE` (one 1.6 GB copy). `tools/get-model.sh` gets them and whisper.cpp.
- The local model runs as `whisper-server` on 127.0.0.1:8178 while it is selected (started by `Services.syncServer`, stopped when another model is picked or the app quits; a server already answering there is reused). Recordings stream to it in pieces cut at pauses (local model only); the whole file goes at key-up when the server isn't loaded yet or a piece fails, and whisper-cli when the server is down. `vtt status` shows `localModelLoaded`.
- Both local models report a `ModelResidency` (off, loading, ready, failed with the reason). `Permissions` polls it each second (and `syncServer` refreshes it when a load ends) for Settings (Loaded, Loading…, Did not load + Try Again) and the pill ("Loading Parakeet Ultra…" / "Downloading Parakeet Ultra (610 MB)…" instead of "Transcribing…"); `vtt status` reads the models live under `models`. A canceled request never marks the server as gone.
- Parakeet Ultra (`parakeet-ultra-local`): FluidAudio, pinned by commit in `Package.swift` (no tagged release has Ultra), with no traits (ASR only). The model (610 MB) downloads on the first pick into `~/Library/Application Support/FluidAudio/Models/parakeet-ultra`, loads in ~0.1 s, stays loaded while selected (`ParakeetTranscriber.load`/`unload` from `Services.syncServer`). No streaming: a 23 s dictation takes ~0.1 s whole. The recorder's 16 kHz samples are kept in a `SampleBuffer` and go to Parakeet from memory at key-up (`vtt stop` reports `inMemory`); the m4a is still written, for Retry, and is used when samples are missing or the memory path fails. `vtt status` shows `parakeetModel`, `parakeetLoaded` (for the selected Parakeet).
- Parakeet Unified English (`parakeet-unified-en-local`): FluidAudio's `UnifiedAsrManager` (batch, int8 offline encoder, 15 s windows), English only with punctuation; ignores the language. Downloads (~600 MB) into `~/Library/Application Support/FluidAudio/Models/parakeet-unified-en-0.6b`. Same `ParakeetTranscriber` as Ultra (`Parakeet.Variant`): one variant in memory at a time, picking the other replaces it; a transcription for the unselected one loads it for that call only.
- Voice commands: `voiceCommands` (false) and `voicePhrases` in settings.json; defaults start "start dictation" / "empezar dictado" / "empezar el dictado", stop "stop dictation" / "terminar dictado" / "termina el dictado", cancel "cancel dictation" / "cancelar dictado" / "cancelar el dictado" (the "el" forms are how Apple's Spanish model hears the phrases said at speed through a real microphone) (two words or more each; `VoicePhrases.problem`).
  - Engine: Apple's `SpeechAnalyzer` + `SpeechTranscriber` (macOS 26), on this Mac, a new analyzer per clip (~0.1 s), so there is no session to restart. It needs no Speech Recognition permission and no usage string (checked on macOS 26.6 with the status not determined); the only permission is the Microphone. The locale models are system assets: `AppleSpeechRecognizer.prepare` installs them when the mode is turned on (status `preparing`, or `failed` with Try Again). Locales: the dictation language, the Mac's languages, English, two at most (`VoiceLocales.pick`); each clip is recognized in each.
  - Low CPU: `UtteranceDetector` only measures the level. The recognizer runs once after something was said and a 0.55 s pause, on at most 4 s of audio; idle, an utterance longer than 4 s is never recognized.
  - Matching: idle the utterance must be the phrase alone (`whole`); while recording it must end with the stop or cancel phrase. `VoiceMatcher.alike` (0.9) allows a one-letter slip.
  - The mic: one engine at a time. Idle, a second `MicRecorder` with no file (`listen`/`hush`). `ListeningRecorder.start` waits for `VoiceControl.recorderWillOpen` (closes the idle mic), then the dictation's audio also goes to the ear; `stop`/`cancel` call `recorderDidClose` (not waited for: the text never waits for the idle mic). Changes of the mic run one at a time on `VoiceControl`'s queue.
  - Trimming: a voice stop passes the stop phrases to `Dictation.stop(paste:trimming:)`; `VoiceMatcher.trim` cuts the phrase and what follows from the final text (the same words within the last words, else a tail that sounds alike). Retry of that recording trims too. A hotkey stop never trims.
  - `vtt status` › `voice`: `enabled`, `listening`, `status` (off, preparing, listening, needsMicrophone, failed), `permission`, `locales`, `phrases`, `checked`, `lastHeard` (the last utterance as each locale heard it, command or not), `lastCommand`. `vtt voice say <text>` acts on a phrase with no audio; `vtt voice hear <file>` plays a file into the listener of a test copy started with `APP_FAKE_MIC` (its idle mic is a `FakeVoiceMic`).
- Microphone: `microphone` in settings.json, a Core Audio UID ("" = the system's input). Both `MicRecorder`s (dictation and the voice listener) read it from `MicrophoneChoice` each time they open and set it on the engine's input unit; an unplugged one falls back to the system's. A configuration change (device in or out, AirPods to call mode) builds a fresh engine, retried each second while it won't start. `Services.syncMicrophone` moves the idle voice listener when the device in use changes. `vtt status` › `input`: `chosen`, `connected`, `using`, `bluetooth`, `devices`. Bluetooth inputs take ~3.3 s to open (measured; built-in and MX Brio ~0.3 s).
- Voice phrases equal to the standard ones are not saved, and an older version's saved standard set (`VoicePhrases.earlierStandards`) loads as today's, so new default aliases reach existing users.
- `APP_STORE=<folder>` moves the store. A copy started with it never takes the global shortcut.
- The shortcut: `shortcut` in settings.json (default ⌃.), changed in Settings (`ShortcutRecorder` in `SystemHooks.swift`). `vtt status` shows it. Modifiers alone (⌥⌘, key code `0xFFFF`) fire on release with no key or click between (`ModifierTap`); they use event monitors, so they need Accessibility. The mic opens on the press (`ModifierTap` `pressed` → `Dictation.openEarly`, unseen, at most 3 s) and is dropped silently when it turns out to be another shortcut (`spoiled` → `dropEarly`); the release adopts it. Only the real copy wires this; the self-test calls `openEarly`/`dropEarly` directly.

## Build and check

This Mac has Command Line Tools only (no Xcode). See the `mac-app` skill for the fixes.

- Build and install: `./build.sh`. `--open` restarts the app. Fix every warning.
- Unit tests: `tools/test.sh .`
- Self-test with fakes (no mic, no API, no paste): `tools/selftest.sh`. Exit 0 when every check passes. Add a check per story to `SelfTest.swift`.
- End to end against the real API (a few `say` clips): `tools/e2e.sh`. `--mic` also records 3 s from the real mic.
- Speed of the local models: `tools/latency.sh` (whisper-cli vs server vs Parakeet). `--file-mic` streams a 23 s clip through the real pipeline (`APP_FAKE_MIC`, test copies only); `--mic` uses the speaker and mic for Parakeet and Whisper: time to open the mic, key-up to text, `inMemory` (poor audio: the stream rarely cuts).
- Voice commands end to end, no microphone (`say` clips, Apple's speech, Parakeet): `tools/voice-e2e.sh`. `--mic` speaks through the speakers into the real microphone, hands free (`APP_NO_PASTE`: the test copy never presses ⌘V).
- Agent CLI rules: `APP_STORE=/tmp/VoiceToText-cli.store ~/Repositories/references/bama/skills/code/agent-cli/scripts/check-agent-cli.sh vtt`
- Snapshots: `tools/snap.sh` writes `/tmp/VoiceToText-shots/hud-<state>-light|dark.png`, `menubar-<state>-…png` (drawn from the view: the menu bar window can't be screencaptured) and `settings-light|dark.png` (and `settings-voice-`, `settings-voice-phrases-`, `settings-voice-denied-`). Open and judge every one after a UI change.
- Grid: `tools/grid-lint.sh && swift tools/check-layout.swift /tmp/VoiceToText-shots/*-layout.json`
- Never test against the real store. Self-test, seed data, and snapshots refuse without `APP_STORE`.

## Design rules

- Minimal UI: a menu bar icon, a HUD pill while dictating, one Settings window. No main window, no Dock icon (`LSUIElement`).
- Apple's controls and system styles. Colors from `UI/Theme.swift` (`Palette`), spacing from `Space` in `UI/Grid.swift` (4 pt grid). No hard-coded colors or sizes in views.
- The HUD never takes focus or clicks: the text must land in the app you were typing in.
- Liquid Glass on the HUD only.

## Git

Commit after each working change, with a message that says what the user can now do.
