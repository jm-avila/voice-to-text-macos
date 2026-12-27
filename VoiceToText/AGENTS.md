# VoiceToText

A native macOS menu bar app in Swift and SwiftUI: press the shortcut to record, press it again to
transcribe with Parakeet on this Mac and paste at the cursor. Local models only. It replaces the Hammerspoon + bash
version one folder up (`../SPEC.md`) and shares its files.

## Layout

- `Sources/VoiceToText/` the app.
  - `Dictation.swift` the one state machine. A private `Phase` enum (idle, priming, starting, recording, transcribing) holds each state's data, so stray flags can't disagree; `state` is what the person sees (priming, the unseen early mic, shows as idle). `allows(_:)` is the one table of what each state permits; entry points check it and `vtt status` lists it as `actions`. A notice shows only when back to idle. Cancel while transcribing stops waiting and keeps the recording for Retry (`canRetry`). Hotkey, menu, and CLI all go through it.
  - `Recorder.swift` the mic (`AudioRecording`), `Microphones.swift` the input devices (Core Audio, read again when Settings opens) and the saved choice, `SystemHooks.swift` hotkey, permissions, ⌘V.
  - `StatusItem.swift` the menu bar icon (SF Symbols: waveform, badge, mic, record + time, ellipsis, ✓/✕; always visible) and menu, `HUD.swift` the floating pill, `SettingsView.swift` the one Settings window.
  - `App.swift` wires `Services` (live, or `testing()` with the fakes in `Fakes.swift`).
  - `Agent/` the `vtt` CLI and its socket. Commands live in `Agent/AgentCommands.swift`. Replies are always JSON.
- `Sources/VoiceToTextKit/` logic with no AppKit: transcript cleanup, `history.md` format, settings, the shortcut and `ModifierTap`, and the models (`Parakeet.swift`). Tests in `Tests/VoiceToTextKitTests/`.
- `Package.swift` a Swift package. There is no Xcode project.
- `build.sh` builds, signs (ad hoc), installs `~/Applications/VoiceToText.app`, and links `~/.local/bin/vtt`.
- `tools/draw_icon.swift` the icon, drawn in code. `build.sh` turns it into `Resources/AppIcon.icns`.
- `docs/` the brief and the user stories (S-001…S-021; the removed ones are listed at the top).

## Files

- Store: `~/Library/Application Support/voice-to-text/` (the bash tool's folder): `history.md`, `settings.json`, `last-recording.m4a`, `agent.sock`.
- `history.md` keeps the bash tool's format (`## yyyy-MM-dd HH:mm:ss`, blank line, text). Both tools read and append it.
- `settings.json`: `model`, `language` ("", `en`, `es`), `sounds`, `shortcut`, `microphone`. An older file with a removed model (OpenAI, Whisper) or language falls back to Parakeet Ultra and detect; removed keys (voice commands, click to dictate) are ignored.
- Models (FluidAudio, pinned by commit in `Package.swift`, no traits: ASR only). One is in memory at a time (`ParakeetTranscriber`); picking the other replaces it (`Services.loadModel`).
  - Parakeet Ultra (`parakeet-ultra-local`, default): TDT v3 post-trained, 25 languages detected from the speech; the language is only a script hint. 610 MB into `~/Library/Application Support/FluidAudio/Models/parakeet-ultra`.
  - Parakeet Unified English (`parakeet-unified-en-local`): `UnifiedAsrManager`, batch, int8 encoder, 15 s windows. English only with punctuation; ignores the language. ~600 MB into `…/Models/parakeet-unified-en-0.6b`.
- The recorder's 16 kHz samples are kept in a `SampleBuffer` and go to the model from memory at key-up (`vtt stop` reports `inMemory`); the m4a is still written, for Retry, and is used when samples are missing or the memory path fails.
- `ModelResidency` (off, loading, ready, failed with the reason): `Permissions` polls it each second for Settings (Loaded, Loading…, Did not load + Try Again) and the pill ("Loading Parakeet Ultra…" / "Downloading Parakeet Ultra (610 MB)…" instead of "Transcribing…"); `vtt status` reads the models live under `models`, and `modelLoaded`.
- Microphone: `microphone` in settings.json, a Core Audio UID ("" = the system's input). `MicRecorder` reads it from `MicrophoneChoice` each time it opens and sets it on the engine's input unit; an unplugged one falls back to the system's. A configuration change (device in or out, AirPods to call mode) builds a fresh engine, retried each second while it won't start. `vtt status` › `input`. Bluetooth inputs take ~3.3 s to open.
- `APP_STORE=<folder>` moves the store. A copy started with it never takes the global shortcut.
- The shortcut: `shortcut` in settings.json (default ⌃.), changed in Settings (`ShortcutRecorder` in `SystemHooks.swift`). Modifiers alone (⌥⌘, key code `0xFFFF`) fire on release with no key or click between (`ModifierTap`); they use event monitors, so they need Accessibility. The mic opens on the press (`pressed` → `Dictation.openEarly`, unseen, at most 3 s) and is dropped silently when it turns out to be another shortcut (`spoiled` → `dropEarly`); the release adopts it.

## Build and check

This Mac has Command Line Tools only (no Xcode). See the `mac-app` skill for the fixes.

- Build and install: `./build.sh`. `--open` restarts the app. Fix every warning. Installing resets the Mic and Accessibility grants.
- Unit tests: `tools/test.sh .` (the real-model tests run when the models are downloaded).
- Self-test with fakes (no mic, no model, no paste): `tools/selftest.sh` runs the installed app; without installing, `APP_STORE=/tmp/VoiceToText-self.store .build/debug/VoiceToText --selftest`. Exit 0 when every check passes. Add a check per story to `SelfTest.swift`.
- Snapshots: `tools/snap.sh` writes `/tmp/VoiceToText-shots/hud-<state>-light|dark.png`, `menubar-<state>-…png` and `settings-light|dark.png` (and `settings-failed-`, `settings-custom-`, `settings-recording-`). Open and judge every one after a UI change.
- Grid: `tools/grid-lint.sh`.
- Never test against the real store. Self-test, seed data, and snapshots refuse without `APP_STORE`.

## Design rules

- Minimal UI: a menu bar icon, a HUD pill while dictating, one Settings window. No main window, no Dock icon (`LSUIElement`).
- Apple's controls and system styles. Colors from `UI/Theme.swift` (`Palette`), spacing from `Space` in `UI/Grid.swift` (4 pt grid). No hard-coded colors or sizes in views.
- The HUD never takes focus or clicks: the text must land in the app you were typing in.
- Liquid Glass on the HUD only.

## Git

Feature branch, issue and PR; never push to `main`. Commit messages say what the user can now do.
