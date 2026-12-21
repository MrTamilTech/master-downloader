#!/usr/bin/env bash
# Downloads deno.exe (github.com/denoland/deno), the one program bundled with the Windows app, into Windows/tools/bin/.
# The app itself gets yt-dlp and ffmpeg from their projects on first start: they are GPL builds, and that ffmpeg also
# contains libdvdcss. The exact version and checksum are in tool-versions.sh. Nothing unchecked is unpacked or kept,
# and the program is never run here. A file of the pinned version is kept unless --force.
# Usage: scripts/fetch-tools.sh [--force]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tool-versions.sh
. "$ROOT/scripts/tool-versions.sh"
BIN="$ROOT/tools/bin"
STAMP="$BIN/TOOL_VERSIONS.txt"
mkdir -p "$BIN"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
[[ "${1:-}" == "--force" ]] && rm -f "$STAMP"

# Is this exact version already here? (the stamp line is written only after a checked download)
have() { # "stamp line" file...
  local line="$1"; shift
  grep -qxF "$line" "$STAMP" 2>/dev/null || return 1
  for f in "$@"; do [[ -s "$BIN/$f" ]] || return 1; done
  echo "  $line: already there"
}

stamp() { # name "stamp line"
  { grep -v "^$1 " "$STAMP" 2>/dev/null || true; echo "$2"; } > "$WORK/stamp"
  mv -f "$WORK/stamp" "$STAMP"
}

fetch() { # url sha256 dest
  echo "  downloading $1"
  curl -fL --retry 3 --proto '=https' --tlsv1.2 -o "$3" "$1"
  local got
  got="$( (sha256sum "$3" 2>/dev/null || shasum -a 256 "$3") | cut -d' ' -f1)"
  [[ "$got" == "$2" ]] || { echo "error: wrong SHA-256 for $1 (expected $2, got $got)" >&2; exit 1; }
}

# unzip just the named files (anywhere inside the zip) into $BIN
extract() { # zip name...
  local zip="$1"; shift
  local dir
  dir="$WORK/x-$(basename "$zip" .zip)"
  mkdir -p "$dir"
  unzip -q -o "$zip" -d "$dir"
  for n in "$@"; do
    local f
    f="$(find "$dir" -type f -name "$n" | head -n 1)"
    [[ -n "$f" ]] || { echo "error: $n not found in $(basename "$zip")" >&2; exit 1; }
    mv -f "$f" "$BIN/$n"
  done
}

echo "Tools folder: $BIN"
rm -f "$BIN"/{yt-dlp,ffmpeg,ffprobe}.exe   # bundled before 3.0.0
[[ ! -f "$STAMP" ]] || { grep '^deno ' "$STAMP" > "$WORK/stamp" || true; mv -f "$WORK/stamp" "$STAMP"; }

LINE="deno $DENO_VERSION"
have "$LINE" deno.exe || {
  fetch "https://github.com/denoland/deno/releases/download/v$DENO_VERSION/deno-x86_64-pc-windows-msvc.zip" "$DENO_SHA256" "$WORK/deno.zip"
  extract "$WORK/deno.zip" deno.exe
  stamp deno "$LINE"
}

echo
echo "Sizes:"
for f in deno.exe; do
  bytes=$(wc -c < "$BIN/$f" | tr -d ' ')
  awk -v f="$f" -v b="$bytes" 'BEGIN { printf "  %-12s %6.1f MB\n", f, b / 1048576 }'
done
