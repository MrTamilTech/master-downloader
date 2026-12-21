#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Download Clipboard Link
# @raycast.mode compact

# Optional parameters:
# @raycast.icon ⬇️
# @raycast.packageName Master Downloader
# @raycast.description Sends the link on the clipboard to Master Downloader (file, video, playlist, magnet).

MDL="${MASTERDL_CLI:-/Applications/Master Downloader.app/Contents/Helpers/masterdl}"
export NO_COLOR=1

url="$(pbpaste | tr -d '\r' | awk 'NF{print $1; exit}')"
case "$url" in
  http://*|https://*|magnet:*) ;;
  *) echo "Clipboard has no link"; exit 1 ;;
esac

"$MDL" add "$url" || exit $?
