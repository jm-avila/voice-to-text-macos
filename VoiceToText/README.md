# VoiceToText: developer notes

The native Swift app. **Users: see the [main README](../README.md)** for screenshots, requirements, permissions, setup
and troubleshooting. This page covers how it is built and checked.

## Build

```sh
./build.sh            # release build, installs ~/Applications/VoiceToText.app, links ~/.local/bin/vtt
./build.sh --open     # same, then restarts the app
```

A Swift package (swift-tools 6.2, macOS 26+) built with the Command Line Tools only. Ad hoc signing means every
rebuild resets the Microphone and Accessibility grants. The models download on first pick (FluidAudio, Hugging Face).

## Architecture

| Part | File | Role |
|---|---|---|
| State machine | `Sources/VoiceToText/Dictation.swift` | idle → (priming) → starting → recording → transcribing. One private `Phase` enum holds each state's data (the mic and its sample buffer, the transcription job); `allows(_:)` is the one table of what each state permits, and `vtt status` lists it as `actions`. Hotkey, menu and CLI all go through it. |
| Models | `Sources/VoiceToTextKit/Parakeet.swift` | `ParakeetTranscriber` holds one model at a time: Parakeet Ultra (`AsrManager`, TDT, 25 languages) or Parakeet Unified English (`UnifiedAsrManager`, English only). Samples go from memory at key-up; the m4a is the fallback and what Retry sends. |
| Model residency | `Sources/VoiceToTextKit/ModelResidency.swift` | off / loading / ready / failed(reason). Settings, the pill, and `vtt status` (`models`) show it. |
| Microphone | `Recorder.swift`, `Microphones.swift` | `AVAudioEngine` → 16 kHz mono, to an AAC file and the sample buffer. The chosen input device, or the system's. |
| Paste | `Dictation.swift` (`Paster`), `SystemHooks.swift` | Pasteboard, then a synthetic ⌘V when Accessibility is granted. |
| Shortcut | `SystemHooks.swift`, `Sources/VoiceToTextKit/Shortcut.swift` | Carbon hotkey, or modifiers alone (⌥⌘) through event monitors; the mic opens on the press. |
| UI | `StatusItem.swift`, `HUD.swift`, `SettingsView.swift` | Menu bar item, glass pill, Settings window. Colors in `UI/Theme.swift`, spacing in `UI/Grid.swift`. |
| Agent | `Agent/` | `vtt` CLI over a Unix socket. |
| Wiring | `App.swift` | `Services.live()` or `Services.testing()` with the fakes in `Fakes.swift`. |

Logic without AppKit lives in `VoiceToTextKit` and is unit tested. Each boundary (recorder, transcriber, pasteboard)
is a protocol, so the self-test runs with fakes.

## For agents: `vtt`

```sh
vtt status                                # state, phase, actions (what works now), models, settings, mic/Accessibility
vtt transcribe ~/Desktop/memo.m4a         # any audio file, not saved to history
vtt start && sleep 5 && vtt stop          # record from the mic, print the text, save to history
vtt retry                                 # the last failed or canceled recording again
vtt history list --limit 3
vtt settings update --model parakeet-unified-en-local --language en
```

Replies are JSON. Exit codes: 0 ok, 1 error, 2 usage, 3 not found, 4 app not running. The skill for agents is
`.claude/skills/vtt/SKILL.md`.

## Checks

| Check | Command | Result |
| --- | --- | --- |
| Unit tests | `tools/test.sh .` | 31 tests (transcript cleanup, history format, settings, shortcut, Parakeet) pass; the two real-model tests run when the models are downloaded |
| Self-test | `tools/selftest.sh` | 117 checks pass, with a fake mic and transcriber |
| Snapshots | `tools/snap.sh` | HUD states and Settings, light and dark, judged by eye |
| Grid | `tools/grid-lint.sh` | PASS |

Not covered by an automated check: the real microphone and the real shortcut press.

Not fixed: ⌘V is sent as the V key position, so on Dvorak it sends another key. Fine for QWERTY and Spanish layouts.
