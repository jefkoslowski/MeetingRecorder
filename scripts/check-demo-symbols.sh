#!/bin/sh
# The demo mode (App/Demo, the DEMO_MODE flag) must never reach a release. Exits 1 when the app carries any of its names or its
# environment variables in its executables (Debug and Demo builds keep the code in a .debug.dylib beside the stub executable).
#   scripts/check-demo-symbols.sh <app bundle>                 # fails when it finds demo code
#   scripts/check-demo-symbols.sh --expect-demo <app bundle>   # the reverse: proves the check can see demo code
set -eu
expect=0
if [ "${1:-}" = "--expect-demo" ]; then expect=1; shift; fi
app=${1:?usage: check-demo-symbols.sh [--expect-demo] <app bundle>}
[ -d "$app/Contents/MacOS" ] || { echo "error: $app is not an app bundle" >&2; exit 2; }
# Swift type names are in the binary as length-prefixed names ("8DemoMode"). The digit keeps out the object file paths the linker
# records ("…/DemoMode.o"), which a release build has because the files compile to nothing. grep reads the whole file, where
# `strings` stops at the end of the last Mach-O segment.
found=$(find "$app/Contents/MacOS" "$app/Contents/Frameworks" -type f 2>/dev/null -exec sh -c \
  'grep -aoE "[0-9](DemoMode|DemoDriver|DemoFeed|DemoStage)|MEETING_DEMO_DIR|MEETING_DEMO_FIXTURE" "$1" | sort -u | head -3 | sed "s|^|$1: |"' _ {} \; || true)
if [ "$expect" -eq 1 ]; then
  [ -n "$found" ] || { echo "error: the demo build carries no demo symbols: this check cannot see them" >&2; exit 1; }
  exit 0
fi
if [ -n "$found" ]; then
  printf "error: the release build carries demo code:\n%s\n" "$found" >&2
  exit 1
fi
