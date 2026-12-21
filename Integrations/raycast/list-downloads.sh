#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title List Active Downloads
# @raycast.mode fullOutput

# Optional parameters:
# @raycast.icon 📥
# @raycast.packageName Master Downloader
# @raycast.description Shows downloads that are running, waiting or paused.

MDL="${MASTERDL_CLI:-/Applications/Master Downloader.app/Contents/Helpers/masterdl}"
export NO_COLOR=1

found=0
for st in downloading processing probing queued paused; do
  out="$("$MDL" list --status "$st" 2>&1)" || { echo "$out"; exit 1; }
  rows="$(printf '%s\n' "$out" | tail -n +2)"
  if [ -n "$rows" ]; then
    [ "$found" = 0 ] && printf '%s\n' "$(printf '%s\n' "$out" | head -n 1)"
    found=1
    printf '%s\n' "$rows"
  fi
done
[ "$found" = 0 ] && echo "No active downloads"
exit 0
