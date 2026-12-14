#!/bin/sh
# Writes the update list and its signature for a release DMG.
#   scripts/make-feed.sh <dmg> <version> <download-url> <key-file> <out-folder> [notes]
# Makes <out-folder>/feed.json ({"stable": {version, url, sha256, notes}}) and feed.json.sig (the key's signature of its bytes).
# Upload both beside the DMG; the app reads feed.json from the latest release.
set -eu
cd "$(dirname "$0")/.."
case "${4:-}" in /*|"") ;; *) set -- "$1" "$2" "$3" "$PWD/$4" "$5" "${6:-}" ;; esac
[ $# -ge 5 ] || { echo "usage: scripts/make-feed.sh <dmg> <version> <download-url> <key-file> <out-folder> [notes]" >&2; exit 2; }
dmg=$1; version=$2; url=$3; key=$4; out=$5; notes=${6:-}
mkdir -p "$out"
sum=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
# python3 writes the JSON so notes with quotes or newlines stay valid.
python3 -I - "$version" "$url" "$sum" "$notes" > "$out/feed.json" <<'PY'
import json, sys
version, url, sha, notes = sys.argv[1:5]
print(json.dumps({"stable": {"version": version, "url": url, "sha256": sha, "notes": notes}}, indent=2))
PY
swift scripts/update-tool.swift sign "$key" "$out/feed.json" > "$out/feed.json.sig"
swift scripts/update-tool.swift verify "$key" "$out/feed.json" "$out/feed.json.sig"
echo "$out/feed.json"
