#!/bin/zsh
# End-to-end check of voice command mode (S-020) with no microphone and no key.
# A test copy (APP_STORE in /tmp, APP_FAKE_MIC) hears `say` clips: the listener's
# idle microphone through `vtt voice hear`, the dictation's through APP_FAKE_MIC.
# The words are recognized by Apple's on-device speech, the real one, and the
# dictation by Parakeet (610 MB, downloaded the first time). Nothing is pasted
# into your apps unless the copy has Accessibility; the text goes to the clipboard.
#   --mic  the real microphone instead: `say` speaks the phrases through the
#          speakers and the test copy hears the room (about 1 minute; turn the
#          volume up and stay quiet). Hands free: it takes no keys and no focus,
#          and never pastes (APP_NO_PASTE); the text replaces your clipboard.
#          The copy needs the Microphone allowed (macOS asks once).
# Usage: tools/voice-e2e.sh [--mic]  (after ./build.sh)
#        tools/voice-e2e.sh --help
set -uo pipefail
if [[ ${1:-} == -h || ${1:-} == --help ]]; then sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0; fi
cli=~/Applications/VoiceToText.app/Contents/MacOS/VoiceToText
export APP_STORE=/tmp/VoiceToText-voice.store
export APP_AGENT_SOCKET=$APP_STORE.sock
work=$(mktemp -d)
export APP_FAKE_MIC=$work/mic.m4a
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
# Reads one value from a JSON reply. The expressions are fixed strings in this script.
json() { python3 -I -c "import json,sys; d=json.loads(sys.argv[1]); print(eval(sys.argv[2], {'d': d}))" "$1" "$2" 2>/dev/null; }
has() { [[ ${(L)1} == *${(L)2}* ]]; }
quit_copy() { local pid=$(lsof -t "$APP_AGENT_SOCKET" 2>/dev/null | head -1); [[ -n "$pid" ]] && kill "$pid" 2>/dev/null; sleep 0.5; }
cleanup() { quit_copy; rm -rf "$work"; }
trap cleanup EXIT
state() { json "$("$cli" status --json)" "d['state']"; }
voice() { json "$("$cli" status --json)" "d['voice']$1"; }
# Waits (up to $2 seconds, default 20) for the state $1.
wait_state() { for i in $(seq $(( ${2:-20} * 5 ))); do [[ $(state) == $1 ]] && return 0; sleep 0.2; done; return 1; }
newest() { json "$("$cli" history list --limit 1 --json)" "d['entries'][0]['text'] if d['entries'] else ''"; }
total() { json "$("$cli" history list --limit 1 --json)" "d['total']"; }
# A clip: clip <name> <voice> <text>. `[[slnc 2000]]` is two seconds of quiet.
clip() { say -v "$2" -o "$work/$1.aiff" "$3" && afconvert -f m4af -d aac "$work/$1.aiff" "$work/$1.m4a"; }
# What the dictation's microphone will play.
mic() { cp "$work/$1.m4a" "$APP_FAKE_MIC"; }
seconds() { afinfo "$work/$1.m4a" | awk '/estimated duration/ {print $3}'; }

english=Samantha; spanish=Mónica

if [[ ${1:-} == --mic ]]; then
  unset APP_FAKE_MIC
  export APP_NO_PASTE=1
  quit_copy; rm -rf "$APP_STORE"; mkdir -p "$APP_STORE"
  "$cli" settings update --voice-commands true --language es --json >/dev/null
  for i in {1..120}; do [[ $(voice "['status']") != preparing ]] && break; sleep 0.5; done
  if [[ $(voice "['listening']") != True ]]; then
    echo "FAIL not listening: $(voice "") (microphone: $(json "$("$cli" status --json)" "d['microphone']")). Allow the Microphone for VoiceToText and run again."
    exit 1
  fi
  pass "S-020 mic: listening through the real microphone ($(voice "['locales']"))"
  sleep 1
  say -v $english "I told him to start dictation tomorrow morning."; sleep 1.5
  [[ $(state) == idle ]] && pass "S-020 mic: normal speech starts nothing (utterances checked: $(voice "['checked']"))" || { fail "S-020 mic: normal speech started a dictation"; "$cli" cancel --json >/dev/null; }
  say -v $english "Start dictation."
  if wait_state recording 8; then
    pass "S-020 mic: \"start dictation\" starts (heard \"$(voice "['lastCommand']['text']")\")"
    sleep 1
    say -v $spanish "Esta es una prueba del modo de comandos de voz."; sleep 0.8
    say -v $spanish "Terminar dictado."
    if wait_state idle 20; then
      text=$(newest)
      has "$text" "prueba" && ! has "$text" "terminar" && pass "S-020 mic: \"terminar dictado\" stops, text: \"$text\"" || fail "S-020 mic: text \"$text\""
    else
      fail "S-020 mic: the stop phrase was not heard ($(voice ""))"; "$cli" cancel --json >/dev/null
    fi
  else
    fail "S-020 mic: the start phrase was not heard ($(voice ""))"
  fi
  sleep 1.5
  before=$(total)
  say -v $spanish "Empezar dictado."
  if wait_state recording 8; then
    sleep 1
    say -v $english "This one is thrown away."; sleep 0.8
    say -v $english "Cancel dictation."
    wait_state idle 20 && [[ $(total) == $before && $(json "$("$cli" status --json)" "d['lastOutcome']") == canceled ]] \
      && pass "S-020 mic: \"empezar dictado\" starts and \"cancel dictation\" discards" || { fail "S-020 mic: cancel ($(voice ""))"; "$cli" cancel --json >/dev/null; }
  else
    fail "S-020 mic: the Spanish start phrase was not heard ($(voice ""))"
  fi
  "$cli" settings update --voice-commands false --json >/dev/null
  say -v $english "Start dictation."; sleep 1.5
  [[ $(state) == idle && $(voice "['listening']") == False ]] && pass "S-020 mic: off, nothing is heard" || fail "S-020 mic: heard while off"
  echo
  (( fails == 0 )) && echo "VOICE E2E (mic) PASS" || echo "VOICE E2E (mic) FAIL $fails"
  exit $(( fails > 0 ))
fi

clip start-en $english "Start dictation."
clip start-es $spanish "Empezar dictado."
clip normal-en $english "I told him to start dictation tomorrow morning."
clip normal-es $spanish "Mañana vamos a empezar el dictado de la carta."
clip near-en $english "Start the station."
clip dict-en $english "Please move our sync to Thursday at four. [[slnc 800]] Stop dictation. [[slnc 2500]]"
clip dict-es $spanish "Mueve la reunión al jueves a las cuatro. [[slnc 800]] Terminar dictado. [[slnc 2500]]"
clip flow-en $english "See you tomorrow at the office stop dictation. [[slnc 2500]]"
clip cancel-es $spanish "Esto no vale, lo repito luego. [[slnc 800]] Cancelar dictado. [[slnc 2500]]"
clip middle-en $english "We say stop dictation at the end of every message and then we keep talking about something else. [[slnc 2500]]"
mic dict-en

quit_copy; rm -rf "$APP_STORE"; mkdir -p "$APP_STORE"

# Off by default: nothing listens.
st=$("$cli" status --json)
[[ $(json "$st" "d['voice']['enabled']") == False && $(json "$st" "d['voice']['listening']") == False && $(json "$st" "d['voice']['status']") == off ]] \
  && pass "S-020 voice commands are off by default" || fail "S-020 off by default ($st)"
"$cli" voice hear "$work/start-en.m4a" --json >/dev/null 2>&1; code=$?
[[ $code == 1 && $(state) == idle ]] && pass "S-020 off, a start phrase is not heard (exit 1)" || fail "S-020 heard while off (exit $code, $(state))"

# On: the speech models for Spanish and English, then listening. No permission of its own.
up=$("$cli" settings update --voice-commands true --model parakeet-ultra-local --language es --json)
[[ $(json "$up" "d['voiceCommands']") == True ]] && pass "S-020 settings update turns voice commands on" || fail "S-020 turn on ($up)"
echo "     waiting for the speech models (a download the first time)…"
for i in {1..600}; do [[ $(voice "['status']") != preparing ]] && break; sleep 0.5; done
st=$("$cli" status --json)
[[ $(json "$st" "d['voice']['listening']") == True && $(json "$st" "d['voice']['locales']") == "['es-ES', 'en-US']" ]] \
  && pass "S-020 it listens in Spanish and English (Apple's on-device speech, permission: $(json "$st" "d['voice']['permission']"))" \
  || fail "S-020 listening ($(json "$st" "d['voice']"))"
echo "     waiting for Parakeet (the dictation model; 610 MB the first time)…"
for i in {1..1200}; do [[ $(json "$("$cli" status --json)" "d['parakeetLoaded']") == True ]] && break; sleep 0.5; done

# Normal speech with the words in it, and a near miss: nothing starts.
for name in normal-en normal-es near-en; do
  heard=$("$cli" voice hear "$work/$name.m4a" --json)
  [[ $(json "$heard" "d['checked']") == 1 && $(json "$heard" "d['state']") == idle && $(json "$heard" "'lastCommand' in d") == False ]] \
    && pass "S-020 $name is recognized and starts nothing" || fail "S-020 $name ($heard)"
done

# Start by voice, dictate, stop by voice: English, then Spanish.
dictate() {   # dictate <start clip> <mic clip> <kept word> <command word>...
  local start=$1 clip=$2 kept=$3; shift 3
  mic $clip
  local heard=$("$cli" voice hear "$work/$start.m4a" --json)
  if [[ $(json "$heard" "d['lastCommand']['command']") == start ]] && wait_state recording 5; then
    pass "S-020 $start starts a dictation (heard \"$(json "$heard" "d['lastCommand']['text']")\")"
  else
    fail "S-020 $start ($heard)"; "$cli" cancel --json >/dev/null; return
  fi
  if wait_state idle 25; then
    local text=$(newest) ok=true
    has "$text" "$kept" || ok=false
    for word in "$@"; do has "$text" "$word" && ok=false; done
    [[ $(voice "['lastCommand']['command']") == stop ]] || ok=false
    $ok && pass "S-020 $clip stops by voice, and the text has no command: \"$text\"" || fail "S-020 $clip text \"$text\" ($(voice "['lastCommand']"))"
  else
    fail "S-020 $clip never stopped"; "$cli" cancel --json >/dev/null
  fi
}
dictate start-en dict-en "thursday" "stop" "dictation"
dictate start-es dict-es "jueves" "terminar" "dictado"
dictate start-es flow-en "tomorrow" "stop" "dictation"
[[ $(voice "['listening']") == True ]] && pass "S-020 after a dictation it listens again" || fail "S-020 not listening after ($(voice ""))"

# Cancel by voice: nothing is saved.
before=$(total)
mic cancel-es
"$cli" voice hear "$work/start-en.m4a" --json >/dev/null
wait_state recording 5 && wait_state idle 25
st=$("$cli" status --json)
[[ $(total) == $before && $(json "$st" "d['voice']['lastCommand']['command']") == cancel && $(json "$st" "d['lastOutcome']") == canceled ]] \
  && pass "S-020 the cancel phrase discards the recording" || fail "S-020 cancel ($(total) vs $before, $st)"

# Started as the shortcut does (vtt start), stopped by voice.
mic dict-en
"$cli" start --json >/dev/null
if wait_state idle 25; then
  text=$(newest)
  has "$text" "thursday" && ! has "$text" "dictation" && pass "S-020 a dictation started without the voice stops by voice: \"$text\"" || fail "S-020 mixed \"$text\""
else
  fail "S-020 mixed never stopped"; "$cli" cancel --json >/dev/null
fi

# The stop phrase in the middle of a sentence does not stop.
mic middle-en
"$cli" start --json >/dev/null
sleep $(( $(seconds middle-en) + 1 ))
[[ $(state) == recording ]] && pass "S-020 the stop phrase inside a sentence keeps recording" || fail "S-020 middle stopped ($(voice "['lastCommand']"))"
"$cli" cancel --json >/dev/null

# Off again: nothing is heard, idle or recording.
"$cli" settings update --voice-commands false --json >/dev/null
st=$("$cli" status --json)
[[ $(json "$st" "d['voice']['listening']") == False && $(json "$st" "d['voice']['status']") == off ]] \
  && pass "S-020 turned off, it stops listening" || fail "S-020 off ($st)"
"$cli" voice hear "$work/start-en.m4a" --json >/dev/null 2>&1; code=$?
[[ $code == 1 && $(state) == idle ]] && pass "S-020 off, the start phrase starts nothing" || fail "S-020 heard while off (exit $code)"
mic dict-en
"$cli" start --json >/dev/null
sleep $(( $(seconds dict-en) + 1 ))
if [[ $(state) == recording ]]; then
  text=$(json "$("$cli" stop --json)" "d['text']")
  has "$text" "stop dictation" && pass "S-020 off, the stop phrase is just words: \"$text\"" || fail "S-020 off text \"$text\""
else
  fail "S-020 off, it still stopped by voice"
fi

echo
(( fails == 0 )) && echo "VOICE E2E PASS" || echo "VOICE E2E FAIL $fails"
exit $(( fails > 0 ))
