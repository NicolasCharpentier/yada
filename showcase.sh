#!/usr/bin/env bash
# The showcase: every window of a theme, live, in a single window. The installed app is left alone.
# Options: --theme ID, --light, --dark, --output IMAGE.png (no window).
set -euo pipefail
cd "$(dirname "$0")/app"
export PATH="$HOME/.blood/bin:$PATH"
./scripts/build-engine.sh
mkdir -p build
blood build -o build/yada
exec ./build/yada --showcase "$@"
