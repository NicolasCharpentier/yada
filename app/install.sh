#!/usr/bin/env bash
# Builds, signs and installs Yada.app into /Applications/Yada.app (no Gatekeeper quarantine,
# stable local signing identity via scripts/setup-signing.sh), then launches it.
#   YADA_NO_LAUNCH=1           build, sign and install without stopping or launching Yada
#   YADA_INSTALL_DIR=/some/dir install somewhere else (default: /Applications)
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$APP_DIR"

DEST_DIR="${YADA_INSTALL_DIR:-/Applications}"
DEST="$DEST_DIR/Yada.app"
STAGE="$DEST_DIR/.Yada.app.installing"

if [ ! -d "$DEST_DIR" ] || [ ! -w "$DEST_DIR" ]; then
    echo "Cannot write to $DEST_DIR. Make sure your account can write to $DEST_DIR (or set YADA_INSTALL_DIR)." >&2
    exit 1
fi

# Ensure a local signing certificate exists so macOS keeps Microphone & Accessibility across updates.
SIGN_NAME="${YADA_SIGN_IDENTITY:-Yada Dev}"
if [ -z "$(security find-identity -p codesigning 2>/dev/null \
        | awk -v name="\"$SIGN_NAME\"" 'index($0, name) > 0 { print $2; exit }')" ]; then
    if [ "$SIGN_NAME" = "Yada Dev" ]; then
        ./scripts/setup-signing.sh
    fi
fi

YADA_NO_LAUNCH=1 ./run-app.sh

if [ "${YADA_NO_LAUNCH:-0}" != 1 ]; then
    # Any running Yada.app (including a dev checkout): they share the shortcut and history.
    BINARY="/Yada.app/Contents/MacOS/yada"
    running() { ps -Ao pid=,command= | awk -v b="$BINARY" '{ p = $1; sub(/^ *[0-9]+ +/, ""); if (index($0, b) > 0 && $0 !~ /awk/) print p }'; }
    if [ -n "$(running)" ]; then
        echo "Stopping the running Yada…"
        running | xargs kill || true
        for _ in $(seq 1 30); do [ -z "$(running)" ] && break; sleep 0.1; done
    fi
fi

rm -rf "$STAGE"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP_DIR/build/Yada.app" "$STAGE"
xattr -dr com.apple.quarantine "$STAGE" 2>/dev/null || true

rm -rf "$DEST"
mv "$STAGE" "$DEST"
touch "$DEST"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$DEST" 2>/dev/null || true

echo "Installed: $DEST"
[ "${YADA_NO_LAUNCH:-0}" = 1 ] && exit 0

echo "Launching $DEST (log: $HOME/Library/Logs/yada.log)"
if [ $# -gt 0 ]; then
    open "$DEST" --args "$@"
else
    open "$DEST"
fi
