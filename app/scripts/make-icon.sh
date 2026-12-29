#!/usr/bin/env bash
# Regenerates app/resources/AppIcon.icns from scripts/app-icon.m using iconutil.
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$APP_DIR/resources/AppIcon.icns"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

clang -O2 -fobjc-arc -framework AppKit "$APP_DIR/scripts/app-icon.m" -o "$WORK/app-icon"

ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET" "$APP_DIR/resources"

# Render a crisp 1024x1024 master and derive every macOS iconset size.
"$WORK/app-icon" 1024 "$ICONSET/icon_512x512@2x.png"
for spec in \
    "16:icon_16x16.png" \
    "32:icon_16x16@2x.png" \
    "32:icon_32x32.png" \
    "64:icon_32x32@2x.png" \
    "128:icon_128x128.png" \
    "256:icon_128x128@2x.png" \
    "256:icon_256x256.png" \
    "512:icon_256x256@2x.png" \
    "512:icon_512x512.png"
do
    px="${spec%%:*}"
    name="${spec#*:}"
    sips -z "$px" "$px" "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/$name" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$OUT"
echo "Generated $OUT"
