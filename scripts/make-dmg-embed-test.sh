#!/bin/bash
# Proves which builds hold the update address and public key. Builds ad hoc (no keychain) three times with scripts/make-dmg.sh:
# with a scratch update key (both keys embedded and signature intact), again with the same key (a reused build folder must not fail),
# and without a key (neither embedded, nothing left over from the earlier runs).
set -u
# No Finder layout here: the proof is about the update keys, and a desktop session is not needed.
export MEETING_RECORDER_PLAIN_DMG=1
cd "$(dirname "$0")/.."
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
APP="build/rel/Build/Products/Release/Meeting Recorder.app"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" 2>/dev/null; }
pub=$(swift scripts/update-tool.swift keygen "$W/key") || { echo "keygen failed"; exit 1; }
feed="https://github.com/jefkoslowski/MeetingRecorder/releases/latest/download/feed.json"
UPDATE_SIGNING_KEY="$W/key" scripts/make-dmg.sh >"$W/1.log" 2>&1 || bad "the build with a key failed: $(tail -2 "$W/1.log")"
[ "$(plist MeetingRecorderUpdateFeed)" = "$feed" ] && ok "with a key: the feed address is embedded" || bad "with a key: feed is '$(plist MeetingRecorderUpdateFeed)'"
[ "$(plist MeetingRecorderUpdatePublicKey)" = "$pub" ] && ok "with a key: the public key is embedded" || bad "with a key: public key is '$(plist MeetingRecorderUpdatePublicKey)'"
codesign --verify --deep --strict "$APP" 2>/dev/null && ok "with a key: the signature is intact" || bad "with a key: the signature is broken"
UPDATE_SIGNING_KEY="$W/key" scripts/make-dmg.sh >"$W/2.log" 2>&1 && ok "a second build with a key in the reused folder works" || bad "the second build failed: $(tail -2 "$W/2.log")"
scripts/make-dmg.sh >"$W/3.log" 2>&1 || bad "the build without a key failed: $(tail -2 "$W/3.log")"
[ -z "$(plist MeetingRecorderUpdateFeed)" ] && [ -z "$(plist MeetingRecorderUpdatePublicKey)" ] && ok "without a key: neither is embedded" || bad "without a key: keys left over"
codesign --verify --deep --strict "$APP" 2>/dev/null && ok "without a key: the signature is intact" || bad "without a key: the signature is broken"
[ "$fails" = 0 ] && echo "ALL OK" || echo "$fails FAILED"
[ "$fails" = 0 ]
