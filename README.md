# VoiceToText

Push-to-talk dictation for macOS. Press **⌃.** (control + period), speak, press **⌃.** again: the text is pasted where
your cursor is. It transcribes fully offline on your Mac with NVIDIA Parakeet: no key, no network, no cost.

A native Swift menu bar app with no Dock icon and no main window. The original Hammerspoon + bash version is still in
this repo ([below](#legacy-hammerspoon--bash-version)).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/hud-states-dark.png">
    <img src="docs/screenshots/hud-states-light.png" width="440" alt="The dictation pill: opening the mic, recording with level meter and timer, transcribing, pasted, copied, error">
  </picture>
  &nbsp;&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-dark.png">
    <img src="docs/screenshots/settings-light.png" width="380" alt="Settings: shortcut, model, language, sounds, open at login, access status, history">
  </picture>
</p>

## Features

- **One shortcut**, ⌃. to start and ⌃. to stop. Works in any app. Change it in Settings › Shortcut › Change… (Reset goes back to ⌃.). Modifiers alone (⌥⌘) work too, and open the mic while you hold them.
- **Pastes at the cursor.** The text also stays on the clipboard.
- **Two local models** through FluidAudio, on the Neural Engine (see [Models](#models)):
  - **Parakeet Ultra**, the default: English, Spanish and 23 more languages, detected from the speech. Text 0.07 s after you let go of a short dictation, 0.18 s after 23 s.
  - **Parakeet Unified English**: English only, with punctuation.
- **Language**: detect automatically, English, or Spanish (Settings, or one click in the menu).
- **Microphone** (Settings): the one macOS uses (System Settings › Sound › Input, the default) or one you pick. A picked one that is unplugged falls back to the system's. Bluetooth mics (AirPods) take about 3 s to open and switch the headset to call quality; the Mac's own mic or a USB one opens in about 0.3 s.
- **A small pill at the bottom of the screen** while dictating, with a level meter and a timer, then "Pasted", "Copied" or the error. It never takes focus, so the text lands in the app you were typing in.
- **Menu bar icon** that shows the state: a waveform when ready (with a badge after a failed try, or when a permission is missing), a record symbol and a timer while recording, an ellipsis while transcribing, then ✓ or ✕ for a moment. It always shows while the app runs.
- The menu has Start Dictation, Stop and Paste, Cancel, Retry Last Recording (re-sends it after an error), the language, Settings (⌘,) and Quit.
- **Sound cues**: Tink when the mic is live, Pop when recording stops.
- **History** of every transcript in a Markdown file.
- **Agent CLI** (`vtt`) so scripts and AI agents can record, transcribe and read the history.

## Requirements

| What | Version | Notes |
|---|---|---|
| macOS | **26 (Tahoe) or later** | `LSMinimumSystemVersion` 26.0. Tested on macOS 27. |
| Mac | Apple Silicon recommended | Tested on an M4 Pro. Intel is untested. |
| Build tools | Xcode Command Line Tools with Swift 6.2+ | Built and tested with Swift 6.4 (CLT 27.0). Full Xcode is not needed. |
| Disk | 610 MB (Ultra), 600 MB (Unified English) | Each model downloads itself the first time you pick it. |

## Permissions

| Permission | Where to grant | Why | Without it |
|---|---|---|---|
| **Microphone** | Asked on the first recording. System Settings › Privacy & Security › Microphone | To record you | Nothing is recorded |
| **Accessibility** | Settings › Allow, or System Settings › Privacy & Security › **Accessibility** (called **Device Control and Data Access** on macOS 27) | To press ⌘V in the app you are typing in, and for a shortcut of modifiers alone | The text is only copied; you press ⌘V |
| Login item (optional) | Settings › Open at Login | Start with your Mac | Open the app yourself |
| Network | None | Only to download a model the first time | Works offline after that |

> [!WARNING]
> **Rebuilds reset permissions.** Without an Apple Development certificate the app is signed ad hoc, so every rebuild is a
> new app to macOS. It drops the Microphone and Accessibility grants. If text gets copied but not pasted after a
> rebuild, see [Troubleshooting](#troubleshooting).

## Build from source

```sh
xcode-select --install          # Command Line Tools, if you don't have them
git clone https://github.com/jm-avila/voice-to-text-macos.git
cd voice-to-text-macos/VoiceToText
./build.sh --open               # build, install, and start the app
```

`build.sh`:
1. Builds a release binary with `swift build`. Build files go to `~/Library/Developer/VoiceToText`, outside the repo.
2. Installs `~/Applications/VoiceToText.app` and draws its icon from code.
3. Signs it with your Apple Development certificate if you have one, otherwise ad hoc.
4. Links the CLI to `~/.local/bin/vtt`.

| Option | Effect |
|---|---|
| `./build.sh` | Release build and install |
| `./build.sh --debug` | Debug build |
| `./build.sh --open` | Install, then quit the running copy and open the new one |
| `SIGN_IDENTITY="Apple Development: …" ./build.sh` | Sign with a specific certificate |

It is a plain Swift package (`Package.swift`) with no Xcode project. Its one dependency is
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) for Parakeet, pinned to a commit and built
without its optional parts (speech synthesis, diarization). The first build fetches and compiles it (about 2 minutes).

## Set up

1. **Open the app.** A waveform icon appears in the menu bar. Opening the app again shows Settings.
2. **The model.** Parakeet Ultra is the default: it downloads once (610 MB) the first time the app opens, and needs
   nothing else. For English only, pick Parakeet Unified in Settings › Model (600 MB, downloaded on the first pick).
3. **Grant Microphone and Accessibility** (see [Permissions](#permissions)). Settings shows a green check for each when it's ready.
4. Optional: turn on **Open at Login**.

## Models

| Model (Settings) | `vtt` id | Notes |
|---|---|---|
| Parakeet Ultra (English, Spanish, …) | `parakeet-ultra-local` | **Default.** NVIDIA parakeet-tdt-0.6b-v3 post-trained by Moondream. 25 European languages, detected from the speech: English said with Español chosen stays English. The language setting is only a hint for the alphabet; it never translates. |
| Parakeet Unified (English only) | `parakeet-unified-en-local` | NVIDIA Parakeet Unified 0.6B, int8. English only, with punctuation and capitalization; best English accuracy in FluidAudio's LibriSpeech benchmark (2.15% WER vs 2.6% for TDT v3). Ignores the language setting: Spanish comes out as English-sounding words, so pick Ultra for Spanish. |

Only one model is kept in memory: picking the other one replaces it. Each loads in about 0.1 s once downloaded.

### Speed

From letting go of the shortcut to the text, Parakeet Ultra on an M4 Pro (`say` clips through the app, median of 5,
without the paste): **0.07 s** for 2–4 s of speech, **0.115 s** for 7 s, **0.17–0.19 s** for 23 s. Through the
MacBook's own mic: opening the mic 0.40 s, then 0.09–0.17 s after you let go.

The model gets the recorder's samples from memory at key-up, so nothing waits for the m4a to be finished, read back and
resampled. The file is still saved, for Retry. Opening the mic takes longer than transcribing: with ⌃. you wait for it
before you talk (the pill says "Speak now" when it's live); with ⌥⌘ it opens while you hold the keys.

Measure your own dictations: `vtt start; sleep 5; vtt stop` prints `latencyMs` (key-up to text).

## Use

| Action | How |
|---|---|
| Start dictating | ⌃. (wait for the Tink and the red "Speak now"; the pill says "Opening the mic… wait" until then). With ⌥⌘ (Settings › Shortcut) the mic opens while you hold the keys, so you can talk as you let go. |
| Stop, transcribe, paste | ⌃. again |
| Cancel | Menu › Cancel Recording, or `vtt cancel` |
| Retry after an error | Menu › Retry Last Recording (re-sends the saved recording) |
| See all transcripts | Settings › History › Show in Finder, or `vtt history list` |

### From the shell or an agent: `vtt`

Every reply is one JSON object.

```sh
vtt status                                # state, model, language, mic / Accessibility, history count
vtt transcribe ~/Desktop/memo.m4a         # any audio file (m4a, mp3, wav, …), not saved to history
vtt start && sleep 5 && vtt stop          # record from the mic, print the text, save to history
vtt stop --paste                          # …and paste it into the front app
vtt history list --limit 3
vtt settings update --model parakeet-unified-en-local --language en
vtt help                                  # every command
```

Exit codes: 0 ok, 1 error, 2 usage, 3 not found, 4 app not running. There is a skill for agents in
[`VoiceToText/.claude/skills/vtt/SKILL.md`](VoiceToText/.claude/skills/vtt/SKILL.md).

## Files and privacy

Everything lives in `~/Library/Application Support/voice-to-text/`:

| File | What | Kept |
|---|---|---|
| `history.md` | Every transcript (`## yyyy-MM-dd HH:mm:ss`, blank line, text) | Forever, append-only |
| `settings.json` | Model, language, sounds, shortcut, microphone | |
| `last-recording.m4a` | The latest recording, for Retry | Replaced on the next one |
| `agent.sock` | Socket for `vtt` | While the app runs |

The models live in `~/Library/Application Support/FluidAudio/Models/`. Audio never leaves your Mac.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Text is copied but not pasted | Accessibility is off, usually after a rebuild. Check `vtt status` for `"accessibility": false`. Run `tccutil reset Accessibility com.jmavila.voicetotext`, then turn VoiceToText on again in System Settings › Privacy & Security › Accessibility (Device Control and Data Access on macOS 27). An old entry whose switch won't stay on needs this reset. |
| Nothing happens on ⌃. | Is the menu bar icon there? If Settings says "Another app uses ⌃.", turn the shortcut off in that app (for example the Hammerspoon version) or change it. |
| "Nothing heard" | Microphone not granted, or you talked before the Tink. |
| Spanish comes out as English words | Parakeet Unified is English only: pick Parakeet Ultra in Settings › Model. |
| A model "did not load" | The first download needs the network. Settings › Try Again, or dictate again. |
| `vtt` says the app is not running (exit 4) | Open `~/Applications/VoiceToText.app`. |

## Development

```sh
cd VoiceToText
tools/test.sh .        # 31 unit tests (the real-model ones run when the models are downloaded)
tools/selftest.sh      # 117 in-app checks with a fake mic and transcriber
tools/snap.sh          # screenshots of every pill state and Settings, light and dark
```

Architecture, checks and design rules are in [`VoiceToText/README.md`](VoiceToText/README.md) and
[`VoiceToText/CLAUDE.md`](VoiceToText/CLAUDE.md). The user stories are in
[`VoiceToText/docs/STORIES.md`](VoiceToText/docs/STORIES.md).

## Legacy: Hammerspoon + bash version

The first version: a bash script (`voice-to-text`) driven by a Hammerspoon hotkey, recording with `ffmpeg`. It uses
the same shortcut, history file and Keychain key, so **run only one of the two**. The full specification is in
[`SPEC.md`](SPEC.md).

```
ctrl+.  →  Hammerspoon (Lua)  →  voice-to-text (bash)  →  ffmpeg (mic → .m4a)
                                                        →  OpenAI API (audio → text)
        ←  cmd+v at cursor    ←  transcript on stdout   →  history.md
```

**Install:** `./install.sh` (safe to re-run). It:
1. Installs `ffmpeg` and Hammerspoon with Homebrew.
2. Adds `dofile("<repo>/voice-to-text.lua")` to `~/.hammerspoon/init.lua`.
3. Stores your OpenAI key in the Keychain.
4. Enables Hammerspoon at login.

Then grant Accessibility and Microphone to **Hammerspoon**.

**Use:** ⌃. to start and stop. The script also works on its own:

```sh
./voice-to-text start | stop | toggle | status
./voice-to-text transcribe file.m4a
./voice-to-text history 3
```

**Configure** (defaults at the top of `voice-to-text`, since Hammerspoon doesn't read your shell profile):

| Setting | Variable | Default |
|---|---|---|
| Model | `VTT_MODEL` | `gpt-4o-transcribe` |
| Microphone | `VTT_MIC` | `:default` |
| Mic start timeout | `VTT_START_TIMEOUT` | `10` s |
| History file | `VTT_HISTORY` | `~/Library/Application Support/voice-to-text/history.md` |
| API base URL | `OPENAI_BASE_URL` | `https://api.openai.com/v1` |

The hotkey and sound cues are `M.hotkey` and `M.sounds` in `voice-to-text.lua`. Reload with `hs -c 'hs.reload()'`.
Tests: `bash test.sh` (`--live` also calls the API).

**Switch to the app:**
1. Comment out the `dofile` line in `~/.hammerspoon/init.lua` and reload Hammerspoon.
2. Open VoiceToText and grant it Microphone and Accessibility.

To go back, quit VoiceToText and restore the line.

## License

[MIT](LICENSE).

The Parakeet models are not in this repo: they download from Hugging Face on first use.
[Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra) (Moondream, post-trained from NVIDIA's
[parakeet-tdt-0.6b-v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)) is licensed CC-BY-4.0; the Core ML build is
[FluidInference/parakeet-ultra-coreml](https://huggingface.co/FluidInference/parakeet-ultra-coreml).
[Parakeet Unified English](https://huggingface.co/nvidia/parakeet-unified-en-0.6b) (NVIDIA) is licensed CC-BY-4.0; the Core ML build is
[FluidInference/parakeet-unified-en-0.6b-coreml](https://huggingface.co/FluidInference/parakeet-unified-en-0.6b-coreml).
