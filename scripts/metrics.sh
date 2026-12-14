#!/bin/bash
# Saves launch numbers that GitHub drops: release download counts and the repository traffic (14-day window).
# Usage: scripts/metrics.sh downloads|traffic <data-dir>
# Needs gh and jq; REPO (owner/name); downloads uses GH_TOKEN, traffic needs METRICS_TOKEN (Administration read).
# Each kind is one JSON file in <data-dir>, merged by day so days GitHub no longer reports are kept.
set -euo pipefail

kind="${1:?downloads or traffic}"
dir="${2:?data directory}"
: "${REPO:?REPO is owner/name}"
today="${METRICS_DATE:-$(date -u +%F)}"
mkdir -p "$dir"

# merge FILE JQ-FILTER [jq args]: applies the filter to the saved file (or {}) and writes it back with sorted keys.
merge() {
  local file="$dir/$1" filter="$2"; shift 2
  local old='{}'
  [ -f "$file" ] && old="$(cat "$file")"
  # Written to a temporary name first so a jq failure never leaves a truncated or stray file in the branch.
  printf '%s' "$old" | jq -S "$@" "$filter" > "$file.tmp" || { rm -f "$file.tmp"; return 1; }
  mv "$file.tmp" "$file"
}

case "$kind" in
downloads)
  snapshot="$(gh api --paginate "repos/$REPO/releases?per_page=100" \
    --jq '.[] | {tag: .tag_name, assets: ([.assets[] | {key: .name, value: .download_count}] | from_entries)}' \
    | jq -s 'map({key: .tag, value: .assets}) | from_entries')"
  # One snapshot per day: counts are cumulative, so a rerun the same day replaces that day's entry.
  merge downloads.json '.[$d] = $s' --arg d "$today" --argjson s "$snapshot"
  ;;
traffic)
  if [ -z "${METRICS_TOKEN:-}" ]; then
    echo "::error title=METRICS_TOKEN is missing::Traffic needs a fine-grained token with Repository permissions > Administration: Read-only on this repository, saved as the Actions secret METRICS_TOKEN. Downloads were still saved."
    exit 1
  fi
  export GH_TOKEN="$METRICS_TOKEN"
  for k in views clones; do
    data="$(gh api "repos/$REPO/traffic/$k")"
    # Days are keyed by their own date, so a day that GitHub revises is replaced and older days stay.
    merge "$k.json" 'reduce $n[$k][] as $v (.; .[$v.timestamp[0:10]] = {count: $v.count, uniques: $v.uniques})' \
      --argjson n "$data" --arg k "$k"
  done
  # Referrers and paths are totals over the last 14 days, so each run is saved as that day's snapshot.
  merge referrers.json '.[$d] = $s' --arg d "$today" --argjson s "$(gh api "repos/$REPO/traffic/popular/referrers")"
  merge paths.json '.[$d] = $s' --arg d "$today" --argjson s "$(gh api "repos/$REPO/traffic/popular/paths")"
  ;;
*) echo "unknown kind: $kind" >&2; exit 2 ;;
esac
