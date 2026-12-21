# Third-party notices

Master Downloader's own code is under the [MIT licence](LICENSE). It includes, or works with, the software below, which keeps its own licences. The full texts are in [licenses/](licenses/), and inside the Mac app in `Contents/Resources/licenses`.

## MIT and GPL together

The app starts ffmpeg and yt-dlp as separate programs, through their command lines, and has no GPL code in it or linked to it, so each program keeps its own licence: MIT for Master Downloader, GPL for them. Shipping them side by side is what the GPL calls an aggregate, and it means every release must include the GPL text and the exact source code of those programs, which is attached to each release as `Master-Downloader-<version>-mac-sources.tar` and `-windows-sources.tar`.

## In the Mac app

The exact versions in a given build are in `licenses/BUNDLED_VERSIONS.txt` inside the app. All of these are unmodified Homebrew builds. `scripts/build-app.sh` only rewrites the paths they use to find each other, and signs them again.

**Used by the app itself** (linked)

| Software | Licence | Texts |
|---|---|---|
| [libtorrent (Rasterbar)](https://www.libtorrent.org) | BSD-3-Clause | [licenses/libtorrent-rasterbar](licenses/libtorrent-rasterbar) |
| [OpenSSL 4](https://www.openssl.org) | Apache-2.0 | [licenses/openssl@4](licenses/openssl@4) |
| [Boost](https://www.boost.org) (headers, compiled in) | BSL-1.0 | [licenses/boost](licenses/boost) |

**ffmpeg and ffprobe** (separate programs, with these libraries next to them)

The bundled [ffmpeg](https://ffmpeg.org) is built with `--enable-gpl --enable-version3`, so as a whole it is under the **GNU General Public License, version 3 or later**.

| Software | Licence | Texts |
|---|---|---|
| ffmpeg, ffprobe, libav*, libsw* | GPL-3.0-or-later as built | [licenses/ffmpeg](licenses/ffmpeg) |
| [x264](https://www.videolan.org/developers/x264.html) | GPL-2.0-or-later | [licenses/x264](licenses/x264) |
| [x265](https://www.x265.org) | GPL-2.0-or-later | [licenses/x265](licenses/x265) |
| [LAME](https://lame.sourceforge.io) | LGPL-2.0-or-later | [licenses/lame](licenses/lame) |
| [mpg123](https://www.mpg123.de) | LGPL-2.1 | [licenses/mpg123](licenses/mpg123) |
| [SVT-AV1](https://gitlab.com/AOMediaCodec/SVT-AV1) | BSD-3-Clause-Clear, AOM Patent License 1.0 | [licenses/svt-av1](licenses/svt-av1) |
| [dav1d](https://code.videolan.org/videolan/dav1d) | BSD-2-Clause | [licenses/dav1d](licenses/dav1d) |
| [libvpx](https://github.com/webmproject/libvpx) | BSD-3-Clause | [licenses/libvpx](licenses/libvpx) |
| [Opus](https://opus-codec.org) | BSD-3-Clause | [licenses/opus](licenses/opus) |
| [VMAF](https://github.com/Netflix/vmaf) | BSD-2-Clause-Patent | [licenses/libvmaf](licenses/libvmaf) |
| [liblzma (XZ Utils)](https://tukaani.org/xz/) | 0BSD | [licenses/xz](licenses/xz) |
| [OpenSSL 3](https://www.openssl.org) | Apache-2.0 | [licenses/openssl@3](licenses/openssl@3) |

**deno** (separate program, used by yt-dlp for some sites)

| Software | Licence | Texts |
|---|---|---|
| [Deno](https://deno.com) | MIT | [licenses/deno](licenses/deno) |
| V8, ICU (inside Deno) | BSD-3-Clause, Unicode-3.0 | [licenses/deno](licenses/deno) |
| [Little CMS](https://www.littlecms.com) | MIT | [licenses/little-cms2](licenses/little-cms2) |
| [SQLite](https://www.sqlite.org) | Public domain | [licenses/sqlite](licenses/sqlite) |

Deno also has several hundred Rust libraries compiled in. They are listed in the `Cargo.lock` file of [its source](https://github.com/denoland/deno).

## In the Windows app

| Software | Licence | Texts |
|---|---|---|
| [Tauri](https://tauri.app) and 401 other Rust crates | Mostly MIT or Apache-2.0. Five are MPL-2.0: cssparser, cssparser-macros, dtoa-short, option-ext, selectors (unmodified, source on [crates.io](https://crates.io)) | [list](licenses/rust-crates/CRATES.txt), [texts](licenses/rust-crates/LICENSES.txt) |
| [librqbit](https://github.com/ikatson/rqbit) 9.1.0, **changed** | Apache-2.0 | [what was changed](Windows/vendor/librqbit/NOTICE-MODIFICATIONS.md), [text](Windows/vendor/librqbit/LICENSE) |
| ffmpeg.exe, ffprobe.exe, built by [BtbN](https://github.com/BtbN/FFmpeg-Builds) | GPL-3.0-or-later as built | [licenses/ffmpeg](licenses/ffmpeg), [library list](licenses/ffmpeg-windows/LIBRARIES.txt) |
| [yt-dlp.exe](https://github.com/yt-dlp/yt-dlp) | The code is in the public domain (Unlicense). The .exe also contains GPL parts, so as a whole it is GPL-3.0-or-later | [licenses/yt-dlp](licenses/yt-dlp), [GPL text](licenses/ffmpeg/COPYING.GPLv3) |
| deno.exe | MIT | [licenses/deno](licenses/deno) |

The exact versions are in [Windows/scripts/tool-versions.sh](Windows/scripts/tool-versions.sh).

## Downloaded later, not included

- **yt-dlp** for Mac: the app downloads it from yt-dlp's GitHub releases on first launch and keeps it up to date (you can turn updates off). Licences as above.
- **Whisper model** (`ggml-base.bin`, MIT): only when you press its download button. The `whisper-cli` program comes from [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT), which you install yourself.

## Names

Product names such as DaVinci Resolve, Premiere Pro, After Effects, Chrome and Raycast belong to their owners. Master Downloader is not made or endorsed by any of them.
