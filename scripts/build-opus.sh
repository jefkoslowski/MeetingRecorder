#!/bin/sh
# Builds libogg, libopus and opusfile (pinned tags) into static libraries under build/opus, so the app can import
# Ogg Opus files (WhatsApp voice notes, meetings from the Linux app). Needs git and cmake on PATH.
# ARCHS (space separated, as Xcode sets it) picks the architectures; the default is this Mac's.
set -eu
OGG=v1.3.6; OPUS=v1.6.1; OPUSFILE=v0.12
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/opus"
ARCHS="${ARCHS:-$(uname -m)}"
STAMP="$OUT/stamp-$OGG-$OPUS-$OPUSFILE-$(echo "$ARCHS" | tr ' ' '-')"
[ -f "$STAMP" ] && exit 0
# A universal library holds both slices, so a one-architecture build reuses it; the linker takes the slice it needs.
UNIVERSAL="$OUT/stamp-$OGG-$OPUS-$OPUSFILE-arm64-x86_64"
if [ "$ARCHS" = arm64 ] || [ "$ARCHS" = x86_64 ]; then [ -f "$UNIVERSAL" ] && exit 0; fi
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v cmake >/dev/null || { echo "error: cmake is needed to build libopus (brew install cmake)" >&2; exit 1; }
SRC="$ROOT/build/opus-src"; BUILD="$ROOT/build/opus-build"
mkdir -p "$SRC"
# git prints a warning for each pinned tag it reads; its output is shown only when a clone fails.
fetch() {
  [ -d "$SRC/$1" ] && return 0
  err=$(git clone --quiet --depth 1 --branch "$2" "https://github.com/xiph/$1" "$SRC/$1" 2>&1) || { printf '%s\n' "$err" >&2; return 1; }
}
fetch ogg "$OGG"; fetch opus "$OPUS"; fetch opusfile "$OPUSFILE"
rm -rf "$BUILD" "$OUT"; mkdir -p "$OUT"
OSX_ARCHS=$(echo "$ARCHS" | tr ' ' ';')
# $1 is the folder; the rest are extra cmake options. Paths are quoted one by one: the working copy's path can hold spaces.
build_one() {
  name=$1; shift
  cmake -S "$SRC/$name" -B "$BUILD/$name" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$OSX_ARCHS" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_PREFIX="$OUT" -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_PREFIX_PATH="$OUT" "$@" >/dev/null
  cmake --build "$BUILD/$name" -j "$(sysctl -n hw.ncpu)" >/dev/null
  cmake --install "$BUILD/$name" >/dev/null
}
build_one ogg -DBUILD_TESTING=OFF -DINSTALL_DOCS=OFF
build_one opus -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF
# opusfile only ships autotools files, and without HTTP it is four C files: compiled here.
archflags=""
for a in $ARCHS; do archflags="$archflags -arch $a"; done
mkdir -p "$BUILD/opusfile"
for f in opusfile info internal stream; do
  # shellcheck disable=SC2086
  cc -O2 -c $archflags -mmacosx-version-min=26.0 -DUSE_ALLOCA -DOP_FIXED_POINT=0 \
    -I"$SRC/opusfile/include" -I"$SRC/opusfile/src" -I"$OUT/include" -I"$OUT/include/opus" \
    "$SRC/opusfile/src/$f.c" -o "$BUILD/opusfile/$f.o"
done
libtool -static -o "$OUT/lib/libopusfile.a" "$BUILD/opusfile/"*.o
mkdir -p "$OUT/include/opus"
cp "$SRC/opusfile/include/opusfile.h" "$OUT/include/opus/"
touch "$STAMP"
