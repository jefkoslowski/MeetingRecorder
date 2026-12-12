#!/bin/sh
# The gate: Rust core tests, the encoder's tests, then a full app build (which builds the core's static library first).
set -eu
cd "$(dirname "$0")/.."
(cd core && RUSTFLAGS="-D warnings" cargo test --release)
swift test --package-path Packages/AudioEncoder
xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Debug -derivedDataPath build/dd build 2>&1 | grep -E "error:|warning:|\*\* BUILD" | grep -v "^---" || true
