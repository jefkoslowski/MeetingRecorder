#!/bin/sh
# The gate: Rust core tests, the encoder's tests, then a full app build (which builds the core's static library first).
set -eu
cd "$(dirname "$0")/.."
(cd core && RUSTFLAGS="-D warnings" cargo test --release)
swift test --package-path Packages/AudioEncoder
xcodegen generate
log=$(mktemp)
status=0
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorderTests -configuration Debug -derivedDataPath build/dd test > "$log" 2>&1 || status=$?
if [ "$status" -eq 0 ]; then
  xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Debug -derivedDataPath build/dd build >> "$log" 2>&1 || status=$?
fi
grep -E "(error|warning): |\*\* BUILD|\*\* TEST" "$log" | grep -v "^---" || true
# A build that prints any warning or error line, linker and build-system ones included, fails the gate.
if [ "$status" -ne 0 ] || grep -qE "(error|warning): " "$log"; then
  rm -f "$log"
  exit 1
fi
rm -f "$log"
