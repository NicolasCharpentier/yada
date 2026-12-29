#!/usr/bin/env bash
# End-to-end trial on the real signed bundle, launched with `open` like run-app.sh does: real
# shortcut, window, engine and models. The microphone is a WAV file and the system is fake: nothing
# is listened to, pasted or copied, and no permission is requested.
#
# Nothing shows up either: the window exists but never reaches the screen (the trial checks it), the
# app is neither activated nor in the Dock, and Escape is not grabbed from the keyboard.
#
#   scripts/bundle-trial.sh              startup, warm, cold, cancel; exit code 1 if one fails
#   scripts/bundle-trial.sh warm disk    only these cases
#     startup  empty caches, dictation 12 s after launch: the very first one
#     cold     empty caches, dictation 1 s after launch: the worst case
#     shaders  only the shader cache is empty; disk: only the models are out of the disk cache
#     warm     everything cached; cancel: Escape during a cold load
#   NO_BUILD=1                           reuse the trial bundle already built
#   WAV=file.wav                         another clip (16 kHz mono)
#   FIRST_MAX_MS, COLD_MAX_MS, GAP_MAX_MS   thresholds (2500, 15000, 300)
#
# The bundle has its own identifier (dev.yada.trial), hence its own shader cache: "cold" empties it
# without touching the user's.
set -euo pipefail
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$APP_DIR"
ID=dev.yada.trial
APP="$APP_DIR/build/bundle-trial/Yada Trial.app"
WAV="$(cd "$(dirname "${WAV:-tests/audio/two-sentences-stop.wav}")" && pwd)/$(basename "${WAV:-two-sentences-stop.wav}")"
MODELS="$HOME/Library/Application Support/yada/modeles"
SHADERS="$(getconf DARWIN_USER_CACHE_DIR)$ID"
[ $# -gt 0 ] || set -- startup warm cold cancel

LOCK=/tmp/yada-measure.lock
until mkdir "$LOCK" 2>/dev/null; do sleep 2; done
trap 'rmdir "$LOCK"' EXIT

if [ "${NO_BUILD:-0}" != 1 ]; then
    YADA_NO_LAUNCH=1 ./run-app.sh >/dev/null
    rm -rf "$APP"; mkdir -p "$(dirname "$APP")"
    cp -cR "build/Yada.app" "$APP"
    plutil -replace CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
    identity="$(security find-identity -p codesigning 2>/dev/null | awk '/"Yada Dev"/ { print $2; exit }')"
    codesign --force --deep --sign "${identity:--}" --identifier "$ID" "$APP" 2>/dev/null
    clang -O1 scripts/file-cache.c -o build/bundle-trial/file-cache
fi

failures=0
for name in "$@"; do
    gesture=dictation; after=1; max=${FIRST_MAX_MS:-2500}
    case "$name" in
        startup|cold) [ $name = cold ] && max=${COLD_MAX_MS:-15000} || after=12; rm -rf "$SHADERS"; build/bundle-trial/file-cache -e "$MODELS"/nemotron-3.5-*.gguf "$MODELS"/cohere-transcribe-2.0-Q8_0.gguf ;;
        shaders) max=${COLD_MAX_MS:-15000}; rm -rf "$SHADERS" ;;
        disk) build/bundle-trial/file-cache -e "$MODELS"/nemotron-3.5-*.gguf "$MODELS"/cohere-transcribe-2.0-Q8_0.gguf ;;
        cancel) rm -rf "$SHADERS"; gesture=cancel ;;
        warm) ;;
        *) echo "unknown case: $name" >&2; exit 2 ;;
    esac
    log="build/bundle-trial/$name.log"; : > "$log"
    echo "=== $name · $(sysctl -n vm.swapusage)"
    open -g -j -n -W --stdout "$APP_DIR/$log" --stderr "$APP_DIR/$log" "$APP" --args --wav "$WAV" --trial "$gesture" --after "$after" --shortcut cmd+ctrl+alt+shift+b ${OPTIONS:-}
    cat "$log"
    line="$(grep 'TRIAL {' "$log" || true)"
    field() { sed -n "s/.*\"$1\":\([0-9-]*\).*/\1/p" <<< "$line"; }
    reason=""
    [ -n "$line" ] || reason="no result"
    if [ -n "$line" ]; then
        [ "$(field max_gap_ms)" -le "${GAP_MAX_MS:-300}" ] || reason="UI frozen for $(field max_gap_ms) ms"
        if [ $gesture = dictation ]; then [ "$(field first_text_ms)" -le "$max" ] || reason="first text at $(field first_text_ms) ms, over $max"; fi
    fi
    if [ -n "$reason" ]; then echo "FAILED $name: $reason"; failures=$((failures + 1)); else echo "OK    $name"; fi
done
exit $((failures > 0))
