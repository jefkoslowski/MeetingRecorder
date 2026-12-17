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
#   scripts/make-dmg.sh --notarize  the release: Apple Developer ID with Apple's timestamp. Apple notarizes the app and then
#                                   the image, and both carry their stapled ticket. Needs UPDATE_SIGNING_KEY, RELEASE_NOTES and,
#                                   from a secret store:
#                                     DEVELOPER_ID_P12               the Developer ID Application certificate and key, a .p12 in base64
#                                     DEVELOPER_ID_P12_PASSWORD      the .p12's password
#                                     NOTARY_KEY                     the text of an App Store Connect team API key (.p8)
#                                   and NOTARY_KEY_ID and NOTARY_ISSUER, that key's Key ID and Issuer ID. The certificate goes
#                                   into a throwaway keychain, deleted on exit, that is on the user search list only while a
#                                   command needs it. Writes the same feed files as --sign.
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
# Read once and unset, so no program this script starts, the build's included, finds them in its environment.
P12_B64=${DEVELOPER_ID_P12:-}
P12_PASSWORD=${DEVELOPER_ID_P12_PASSWORD:-}
NOTARY_P8=${NOTARY_KEY:-}
unset DEVELOPER_ID_P12 DEVELOPER_ID_P12_PASSWORD NOTARY_KEY
NOTARY_KEY_ID=${NOTARY_KEY_ID:-}
NOTARY_ISSUER=${NOTARY_ISSUER:-}
UPDATE_REPO=${UPDATE_REPO:-jefkoslowski/MeetingRecorder}
cd "$(dirname "$0")/.."

# Every refusal that needs no build comes first, before the keychain is touched.
# The Developer ID and the notary key are refused outside --notarize rather than ignored.
if [ "$MODE" != notarize ] && [ -n "$P12_B64$P12_PASSWORD$NOTARY_P8" ]; then
  echo "error: DEVELOPER_ID_P12, DEVELOPER_ID_P12_PASSWORD and NOTARY_KEY need --notarize" >&2; exit 1
fi
# feed.json carries these notes to every installed copy; an empty one would show the update with no description.
if [ "$MODE" != dry ] && [ -z "$(printf '%s' "${RELEASE_NOTES:-}" | tr -d '[:space:]')" ]; then
  echo "error: set RELEASE_NOTES to the short notes for feed.json; a release refuses empty notes" >&2; exit 1
fi
case "$MODE" in
  dry)
    [ -z "$KEYCHAIN" ] || { echo "error: SIGN_KEYCHAIN needs --sign; a dry run never reads the keychain" >&2; exit 1; }
    [ -z "${SIGN_IDENTITY:-}" ] || { echo "error: SIGN_IDENTITY needs --sign; a dry run is signed ad hoc" >&2; exit 1; }
    identity=-
    ;;
  sign)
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
    [ -z "$KEYCHAIN" ] || { echo "error: --notarize makes its own keychain from DEVELOPER_ID_P12; unset SIGN_KEYCHAIN" >&2; exit 1; }
    [ -z "${SIGN_IDENTITY:-}" ] || { echo "error: --notarize signs with the certificate in DEVELOPER_ID_P12; unset SIGN_IDENTITY" >&2; exit 1; }
    [ -n "$P12_B64" ] || { echo "error: set DEVELOPER_ID_P12 to the Developer ID Application .p12, in base64" >&2; exit 1; }
    [ -n "$P12_PASSWORD" ] || { echo "error: set DEVELOPER_ID_P12_PASSWORD to the .p12's password" >&2; exit 1; }
    case "$NOTARY_P8" in
      "-----BEGIN PRIVATE KEY-----"*) ;;
      *) echo "error: set NOTARY_KEY to the text of the App Store Connect API key (.p8)" >&2; exit 1 ;;
    esac
    printf '%s' "$NOTARY_KEY_ID" | grep -Eq '^[A-Z0-9]{10}$' || { echo "error: set NOTARY_KEY_ID to the API key's Key ID" >&2; exit 1; }
    printf '%s' "$NOTARY_ISSUER" | grep -Eqi '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' || { echo "error: set NOTARY_ISSUER to the API key's Issuer ID" >&2; exit 1; }
    : "${UPDATE_KEY:?set UPDATE_SIGNING_KEY to the update key file}"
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
team_id=
SAVED_LIST=
LISTED=
UNLOCKED=
SECRET_DIR=
KEYCHAIN_PASSWORD=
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
# names it, and a certificate's chain is built only from keychains on the list. The release keychain joins the list for
# this one command; LISTED stays set until the list is back.
with_keychain() {
  raw=$(security list-keychains -d user)
  SAVED_LIST=$(printf '%s\n' "$raw" | scripts/keychain-paths.sh)
  LISTED=1
  printf '%s\n%s\n' "$KEYCHAIN" "$SAVED_LIST" | apply_list
  status=0
  "$@" || status=$?
  search_list
  LISTED=
  return "$status"
}
# --timestamp=none: the default asks Apple's timestamp server, which fails offline and for non-Apple certificates.
sign() {
  if [ -z "$KEYCHAIN" ]; then codesign --force "$STAMP" "$@"; return; fi
  with_keychain codesign --force "$STAMP" --keychain "$KEYCHAIN" "$@"
}
# Runs xcrun notarytool with the App Store Connect API key, which is written to SECRET_DIR only after the build.
notary() {
  sub=$1
  shift
  xcrun notarytool "$sub" "$@" --key "$SECRET_DIR/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER"
}
# Sends $1 to Apple's notary service and waits for the verdict. A rejection prints Apple's log, which names each problem.
notarize() {
  result=$(notary submit "$1" --wait --timeout 2h --output-format json) || true
  echo "$result"
  if [ "$(printf '%s' "$result" | plutil -extract status raw -o - - 2>/dev/null)" != "Accepted" ]; then
    id=$(printf '%s' "$result" | plutil -extract id raw -o - - 2>/dev/null) || true
    [ -n "$id" ] && notary log "$id" || true
    echo "error: Apple did not accept $1 for notarization" >&2
    exit 1
  fi
}
cleanup() {
  [ -n "${stage:-}" ] && rm -rf "$stage"
  if [ -n "$LISTED" ]; then
    search_list || echo "could not put back the keychain search list; $KEYCHAIN may still be on it (security list-keychains -d user)" >&2
  fi
  # Locked only after this script unlocked it, so a refused run never touches a keychain it did not open.
  if [ -n "$UNLOCKED" ]; then security lock-keychain "$KEYCHAIN" 2>/dev/null || true; fi
  if [ -n "$SECRET_DIR" ]; then
    # delete-keychain also takes the keychain off the search list, should an interruption have left it there.
    if [ -f "$KEYCHAIN" ]; then security delete-keychain "$KEYCHAIN" 2>/dev/null || echo "could not delete the throwaway keychain $KEYCHAIN" >&2; fi
    rm -rf "$SECRET_DIR"
  fi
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
if [ "$MODE" = notarize ]; then
  # Before the build, so a wrong password or certificate stops the release in seconds. The keychain's password is made
  # here and dies with the keychain, so it may appear on security's command line; the .p12's own password never does.
  SECRET_DIR=$(mktemp -d)
  KEYCHAIN=$SECRET_DIR/developer-id.keychain-db
  KEYCHAIN_PASSWORD=$(/usr/bin/openssl rand -base64 24)
  # Apple's Developer ID G2 intermediate, valid until 2031, completes the certificate's chain to Apple's root, which a
  # .p12 does not carry. The digest stops the release if the download is not that certificate.
  curl -fsS --proto =https -o "$SECRET_DIR/DeveloperIDG2CA.cer" https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
  [ "$(shasum -a 256 "$SECRET_DIR/DeveloperIDG2CA.cer" | cut -d' ' -f1)" = f16cd3c54c7f83cea4bf1a3e6a0819c8aaa8e4a1528fd144715f350643d2df3a ] \
    || { echo "error: the Developer ID intermediate from apple.com is not the expected certificate" >&2; exit 1; }
  (umask 077 && printf '%s' "$P12_B64" | base64 -D > "$SECRET_DIR/developer-id.p12")
  P12_B64=
  # create-keychain can add the new keychain to the search list; the list is put back as it was.
  raw=$(security list-keychains -d user)
  SAVED_LIST=$(printf '%s\n' "$raw" | scripts/keychain-paths.sh)
  LISTED=1
  security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  search_list
  LISTED=
  # No automatic lock: notarization can take longer than the default five minutes, and a locked keychain makes codesign ask.
  security set-keychain-settings "$KEYCHAIN"
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  security import "$SECRET_DIR/DeveloperIDG2CA.cer" -k "$KEYCHAIN" >/dev/null
  MEETING_RECORDER_P12_PASSWORD=$P12_PASSWORD swift -suppress-warnings scripts/import-identity.swift "$KEYCHAIN" "$SECRET_DIR/developer-id.p12"
  P12_PASSWORD=
  rm -f "$SECRET_DIR/developer-id.p12"
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
  # -v lists only an identity whose chain reaches Apple's root and has not expired. The SHA-1 names it for codesign
  # even when another keychain holds a certificate of the same name.
  with_keychain security find-identity -v -p codesigning "$KEYCHAIN" > "$SECRET_DIR/identities"
  found=$(grep '"Developer ID Application: ' "$SECRET_DIR/identities" || true)
  [ "$(printf '%s' "$found" | grep -c .)" = 1 ] || { echo "error: the .p12 must hold one valid Developer ID Application certificate; found: ${found:-none}" >&2; exit 1; }
  identity=$(printf '%s\n' "$found" | awk '{print $2}')
  identity_name=$(printf '%s\n' "$found" | sed 's/^[^"]*"\(.*\)"$/\1/')
  team_id=$(printf '%s\n' "$identity_name" | sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p')
  [ -n "$team_id" ] || { echo "error: no Team ID in the certificate name: $identity_name" >&2; exit 1; }
  echo "signing as $identity_name"
  # Locked for the build, which needs no key; unlocked again just before signing.
  security lock-keychain "$KEYCHAIN"
elif [ "$MODE" = sign ]; then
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
[ "$MODE" != notarize ] || security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
sign --options runtime --entitlements App/Resources/MeetingRecorder.entitlements --sign "$identity" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
scripts/check-entitlements.sh "$app"
scripts/release-checks.sh runtime "$app"
[ "$MODE" = dry ] || [ -n "$identity_name" ] || { echo "error: find-identity gave no name for \"$identity\"" >&2; exit 1; }
[ "$MODE" = dry ] || scripts/release-checks.sh authority "$app" "$identity_name"
if [ "$MODE" = sign ] && codesign -dv --verbose=4 "$app" 2>&1 | grep -q "^Timestamp="; then
  echo "error: unexpected Apple timestamp on a --sign build" >&2; exit 1
fi
if [ "$MODE" = notarize ]; then
  codesign -dv "$app" 2>&1 | grep -qx "TeamIdentifier=$team_id" || { echo "error: the app's Team ID is not $team_id" >&2; exit 1; }
  # The notary key is written only now, so nothing the build ran could read it.
  (umask 077 && printf '%s\n' "$NOTARY_P8" > "$SECRET_DIR/notary.p8")
  NOTARY_P8=
  # The check below must be able to fail: before notarization this app has the right signature and no ticket.
  if scripts/check-notarized.sh "$app" >/dev/null 2>&1; then echo "error: check-notarized.sh accepted the app before notarization" >&2; exit 1; fi
  # The app is notarized and stapled on its own, so a copy dragged out of the image opens without asking Apple's servers.
  ditto -c -k --keepParent "$app" "$SECRET_DIR/Meeting Recorder.zip"
  notarize "$SECRET_DIR/Meeting Recorder.zip"
  xcrun stapler staple "$app"
  scripts/check-notarized.sh "$app"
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
  [ "$MODE" != notarize ] || security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  sign --sign "$identity" "$dmg"
  codesign --verify "$dmg"
fi
if [ "$MODE" = notarize ]; then
  notarize "$dmg"
  xcrun stapler staple "$dmg"
  scripts/check-notarized.sh "$dmg"
fi
# The update list is written last: its SHA-256 is of the image as shipped, and signing the image (and notarizing it) changes its bytes.
if [ "$MODE" != dry ]; then
  scripts/make-feed.sh "$dmg" "$version" "https://github.com/$UPDATE_REPO/releases/download/v$version/Meeting-Recorder.dmg" "$UPDATE_KEY" build "${RELEASE_NOTES:-}"
else
  echo "dmg sha256: $(shasum -a 256 "$dmg" | cut -d' ' -f1)"
fi
echo "$dmg ($MODE)"
