#!/bin/sh
# Plays the launch demo on the real app, over a scratch folder, and leaves the frames in <scratch>/frames.
#   scripts/demo/run.sh [scratch-folder]        # builds the Demo configuration, then runs it
# Nothing is read from or written to the real Meetings folder or Application Support: the Demo build refuses to start without
# MEETING_DEMO_DIR, and keeps its settings under its own bundle ID. Only the speech model file is linked into the scratch folder, and the Demo build never downloads.
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
scratch=${1:-$(mktemp -d "${TMPDIR:-/tmp}/meeting-demo.XXXXXX")}
mkdir -p "$scratch"
scratch=$(cd "$scratch" && pwd)
case "$scratch" in "$HOME/Documents"*|"$HOME/Library/Application Support/Meeting Recorder"*) echo "the scratch folder must not be inside the real folders" >&2; exit 1 ;; esac

xcodegen generate >/dev/null
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Demo -derivedDataPath build/dd-demo build >"$scratch/build.log" 2>&1 \
  || { tail -30 "$scratch/build.log"; exit 1; }

model="$HOME/Library/Application Support/Meeting Recorder/Models/ggml-large-v3-turbo.bin"
[ -f "$model" ] || { echo "the speech model is not installed: open Meeting Recorder once and download it" >&2; exit 1; }
rm -rf "$scratch/Support" "$scratch/Meetings" "$scratch/frames"
mkdir -p "$scratch/Support/Meeting Recorder/Models"
ln -s "$model" "$scratch/Support/Meeting Recorder/Models/ggml-large-v3-turbo.bin"

# Launched through LaunchServices so the window is the active one and draws as it does for a person (a window of an inactive app
# draws dimmed). The app takes the focus until the run ends, about two minutes: leave the keyboard alone.
app="$root/build/dd-demo/Build/Products/Demo/Meeting Recorder Demo.app"
open -W -n --env "MEETING_DEMO_DIR=$scratch" --env "MEETING_DEMO_FIXTURE=$root/bench/fixtures/call" --stderr "$scratch/demo.log" "$app" --args -AppleLanguages "(en)"
[ "$(cat "$scratch/frames/result.txt" 2>/dev/null)" = ok ] || { echo "the demo run failed: $(cat "$scratch/frames/result.txt" 2>/dev/null)" >&2; tail -5 "$scratch/demo.log" >&2; exit 1; }
echo "frames: $scratch/frames"
