#!/bin/bash
# Proves the part of an update that unit tests cannot: the app really quits on "Restart to Update", the helper outlives it, and the new
# app (or, when the swap fails, the old one) is opened again by /usr/bin/open. A third case opens a new app that never confirms it
# launched: the helper must wait, quit it, put the old version back and open that. The last case does that with the real 60 s wait.
# Runs disposable ad hoc copies of a proof build from a scratch folder, over scratch data, under a scratch bundle ID (so the real
# settings and permissions are never read), against a local signed update list. The real Applications folder is never touched.
# Usage: scripts/update-restart-proof.sh [log-dir]      FAST=1 skips the 60 s case.
set -u
cd "$(dirname "$0")/.."
OUT="${1:-}"
# The proof build is the only build with the hooks (the UPDATE_PROOF flag); a normal build has none.
xcodegen generate >/dev/null 2>&1
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Debug -derivedDataPath build/proof \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) UPDATE_PROOF' build >"${TMPDIR:-/tmp}/mr-proof-build.log" 2>&1 || { echo "the proof build failed (see ${TMPDIR:-/tmp}/mr-proof-build.log)"; exit 1; }
BUILT="build/proof/Build/Products/Debug/Meeting Recorder.app"
ID=io.github.jefkoslowski.meetingrecorder.updateproof
EXE="MR Update Proof"
W=$(mktemp -d "$(printf %s "${TMPDIR:-/tmp}" | sed "s,/*$,,")/mr-restart.XXXXXX") && [ -d "$W" ] || { echo "cannot make the scratch folder"; exit 1; }
cleanup() {
  pkill -f "$W/" 2>/dev/null
  # A copy killed while it had the DMG open leaves it mounted inside the scratch folder; rm must never walk into a mounted image.
  mount | sed -n "s|^.* on \(${W}.*\) (.*|\1|p" | while read -r m; do hdiutil detach -force "$m" >/dev/null 2>&1; done
  [ -n "${KEEP:-}" ] && { echo "kept $W"; trap - EXIT; return; }
  chflags -R nouchg "$W" 2>/dev/null; rm -rf "$W"; defaults delete "$ID" >/dev/null 2>&1; }
trap cleanup EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist"; }
# A scratch copy: its own bundle ID and version, signed ad hoc again because the plist is sealed in the signature.
make_app() {  # destination, version
  rm -rf "$1"; mkdir -p "$(dirname "$1")"; ditto "$BUILT" "$1"
  # The executable has its own name so that another script's `pkill -x "Meeting Recorder"` cannot stop a copy that is part of this proof.
  mv "$1/Contents/MacOS/Meeting Recorder" "$1/Contents/MacOS/$EXE"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" -c "Set :CFBundleShortVersionString $2" -c "Set :CFBundleExecutable $EXE" "$1/Contents/Info.plist"
  codesign --force --deep --sign - "$1" >/dev/null 2>&1
}
make_app "$W/base/Meeting Recorder.app" 0.1.0
make_app "$W/new/Meeting Recorder.app" 9.9.9
hdiutil create -quiet -volname "Meeting Recorder" -srcfolder "$W/new" -format UDZO "$W/Meeting-Recorder-9.9.9.dmg"
swift scripts/update-tool.swift keygen "$W/key" > "$W/pub"
scripts/make-feed.sh "$W/Meeting-Recorder-9.9.9.dmg" 9.9.9 "file://$W/Meeting-Recorder-9.9.9.dmg" "$W/key" "$W" "Restart proof." >/dev/null || { echo "could not make the feed"; exit 1; }
mkdir -p "$W/data"
cat > "$W/open.sh" <<J
#!/bin/sh
echo "\$(date +%s) \$@" >> "$W/opened.txt"
SKIP=""; [ -e "$W/noconfirm" ] && SKIP="--env MR_UPDATE_SKIP_CONFIRM=1"
exec /usr/bin/open -n \$SKIP --env MR_UPDATE_FEED="file://$W/feed.json" --env MR_UPDATE_KEY="$(cat "$W/pub")" --env MR_UPDATE_DATA_DIR="$W/data" --env MR_UPDATE_FIRST_CHECK=4 --env MR_UPDATE_OPENER="$W/open.sh" --stdout "$W/relaunch.log" --stderr "$W/relaunch.log" "\$@"
J
chmod +x "$W/open.sh"

APPS="$W/Apps/Meeting Recorder.app"
running() { pgrep -f "$APPS/Contents/MacOS/$EXE" | while read -r p; do echo "$p $(ps -o command= -p "$p" 2>/dev/null)"; done; }

runcase() {  # name, whether the swap is made to fail, whether the new app never confirms, confirm seconds
  local name="$1" breakswap="$2" noconfirm="${3:-0}" secs="${4:-8}"
  rm -rf "$W/Apps" "$W/opened.txt" "$W/noconfirm" "$W/relaunch.log" "$W/data/update-confirmed" "$W/data/update-rolled-back" "$W/data/updates"; mkdir "$W/Apps"; make_app "$APPS" 0.1.0
  [ "$noconfirm" = 1 ] && : > "$W/noconfirm"
  # 60 is the app's own default, so the variable that shortens the wait is left out for that case.
  local override=(); [ "$secs" != 60 ] && override=(--env MR_UPDATE_CONFIRM_SECONDS="$secs")
  [ "$breakswap" = 1 ] && chflags uchg "$APPS"
  # Started through LaunchServices, as Finder or a login item starts it, so "the helper outlives it" is shown for a real app launch.
  /usr/bin/open -n --env MR_UPDATE_FEED="file://$W/feed.json" --env MR_UPDATE_KEY="$(cat "$W/pub")" --env MR_UPDATE_DATA_DIR="$W/data" --env MR_UPDATE_FIRST_CHECK=4 \
    --env MR_UPDATE_OPENER="$W/open.sh" ${override[@]+"${override[@]}"} --stdout "$W/$name.log" --stderr "$W/$name.log" "$APPS"
  local first="" j
  for j in $(seq 1 20); do first=$(pgrep -f "$APPS/Contents/MacOS/$EXE" | head -1); [ -n "$first" ] && break; sleep 0.5; done
  [ -n "$first" ] || { bad "$name: Meeting Recorder did not start"; return; }
  local i again=""
  for i in $(seq 1 $((secs + 90))); do
    sleep 1
    kill -0 "$first" 2>/dev/null && continue
    again=$(running | head -1); [ -n "$again" ] && break
  done
  # A new app that never confirms is replaced after the wait: the opener has then run twice, the second time for the old version.
  [ "$noconfirm" = 1 ] && for i in $(seq 1 $((secs + 60))); do [ "$(wc -l < "$W/opened.txt" 2>/dev/null | tr -d ' ')" = 2 ] && break; sleep 1; done
  [ "$noconfirm" = 1 ] && for i in $(seq 1 20); do grep -q "could not start" "$W/relaunch.log" 2>/dev/null && [ ! -e "$W/data/update-rolled-back" ] && break; sleep 1; done
  # A new app that does confirm writes its version about 3 s after it starts; the helper then removes the old copy it kept.
  [ "$noconfirm" = 0 ] && [ "$breakswap" = 0 ] && for i in $(seq 1 30); do [ -e "$W/Apps/.Meeting-Recorder-old.app" ] || break; sleep 1; done
  grep -q "pressing" "$W/$name.log" && ok "$name: the scheduled check found the update and the dialog's button was pressed" || bad "$name: no dialog was pressed ($(tail -3 "$W/$name.log" | tr '\n' ' '))"
  grep -q "icon is the app icon: true" "$W/$name.log" && ok "$name: the dialog showed the app icon" || bad "$name: the dialog's icon is not the app icon"
  kill -0 "$first" 2>/dev/null && bad "$name: the original app is still running" || ok "$name: the original app quit"
  [ -n "$again" ] && ok "$name: the app was opened again: ${again#* }" || bad "$name: nothing was opened again"
  [ -s "$W/opened.txt" ] && ok "$name: the helper ran the opener" || bad "$name: the opener never ran"
  # The helper waits the whole limit before it puts the old app back: the time between its two opens is at least that limit.
  if [ "$noconfirm" = 1 ]; then
    local t1 t2; t1=$(sed -n 1p "$W/opened.txt" | cut -d' ' -f1); t2=$(sed -n 2p "$W/opened.txt" | cut -d' ' -f1)
    [ -n "$t1" ] && [ -n "$t2" ] && [ $((t2 - t1)) -ge "$secs" ] && ok "$name: the old app came back after $((t2 - t1)) s, not before $secs s" || bad "$name: the rollback came after ${t1:+${t2:+$((t2 - t1))}} s, expected at least $secs s"
  fi
  echo "$name: installed version $(version "$APPS")"
  pkill -f "$APPS" 2>/dev/null; sleep 1
}

# While a recording or a transcription is running (stood in for by MR_UPDATE_BUSY), the update is downloaded and checked but no dialog
# is shown, the app keeps running and nothing is installed.
runbusy() {  # what the app is busy with
  local what="$1"
  rm -rf "$W/Apps" "$W/opened.txt" "$W/noconfirm" "$W/data/updates"; mkdir "$W/Apps"; make_app "$APPS" 0.1.0
  /usr/bin/open -n --env MR_UPDATE_FEED="file://$W/feed.json" --env MR_UPDATE_KEY="$(cat "$W/pub")" --env MR_UPDATE_DATA_DIR="$W/data" --env MR_UPDATE_FIRST_CHECK=4 \
    --env MR_UPDATE_BUSY="$what" --stdout "$W/busy-$what.log" --stderr "$W/busy-$what.log" "$APPS"
  sleep 25
  pgrep -f "$APPS/Contents/MacOS/$EXE" >/dev/null && ok "busy ($what): the app is still running" || bad "busy ($what): the app quit"
  grep -q "dialog:" "$W/busy-$what.log" && bad "busy ($what): a dialog was shown" || ok "busy ($what): no dialog was shown"
  [ -d "$W/data/updates/Meeting Recorder.app" ] && ok "busy ($what): the update was downloaded and checked" || bad "busy ($what): the update was not downloaded"
  [ "$(version "$APPS")" = 0.1.0 ] && ok "busy ($what): nothing was installed" || bad "busy ($what): the folder holds $(version "$APPS")"
  pkill -f "$APPS" 2>/dev/null; sleep 1
}
runbusy recording
runbusy transcribing

runcase swap 0
[ "$(version "$APPS")" = 9.9.9 ] && ok "swap: the app in the folder is 9.9.9" || bad "swap: the app in the folder is not 9.9.9"
codesign --verify --strict "$APPS" 2>/dev/null && ok "swap: the new app passes codesign" || bad "swap: the new app fails codesign"
[ -z "$(ls -A "$W/Apps" | grep -v '^Meeting Recorder.app$')" ] && ok "swap: nothing left beside the app" || bad "swap: files left beside the app: $(ls -A "$W/Apps" | tr '\n' ' ')"
[ "$(cat "$W/data/update-confirmed" 2>/dev/null)" = 9.9.9 ] && ok "swap: the new app confirmed its version" || bad "swap: the new app never confirmed"
runcase failed 1
chflags nouchg "$APPS"
[ "$(version "$APPS")" = 0.1.0 ] && ok "failed: the old app is still in place" || bad "failed: the folder holds $(version "$APPS")"
[ "$(wc -l < "$W/opened.txt" | tr -d ' ')" = 1 ] && ok "failed: the old app was opened again" || bad "failed: the opener ran $(wc -l < "$W/opened.txt" | tr -d ' ') times"
runcase unconfirmed 0 1 8
sleep 2
[ "$(version "$APPS")" = 0.1.0 ] && ok "unconfirmed: the old version is back in the folder" || bad "unconfirmed: the folder holds $(version "$APPS")"
[ "$(wc -l < "$W/opened.txt" | tr -d ' ')" = 2 ] && ok "unconfirmed: the new app was opened, then the old one" || bad "unconfirmed: the opener ran $(wc -l < "$W/opened.txt" | tr -d ' ') times"
grep -q "could not start" "$W/relaunch.log" && ok "unconfirmed: the old app told the person the update could not start" || bad "unconfirmed: the old app said nothing about the rollback"
[ "$(cat "$W/data/update-rolled-back" 2>/dev/null)" = "" ] && ok "unconfirmed: the rollback note was read and removed" || bad "unconfirmed: the rollback note is still there"
[ -z "$(ls -A "$W/Apps" | grep -v '^Meeting Recorder.app$')" ] && ok "unconfirmed: nothing left beside the app" || bad "unconfirmed: files left beside the app: $(ls -A "$W/Apps" | tr '\n' ' ')"
if [ -z "${FAST:-}" ]; then
  # The default limit: 60 s, as the app has it. Nothing here shortens it.
  runcase unconfirmed60 0 1 60
  sleep 2
  [ "$(version "$APPS")" = 0.1.0 ] && ok "unconfirmed60: the old version is back after the full wait" || bad "unconfirmed60: the folder holds $(version "$APPS")"
fi
[ -n "$OUT" ] && cp "$W"/*.log "$OUT/" 2>/dev/null
[ "$fails" = 0 ] && echo "ALL OK" || echo "$fails FAILED"
exit $((fails > 0))
