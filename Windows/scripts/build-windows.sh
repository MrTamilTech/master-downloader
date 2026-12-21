#!/bin/bash
# Builds the Windows installer (NSIS .exe) on this Mac by cross-compiling with cargo-xwin.
# Output: Windows/dist/Master Downloader_<version>_x64-setup.exe
# Needs: rustup target x86_64-pc-windows-msvc, cargo-xwin, cargo-tauri, makensis (brew install makensis).
set -euo pipefail
cd "$(dirname "$0")/.."
WIN="$PWD"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"

# 1. bundled tools (yt-dlp, ffmpeg, deno) in tools/bin: pinned versions, fetched only when missing or outdated
echo "== tools"
bash scripts/fetch-tools.sh || echo "!! fetch-tools.sh failed: building without some bundled tools (the app downloads yt-dlp on first start). Not for a release."

# The licences must travel with the programs. Everything in tools/bin is bundled (flat) into the app's bin folder.
cp ../LICENSE tools/bin/LICENSE.txt
cp ../THIRD_PARTY_NOTICES.md tools/bin/THIRD_PARTY_NOTICES.txt
rm -f tools/bin/licenses.zip
(cd .. && zip -q -r "$WIN/tools/bin/licenses.zip" licenses -x '*.DS_Store')

# 2. cross-compile + NSIS (makensis 3.x from Homebrew crashes with bad_alloc without a UTF-8 locale)
echo "== cargo tauri build (x86_64-pc-windows-msvc, nsis)"
cd src-tauri
LC_ALL=en_US.UTF-8 cargo tauri build --runner cargo-xwin --target x86_64-pc-windows-msvc --bundles nsis

# 3. copy the installer
mkdir -p "$WIN/dist"
EXE=$(ls -t target/x86_64-pc-windows-msvc/release/bundle/nsis/*.exe | head -1)
cp "$EXE" "$WIN/dist/"
echo "== done: $WIN/dist/$(basename "$EXE") ($(du -h "$EXE" | cut -f1))"
