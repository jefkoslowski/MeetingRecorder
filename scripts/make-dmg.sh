#!/bin/sh
# Builds the universal (arm64 and x86_64) Release app and packs it into build/Meeting-Recorder.dmg. The image has no
# version in its name, so https://github.com/<repo>/releases/latest/download/Meeting-Recorder.dmg is a permanent link.
#   scripts/make-dmg.sh             dry run: ad hoc signature, no keychain, no network except what the build fetches
#                                   (checks the pipeline only; the image is not for release)
#   scripts/make-dmg.sh --sign      own certificate, no Apple timestamp, no notarization. Needs
#                                     SIGN_KEYCHAIN                  the release keychain file made by scripts/release-keys.sh
#                                     SIGN_KEYCHAIN_PASSWORD_FILE    defaults to keychain.password beside the keychain
#                                     SIGN_IDENTITY                  defaults to "Meeting Recorder Release"
#                                     UPDATE_SIGNING_KEY             the update key file; defaults to update-signing.key beside the keychain
#                                   Writes build/feed.json and build/feed.json.sig. The release keychain is on the user
#                                   search list only while codesign runs.
#   scripts/make-dmg.sh --notarize  dormant until an Apple Developer account exists. Needs SIGN_IDENTITY ("Developer ID
#                                   Application: ..."), NOTARY_PROFILE (a notarytool keychain profile) and UPDATE_SIGNING_KEY.
# Both release modes refuse a version that is not x.y.z or differs between project.yml, core/Cargo.toml and core/Cargo.lock.
# Optional: UPDATE_REPO (default jefkoslowski/MeetingRecorder, where releases are published and the feed address is built from),
#   RELEASE_NOTES (text for feed.json), MEETING_RECORDER_PLAIN_DMG=1 (dry run only: no Finder window layout, for a machine with no desktop session).
# A dry run embeds the update address and public key only when UPDATE_SIGNING_KEY is set.
# A stable certificate keeps granted permissions across updates; an ad hoc signature does not.
set -eu
usage() { echo "usage: scripts/make-dmg.sh [--sign | --notarize]" >&2; exit 2; }
MODE=dry
case "${1:-}" in
  "") ;;
  --sign) MODE=sign ;;
  --notarize) MODE=notarize ;;
  *) usage ;;
esac
[ $# -le 1 ] || usage
# Paths from the caller are made absolute before the cd below: security reads a relative keychain path under ~/Library/Keychains.
abspath() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
KEYCHAIN=${SIGN_KEYCHAIN:+$(abspath "$SIGN_KEYCHAIN")}
PW_FILE=${SIGN_KEYCHAIN_PASSWORD_FILE:+$(abspath "$SIGN_KEYCHAIN_PASSWORD_FILE")}
UPDATE_KEY=${UPDATE_SIGNING_KEY:+$(abspath "$UPDATE_SIGNING_KEY")}
[ -n "$UPDATE_KEY" ] || { [ -n "$KEYCHAIN" ] && [ -f "$(dirname "$KEYCHAIN")/update-signing.key" ] && UPDATE_KEY="$(dirname "$KEYCHAIN")/update-signing.key"; } || true
NOTARY_PROFILE=${NOTARY_PROFILE:-}
UPDATE_REPO=${UPDATE_REPO:-jefkoslowski/MeetingRecorder}
cd "$(dirname "$0")/.."

# Every refusal that needs no build comes first, before the keychain is touched.
case "$MODE" in
  dry)
    [ -z "$KEYCHAIN" ] || { echo "error: SIGN_KEYCHAIN needs --sign; a dry run never reads the keychain" >&2; exit 1; }
    [ -z "${SIGN_IDENTITY:-}" ] || { echo "error: SIGN_IDENTITY needs --sign or --notarize; a dry run is signed ad hoc" >&2; exit 1; }
    [ -z "$NOTARY_PROFILE" ] || { echo "error: NOTARY_PROFILE needs --notarize" >&2; exit 1; }
    identity=-
    ;;
  sign)
    # feed.json carries these notes to every installed copy; an empty one would show the update with no description.
    [ -n "$(printf '%s' "${RELEASE_NOTES:-}" | tr -d '[:space:]')" ] || { echo "error: set RELEASE_NOTES to the short notes for feed.json; a signed release refuses empty notes" >&2; exit 1; }
    : "${KEYCHAIN:?set SIGN_KEYCHAIN to the release keychain file}"
    case "$KEYCHAIN" in
      *login.keychain*) echo "error: SIGN_KEYCHAIN must be the release keychain, not the login keychain" >&2; exit 1 ;;
    esac
    [ -f "$KEYCHAIN" ] || { echo "error: no keychain file $KEYCHAIN" >&2; exit 1; }
    : "${UPDATE_KEY:?set UPDATE_SIGNING_KEY to the update key file, or put update-signing.key beside the keychain}"
    PW_FILE=${PW_FILE:-$(dirname "$KEYCHAIN")/keychain.password}
    [ -f "$PW_FILE" ] || { echo "error: set SIGN_KEYCHAIN_PASSWORD_FILE, or put keychain.password next to the keychain" >&2; exit 1; }
    identity=${SIGN_IDENTITY:-Meeting Recorder Release}
    ;;
  notarize)
    : "${SIGN_IDENTITY:?set SIGN_IDENTITY to a Developer ID Application identity}"
    : "${NOTARY_PROFILE:?set NOTARY_PROFILE to a notarytool keychain profile}"
    : "${UPDATE_KEY:?set UPDATE_SIGNING_KEY to the update key file}"
    [ -z "$KEYCHAIN" ] || { echo "error: --notarize signs with a Developer ID identity from your own keychains; unset SIGN_KEYCHAIN" >&2; exit 1; }
    identity=$SIGN_IDENTITY
    ;;
esac
[ "$MODE" = dry ] || [ -z "${MEETING_RECORDER_PLAIN_DMG:-}" ] || { echo "error: MEETING_RECORDER_PLAIN_DMG is for a dry run; a release image has its window layout" >&2; exit 1; }
if [ "$MODE" != dry ]; then
  scripts/release-checks.sh version project.yml core/Cargo.toml core/Cargo.lock
  if [ ! -f "$UPDATE_KEY" ]; then echo "error: no update key file $UPDATE_KEY" >&2; exit 1; fi
fi
# The public key is read before the keychain is opened or anything is built, so a bad key file costs nothing.
pubkey=
if [ -n "$UPDATE_KEY" ]; then
  pubkey=$(swift scripts/update-tool.swift public "$UPDATE_KEY")
  [ -n "$pubkey" ] || { echo "error: could not read the public key from $UPDATE_KEY" >&2; exit 1; }
fi
# A release carries the license notices of every library in it: current with Cargo.lock.
scripts/gen-notices.sh --check

identity_name=
SAVED_LIST=
LISTED=
UNLOCKED=
STAMP=--timestamp=none
[ "$MODE" != notarize ] || STAMP=--timestamp
# Sets the user keychain search list to the paths on stdin, one per line so a space in a path stays one argument.
apply_list() {
  set --
  while IFS= read -r path; do
    [ -n "$path" ] && set -- "$@" "$path"
  done
  security list-keychains -d user -s "$@"
}
search_list() { printf '%s\n' "$SAVED_LIST" | apply_list; }
# On macOS 26, codesign answers "no identity found" for a keychain that is off the search list, even when --keychain
# names it. The release keychain joins the list for this one command; LISTED stays set until the list is back.
# --timestamp=none: the default asks Apple's timestamp server, which fails offline and for non-Apple certificates.
sign() {
  if [ -z "$KEYCHAIN" ]; then codesign --force "$STAMP" "$@"; return; fi
  raw=$(security list-keychains -d user)
  SAVED_LIST=$(printf '%s\n' "$raw" | scripts/keychain-paths.sh)
  LISTED=1
  printf '%s\n%s\n' "$KEYCHAIN" "$SAVED_LIST" | apply_list
  status=0
  codesign --force "$STAMP" --keychain "$KEYCHAIN" "$@" || status=$?
  search_list
  LISTED=
  return "$status"
}
cleanup() {
  [ -n "${stage:-}" ] && rm -rf "$stage"
  if [ -n "$LISTED" ]; then
    search_list || echo "could not put back the keychain search list; $KEYCHAIN may still be on it (security list-keychains -d user)" >&2
  fi
  # Locked only after this script unlocked it, so a refused run never touches a keychain it did not open.
  if [ -n "$UNLOCKED" ]; then security lock-keychain "$KEYCHAIN" 2>/dev/null || true; fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$MODE" = sign ]; then
  # Unlocked before find-identity: a locked keychain lists no identities or asks for its password in a dialog.
  # unlock-keychain has no password-file flag, so the password goes on its command line and is never printed.
  security unlock-keychain -p "$(cat "$PW_FILE")" "$KEYCHAIN"
  UNLOCKED=1
fi
if [ "$MODE" != dry ]; then
  # No -v: it hides self-signed certificates not marked Always Trust, which codesign can still use.
  # The identity is compared as plain text, never as a pattern: names such as "Name (TEAMID)" hold regex characters.
  # The certificate's common name is kept: the signature's Authority line shows that name, never a SHA-1 the caller gave.
  if ! identity_name=$(security find-identity -p codesigning ${KEYCHAIN:+"$KEYCHAIN"} | WANT="$identity" awk '
      /CSSMERR_TP_CERT_EXPIRED|CSSMERR_TP_CERT_REVOKED/ { next }
      $1 ~ /^[0-9]+\)$/ {
        first = index($0, "\""); last = 0
        for (i = length($0); i > first; i--) if (substr($0, i, 1) == "\"") { last = i; break }
        name = (first && last) ? substr($0, first + 1, last - first - 1) : ""
        if (tolower($2) == tolower(ENVIRON["WANT"]) || name == ENVIRON["WANT"]) { found = 1; resolved = name }
      }
      END { if (found) print resolved; exit !found }'); then
    echo "error: no usable code-signing identity \"$identity\"" >&2
    exit 1
  fi
fi

xcodegen generate
# Both architectures in one build: Xcode runs the pre-build scripts once with ARCHS set, and they build the Rust core,
# whisper.cpp and Opus for each. A leftover thin library from a gate run is rebuilt because the scripts' stamps name the architectures.
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release \
  -derivedDataPath build/rel ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
app="build/rel/Build/Products/Release/Meeting Recorder.app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
[ "$MODE" = dry ] || [ "$version" = "$(sed -n 's/^ *CFBundleShortVersionString: "\{0,1\}\([^" ]*\)"\{0,1\} *$/\1/p' project.yml | head -n 1)" ] \
  || { echo "error: the built app says $version, not project.yml's version" >&2; exit 1; }

# Fails unless every Mach-O in the app lists both architectures.
scripts/release-checks.sh lipo "$app"
# The notices must cover every crate whose code the app's binary holds, the Rust standard library's included.
scripts/gen-notices.sh --covers "$PWD/$app/Contents/MacOS/Meeting Recorder"
scripts/release-checks.sh resources "$app" "$PWD"

# The build folder is reused, so keys from an earlier run are removed first: a build without an update key embeds neither.
for k in MeetingRecorderUpdateFeed MeetingRecorderUpdatePublicKey; do
  /usr/libexec/PlistBuddy -c "Delete :$k" "$app/Contents/Info.plist" >/dev/null 2>&1 || true
done
FEED_URL="https://github.com/$UPDATE_REPO/releases/latest/download/feed.json"
if [ -n "$UPDATE_KEY" ]; then
  # Both or neither, put in before signing, which seals Info.plist.
  /usr/libexec/PlistBuddy -c "Add :MeetingRecorderUpdateFeed string $FEED_URL" \
    -c "Add :MeetingRecorderUpdatePublicKey string $pubkey" "$app/Contents/Info.plist"
fi

# The two device entitlements are the only ones: without them the hardened runtime blocks the microphone, the system-audio
# tap and the camera with no prompt. Nothing else loosens it (no JIT, unsigned memory or library exception).
sign --options runtime --entitlements App/Resources/MeetingRecorder.entitlements --sign "$identity" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
scripts/check-entitlements.sh "$app"
scripts/release-checks.sh runtime "$app"
[ "$MODE" = dry ] || [ -n "$identity_name" ] || { echo "error: find-identity gave no name for \"$identity\"" >&2; exit 1; }
[ "$MODE" = dry ] || scripts/release-checks.sh authority "$app" "$identity_name"
if [ "$MODE" = sign ] && codesign -dv --verbose=4 "$app" 2>&1 | grep -q "^Timestamp="; then
  echo "error: unexpected Apple timestamp on a --sign build" >&2; exit 1
fi

stage=$(mktemp -d)
ditto "$app" "$stage/Meeting Recorder.app"
ln -s /Applications "$stage/Applications"
dmg=build/Meeting-Recorder.dmg
rm -f "$dmg"
if [ -n "${MEETING_RECORDER_PLAIN_DMG:-}" ]; then
  # Left to size the image itself, hdiutil made one too small for the universal app on an Intel Mac ("No space left on
  # device" with over 100 GiB free on the disk), so the volume is HFS+ with an explicit size, as in dmg-layout.sh.
  SIZE_MB=$(( $(du -sm "$stage" | cut -f1) + 20 ))
  hdiutil create -volname "Meeting Recorder" -srcfolder "$stage" -fs HFS+ -size "${SIZE_MB}m" -format UDZO -ov "$dmg" >/dev/null
else
  # The window layout (background, icon positions) is written by Finder into the volume's .DS_Store, so the image is
  # built read-write, laid out, then converted to the compressed read-only one that ships.
  scripts/dmg-layout.sh "$stage" "$dmg"
fi
if [ "$MODE" != dry ]; then
  sign --sign "$identity" "$dmg"
  codesign --verify "$dmg"
fi
if [ "$MODE" = notarize ]; then
  result=$(xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json) || true
  echo "$result"
  if [ "$(printf '%s' "$result" | plutil -extract status raw -o - - 2>/dev/null)" != "Accepted" ]; then
    id=$(printf '%s' "$result" | plutil -extract id raw -o - - 2>/dev/null) || true
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" || true
    echo "error: notarization was not accepted" >&2
    exit 1
  fi
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi
# The update list is written last: its SHA-256 is of the image as shipped, and signing the image (and notarizing it) changes its bytes.
if [ "$MODE" != dry ]; then
  scripts/make-feed.sh "$dmg" "$version" "https://github.com/$UPDATE_REPO/releases/download/v$version/Meeting-Recorder.dmg" "$UPDATE_KEY" build "${RELEASE_NOTES:-}"
else
  echo "dmg sha256: $(shasum -a 256 "$dmg" | cut -d' ' -f1)"
fi
echo "$dmg ($MODE)"
