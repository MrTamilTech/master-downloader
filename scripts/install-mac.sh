#!/bin/bash
# Installs Master Downloader on a Mac, or updates the copy that is already there. Settings, the download list and
# unfinished downloads are kept: they live in ~/Library/Application Support/Master Downloader, not in the app.
#
#   curl -fsSL https://raw.githubusercontent.com/MrTamilTech/master-downloader/main/scripts/install-mac.sh | bash
#
# It takes the newest release, checks it, and only then replaces the old app. If anything fails, the old app stays.
set -euo pipefail

main() {
  local repo="MrTamilTech/master-downloader" name="Master Downloader" id="app.masterdownloader.mac"
  local dest="${MASTERDL_INSTALL_DIR:-/Applications}"
  local app="$dest/$name.app"
  die() { echo "✗ $*" >&2; exit 1; }

  [ "$(uname -s)" = Darwin ] || die "This script is for Macs."
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] || die "This needs a Mac with Apple silicon (M1 or newer)."

  WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
  echo "▸ Looking for the newest version"
  # The newest release that has a Mac app: a release may be for Windows only.
  curl -fsSL "https://api.github.com/repos/$repo/releases?per_page=20" -o "$WORK/releases.json" || die "GitHub did not answer. Try again in a few minutes."
  local url
  url="$(grep -oE '"browser_download_url": *"[^"]*-mac\.zip"' "$WORK/releases.json" | head -1 | cut -d'"' -f4)"
  [ -n "$url" ] || die "There is no Mac release yet."

  echo "▸ Downloading $(basename "$url")"
  curl -fL --progress-bar -o "$WORK/$(basename "$url")" "$url"
  curl -fsSL -o "$WORK/SHA256SUMS.txt" "$(dirname "$url")/SHA256SUMS.txt"
  (cd "$WORK" && grep " $(basename "$url")\$" SHA256SUMS.txt | shasum -a 256 -c - >/dev/null) || die "The download is damaged. Run this again."
  ditto -x -k "$WORK/$(basename "$url")" "$WORK/new"
  local new="$WORK/new/$name.app" needs has version
  [ "$(defaults read "$new/Contents/Info" CFBundleIdentifier)" = "$id" ] || die "The download is not $name."
  codesign --verify --deep "$new" || die "The download is damaged. Run this again."
  version="$(defaults read "$new/Contents/Info" CFBundleShortVersionString)"
  needs="$(defaults read "$new/Contents/Info" LSMinimumSystemVersion)"; has="$(sw_vers -productVersion)"
  [ "$(printf '%s\n%s\n' "$needs" "$has" | sort -V | head -1)" = "$needs" ] \
    || die "Version $version needs macOS $needs or newer, and this Mac has $has. Nothing was changed."

  # The bundled libraries can be made for a newer macOS than this one, so try the app before the old one goes.
  { [ "$("$new/Contents/MacOS/$name" --version 2>/dev/null)" = "$version" ] && "$new/Contents/Helpers/ffmpeg" -version >/dev/null 2>&1; } \
    || die "Version $version does not run on macOS $has. Nothing was changed. The release notes say which macOS it needs."

  if [ -d "$app" ]; then echo "▸ Updating $(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "the old version") to $version"
  else echo "▸ Installing $version"; fi
  mkdir -p "$dest"; [ -w "$dest" ] || die "You may not write to $dest. Run this from an administrator's account."
  if [ -z "${MASTERDL_INSTALL_DIR:-}" ]; then
    # Quit in the menu only hides older versions, so end the process.
    pkill -x "$name" 2>/dev/null || true
    for _ in $(seq 1 20); do pgrep -x "$name" >/dev/null || break; sleep 0.5; done
    ! pgrep -x "$name" >/dev/null || die "$name is still running. Quit it from the menu bar icon and run this again."
  fi
  if [ -d "$app" ]; then mv "$app" "$WORK/old.app"; fi
  if ! ditto "$new" "$app"; then
    rm -rf "$app"; [ ! -d "$WORK/old.app" ] || mv "$WORK/old.app" "$app"
    die "Could not copy the app. The old version is back."
  fi
  xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
  [ -z "${MASTERDL_INSTALL_DIR:-}" ] || { echo "✓ $app"; return; }

  # A second copy somewhere else would be opened by mistake. It goes to the Trash, so nothing is lost.
  local d other
  for d in "$HOME/Applications" "$HOME/Downloads" "$HOME/Desktop"; do
    other="$d/$name.app"
    if [ -d "$other" ] && mv "$other" "$HOME/.Trash/$name $(date +%Y-%m-%d-%H%M%S).app" 2>/dev/null; then echo "▸ Moved another copy to the Trash: $other"; fi
  done
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app" || true
  open "$app"
  echo "✓ $name $version is ready. Your settings and downloads are kept."
}
main
