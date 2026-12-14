#!/bin/sh
# Checks the update tool end to end in a scratch folder: keygen, public, sign and verify, and that a changed file is refused.
set -eu
cd "$(dirname "$0")/.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
tool() { swift scripts/update-tool.swift "$@"; }
pub=$(tool keygen "$W/key") && ok "keygen printed a public key" || bad "keygen failed"
[ "$(stat -f %Lp "$W/key")" = 600 ] && ok "the key file is mode 600" || bad "the key file is not mode 600"
tool keygen "$W/key" >/dev/null 2>&1 && bad "keygen overwrote an existing key" || ok "keygen refuses to overwrite"
[ "$(tool public "$W/key")" = "$pub" ] && ok "public matches keygen" || bad "public differs from keygen"
printf '{"stable":{"version":"9.9.9"}}' > "$W/feed.json"
tool sign "$W/key" "$W/feed.json" > "$W/feed.json.sig" && ok "sign wrote a signature" || bad "sign failed"
tool verify "$W/key" "$W/feed.json" "$W/feed.json.sig" && ok "verify accepts the signed file" || bad "verify refused the signed file"
printf '{"stable":{"version":"9.9.8"}}' > "$W/other.json"
tool verify "$W/key" "$W/other.json" "$W/feed.json.sig" 2>/dev/null && bad "verify accepted a changed file" || ok "verify refuses a changed file"
[ "$fails" = 0 ] && echo "ALL OK" || echo "$fails FAILED"
[ "$fails" = 0 ]
