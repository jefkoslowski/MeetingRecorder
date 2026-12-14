#!/bin/sh
# Builds whisper.cpp (pinned tag, Metal shaders embedded) into static libraries under build/whisper.
# Needs git and cmake on PATH. Skips the work when the libraries for this tag already exist.
# ARCHS (space separated, as Xcode sets it) picks the architectures; the default is this Mac's.
set -eu
TAG=v1.9.6
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/whisper"
ARCHS="${ARCHS:-$(uname -m)}"
STAMP="$OUT/stamp-$TAG-$(echo "$ARCHS" | tr ' ' '-')"
[ -f "$STAMP" ] && exit 0
# A universal library holds both slices, so a one-architecture build reuses it; the linker takes the slice it needs.
UNIVERSAL="$OUT/stamp-$TAG-arm64-x86_64"
if [ "$ARCHS" = arm64 ] || [ "$ARCHS" = x86_64 ]; then [ -f "$UNIVERSAL" ] && exit 0; fi
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v cmake >/dev/null || { echo "error: cmake is needed to build whisper.cpp (brew install cmake)" >&2; exit 1; }
SRC="$ROOT/build/whisper-src"
if [ ! -d "$SRC" ]; then
  # git prints a warning for each pinned tag it reads; its output is shown only when the clone fails.
  err=$(git clone --quiet --depth 1 --branch "$TAG" https://github.com/ggml-org/whisper.cpp "$SRC" 2>&1) || { printf '%s\n' "$err" >&2; exit 1; }
fi
BUILD="$ROOT/build/whisper-build"
rm -rf "$BUILD" "$OUT"
mkdir -p "$OUT/lib" "$OUT/include"
OSX_ARCHS=$(echo "$ARCHS" | tr ' ' ';')
cmake -S "$SRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$OSX_ARCHS" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_EXAMPLES=OFF \
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_BLAS_DEFAULT=ON -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF >/dev/null
cmake --build "$BUILD" --config Release -j "$(sysctl -n hw.ncpu)" >/dev/null
# One library with everything, so the app links a single name.
# The working copy's path can hold spaces, so the list is built as arguments, never split from text.
set --
for lib in $(find "$BUILD" -name '*.a' | tr ' ' '\001'); do set -- "$@" "$(printf '%s' "$lib" | tr '\001' ' ')"; done
libtool -static -o "$OUT/lib/libwhisper_all.a" "$@" 2>/dev/null
cp "$SRC/include/whisper.h" "$SRC/ggml/include/"*.h "$OUT/include/"
touch "$STAMP"
