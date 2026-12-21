#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Clip Clipboard Link
# @raycast.mode compact

# Optional parameters:
# @raycast.icon ✂️
# @raycast.packageName Master Downloader
# @raycast.description Downloads only a part of the video link on the clipboard.
# @raycast.argument1 { "type": "text", "placeholder": "Start (1:20)" }
# @raycast.argument2 { "type": "text", "placeholder": "End (2:05)" }

MDL="${MASTERDL_CLI:-/Applications/Master Downloader.app/Contents/Helpers/masterdl}"
export NO_COLOR=1

url="$(pbpaste | tr -d '\r' | awk 'NF{print $1; exit}')"
case "$url" in
  http://*|https://*) ;;
  *) echo "Clipboard has no link"; exit 1 ;;
esac

start="$1"
end="$2"
if [ -z "$start" ] || [ -z "$end" ]; then
  echo "Enter a start and an end time"
  exit 1
fi

"$MDL" add "$url" --clip "$start-$end" || exit $?
