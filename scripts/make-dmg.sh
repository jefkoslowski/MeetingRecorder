#!/bin/sh
# Builds the Release app and packs it into build/Meeting-Recorder-<version>.dmg.
# SIGN_IDENTITY: "-" (default) signs ad hoc. Pass the name of a self-signed code-signing
# certificate you created yourself to keep granted permissions across updates.
# The script never reads or writes a keychain unless that identity is given.
set -eu
cd "$(dirname "$0")/.."
identity="${SIGN_IDENTITY:--}"

if [ "$identity" != "-" ] && ! security find-identity -v -p codesigning | grep -qF "\"$identity\""; then
  echo "error: no valid code-signing identity named \"$identity\"" >&2
  exit 1
fi

xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release \
  -derivedDataPath build/rel CODE_SIGN_IDENTITY="$identity" build
app="build/rel/Build/Products/Release/Meeting Recorder.app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")

# Xcode signs with the project's settings; sign again so the identity given here is the one shipped.
codesign --force --deep --options runtime --sign "$identity" \
  --entitlements App/Resources/MeetingRecorder.entitlements "$app"
codesign --verify --deep --strict "$app"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Meeting Recorder.app"
ln -s /Applications "$stage/Applications"
dmg="build/Meeting-Recorder-$version.dmg"
rm -f "$dmg"
hdiutil create -volname "Meeting Recorder" -srcfolder "$stage" -format UDZO -ov "$dmg" >/dev/null
echo "$dmg"
