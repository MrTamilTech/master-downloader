#!/bin/bash
# Collects the source code that must accompany a Mac release, because the app ships a GPL build of ffmpeg.
# Attach the resulting .tar to the same GitHub release. (The Windows app contains no GPL programs.)
#
#   scripts/collect-sources.sh mac [--all] [--keep]      after scripts/build-app.sh
#
# Reads build/BUNDLED_VERSIONS.txt (written by build-app.sh: the exact Homebrew builds in the app) and the formula
# files Homebrew keeps with each installed version, so the sources always match the binaries. Run it on the build
# machine, before "brew upgrade". --all adds the permissively licensed parts too, --keep keeps the unpacked folder.
# Every download is checked against a SHA-256 or a git commit. Any failure stops the script.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${1:-}"; [ $# -gt 0 ] && shift
ALL=0 KEEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --all) ALL=1 ;; --keep) KEEP=1 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/scripts/build-app.sh")"
OUT="$ROOT/build/sources/$PLATFORM"

die() { echo "error: $*" >&2; exit 1; }
fetch() { # url sha256 dest
  echo "  $1"
  curl -fsSL --retry 3 --proto '=http,https' --proto-redir '=http,https' -o "$3" "$1" || die "could not download $1"
  [ "$(shasum -a 256 "$3" | cut -d' ' -f1)" = "$2" ] || die "wrong SHA-256 for $1"
}
git_source() { # name url commit-or-tag [sub]: a snapshot without the history, with its submodules if asked
  echo "  $2 @ $3"
  local d="$WORK/$1"
  rm -rf "$d"; git init -q "$d"; git -C "$d" remote add origin "$2"
  # Some servers refuse to serve a single commit; those get a full fetch.
  git -C "$d" fetch -q --depth 1 origin "$3" 2>/dev/null && git -C "$d" checkout -q FETCH_HEAD \
    || { git -C "$d" fetch -q --tags origin && git -C "$d" checkout -q "$3"; } || die "could not fetch $2 @ $3"
  if [ "${4:-}" = sub ]; then git -C "$d" submodule -q update --init --recursive --depth 1 || die "submodules of $2"; fi
  git -C "$d" rev-parse HEAD > "$d/SOURCE_COMMIT"
  if [ -f "$d/Cargo.toml" ]; then
    command -v cargo >/dev/null || die "cargo is needed to add the Rust crates of $1"
    (cd "$d" && mkdir -p .cargo && cargo vendor --quiet --versioned-dirs > .cargo/config.toml) || die "cargo vendor failed for $1"
  fi
  find "$d" -name .git -prune -exec rm -rf {} +
  tar -C "$WORK" -cJf "$OUT/$1.tar.xz" "$1"; rm -rf "$d"
}

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

mac() {
  local manifest="$ROOT/build/BUNDLED_VERSIONS.txt" name ver keg
  [ -f "$manifest" ] || die "$manifest not found: run scripts/build-app.sh first"
  while read -r name ver; do
    case "$name" in
      \#*|"") continue ;;
      # Permissively licensed and not part of the ffmpeg program.
      boost|deno|libtorrent-rasterbar|little-cms2|openssl@4|sqlite) [ $ALL = 1 ] || continue ;;
    esac
    keg="$(brew --cellar)/$name/$ver"
    [ -f "$keg/.brew/$name.rb" ] || die "$name $ver is not installed any more (brew upgrade?). Build the app again, then run this."
    mkdir -p "$OUT/$name"
    cp "$keg/.brew/$name.rb" "$OUT/$name/"      # build recipe, including any inline patch
    echo "$name $ver"
    python3 -I - "$OUT/$name/$name.rb" > "$WORK/list" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
head = re.split(r'^  (?:livecheck|bottle|head|resource|def|test)\b', text, flags=re.M)[0]
url = re.search(r'^\s+url "([^"]+)"', head, re.M).group(1)
sha = re.search(r'^\s+sha256 "([0-9a-f]{64})"', head, re.M)
rev = re.search(r'revision:\s*"([0-9a-f]{40})"', head)
if rev: print("git", url, rev.group(1))
elif sha: print("file", url, sha.group(1))
else: sys.exit("no checksum in " + sys.argv[1])
for block in re.findall(r'^\s+patch(?: :p\d)? do\n(.*?)^\s+end', text, re.M | re.S):
    print("file", re.search(r'url "([^"]+)"', block).group(1), re.search(r'sha256 "([0-9a-f]{64})"', block).group(1))
PY
    local kind url sum
    while read -r kind url sum; do
      if [ "$kind" = git ]; then OUT="$OUT/$name" git_source "$name-$ver" "$url" "$sum"
      else fetch "$url" "$sum" "$OUT/$name/$(basename "$url")"; fi
    done < "$WORK/list"
  done < "$manifest"
  cp "$manifest" "$OUT/"
  cat > "$OUT/README.txt" <<TXT
Source code for the ffmpeg and ffprobe programs inside Master Downloader $VERSION for macOS.
They are unmodified Homebrew builds. Each folder holds the original source archive, any patch, and the Homebrew
formula (.rb) with the build steps. BUNDLED_VERSIONS.txt lists every bundled part. ffmpeg as built here is under
the GNU General Public License, version 3 or later; the other licences are inside the archives.
To replace them in the app, put your own builds in "Master Downloader.app/Contents/Helpers" and sign the app again
with: codesign --force --deep --sign - "Master Downloader.app"
TXT
}

[ "$PLATFORM" = mac ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
rm -rf "$OUT"; mkdir -p "$OUT"
"$PLATFORM"
(cd "$OUT" && find . -type f ! -name SHA256SUMS.txt -print0 | sort -z | xargs -0 shasum -a 256 > SHA256SUMS.txt)
TAR="$ROOT/build/sources/Master-Downloader-$VERSION-$PLATFORM-sources.tar"
tar -C "$ROOT/build/sources" -cf "$TAR" "$PLATFORM"
[ $KEEP = 1 ] || rm -rf "$OUT"
echo "Done: $TAR ($(du -h "$TAR" | cut -f1))"
