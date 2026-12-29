#!/usr/bin/env bash
# Builds and runs the native system trials. Icon and menu images go to the given folder (default:
# build/system-trials).
set -euo pipefail
cd "$(dirname "$0")/../../.."
OUTPUT="${1:-build/system-trials}"
mkdir -p "$OUTPUT"
clang -std=gnu23 -fobjc-arc -O1 -g -Wall -Wno-deprecated-declarations ${TRIAL_FLAGS:-} src/system/trials/trials.m -o "$OUTPUT/trials" \
    -framework AppKit -framework Carbon -framework AVFoundation -framework ApplicationServices -framework QuartzCore -framework ServiceManagement
"$OUTPUT/trials" "$OUTPUT"
