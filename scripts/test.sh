#!/bin/sh
# The gate: Rust core tests, the encoder's tests, then a full app build (which builds the core's static library first), the Demo
# configuration, and a Release build that must carry none of the demo mode.
set -eu
cd "$(dirname "$0")/.."
# LICENSE is the verbatim GNU GPL, version 3 (https://www.gnu.org/licenses/gpl-3.0.txt); this is that file's SHA-256.
# core/Cargo.toml names the same license.
test "$(shasum -a 256 LICENSE | cut -d' ' -f1)" = 3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986 \
  || { echo "error: LICENSE is not the verbatim GNU GPL, version 3" >&2; exit 1; }
grep -q '^license = "GPL-3.0-or-later"$' core/Cargo.toml || { echo "error: core/Cargo.toml does not name GPL-3.0-or-later" >&2; exit 1; }
# The license notices that ship in the app are generated from Cargo.lock and core/notices; fail when they are stale.
scripts/gen-notices.sh --check
# The release checks (version, universal binaries, resources, hardened runtime, entitlements) refuse what they must.
scripts/check-entitlements-test.sh
scripts/release-checks-test.sh
(cd core && RUSTFLAGS="-D warnings" cargo test --release)
swift test --package-path Packages/AudioEncoder
xcodegen generate
log=$(mktemp)
status=0
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorderTests -configuration Debug -derivedDataPath build/dd test > "$log" 2>&1 || status=$?
if [ "$status" -eq 0 ]; then
  xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Debug -derivedDataPath build/dd build >> "$log" 2>&1 || status=$?
fi
# The notices must cover every crate whose code the app's binary holds, the Rust standard library's included.
if [ "$status" -eq 0 ]; then
  # A Debug build keeps the code in "Meeting Recorder.debug.dylib", beside an executable that only loads it.
  macos="$PWD/build/dd/Build/Products/Debug/Meeting Recorder.app/Contents/MacOS"
  scripts/gen-notices.sh --covers "$macos/Meeting Recorder" "$macos/Meeting Recorder.debug.dylib" || status=$?
fi
# The app carries the license and the notices it shows: the same files as the repository's.
if [ "$status" -eq 0 ]; then
  res="$PWD/build/dd/Build/Products/Debug/Meeting Recorder.app/Contents/Resources"
  cmp -s LICENSE "$res/LICENSE" && cmp -s App/Resources/OriginalLicense.txt "$res/OriginalLicense.txt" \
    && cmp -s App/Resources/ThirdPartyNotices.txt "$res/ThirdPartyNotices.txt" \
    || { echo "error: the app bundle lacks LICENSE, OriginalLicense.txt or ThirdPartyNotices.txt, or holds a different copy" >&2; status=1; }
fi
# The demo configuration compiles, and the symbol check can see its code; then the release build must not carry any.
if [ "$status" -eq 0 ]; then
  xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Demo -derivedDataPath build/dd-demo build >> "$log" 2>&1 || status=$?
fi
if [ "$status" -eq 0 ]; then
  scripts/check-demo-symbols.sh --expect-demo "build/dd-demo/Build/Products/Demo/Meeting Recorder Demo.app" >> "$log" 2>&1 || status=$?
fi
if [ "$status" -eq 0 ]; then
  xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release -derivedDataPath build/rel build >> "$log" 2>&1 || status=$?
fi
if [ "$status" -eq 0 ]; then
  scripts/check-demo-symbols.sh "build/rel/Build/Products/Release/Meeting Recorder.app" >> "$log" 2>&1 || status=$?
fi
grep -E "(error|warning): |\*\* BUILD|\*\* TEST" "$log" | grep -v "^---" || true
# A build that prints any warning or error line, linker and build-system ones included, fails the gate.
if [ "$status" -ne 0 ] || grep -qE "(error|warning): " "$log"; then
  rm -f "$log"
  exit 1
fi
rm -f "$log"
