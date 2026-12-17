#!/bin/sh
# Proves each check of scripts/release-checks.sh against a good input and a bad one, that scripts/check-notarized.sh refuses
# code that is not notarized Developer ID code, and that scripts/make-dmg.sh refuses
# a release run before building when its variables are missing.
set -eu
cd "$(dirname "$0")/.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
CHECK=scripts/release-checks.sh
# $1 label, $2 expected pass or fail, the rest is the command
expect() {
  label=$1; want=$2; shift 2
  if "$@" >/dev/null 2>"$W/err"; then got=pass; else got=fail; fi
  [ "$got" = "$want" ] && ok "$label: $got" || bad "$label: expected $want, got $got"
}
# Same as expect, and the refusal must name this text.
refuses() {
  label=$1; text=$2; shift 2
  if "$@" >/dev/null 2>"$W/err"; then bad "$label: passed"; elif grep -q "$text" "$W/err"; then ok "$label: refused"; else bad "$label: refused with '$(cat "$W/err")'"; fi
}

# --- version
mkdir "$W/v"
yml() { printf 'targets:\n  A:\n    info:\n      properties:\n        CFBundleShortVersionString: "%s"\n' "$1" > "$W/v/project.yml"; }
cargo() { printf '[package]\nname = "meeting-core"\nversion = "%s"\n' "$1" > "$W/v/Cargo.toml"; }
lock() { printf '[[package]]\nname = "meeting-core"\nversion = "%s"\n' "$1" > "$W/v/Cargo.lock"; }
yml 1.2.3; cargo 1.2.3; lock 1.2.3
expect "version: the same in all three" pass $CHECK version "$W/v/project.yml" "$W/v/Cargo.toml" "$W/v/Cargo.lock"
yml 1.2.3-beta.1; cargo 1.2.3-beta.1; lock 1.2.3-beta.1
refuses "version: a suffix" "no suffix" $CHECK version "$W/v/project.yml" "$W/v/Cargo.toml" "$W/v/Cargo.lock"
yml 1.2.3; cargo 1.2.4; lock 1.2.3
refuses "version: project.yml differs from Cargo.toml" "differs" $CHECK version "$W/v/project.yml" "$W/v/Cargo.toml" "$W/v/Cargo.lock"
cargo 1.2.3; lock 1.2.2
refuses "version: Cargo.lock is behind" "Cargo.lock" $CHECK version "$W/v/project.yml" "$W/v/Cargo.toml" "$W/v/Cargo.lock"
expect "version: the real repository agrees" pass $CHECK version project.yml core/Cargo.toml core/Cargo.lock

# --- lipo
printf 'int main(void) { return 0; }\n' > "$W/p.c"
mkdir -p "$W/fat.app/Contents/MacOS" "$W/thin.app/Contents/MacOS" "$W/intel.app/Contents/MacOS" "$W/text.app/Contents"
cc -arch arm64 -arch x86_64 -o "$W/fat.app/Contents/MacOS/p" "$W/p.c"
cc -arch arm64 -o "$W/thin.app/Contents/MacOS/p" "$W/p.c"
cc -arch x86_64 -o "$W/intel.app/Contents/MacOS/p" "$W/p.c"
echo hello > "$W/text.app/Contents/note.txt"
expect "lipo: both architectures" pass $CHECK lipo "$W/fat.app"
refuses "lipo: arm64 only" "lacks x86_64" $CHECK lipo "$W/thin.app"
refuses "lipo: x86_64 only" "lacks arm64" $CHECK lipo "$W/intel.app"
# One thin library beside a universal executable must fail too.
cp -R "$W/fat.app" "$W/mixed.app"; cp "$W/thin.app/Contents/MacOS/p" "$W/mixed.app/Contents/MacOS/lib.dylib"
refuses "lipo: a thin file inside a universal app" "lacks x86_64" $CHECK lipo "$W/mixed.app"
refuses "lipo: no Mach-O at all" "no Mach-O" $CHECK lipo "$W/text.app"

# --- resources
mkdir -p "$W/repo/App/Resources" "$W/res.app/Contents/Resources"
echo licence > "$W/repo/LICENSE"; echo original > "$W/repo/App/Resources/OriginalLicense.txt"; echo notices > "$W/repo/App/Resources/ThirdPartyNotices.txt"
cp "$W/repo/LICENSE" "$W/res.app/Contents/Resources/LICENSE"
cp "$W/repo/App/Resources/OriginalLicense.txt" "$W/repo/App/Resources/ThirdPartyNotices.txt" "$W/res.app/Contents/Resources/"
expect "resources: all three present" pass $CHECK resources "$W/res.app" "$W/repo"
rm "$W/res.app/Contents/Resources/LICENSE"
refuses "resources: LICENSE missing" "LICENSE" $CHECK resources "$W/res.app" "$W/repo"
echo other > "$W/res.app/Contents/Resources/LICENSE"
refuses "resources: LICENSE differs" "LICENSE" $CHECK resources "$W/res.app" "$W/repo"

# --- runtime and authority
cp "$W/fat.app/Contents/MacOS/p" "$W/hard"; codesign --force --options runtime --timestamp=none --sign - "$W/hard" 2>/dev/null
cp "$W/fat.app/Contents/MacOS/p" "$W/soft"; codesign --force --timestamp=none --sign - "$W/soft" 2>/dev/null
expect "runtime: flag present" pass $CHECK runtime "$W/hard"
refuses "runtime: flag missing" "hardened runtime" $CHECK runtime "$W/soft"
refuses "authority: an ad hoc signature has none" "not signed by" $CHECK authority "$W/hard" "Meeting Recorder Release"
# A system binary keeps Apple's signature when copied: its chain is these three certificates, leaf first.
cp /usr/bin/true "$W/apple"
expect "authority: the signing certificate's name" pass $CHECK authority "$W/apple" "macOS Software Signing"
refuses "authority: another name" "not signed by" $CHECK authority "$W/apple" "Meeting Recorder Release"
refuses "authority: an issuer in the middle of the chain is not the signer" "not signed by" $CHECK authority "$W/apple" "Apple Code Signing Certification Authority"
refuses "authority: the root of the chain is not the signer" "not signed by" $CHECK authority "$W/apple" "Apple Root CA"
refuses "authority: an empty name is refused, even for an ad hoc build" "no signing authority name" $CHECK authority "$W/hard" ""

# --- check-notarized.sh: a release must open without Gatekeeper's warning, so the check that make-dmg.sh --notarize runs on
# the app and the image refuses whatever is not Developer ID signed, notarized and stapled.
refuses "notarized: an ad hoc signature, as a source build has" "not signed with a Developer ID Application certificate" scripts/check-notarized.sh "$W/hard"
refuses "notarized: Apple's own signature is not a Developer ID" "not signed with a Developer ID Application certificate" scripts/check-notarized.sh "$W/apple"

# --- make-dmg.sh refuses before it builds or touches a keychain
for mode in --notarize --sign; do
  env -i PATH="$PATH" HOME="$HOME" scripts/make-dmg.sh $mode >/dev/null 2>"$W/err" && bad "make-dmg $mode without its variables ran" || { grep -q "set " "$W/err" && ok "make-dmg $mode without its variables: refused" || bad "make-dmg $mode: '$(cat "$W/err")'"; }
done
# A dry run never signs with a named identity or notarizes, so those variables are refused rather than ignored.
env -i PATH="$PATH" HOME="$HOME" SIGN_IDENTITY=x scripts/make-dmg.sh >/dev/null 2>"$W/err" && bad "make-dmg dry run ignored SIGN_IDENTITY" || { grep -q "SIGN_IDENTITY needs" "$W/err" && ok "make-dmg dry run refuses SIGN_IDENTITY" || bad "make-dmg SIGN_IDENTITY: '$(cat "$W/err")'"; }
env -i PATH="$PATH" HOME="$HOME" DEVELOPER_ID_P12=x scripts/make-dmg.sh >/dev/null 2>"$W/err" && bad "make-dmg dry run ignored DEVELOPER_ID_P12" || { grep -q "DEVELOPER_ID_P12.* need --notarize" "$W/err" && ok "make-dmg dry run refuses DEVELOPER_ID_P12" || bad "make-dmg DEVELOPER_ID_P12: '$(cat "$W/err")'"; }
env -i PATH="$PATH" HOME="$HOME" scripts/make-dmg.sh --bogus >/dev/null 2>&1 && bad "make-dmg accepted an unknown flag" || ok "make-dmg refuses an unknown flag"
# A signed release with no notes would publish an empty feed.json: refused before the keychain is read, even with every other variable set.
env -i PATH="$PATH" HOME="$HOME" SIGN_KEYCHAIN="$W/none.keychain-db" UPDATE_SIGNING_KEY="$W/none.key" scripts/make-dmg.sh --sign >/dev/null 2>"$W/err" && bad "make-dmg --sign ran without RELEASE_NOTES" || { grep -q "RELEASE_NOTES" "$W/err" && ok "make-dmg --sign without RELEASE_NOTES: refused" || bad "make-dmg --sign without RELEASE_NOTES: '$(cat "$W/err")'"; }
env -i PATH="$PATH" HOME="$HOME" SIGN_KEYCHAIN="$W/none.keychain-db" UPDATE_SIGNING_KEY="$W/none.key" RELEASE_NOTES="   " scripts/make-dmg.sh --sign >/dev/null 2>"$W/err" && bad "make-dmg --sign ran with blank RELEASE_NOTES" || { grep -q "RELEASE_NOTES" "$W/err" && ok "make-dmg --sign with blank RELEASE_NOTES: refused" || bad "make-dmg --sign blank notes: '$(cat "$W/err")'"; }
[ "$fails" = 0 ] && echo "ALL OK" || echo "$fails FAILED"
[ "$fails" = 0 ]
