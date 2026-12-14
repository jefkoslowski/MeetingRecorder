#!/bin/sh
# Builds the Release app and packs it into build/Meeting-Recorder-<version>.dmg.
#   scripts/make-dmg.sh                                  signed ad hoc; the keychain is not read
#   SIGN_KEYCHAIN=<folder>/release.keychain-db scripts/make-dmg.sh
#                                                        signed with the certificate made by scripts/release-keys.sh;
#                                                        the password is read from keychain.password beside it, or from
#                                                        SIGN_KEYCHAIN_PASSWORD_FILE. SIGN_IDENTITY defaults to
#                                                        "Meeting Recorder Release".
#   SIGN_IDENTITY=<name or SHA-1> scripts/make-dmg.sh    signed with a code-signing certificate from your own keychains
# Updates: a release build embeds the update address and the public half of the update signing key
# (scripts/update-tool.swift keygen); a build without UPDATE_SIGNING_KEY embeds neither and never checks for updates.
#   UPDATE_SIGNING_KEY=<folder>/update-signing.key       the key file; defaults to update-signing.key beside SIGN_KEYCHAIN when it exists
#   UPDATE_REPO=jefkoslowski/MeetingRecorder             where releases are published (the feed address is built from it)
# A stable certificate keeps granted permissions across updates; an ad hoc signature does not.
set -eu
# Paths from the caller are made absolute before the cd below: security reads a relative keychain path under ~/Library/Keychains.
abspath() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
KEYCHAIN=${SIGN_KEYCHAIN:+$(abspath "$SIGN_KEYCHAIN")}
PW_FILE=${SIGN_KEYCHAIN_PASSWORD_FILE:+$(abspath "$SIGN_KEYCHAIN_PASSWORD_FILE")}
UPDATE_KEY=${UPDATE_SIGNING_KEY:+$(abspath "$UPDATE_SIGNING_KEY")}
[ -n "$UPDATE_KEY" ] || { [ -n "$KEYCHAIN" ] && [ -f "$(dirname "$KEYCHAIN")/update-signing.key" ] && UPDATE_KEY="$(dirname "$KEYCHAIN")/update-signing.key"; } || true
cd "$(dirname "$0")/.."
identity="${SIGN_IDENTITY:-}"
[ -n "$identity" ] || { [ -n "$KEYCHAIN" ] && identity="Meeting Recorder Release" || identity="-"; }

SAVED_LIST=
LISTED=
UNLOCKED=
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
sign() {
  if [ -z "$KEYCHAIN" ]; then codesign --force --timestamp=none "$@"; return; fi
  raw=$(security list-keychains -d user)
  SAVED_LIST=$(printf '%s\n' "$raw" | scripts/keychain-paths.sh)
  LISTED=1
  printf '%s\n%s\n' "$KEYCHAIN" "$SAVED_LIST" | apply_list
  status=0
  codesign --force --timestamp=none --keychain "$KEYCHAIN" "$@" || status=$?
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

if [ -n "$KEYCHAIN" ]; then
  case "$KEYCHAIN" in
    *login.keychain*) echo "error: SIGN_KEYCHAIN must be the release keychain, not the login keychain" >&2; exit 1 ;;
  esac
  [ -f "$KEYCHAIN" ] || { echo "error: no keychain file $KEYCHAIN" >&2; exit 1; }
  PW_FILE=${PW_FILE:-$(dirname "$KEYCHAIN")/keychain.password}
  [ -f "$PW_FILE" ] || { echo "error: set SIGN_KEYCHAIN_PASSWORD_FILE, or put keychain.password next to the keychain" >&2; exit 1; }
  # Unlocked before find-identity: a locked keychain lists no identities or asks for its password in a dialog.
  # unlock-keychain has no password-file flag, so the password goes on its command line and is never printed.
  security unlock-keychain -p "$(cat "$PW_FILE")" "$KEYCHAIN"
  UNLOCKED=1
fi
if [ "$identity" != "-" ]; then
  # No -v: it hides self-signed certificates not marked Always Trust, which codesign can still use.
  # The identity is compared as plain text, never as a pattern: names such as "Name (TEAMID)" hold regex characters.
  if ! security find-identity -p codesigning ${KEYCHAIN:+"$KEYCHAIN"} | WANT="$identity" awk '
      /CSSMERR_TP_CERT_EXPIRED|CSSMERR_TP_CERT_REVOKED/ { next }
      $1 ~ /^[0-9]+\)$/ {
        first = index($0, "\""); last = 0
        for (i = length($0); i > first; i--) if (substr($0, i, 1) == "\"") { last = i; break }
        name = (first && last) ? substr($0, first + 1, last - first - 1) : ""
        if (tolower($2) == tolower(ENVIRON["WANT"]) || name == ENVIRON["WANT"]) found = 1
      }
      END { exit !found }'; then
    echo "error: no usable code-signing identity \"$identity\"" >&2
    exit 1
  fi
fi
xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release \
  -derivedDataPath build/rel build
app="build/rel/Build/Products/Release/Meeting Recorder.app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")

# The build folder is reused, so keys from an earlier run are removed first: a build without an update key embeds neither.
for k in MeetingRecorderUpdateFeed MeetingRecorderUpdatePublicKey; do
  /usr/libexec/PlistBuddy -c "Delete :$k" "$app/Contents/Info.plist" >/dev/null 2>&1 || true
done
if [ -n "$UPDATE_KEY" ]; then
  # Both or neither, put in before signing, which seals Info.plist. The public key is read on its own line so a failure stops the script.
  pubkey=$(swift scripts/update-tool.swift public "$UPDATE_KEY")
  [ -n "$pubkey" ] || { echo "error: could not read the public key from $UPDATE_KEY" >&2; exit 1; }
  /usr/libexec/PlistBuddy -c "Add :MeetingRecorderUpdateFeed string https://github.com/${UPDATE_REPO:-jefkoslowski/MeetingRecorder}/releases/latest/download/feed.json" \
    -c "Add :MeetingRecorderUpdatePublicKey string $pubkey" "$app/Contents/Info.plist"
fi

# --timestamp=none (in sign): the default asks Apple's timestamp server, which fails offline and for non-Apple certificates.
sign --options runtime --entitlements App/Resources/MeetingRecorder.entitlements --sign "$identity" "$app"
codesign --verify --deep --strict "$app"

stage=$(mktemp -d)
ditto "$app" "$stage/Meeting Recorder.app"
ln -s /Applications "$stage/Applications"
dmg="build/Meeting-Recorder-$version.dmg"
rm -f "$dmg"
hdiutil create -volname "Meeting Recorder" -srcfolder "$stage" -format UDZO -ov "$dmg" >/dev/null
if [ "$identity" != "-" ]; then
  sign --sign "$identity" "$dmg"
  codesign --verify "$dmg"
fi
echo "$dmg"
