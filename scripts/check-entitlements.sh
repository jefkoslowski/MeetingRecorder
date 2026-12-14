#!/bin/sh
# Fails unless the signed code at $1 holds exactly two entitlements, both true: com.apple.security.device.audio-input
# (microphone and the system-audio tap) and com.apple.security.device.camera (the webcam). The hardened runtime blocks
# both devices without them; any other entitlement (JIT, unsigned memory, library exceptions, get-task-allow) would
# loosen the hardened runtime and must not ship.
set -eu
[ $# -eq 1 ] || { echo "usage: scripts/check-entitlements.sh <signed code>" >&2; exit 2; }
# Compared as data, so the order codesign prints the keys in does not matter.
FOUND=$(codesign -d --entitlements - --xml "$1" 2>/dev/null | plutil -convert json -o - - 2>/dev/null) || FOUND="none"
printf '%s' "$FOUND" | python3 -I -c '
import json, sys
want = {"com.apple.security.device.audio-input": True, "com.apple.security.device.camera": True}
try:
    got = json.load(sys.stdin)
except ValueError:
    got = None
sys.exit(0 if got == want else 1)
' || { echo "unexpected entitlements in $1: $FOUND (expected only audio-input and camera, both true)" >&2; exit 1; }
