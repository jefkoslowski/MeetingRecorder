#!/bin/sh
# Creates the release signing material in one folder outside the repository.
#   scripts/release-keys.sh <folder>
# Writes release.keychain-db, keychain.password (mode 600) and MeetingRecorderRelease.p12 (mode 600, same
# password). Refuses to overwrite signing material already there. The certificate is named
# "Meeting Recorder Release" and lasts 10 years: a signature made with --timestamp=none is trusted only
# while the certificate is still valid. Keep the folder: a new certificate is a new identity, and macOS
# asks for microphone and system-audio access again.
# The new keychain stays off the login search list: the search list and default keychain are put back.
set -eu
# The folder is made absolute before the cd below, so a relative folder is the caller's and never inside the repository.
case "${1:-}" in /*|"") ;; *) set -- "$PWD/$1" ;; esac
cd "$(dirname "$0")/.."
umask 077
# macOS's own LibreSSL, never the first openssl on PATH. OpenSSL 3 and later protect a PKCS12 with AES-256
# and an HMAC-SHA256 MAC by default, and security import rejects that file with "MAC verification failed".
OPENSSL=/usr/bin/openssl
[ $# -eq 1 ] || { echo "usage: scripts/release-keys.sh <folder>" >&2; exit 2; }
DIR=$1
mkdir -p "$DIR"
chmod 700 "$DIR"
KC="$DIR/release.keychain-db"
PW="$DIR/keychain.password"
P12="$DIR/MeetingRecorderRelease.p12"
if [ -e "$KC" ] || [ -e "$P12" ] || [ -e "$PW" ]; then
  echo "refusing to overwrite signing material already in $DIR" >&2
  exit 1
fi
# Saved before any keychain command, and put back even if a later step fails.
# Paths are one per line so a space in a path stays one argument.
DEFAULT=$(security default-keychain -d user 2>/dev/null | scripts/keychain-paths.sh) || DEFAULT=""
LIST=$(security list-keychains -d user 2>/dev/null | scripts/keychain-paths.sh) || LIST=""
restore() {
  status=$?
  rm -f "$DIR/cert.key" "$DIR/cert.pem"
  # A failed run leaves nothing behind, so the next one is not refused for half-made material.
  if [ "$status" -ne 0 ]; then rm -f "$KC" "$P12" "$PW"; fi
  if [ -n "$DEFAULT" ]; then security default-keychain -d user -s "$DEFAULT" >/dev/null 2>&1 || true; fi
  [ -n "$LIST" ] || return 0
  printf '%s\n' "$LIST" | {
    set --
    while IFS= read -r path; do
      [ -n "$path" ] && set -- "$@" "$path"
    done
    [ $# -gt 0 ] && security list-keychains -d user -s "$@" >/dev/null 2>&1 || true
  }
}
trap restore EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
"$OPENSSL" rand -base64 32 > "$PW"
chmod 600 "$PW"
"$OPENSSL" req -x509 -newkey rsa:2048 -keyout "$DIR/cert.key" -out "$DIR/cert.pem" -days 3650 -nodes \
  -subj "/CN=Meeting Recorder Release" -addext "extendedKeyUsage=codeSigning" -addext "keyUsage=digitalSignature" 2>/dev/null
"$OPENSSL" pkcs12 -export -inkey "$DIR/cert.key" -in "$DIR/cert.pem" -out "$P12" -passout "file:$PW"
rm -f "$DIR/cert.key" "$DIR/cert.pem"
chmod 600 "$P12"
security create-keychain -p "$(cat "$PW")" "$KC"
security set-keychain-settings "$KC"
security unlock-keychain -p "$(cat "$PW")" "$KC"
security import "$P12" -k "$KC" -P "$(cat "$PW")" -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$(cat "$PW")" "$KC" >/dev/null
security lock-keychain "$KC" || true
# create-keychain leaves the file readable by others; it holds the certificate's private key.
chmod 600 "$KC"
echo "created $DIR"
echo "identity: Meeting Recorder Release"
echo "sign with: SIGN_KEYCHAIN=\"$KC\" scripts/make-dmg.sh --sign"
