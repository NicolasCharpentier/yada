#!/usr/bin/env bash
# Builds, assembles, signs and launches Yada.app (dev.yada.app). Signed with "Yada Dev" if that
# certificate exists (scripts/setup-signing.sh), ad hoc otherwise.
#   YADA_NO_LAUNCH=1  build and sign, without stopping or launching anything
#   ./run-app.sh --shortcut cmd+shift+e   options go to the app
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$APP_DIR"
BLOOD_VERSION="0.0.23"
export PATH="$HOME/.blood/bin:$PATH"
if ! command -v blood >/dev/null 2>&1; then
    echo "Blood $BLOOD_VERSION is missing: see app/README.md, Install Blood." >&2
    exit 1
fi
case "$(blood --version 2>&1)" in
    *"$BLOOD_VERSION"*) ;;
    *) echo "Warning: written for Blood $BLOOD_VERSION, found: $(blood --version 2>&1 | head -1)" >&2 ;;
esac

./scripts/build-engine.sh
mkdir -p build
blood build -o build/yada

# Assembled aside, then swapped: the running app keeps its bundle until it stops.
APP="$APP_DIR/build/Yada.app"
FRESH="$APP_DIR/build/bundle/Yada.app"
rm -rf "$FRESH"
mkdir -p "$FRESH/Contents/MacOS" "$FRESH/Contents/Resources/themes"
cp build/yada "$FRESH/Contents/MacOS/yada"
cp src/canvas.metal "$FRESH/Contents/Resources/"
[ -f resources/AppIcon.icns ] && cp resources/AppIcon.icns "$FRESH/Contents/Resources/AppIcon.icns"
for d in src/themes/*/; do
    id="$(basename "$d")"
    mkdir -p "$FRESH/Contents/Resources/themes/$id"
    find "$d" -maxdepth 1 -type f ! -name '*.blood' -exec cp {} "$FRESH/Contents/Resources/themes/$id/" \;
done

cat > "$FRESH/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Yada</string>
    <key>CFBundleDisplayName</key>
    <string>Yada</string>
    <key>CFBundleIdentifier</key>
    <string>dev.yada.app</string>
    <key>CFBundleExecutable</key>
    <string>yada</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Yada listens to you to write what you dictate. Audio never leaves this Mac.</string>
</dict>
</plist>
PLIST

SIGN_NAME="${YADA_SIGN_IDENTITY:-Yada Dev}"
SIGN_HASH="$(security find-identity -p codesigning 2>/dev/null \
    | awk -v name="\"$SIGN_NAME\"" 'index($0, name) > 0 { print $2; exit }')"
if [ -n "$SIGN_HASH" ]; then
    echo "Signing with $SIGN_NAME ($SIGN_HASH)"
else
    SIGN_HASH="-"
    echo "Warning: no $SIGN_NAME certificate, signing ad hoc (macOS will ask for permissions again after each build; see scripts/setup-signing.sh)."
fi
codesign --force --deep --sign "$SIGN_HASH" --identifier dev.yada.app "$FRESH" >/dev/null

if [ "${YADA_NO_LAUNCH:-0}" != 1 ]; then
    # Any Yada app, one from another checkout included: they share the shortcut and the history.
    # Never a capture or a trial in progress (binaries outside a Yada.app).
    BINARY="/Yada.app/Contents/MacOS/yada"
    running() { ps -Ao pid=,command= | awk -v b="$BINARY" '{ p = $1; sub(/^ *[0-9]+ +/, ""); if (index($0, b) > 0 && $0 !~ /awk/) print p }'; }
    if [ -n "$(running)" ]; then
        echo "Stopping the running Yada…"
        running | xargs kill || true
        for _ in $(seq 1 30); do [ -z "$(running)" ] && break; sleep 0.1; done
    fi
fi
rm -rf "$APP"
mv "$FRESH" "$APP"
echo "Ready: $APP"
[ "${YADA_NO_LAUNCH:-0}" = 1 ] && exit 0

LOG="$HOME/Library/Logs/yada.log"
: > "$LOG"
echo "Launching (log: $LOG)"
open --stdout "$LOG" --stderr "$LOG" "$APP" --args "$@"
