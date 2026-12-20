---
name: vtt
description: Drive the VoiceToText dictation app on this Mac from the shell with the `vtt` command. Transcribe an audio file with Parakeet on this Mac, record from the microphone and get the text back, read the user's past dictations, or change the model and language. Use when the user asks to transcribe audio, wants to know what they dictated, asks you to listen or take a voice note, or names VoiceToText or vtt.
---

# vtt

`vtt` runs commands in the VoiceToText menu bar app. The HUD and menu bar show what you do, live.
The app must be running (it opens at login); otherwise `vtt` exits 4: open `~/Applications/VoiceToText.app`.

## Rules

- Every reply is one JSON object on stdout (`--json` is accepted and changes nothing). Exit 0 means ok. Otherwise read
  `error.code` and `error.message`, and do what the message says (exit 2 usage, 3 not found, 4 app not running).
- Transcription is local and free (Parakeet on the Neural Engine). Use `transcribe` on files the user pointed you to.
- `start` records the user's microphone. Only start it when the user asks you to listen. Tell them when it is
  live, and always `stop` or `cancel` it.
- History holds what the user said out loud. Quote only what the task needs.
- To try things without real data, start a test copy first, then put the same `APP_STORE` in front of every command:
  `APP_STORE=/tmp/vtt-test.store open -g -n ~/Applications/VoiceToText.app --env APP_STORE=/tmp/vtt-test.store`.
  It does not take the global shortcut.

## Commands

| Command | Does |
| --- | --- |
| `vtt status` | `state` (idle, starting, recording, transcribing), `phase` (also `priming`: ⌥⌘ held, mic opening unseen), `actions` (the commands that work right now: check it instead of guessing), `model`, `modelLoaded`, `models` (each model's `installed`, `residency` off/loading/ready/failed, and `error`), `waiting` (a dictation waiting for its model), `language`, `input` (microphones), mic/Accessibility, `canRetry`, `lastOutcome`, `lastError`, history count |
| `vtt transcribe <file>` | `{"text": ...}` for an m4a, mp3, wav, … with the current model and language. Not saved |
| `vtt start` | Opens the mic and returns once it is live: speech before that is lost |
| `vtt stop [--paste]` | Stops, transcribes, saves to history: `{"text", "saved", "inMemory", "latencyMs"}` (`inMemory`: the samples went to the model from memory, not the file). `--paste` also pastes into the front app |
| `vtt cancel` | Stops recording and throws the audio away. While transcribing it stops waiting and keeps the recording for `retry` |
| `vtt retry [--paste]` | Sends the last failed or canceled recording again and prints the text |
| `vtt history list [--limit N]` | Past transcripts, newest first: `{"entries": [{date, text}], "total", "file"}` |
| `vtt settings update [--model M] [--language en\|es\|auto] [--sounds true\|false] [--microphone NAME\|system]` | Only the options given change. `--microphone` takes a UID or part of a name from `vtt status` › `input.devices` |

Models: `parakeet-ultra-local` (the default: 25 European languages, detected from the speech, never translated;
the language is only a hint) and `parakeet-unified-en-local` (English only, with punctuation; ignores the language,
and Spanish comes out as English-sounding words). Each downloads ~600 MB the first time it is picked.
Everything else: `vtt help`, and `vtt help <command>` for its options.
