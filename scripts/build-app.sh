#!/bin/bash
# Builds "build/Master Downloader.app" (Apple Silicon). Usage: scripts/build-app.sh [--install]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
NAME="Master Downloader"
APP="$ROOT/build/$NAME.app"
VERSION="3.2.0"

echo "▸ Compiling (release)…"
swift build -c release --arch arm64 --product MasterDL 2>&1 | grep -E "error|Compiling|Build complete" || true
swift build -c release --arch arm64 --product masterdl-cli 2>&1 | grep -E "error|Build complete" || true
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN/MasterDL" "$APP/Contents/MacOS/$NAME"
# SwiftUI keeps source paths for its messages. Blank out this Mac's home folder (same length, so nothing moves).
H="$HOME" perl -0pi -e 's/\Q$ENV{H}\E(?=\/)/"\/" . "x" x (length($ENV{H}) - 1)/ge' "$APP/Contents/MacOS/$NAME"
if [ -f "$BIN/masterdl-cli" ]; then cp "$BIN/masterdl-cli" "$APP/Contents/Helpers/masterdl"; fi
if [ -d "$ROOT/Extension/chrome" ]; then cp -R "$ROOT/Extension/chrome" "$APP/Contents/Resources/Extension"; fi
if [ -d "$ROOT/Integrations" ]; then cp -R "$ROOT/Integrations" "$APP/Contents/Resources/Integrations"; fi
# The licences must travel with the app (it contains GPL, LGPL, BSD and Apache parts).
cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
cp -R "$ROOT/licenses" "$APP/Contents/Resources/licenses"

# Bundle Homebrew dylibs (libtorrent, OpenSSL) so the app runs on Macs without Homebrew.
echo "▸ Bundling libraries"
FW="$APP/Contents/Frameworks"
mkdir -p "$FW"
# "name version" of every Homebrew build that ends up in the app, for scripts/collect-sources.sh.
MANIFEST="$ROOT/build/BUNDLED_VERSIONS.txt"
: > "$MANIFEST.tmp"
record() { realpath "$1" | sed -n 's|.*/Cellar/\([^/]*\)/\([^/]*\)/.*|\1 \2|p' >> "$MANIFEST.tmp"; }
record /opt/homebrew/include/boost/version.hpp   # headers only, compiled in
bundle_deps() {   # $1 = Mach-O file; copies every /opt/homebrew dependency into Frameworks and rewrites the paths
  local f="$1" dep
  for dep in $(otool -L "$f" | awk 'NR>1 {print $1}' | grep '^/opt/homebrew/' || true); do
    local base; base="$(basename "$dep")"
    if [ ! -f "$FW/$base" ]; then
      cp -L "$dep" "$FW/$base"; record "$dep"
      chmod u+w "$FW/$base"
      install_name_tool -id "@rpath/$base" "$FW/$base" 2>/dev/null
      bundle_deps "$FW/$base"
    fi
    install_name_tool -change "$dep" "@rpath/$base" "$f" 2>/dev/null
  done
}
# Video tools ride along too, so other Macs need no Homebrew (yt-dlp itself is fetched by the app on first launch).
for t in ffmpeg ffprobe deno; do
  src="$(command -v "$t" || true)"
  [ -n "$src" ] || { echo "✗ $t not found (brew install ffmpeg deno)"; exit 1; }
  record "$src"; cp -L "$src" "$APP/Contents/Helpers/$t"; chmod u+w "$APP/Contents/Helpers/$t"
done
for exe in "$APP/Contents/MacOS/$NAME" "$APP/Contents/Helpers/"*; do
  [ -f "$exe" ] || continue
  bundle_deps "$exe"
  install_name_tool -delete_rpath /opt/homebrew/lib "$exe" 2>/dev/null || true
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$exe" 2>/dev/null || true
done
for lib in "$FW"/*.dylib; do install_name_tool -add_rpath "@loader_path" "$lib" 2>/dev/null || true; done
if otool -L "$APP/Contents/MacOS/$NAME" "$APP/Contents/Helpers/"* "$FW"/*.dylib | grep -q '/opt/homebrew/'; then echo "✗ Homebrew paths left:"; otool -L "$APP/Contents/MacOS/$NAME" "$APP/Contents/Helpers/"* "$FW"/*.dylib | grep '/opt/homebrew/'; exit 1; fi
for r in $(otool -L "$APP/Contents/Helpers/"* "$FW"/*.dylib | awk '{print $1}' | grep '^@rpath/' | sort -u); do
  [ -f "$FW/${r#@rpath/}" ] || { echo "✗ missing $r"; exit 1; }
done

{ echo "# Homebrew builds inside Master Downloader $VERSION (name version)"; sort -u "$MANIFEST.tmp"; } > "$MANIFEST"
rm "$MANIFEST.tmp"
cp "$MANIFEST" "$APP/Contents/Resources/licenses/"
for name in $(awk '!/^#/ {print $1}' "$MANIFEST"); do
  [ -d "$ROOT/licenses/$name" ] || { echo "✗ licenses/$name is missing: add the licence of $name before shipping it"; exit 1; }
done
MINOS="$(for f in "$APP/Contents/MacOS/$NAME" "$APP/Contents/Helpers/"* "$FW"/*.dylib; do otool -l "$f" | awk '/ minos /{print $2; exit}'; done | sort -t. -k1,1n -k2,2n | tail -1)"
echo "▸ Newest macOS version asked for by a bundled file: $MINOS"

if [ ! -f "$ROOT/build/AppIcon.icns" ]; then
  echo "▸ Drawing icon"
  rm -rf "$ROOT/build/AppIcon.iconset"
  swift "$ROOT/scripts/make-icon.swift" iconset "$ROOT/build/AppIcon.iconset" >/dev/null
  iconutil -c icns "$ROOT/build/AppIcon.iconset" -o "$ROOT/build/AppIcon.icns"
fi
cp "$ROOT/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>app.masterdownloader.mac</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSEnvironment</key><dict><key>MallocLargeCache</key><string>0</string></dict>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSAppleEventsUsageDescription</key><string>Master Downloader can put your Mac to sleep or shut it down when a scheduled queue finishes.</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict><key>CFBundleURLName</key><string>Magnet link</string><key>CFBundleURLSchemes</key><array><string>magnet</string></array></dict>
    <dict><key>CFBundleURLName</key><string>Master Downloader</string><key>CFBundleURLSchemes</key><array><string>masterdl</string></array></dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>BitTorrent file</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>LSItemContentTypes</key><array><string>org.bittorrent.torrent</string></array>
      <key>CFBundleTypeExtensions</key><array><string>torrent</string></array>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>org.bittorrent.torrent</string>
      <key>UTTypeDescription</key><string>BitTorrent file</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
      <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>torrent</string></array></dict>
    </dict>
  </array>
</dict>
</plist>
PLIST

echo "▸ Signing (ad-hoc)"
for lib in "$FW"/*.dylib "$APP/Contents/Helpers/"*; do codesign --force --sign - "$lib" >/dev/null 2>&1; done
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

if [ "${1:-}" = "--install" ]; then
  echo "▸ Installing to /Applications"
  pkill -x "$NAME" 2>/dev/null || true
  rm -rf "/Applications/$NAME.app"
  cp -R "$APP" "/Applications/$NAME.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$NAME.app" || true
fi
echo "✓ $APP"
