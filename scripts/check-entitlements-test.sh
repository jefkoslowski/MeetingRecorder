#!/bin/sh
# Proves scripts/check-entitlements.sh against scratch programs signed with exact, extra, missing and false entitlements.
set -eu
cd "$(dirname "$0")/.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
printf 'int main(void) { return 0; }\n' > "$W/p.c"
cc -o "$W/prog" "$W/p.c"
AUDIO="<key>com.apple.security.device.audio-input</key><true/>"
CAMERA="<key>com.apple.security.device.camera</key><true/>"
plist() { printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>%s</dict></plist>\n' "$1"; }
# $1 label, $2 entitlements body (empty for none), $3 expected: pass or fail
case_for() {
  cp "$W/prog" "$W/signed"
  if [ -n "$2" ]; then plist "$2" > "$W/e.plist"; codesign --force --options runtime --timestamp=none --entitlements "$W/e.plist" --sign - "$W/signed" 2>/dev/null
  else codesign --force --options runtime --timestamp=none --sign - "$W/signed" 2>/dev/null; fi
  if scripts/check-entitlements.sh "$W/signed" 2>"$W/err"; then got=pass; else got=fail; fi
  [ "$got" = "$3" ] && ok "$1: $got" || bad "$1: expected $3, got $got"
}
case_for "the two entitlements" "$AUDIO$CAMERA" pass
case_for "the two in the other order" "$CAMERA$AUDIO" pass
case_for "an extra entitlement (JIT)" "$AUDIO$CAMERA<key>com.apple.security.cs.allow-jit</key><true/>" fail
case_for "an extra entitlement (get-task-allow)" "$AUDIO$CAMERA<key>com.apple.security.get-task-allow</key><true/>" fail
case_for "a missing camera" "$AUDIO" fail
case_for "a missing audio-input" "$CAMERA" fail
case_for "camera set to false" "$AUDIO<key>com.apple.security.device.camera</key><false/>" fail
case_for "no entitlements" "" fail
cp "$W/prog" "$W/unsigned"; codesign --remove-signature "$W/unsigned"
scripts/check-entitlements.sh "$W/unsigned" 2>/dev/null && bad "unsigned code passed" || ok "unsigned code: fail"
# The shipped entitlements file holds exactly what the check wants.
cp "$W/prog" "$W/signed"; codesign --force --options runtime --timestamp=none --entitlements App/Resources/MeetingRecorder.entitlements --sign - "$W/signed" 2>/dev/null
scripts/check-entitlements.sh "$W/signed" && ok "App/Resources/MeetingRecorder.entitlements passes" || bad "App/Resources/MeetingRecorder.entitlements fails the check"
[ "$fails" = 0 ] && echo "ALL OK" || echo "$fails FAILED"
[ "$fails" = 0 ]
