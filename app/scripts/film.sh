#!/usr/bin/env bash
# Films a scene with the app's real drawing, light and dark, without a window: build/films/<scene>-<look>.mp4.
# By default the first launch from end to end, macOS and the download being simulated (src/first_launch.blood).
#   scripts/film.sh [scene] [size]     NO_BUILD=1: reuse build/yada      needs ffmpeg
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.blood/bin:$PATH"
SCENE="${1:-first-launch}"
SIZE="${2:-960x680}"
command -v ffmpeg >/dev/null || { echo "ffmpeg is missing: brew install ffmpeg" >&2; exit 1; }
if [ "${NO_BUILD:-0}" != 1 ]; then
    ./scripts/build-engine.sh
    blood build -o build/yada
fi
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
mkdir -p build/films
film() {
    ./build/yada --capture --theme "${THEME:-gallium}" "--$1" --state "$SCENE" --size "$SIZE" --at 0 --frames 0 --interval 0.033333333 --output "$TEMP/$1"
    ffmpeg -y -loglevel error -framerate 30 -pattern_type glob -i "$TEMP/$1/*.png" -vf "scale=trunc(iw/2)*2:trunc(ih/2)*2" \
        -c:v libx264 -crf 18 -pix_fmt yuv420p -movflags +faststart "build/films/$SCENE-$1.mp4"
    echo "$PWD/build/films/$SCENE-$1.mp4"
}
film light & light=$!
film dark & dark=$!
wait "$light"
wait "$dark"
