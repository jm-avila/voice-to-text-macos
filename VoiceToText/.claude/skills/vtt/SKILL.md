---
name: vtt
description: Drive the VoiceToText dictation app on this Mac from the shell with the `vtt` command. Transcribe an audio file (OpenAI or the local Whisper model), record from the microphone and get the text back, read the user's past dictations, or change the model and language. Use when the user asks to transcribe audio, wants to know what they dictated, asks you to listen or take a voice note, or names VoiceToText or vtt.
---

# vtt

`vtt` runs commands in the VoiceToText menu bar app. The HUD and menu bar show what you do, live.
If the app is closed, the command opens it in the background.

## Rules

- Always add `--json` and read the JSON. Exit 0 means ok. Otherwise read `error.code` and `error.message`, and do what
  the message says (exit 2 usage, 3 not found, 4 app not running).
- `transcribe` with an OpenAI model sends the file to OpenAI and costs a little; the local models are free and offline. Use it on files the user pointed you to.
- `start` records the user's microphone. Only start it when the user asks you to listen. Tell them when it is
  live, and always `stop` or `cancel` it.
- History holds what the user said out loud. Quote only what the task needs.
- To try things without real data, put `APP_STORE=/tmp/vtt-test.store` in front of every command. That starts a
  separate test copy that does not take the ⌃. shortcut.

## Main commands

| Command | Does |
| --- | --- |
| `vtt status --json` | state (idle, starting, recording, transcribing), `phase` (also `priming`: ⌥⌘ held, mic opening unseen), `actions` (the commands that work right now: check it instead of guessing), `models` (each local model's `installed`, `residency` off/loading/ready/failed, and `error`), `retry` (what `vtt retry` would send), `waiting` (a dictation waiting for its model), `lastOutcome`, `voice` (voice command mode: `enabled`, `listening`, `status`, `permission`, `locales`, `phrases`, `lastCommand`), model, language, key/mic/Accessibility, history count, last error |
| `vtt transcribe <file> --json` | `{"text": ...}` for an m4a, mp3, wav, … with the current model and language. Not saved |
| `vtt start --json` | Opens the mic and returns once it is live: speech before that is lost |
| `vtt stop --json` | Stops, transcribes, saves to history: `{"text", "saved", "streamed", "inMemory", "latencyMs"}` (key-up to text; `streamed`: local Whisper transcribed it while it was spoken; `inMemory`: Parakeet took the samples from memory, not the file). `--paste` also pastes into the front app |
| `vtt cancel --json` | Stops recording and throws the audio away. While transcribing it stops waiting and keeps the recording for `retry` |
| `vtt retry --json` | Sends the last failed or canceled recording (or dropped file) again and prints the text. `--paste` pastes a recording |
| `vtt history list --limit N --json` | Past transcripts, newest first: `{"entries": [{date, text}], "total", "file"}` |
| `vtt settings update [--model M] [--language es\|auto] [--sounds true\|false] [--microphone NAME\|system] --json` | Only the options given change. `--microphone` takes a name (or part of it) or UID from `vtt status` › `input.devices`. Voice command mode: `--voice-commands true\|false`, `--voice-start`, `--voice-stop`, `--voice-cancel` (phrases separated by commas, two words or more each) |
| `vtt voice say "<text>" --json` | Acts on a phrase as if the voice command listener heard it: `{"heard", "command", "phrase", "acted", "state"}`. Voice commands must be on (`voice.status` `listening` in status) |

Models: `gpt-4o-transcribe`, `gpt-4o-mini-transcribe`, `whisper-1` (OpenAI), `whisper-large-v3-turbo-local` (whisper.cpp on this Mac; `localModel` in status says whether it is ready, `localModelLoaded` whether it is loaded and waiting), and `parakeet-ultra-local` (the default and the fastest: ~0.1 s for a file, on the Neural Engine; `parakeetModel` / `parakeetLoaded` in status; the first pick downloads 610 MB). With Whisper pick the language (`es` or `en`): detection is slower, and a fixed language translates speech in the other one. Parakeet detects the language itself and never translates.
Everything else: `vtt help`, and `vtt help <command>` for its options.
