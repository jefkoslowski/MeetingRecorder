#!/bin/sh
# Fails unless $1, Meeting Recorder.app or Meeting-Recorder.dmg, is what a download must be for macOS to open it without a
# warning: signed with a Developer ID Application certificate and Apple's timestamp, notarized with the ticket stapled, and
# accepted by Gatekeeper as notarized Developer ID code. scripts/make-dmg.sh --notarize runs it on the app and on the image.
set -eu
[ $# -eq 1 ] || { echo "usage: scripts/check-notarized.sh <Meeting Recorder.app | Meeting-Recorder.dmg>" >&2; exit 2; }
TARGET=$1
fail() { echo "$TARGET: $1" >&2; exit 1; }
INFO=$(codesign -dv --verbose=4 "$TARGET" 2>&1) || fail "not signed"
printf '%s\n' "$INFO" | grep -q '^Authority=Developer ID Application: ' || fail "not signed with a Developer ID Application certificate"
printf '%s\n' "$INFO" | grep -q '^Timestamp=' || fail "no secure timestamp from Apple, which notarization requires"
xcrun stapler validate "$TARGET" >/dev/null 2>&1 || fail "no valid notarization ticket stapled"
# Gatekeeper judges an app as a program to run, and a disk image as a file to open by the image's own signature.
case "$TARGET" in
  *.dmg) VERDICT=$(spctl --assess --type open --context context:primary-signature --verbose=2 "$TARGET" 2>&1) || fail "rejected by Gatekeeper: $VERDICT" ;;
  *) VERDICT=$(spctl --assess --type execute --verbose=2 "$TARGET" 2>&1) || fail "rejected by Gatekeeper: $VERDICT" ;;
esac
# With Gatekeeper switched off, spctl answers accepted with another source, which proves nothing about the download.
printf '%s\n' "$VERDICT" | grep -qx 'source=Notarized Developer ID' || fail "Gatekeeper did not judge it as notarized Developer ID code: $VERDICT"
echo "$TARGET: Developer ID, notarized, ticket stapled, accepted by Gatekeeper"
