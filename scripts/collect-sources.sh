#!/bin/bash
# Collects the source code that must accompany a release, because the app ships a GPL build of ffmpeg
# (and, on Windows, the GPL yt-dlp.exe). Attach the resulting .tar files to the same GitHub release.
#
#   scripts/collect-sources.sh mac [--all] [--keep]      after scripts/build-app.sh
#   scripts/collect-sources.sh windows [--only REGEX] [--keep]
#   scripts/collect-sources.sh windows --list            print what would be fetched, download nothing
#
# mac      Reads build/BUNDLED_VERSIONS.txt (written by build-app.sh: the exact Homebrew builds in the app) and the
#          formula files Homebrew keeps with each installed version, so the sources always match the binaries.
#          Run it on the build machine, before "brew upgrade". --all adds the permissively licensed parts too.
# windows  Reads the pins in Windows/scripts/tool-versions.sh. Uses git and svn; also cargo for Rust crates.
# --keep   Keep the unpacked folder next to the .tar.
# Every download is checked against a SHA-256 or a git commit. Any failure stops the script.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${1:-}"; [ $# -gt 0 ] && shift
ALL=0 KEEP=0 LIST=0 ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --all) ALL=1 ;; --keep) KEEP=1 ;; --list) LIST=1 ;;
    --only) ONLY="${2:?--only needs a pattern}"; shift ;;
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

[ "$PLATFORM" != windows ] || [ $LIST = 1 ] || command -v svn >/dev/null || [ -n "$ONLY" ] || die "svn is needed for two of the libraries (brew install subversion)"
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

windows() {
  # shellcheck source=/dev/null
  . "$ROOT/Windows/scripts/tool-versions.sh"
  local recipes="$WORK/FFmpeg-Builds" name url ref sub
  echo "Build recipes"
  git init -q "$recipes"
  git -C "$recipes" fetch -q --depth 1 "$FFMPEG_BUILD_REPO" "$FFMPEG_BUILD_COMMIT"
  git -C "$recipes" checkout -q FETCH_HEAD
  # Reads (never runs) the recipe files: repository and commit of each library. Linux-only and non-free stages are left out.
  python3 -I - "$recipes" > "$WORK/list" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1]); seen = set()
for f in sorted(root.glob("scripts.d/**/*.sh")):
    t = f.read_text()
    if re.search(r'\$TARGET != linux\* \]\] && return|\$TARGET == linux\* \]\] \|\| return|nonfree\* \]\] \|\| return', t): continue
    v = dict(re.findall(r'^SCRIPT_(\w+)="([^"\n]*)"$', t, re.M))
    for n in ("", "2", "3"):
        if not v.get("REPO" + n): continue
        ref = v.get("COMMIT" + n) or "r" + v["REV"]
        key = (v["REPO" + n], ref)
        if key in seen: continue
        seen.add(key)
        url = v.get("MIRROR" + n, key[0])
        # openssl's submodules are only used by its tests, which the recipe turns off.
        sub = "sub" if "submodule" in t and "openssl" not in f.stem else "-"
        print(re.sub(r"^\d+-", "", f.stem) + (n and "-" + n), url if url.startswith("http") else key[0], ref, sub)
PY
  echo "ffmpeg $FFMPEG_REPO $FFMPEG_COMMIT" >> "$WORK/list"
  if [ $LIST = 1 ]; then cat "$WORK/list"; echo "yt-dlp $YTDLP_VERSION, its Python packages, Python $YTDLP_PYTHON"; return; fi

  rm -rf "$recipes/.git"; tar -C "$WORK" -cJf "$OUT/FFmpeg-Builds-recipes.tar.xz" FFmpeg-Builds
  while read -r name url ref sub; do
    if [ -n "$ONLY" ] && ! [[ "$name" =~ $ONLY ]]; then continue; fi
    if [[ "$ref" == r[0-9]* && "$url" == *svn* ]]; then
      echo "  $url @ $ref"
      svn export -q --non-interactive --username anonymous --password "" -r "${ref#r}" "$url@${ref#r}" "$WORK/$name"
      tar -C "$WORK" -cJf "$OUT/$name.tar.xz" "$name"; rm -rf "${WORK:?}/$name"
    else git_source "$name" "$url" "$ref" "$sub"; fi
  done < "$WORK/list"

  if [ -z "$ONLY" ] || [[ yt-dlp =~ $ONLY ]]; then
    echo "yt-dlp $YTDLP_VERSION"
    mkdir -p "$OUT/yt-dlp"
    fetch "https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_VERSION/yt-dlp.tar.gz" "$YTDLP_SOURCE_SHA256" "$OUT/yt-dlp/yt-dlp.tar.gz"
    git_source yt-dlp-repository https://github.com/yt-dlp/yt-dlp.git "$YTDLP_VERSION"
    tar -xJf "$OUT/yt-dlp-repository.tar.xz" -C "$WORK"
    python3 -I - "$WORK/yt-dlp-repository/bundle/requirements" > "$WORK/pypi" <<'PY'
import json, pathlib, re, subprocess, sys
seen = {}
for n in ("default", "curl-cffi", "win-x64-pyinstaller"):
    text = (pathlib.Path(sys.argv[1]) / f"{n}.txt").read_text()
    # yt-dlp's own build of PyInstaller is given as a link to a wheel.
    text = re.sub(r"^pyinstaller @ \S+/pyinstaller-([0-9.]+)-", r"pyinstaller==\1 ", text, flags=re.M)
    for name, ver, rest in re.findall(r'^([A-Za-z0-9_.-]+)==(\S+)([^\n]*)', text, re.M):
        if "darwin" in rest or "!= 'cpython'" in rest: continue
        seen[name] = ver
for name, ver in sorted(seen.items()):
    d = json.loads(subprocess.run(["curl", "-fsSL", "--retry", "3", f"https://pypi.org/pypi/{name}/{ver}/json"], check=True, capture_output=True).stdout)
    s = [u for u in d["urls"] if u["packagetype"] == "sdist"]
    if not s: sys.exit(f"{name} {ver} has no source archive on PyPI")
    print(s[0]["url"], s[0]["digests"]["sha256"])
PY
    while read -r url ref; do fetch "$url" "$ref" "$OUT/yt-dlp/$(basename "$url")"; done < "$WORK/pypi"
    fetch "https://www.python.org/ftp/python/$YTDLP_PYTHON/Python-$YTDLP_PYTHON.tgz" "$YTDLP_PYTHON_SHA256" "$OUT/yt-dlp/Python-$YTDLP_PYTHON.tgz"
  fi
  cat > "$OUT/README.txt" <<TXT
Source code for the programs bundled with Master Downloader $VERSION for Windows:
- ffmpeg.exe, ffprobe.exe ($FFMPEG_ZIP): every library built into them, and the recipes and patches used
  (FFmpeg-Builds-recipes.tar.xz). As built, they are under the GNU GPL, version 3 or later.
- yt-dlp.exe $YTDLP_VERSION: yt-dlp, the Python packages inside it, and Python. As built, it is under the GNU GPL, version 3 or later.
They are the unmodified files published by their projects.
TXT
}

case "$PLATFORM" in mac|windows) ;; *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;; esac
if [ $LIST = 1 ]; then [ "$PLATFORM" = windows ] || die "--list is for windows"; windows; exit 0; fi
rm -rf "$OUT"; mkdir -p "$OUT"
"$PLATFORM"
(cd "$OUT" && find . -type f ! -name SHA256SUMS.txt -print0 | sort -z | xargs -0 shasum -a 256 > SHA256SUMS.txt)
TAR="$ROOT/build/sources/Master-Downloader-$VERSION-$PLATFORM-sources.tar"
tar -C "$ROOT/build/sources" -cf "$TAR" "$PLATFORM"
[ $KEEP = 1 ] || rm -rf "$OUT"
[ -z "$ONLY" ] || echo "Partial result (--only): not for a release."
echo "Done: $TAR ($(du -h "$TAR" | cut -f1))"
