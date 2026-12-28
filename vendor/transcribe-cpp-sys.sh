#!/bin/sh
# Regenerates vendor/transcribe-cpp-sys: the crate from the cargo registry, plus the Yada patch,
# minus the ggml backends that are useless on macOS. See vendor/README.md.
#
#   vendor/transcribe-cpp-sys.sh            # from the repository root
#
# The crate must be in the local registry: `cargo fetch` in any project that depends on it puts it there.
set -eu
VERSION=0.6.0
cd "$(dirname "$0")"
SRC=$(ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/transcribe-cpp-sys-$VERSION 2>/dev/null | head -1)
[ -n "$SRC" ] || { echo "transcribe-cpp-sys-$VERSION is not in the cargo registry" >&2; exit 1; }

rm -rf transcribe-cpp-sys
cp -R "$SRC" transcribe-cpp-sys
(cd transcribe-cpp-sys && patch -p1 < ../transcribe-cpp-sys.patch)

# Yada runs on Metal (and CPU). The other backends are only compiled when their CMake option is on.
# Removing them keeps the repository light.
for b in cann cuda et hexagon hip musa opencl openvino sycl virtgpu vulkan webgpu zdnn zendnn; do
    rm -rf "transcribe-cpp-sys/ggml/src/ggml-$b"
done
echo "vendor/transcribe-cpp-sys regenerated ($VERSION + Yada patch)"
