#!/bin/sh
# Builds the Release app and packs it into build/Meeting-Recorder-<version>.dmg.
# SIGN_IDENTITY: "-" (default) signs ad hoc. Pass the name or 40-character SHA-1 of a self-made
# code-signing certificate to sign the app and the disk image with it, which keeps granted
# permissions across updates. The keychain is read only when an identity is given.
set -eu
cd "$(dirname "$0")/.."
identity="${SIGN_IDENTITY:--}"

if [ "$identity" != "-" ]; then
  # No -v: it hides self-signed certificates not marked Always Trust, which codesign can still use.
  if ! security find-identity -p codesigning | grep -v -e CSSMERR_TP_CERT_EXPIRED -e CSSMERR_TP_CERT_REVOKED \
      | grep -qE "^ *[0-9]+\) ($identity|[0-9A-F]{40} \"$identity\")( |\$)"; then
    echo "error: no usable code-signing identity \"$identity\"" >&2
    exit 1
  fi
fi

xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release \
  -derivedDataPath build/rel build
app="build/rel/Build/Products/Release/Meeting Recorder.app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")

# --timestamp=none: the default asks Apple's timestamp server, which fails offline and for non-Apple certificates.
codesign --force --options runtime --timestamp=none \
  --entitlements App/Resources/MeetingRecorder.entitlements --sign "$identity" "$app"
codesign --verify --deep --strict "$app"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Meeting Recorder.app"
ln -s /Applications "$stage/Applications"
dmg="build/Meeting-Recorder-$version.dmg"
rm -f "$dmg"
hdiutil create -volname "Meeting Recorder" -srcfolder "$stage" -format UDZO -ov "$dmg" >/dev/null
if [ "$identity" != "-" ]; then
  codesign --force --timestamp=none --sign "$identity" "$dmg"
  codesign --verify "$dmg"
fi
echo "$dmg"
