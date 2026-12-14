#!/bin/bash
#
# Watch https://www.ice.gov/detain/detention-management for new or changed
# ICE detention statistics XLSX files (FY26 snapshots, future FY27 files).
#
# Detects:
#   - NEW file names appearing on the page (e.g. FY27-detentionstats.xlsx,
#     FY26_detentionStatsMMDDYYYY.xlsx) -> downloaded into data/ice/.
#   - Content changes at previously-seen URLs (MD5 comparison) -> the new
#     copy is saved under data/ice/updates/ (pipeline files are never
#     overwritten).
#
# Alerts: macOS notification + a line in data/ice/watch.log.
#
# State: data/ice/watch-state.tsv  (md5 <TAB> url, one line per seen URL)
# Log:   data/ice/watch.log
#
# Install (launchd, hourly):
#   cp scripts/detention-stats-watch.plist ~/Library/LaunchAgents/
#   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/detention-stats-watch.plist
#
# Manual run: bash scripts/detention-stats-watch.sh

set -u

PAGE="https://www.ice.gov/detain/detention-management"
BASE="$(cd "$(dirname "$0")/.." && pwd)"
ICE_DIR="$BASE/data/ice"
STATE="$ICE_DIR/watch-state.tsv"
LOG="$ICE_DIR/watch.log"
UPDATES="$ICE_DIR/updates"
CURL=/usr/bin/curl
MD5=/sbin/md5
OSASC=/usr/bin/osascript
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36"

alert() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG"
  "$OSASC" -e "display notification \"$1\" with title \"ICE detention stats\"" \
    >/dev/null 2>&1
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

"$CURL" -sL --max-time 60 -A "$UA" "$PAGE" -o "$TMP/page.html" \
  || { alert "ERROR: could not fetch $PAGE"; exit 1; }

# Collect xlsx hrefs from the page, making relative URLs absolute.
grep -oE 'href="[^"]+\.xlsx"' "$TMP/page.html" \
  | sed -E 's/^href="//; s/"$//; s|^/|https://www.ice.gov|' \
  | grep -i detention | sort -u > "$TMP/urls"

mkdir -p "$UPDATES"
touch "$STATE"

new_files=0
changed_files=0

while IFS= read -r url; do
  [ -z "$url" ] && continue
  fname="$(basename "$url")"
  prev_md5="$(awk -F'\t' -v u="$url" '$2 == u {print $1}' "$STATE")"

  "$CURL" -sL --max-time 120 -A "$UA" "$url" -o "$TMP/$fname" || continue
  md="$( "$MD5" -q "$TMP/$fname" )"

  if [ -z "$prev_md5" ]; then
    # URL never seen before
    if [ -f "$ICE_DIR/$fname" ]; then
      # File already in the archive under this name (from another URL or a
      # manual download) - just record the state line.
      printf '%s\t%s\n' "$md" "$url" >> "$STATE"
    else
      # New file: move it into data/ice/ and alert.
      mv "$TMP/$fname" "$ICE_DIR/$fname"
      printf '%s\t%s\n' "$md" "$url" >> "$STATE"
      alert "NEW FILE: $fname (from $url)"
      new_files=$((new_files + 1))
    fi
  elif [ "$md" != "$prev_md5" ]; then
    # Content changed at a known URL: keep the pipeline copy untouched and
    # stash the new bytes under data/ice/updates/.
    cp "$TMP/$fname" "$UPDATES/$(date '+%Y%m%d-%H%M%S')_$fname"
    awk -F'\t' -v u="$url" -v m="$md" 'BEGIN{OFS=FS} $2==u {$1=m} {print}' \
      "$STATE" > "$TMP/state.new" && mv "$TMP/state.new" "$STATE"
    alert "CONTENT CHANGED: $fname (old md5 $prev_md5 -> $md; saved to updates/)"
    changed_files=$((changed_files + 1))
  fi
done < "$TMP/urls"

echo "$(date '+%Y-%m-%d %H:%M:%S') OK: page checked, $(wc -l < "$TMP/urls" | tr -d ' ') xlsx URLs seen, $new_files new, $changed_files changed" >> "$LOG"
