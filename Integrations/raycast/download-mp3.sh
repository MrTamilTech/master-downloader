#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Download Clipboard Link as MP3
# @raycast.mode compact

# Optional parameters:
# @raycast.icon 🎵
# @raycast.packageName Master Downloader
# @raycast.description Downloads only the audio (MP3) of the video link on the clipboard.

MDL="${MASTERDL_CLI:-/Applications/Master Downloader.app/Contents/Helpers/masterdl}"
export NO_COLOR=1

url="$(pbpaste | tr -d '\r' | awk 'NF{print $1; exit}')"
case "$url" in
  http://*|https://*) ;;
  *) echo "Clipboard has no link"; exit 1 ;;
esac

"$MDL" add "$url" --audio mp3 || exit $?
