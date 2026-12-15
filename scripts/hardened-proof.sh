#!/bin/bash
# Proves the features the hardened runtime could block, in a build signed the way a release is: the hardened runtime
# flag and exactly the audio-input and camera entitlements (checked by scripts/check-entitlements.sh). Features: microphone, system audio
# (the Core Audio process tap), camera, Shortcut and script actions, chapters (the real model, downloaded into the scratch home),
# model download and transcription (both over scratch data).
#   scripts/hardened-proof.sh [log-folder]       FEATURES="actions chapters" runs only some
# The build is a copy with the HARDENED_PROOF hooks, a scratch bundle ID and an ad hoc signature, so the real app's settings
# and permissions are never read or changed. It runs with a scratch home (HOME and CFFIXED_USER_HOME), and transcription
# runs with --speakers 1 so the speaker model is not fetched. Microphone, system audio and
# camera ask for permission the first time: a person must allow each prompt, and a denied or ignored prompt is a failure.
# The app is launched with `open`, so macOS attributes the permissions to the app and not to the terminal.
set -u
cd "$(dirname "$0")/.."
OUT="${1:-}"
[ -z "$OUT" ] || mkdir -p "$OUT"
FEATURES=${FEATURES:-"actions chapters download transcription mic tap camera"}
ID=io.github.jefkoslowski.meetingrecorder.hardenedproof
xcodegen generate >/dev/null 2>&1
log="${TMPDIR:-/tmp}/mr-hardened-build.log"
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release -derivedDataPath build/hardened \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) HARDENED_PROOF' build >"$log" 2>&1 \
  || { echo "the proof build failed (see $log)"; exit 1; }
W=$(mktemp -d "$(printf %s "${TMPDIR:-/tmp}" | sed 's,/*$,,')/mr-hardened.XXXXXX") && [ -d "$W" ] || { echo "cannot make the scratch folder"; exit 1; }
cleanup() { pkill -f "$W/" 2>/dev/null; tccutil reset All "$ID" >/dev/null 2>&1; defaults delete "$ID" >/dev/null 2>&1; rm -rf "$W"; }
trap cleanup EXIT
APP="$W/Meeting Recorder.app"
ditto "build/hardened/Build/Products/Release/Meeting Recorder.app" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$APP/Contents/Info.plist"
# The release's own signing line: hardened runtime and the entitlements file, ad hoc, no timestamp.
codesign --force --options runtime --timestamp=none --entitlements App/Resources/MeetingRecorder.entitlements --sign - "$APP" 2>/dev/null \
  || { echo "could not sign the proof copy"; exit 1; }
scripts/check-entitlements.sh "$APP" && scripts/release-checks.sh runtime "$APP" || { echo "the proof copy is not signed like a release"; exit 1; }
echo "signed like a release: $(codesign -dv "$APP" 2>&1 | grep -o 'flags=[^ ]*'), entitlements audio-input and camera only"
HOME_DIR="$W/home"; mkdir -p "$HOME_DIR"
fails=0
# $1 label, the rest are the app's arguments. Prints the app's standard output and keeps it beside the logs.
launch() {
  label=$1; shift
  rm -f "$W/out.txt" "$W/err.txt"; : > "$W/out.txt"; : > "$W/err.txt"
  open -n -W --stdout "$W/out.txt" --stderr "$W/err.txt" --env HOME="$HOME_DIR" --env CFFIXED_USER_HOME="$HOME_DIR" "$APP" --args "$@"
  [ -z "$OUT" ] || { cp "$W/out.txt" "$OUT/$label.out.txt"; cp "$W/err.txt" "$OUT/$label.err.txt"; }
  cat "$W/out.txt"
}
for f in $FEATURES; do
  case "$f" in
    transcription)
      model=$(sed -n 's/^proof download: ok \([a-z0-9._-]*\) .*/\1/p' "$W/last-download.txt" 2>/dev/null)
      [ -n "$model" ] || { echo "proof transcription: FAILED the download step must run first"; fails=$((fails + 1)); continue; }
      cp bench/fixtures/import/audio.ogg "$W/audio.ogg"
      launch transcription transcribe-file "$W/audio.ogg" --engine whisper --model "$model" --language en --speakers 1 > "$W/transcript.txt"
      cat "$W/transcript.txt" | head -12
      if grep -qi "release call" "$W/transcript.txt" && grep -qi "theme picker" "$W/transcript.txt"; then echo "proof transcription: ok whisper.cpp (Metal) transcribed the fixture under the hardened runtime"
      else echo "proof transcription: FAILED the expected words are missing: $(cat "$W/err.txt" | head -3)"; fails=$((fails + 1)); fi
      ;;
    *)
      launch "$f" hardened-proof "$f" | tee "$W/last-$f.txt"
      grep -q "^proof $f: ok" "$W/last-$f.txt" || { echo "proof $f: FAILED (no ok line; stderr: $(head -3 "$W/err.txt"))"; fails=$((fails + 1)); }
      ;;
  esac
done
[ "$fails" = 0 ] && echo "ALL OK" || echo "$fails FAILED"
[ "$fails" = 0 ]
