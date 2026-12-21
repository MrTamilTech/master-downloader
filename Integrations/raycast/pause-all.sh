#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Pause All Downloads
# @raycast.mode compact

# Optional parameters:
# @raycast.icon ⏸️
# @raycast.packageName Master Downloader
# @raycast.description Pauses every running or queued download.

MDL="${MASTERDL_CLI:-/Applications/Master Downloader.app/Contents/Helpers/masterdl}"
export NO_COLOR=1

n=0
for st in downloading queued probing; do
  ids="$("$MDL" list --status "$st" --limit 500 2>&1 | awk 'NR>1 && $1 ~ /^[0-9A-Fa-f]+$/ {print $1}')"
  for id in $ids; do
    "$MDL" pause "$id" >/dev/null 2>&1 && n=$((n + 1))
  done
done
echo "Paused $n download$([ "$n" = 1 ] || echo s)"
