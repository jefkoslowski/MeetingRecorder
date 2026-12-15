#!/bin/sh
# Builds llama.cpp and whisper.cpp (pinned tags, Metal shaders embedded) into static libraries under build/whisper.
# The two share ONE copy of ggml, the tensor library: llama.cpp's. Two copies in one app would define the same symbols and
# the same Objective-C classes, so whisper.cpp's own ggml is never built; its two source files are compiled against
# llama.cpp's headers and linked with llama.cpp's libraries.
# Needs git and cmake on PATH. Skips the work when the libraries for these tags already exist.
# ARCHS (space separated, as Xcode sets it) picks the architectures; the default is this Mac's.
set -eu
WHISPER_TAG=v1.9.6
LLAMA_TAG=b13335
TAG="$WHISPER_TAG-$LLAMA_TAG"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/whisper"
ARCHS="${ARCHS:-$(uname -m)}"
STAMP="$OUT/stamp-$TAG-$(echo "$ARCHS" | tr ' ' '-')"
[ -f "$STAMP" ] && exit 0
# A universal library holds both slices, so a one-architecture build reuses it; the linker takes the slice it needs.
UNIVERSAL="$OUT/stamp-$TAG-arm64-x86_64"
if [ "$ARCHS" = arm64 ] || [ "$ARCHS" = x86_64 ]; then [ -f "$UNIVERSAL" ] && exit 0; fi
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v cmake >/dev/null || { echo "error: cmake is needed to build whisper.cpp and llama.cpp (brew install cmake)" >&2; exit 1; }
clone() { # name url tag
  [ -d "$ROOT/build/$1-src" ] && return 0
  # git prints a warning for each pinned tag it reads; its output is shown only when the clone fails.
  err=$(git clone --quiet --depth 1 --branch "$3" "$2" "$ROOT/build/$1-src" 2>&1) || { printf '%s\n' "$err" >&2; exit 1; }
}
clone whisper https://github.com/ggml-org/whisper.cpp "$WHISPER_TAG"
clone llama https://github.com/ggml-org/llama.cpp "$LLAMA_TAG"
WSRC="$ROOT/build/whisper-src"
LSRC="$ROOT/build/llama-src"
BUILD="$ROOT/build/llama-build"
rm -rf "$BUILD" "$OUT" "$ROOT/build/whisper-build"
mkdir -p "$OUT/lib" "$OUT/include" "$ROOT/build/whisper-build"
OSX_ARCHS=$(echo "$ARCHS" | tr ' ' ';')
# Only the library: llama.cpp's tools, server and tests need networking code the app never links.
cmake -S "$LSRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$OSX_ARCHS" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_BLAS_DEFAULT=ON -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF >/dev/null
cmake --build "$BUILD" --config Release --target llama -j "$(sysctl -n hw.ncpu)" >/dev/null
# whisper.cpp's own sources (the library and its optional ANE encoder), for every architecture at once.
ARCH_FLAGS=""
for a in $ARCHS; do ARCH_FLAGS="$ARCH_FLAGS -arch $a"; done
for src in whisper aneforge/whisper-aneforge; do
  # shellcheck disable=SC2086
  clang++ -std=c++17 -O3 -DNDEBUG -DGGML_SCHED_MAX_COPIES=4 -DGGML_USE_BLAS -DGGML_USE_CPU -DGGML_USE_METAL -D_DARWIN_C_SOURCE -D_XOPEN_SOURCE=600 \
    -mmacosx-version-min=26.0 $ARCH_FLAGS -DWHISPER_VERSION="\"${WHISPER_TAG#v}\"" -c "$WSRC/src/$src.cpp" \
    -I "$WSRC/src" -I "$WSRC/include" -I "$LSRC/ggml/include" -o "$ROOT/build/whisper-build/$(basename "$src").o"
done
# One library with everything, so the app links a single name.
# The working copy's path can hold spaces, so the list is built as arguments, never split from text.
set -- "$ROOT/build/whisper-build/whisper.o" "$ROOT/build/whisper-build/whisper-aneforge.o"
for lib in $(find "$BUILD" -name '*.a' | tr ' ' '\001'); do set -- "$@" "$(printf '%s' "$lib" | tr '\001' ' ')"; done
libtool -static -o "$OUT/lib/libwhisper_all.a" "$@" 2>/dev/null
cp "$WSRC/include/whisper.h" "$LSRC/include/llama.h" "$LSRC/ggml/include/"*.h "$OUT/include/"
touch "$STAMP"
