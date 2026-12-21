# Exact versions of the programs bundled with the Windows app. Read by fetch-tools.sh and ../../scripts/collect-sources.sh.
# To update: change the version, then take each SHA-256 from the "digest" GitHub shows for the release file
# (gh api repos/OWNER/REPO/releases/tags/TAG). Steps: docs/RELEASING.md.
YTDLP_VERSION="2026.12.12"
YTDLP_SHA256="4ecf269cf8d492df9a1e5c8b52658a2b531bb18cb7739045229707fa3d8c76b6"          # yt-dlp.exe
YTDLP_SOURCE_SHA256="8376e3b29d340851a8e17fe1d061dc78c9e9ff137f0e3bc21581105039acec25"   # yt-dlp.tar.gz
YTDLP_PYTHON="3.14.11"                    # the Python inside yt-dlp.exe
YTDLP_PYTHON_SHA256="f5ef0f2eee3292c1f4bc08318f5325fa1fbb050d1f1182ec44f261492281a1c4"

# A month-end build: BtbN keeps those for two years, daily builds only for two weeks.
FFMPEG_BUILD_TAG="autobuild-2026-11-30-12-45"
FFMPEG_ZIP="ffmpeg-n9.1-7-gb19b76de55-win64-gpl-9.1.zip"
FFMPEG_SHA256="9eed0a1d7afe36f2ecb44c03104a545c62ef87cc017f7d862ea18bffe0204a14"
FFMPEG_REPO="https://github.com/FFmpeg/FFmpeg.git"
FFMPEG_COMMIT="b19b76de5528db185d0887a931957afbb16d3194"                   # the commit in the file name
FFMPEG_BUILD_REPO="https://github.com/BtbN/FFmpeg-Builds.git"
FFMPEG_BUILD_COMMIT="c749f2e6531ef8ff4b83c5babe7af739d5243aa6"   # the commit of the tag

DENO_VERSION="2.9.9"
DENO_SHA256="efdeb5d780faba02b4af2dddaaae6b360c188f97f0e43774df56e0240b7aeade"           # deno-x86_64-pc-windows-msvc.zip
