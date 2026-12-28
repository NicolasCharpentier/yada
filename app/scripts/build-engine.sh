#!/bin/sh
# Builds transcribe.cpp (sources in vendor/, never modified here) as static libraries with Metal
# embedded, into app/build/engine (ignored by git). Does nothing if the result exists.
# FORCE=1 rebuilds.
set -eu
APP="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$APP/../vendor/transcribe-cpp-sys"
OBJ="$APP/build/engine-obj"
OUT="$APP/build/engine"
if [ -f "$OUT/lib/libtranscribe.a" ] && [ -z "${FORCE:-}" ]; then
  echo "engine: already built ($OUT)"; exit 0
fi
# In a worktree: reuse the main checkout's library if its sources are the same.
COMMON="$(git -C "$APP" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
MAIN="${COMMON:+$(dirname "$COMMON")}"
if [ -z "${FORCE:-}" ] && [ -n "$MAIN" ] && [ "$MAIN/app" != "$APP" ] && [ -f "$MAIN/app/build/engine/lib/libtranscribe.a" ] \
  && diff -rq "$SRC" "$MAIN/vendor/transcribe-cpp-sys" >/dev/null 2>&1; then
  # APFS clone (instant, no extra space): Blood refuses symbolic links.
  mkdir -p "$APP/build" && cp -cR "$MAIN/app/build/engine" "$OUT"
  echo "engine: reused from the main checkout"; exit 0
fi
# Same options as bindings/rust/sys/build.rs.
cmake -S "$SRC" -B "$OBJ" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$OUT" -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DTRANSCRIBE_INSTALL=ON -DTRANSCRIBE_BUILD_TESTS=OFF -DTRANSCRIBE_BUILD_EXAMPLES=OFF \
  -DTRANSCRIBE_BUILD_TOOLS=OFF -DTRANSCRIBE_BUILD_SHARED=OFF \
  -DTRANSCRIBE_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF \
  -DTRANSCRIBE_USE_OPENMP=OFF -DTRANSCRIBE_USE_SYSTEM_BLAS=OFF
cmake --build "$OBJ" -j "${JOBS:-4}"
cmake --install "$OBJ"
rm -rf "$OBJ"
echo "engine: $OUT"
